#!/usr/bin/env bash
# Checks the system integration of a release build in a running emulator:
# media session, notification, media keys (the path Bluetooth/AVRCP buttons
# use), the gapless move to the next track, playing again after Android
# stopped the idle service, and playback resumption after the process died.
# These are what unit tests can't catch, see docs/ANDROID.md.
#
# Needs a booted emulator with the app logged in (a fresh install can log in
# with --login), or --fake-server. Plays the first album on the home screen.
#
#   tool/emulator_check.sh            # install the APK in build/ and check
#   tool/emulator_check.sh --build    # build the release APK first
#   tool/emulator_check.sh --apk x.apk   # e.g. a known-good build to compare
#   tool/emulator_check.sh --no-install  # check what's installed
#   VOIDWEAVER_URL=https://... VOIDWEAVER_USER=... VOIDWEAVER_PASSWORD=... \
#     tool/emulator_check.sh --login  # log in on a fresh install first
#   tool/emulator_check.sh --fake-server --build   # no server or login needed
#
# --fake-server runs the tests' fake Subsonic server on this machine
# (tool/fake_server.dart), reachable in the emulator as https://localhost
# through `adb reverse`, clears the app's data and logs in to it. The APK has
# to trust that server: --build makes a release build that does
# (-PtrustFakeServer=true and the VOIDWEAVER_TEST_CA define, otherwise like
# the release build, R8 included) and moves it to build/emulator-check/, so it's
# never mistaken for the real one. On an emulator whose own ABI is x86_64 (the
# nightly workflow's), that build is for x86_64; the release APK is arm64 only.
#
# Exits non-zero if a check fails, and saves a screenshot, the UI hierarchy
# and logcat to build/emulator-check/diagnostics/. It stops at the first
# failure that makes the rest meaningless (no app, no login, no playback).

set -uo pipefail

SDK="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
ADB="$SDK/platform-tools/adb"
PKG=red.ochsenbein.voidweaver
APK=build/app/outputs/flutter-apk/app-release.apk
FAKE_SERVER_APK=build/emulator-check/app-release-trusts-fake-server.apk
FAKE_SERVER_PORT="${FAKE_SERVER_PORT:-8443}"
build=false install=true login=false fake_server=false apk_given=false

while [ $# -gt 0 ]; do
  case "$1" in
    --build) build=true ;;
    --apk) APK="$2"; apk_given=true; shift ;;
    --no-install) install=false ;;
    --login) login=true ;;
    --fake-server) fake_server=true login=true ;;
    -h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

cd "$(dirname "$0")/.."

failures=0
pass() { echo "  ok    $1"; }
fail() { echo "  FAIL  $1"; failures=$((failures + 1)); }
step() { echo; echo "== $1"; }
key() { "$ADB" shell input keyevent "$1"; }

# The app's sessions in `dumpsys media_session`, one block each
sessions() {
  "$ADB" shell dumpsys media_session | grep -A12 "package=$PKG"
}
session_count() { "$ADB" shell dumpsys media_session | grep -c "package=$PKG"; }
session_active() { sessions | grep -m1 -o 'active=[a-z]*' | cut -d= -f2; }
# PLAYING, PAUSED, NONE, ...
session_state() {
  sessions | grep -m1 -o 'state=PlaybackState {state=[A-Z_]*' | sed 's/.*state=//'
}
# "title, artist, album"
session_title() {
  sessions | grep -m1 -o 'description=.*' | sed 's/description=//' | tr -d '\r'
}
app_pid() { "$ADB" shell pidof "$PKG" | tr -d '\r'; }

# Waits up to $2 seconds (default 15) for the session to be in state $1
wait_state() {
  local want="$1" timeout="${2:-15}" i
  for ((i = 0; i < timeout * 2; i++)); do
    [ "$(session_state)" = "$want" ] && return 0
    sleep 0.5
  done
  return 1
}

# Waits up to $2 seconds for the title to differ from $1
wait_title_change() {
  local from="$1" timeout="${2:-15}" i
  for ((i = 0; i < timeout * 2; i++)); do
    local now
    now="$(session_title)"
    [ -n "$now" ] && [ "$now" != "$from" ] && return 0
    sleep 0.5
  done
  return 1
}

expect_state() {
  local want="$1" what="$2"
  if wait_state "$want"; then
    pass "$what: $want"
  else
    fail "$what: expected $want, got '$(session_state)' (active=$(session_active))"
  fi
}

# The UI hierarchy, one <node .../> per line. Flutter exposes its semantics
# (labels, hints) to uiautomator. Empty while the screen doesn't settle.
ui_nodes() {
  "$ADB" shell uiautomator dump /sdcard/voidweaver_ui.xml >/dev/null 2>&1 || return 0
  "$ADB" shell cat /sdcard/voidweaver_ui.xml | grep -o '<node [^>]*>'
}

# Waits up to $2 seconds (default 30) for a node matching the regex $1
wait_ui() {
  local pattern="$1" end=$((SECONDS + ${2:-30}))
  while [ "$SECONDS" -lt "$end" ]; do
    ui_nodes | grep -qE "$pattern" && return 0
    sleep 1
  done
  return 1
}

# Taps the center of the first node matching the regex $1
tap_ui() {
  local bounds
  bounds="$(ui_nodes | grep -m1 -E "$1" | grep -o 'bounds="[^"]*"')"
  [ -n "$bounds" ] || return 1
  # bounds="[x1,y1][x2,y2]"
  set -- $(echo "$bounds" | tr -c '0-9' ' ')
  "$ADB" shell input tap $((($1 + $3) / 2)) $((($2 + $4) / 2))
}

# Screenshot, UI hierarchy and log, to see what went wrong
DIAGNOSTICS=build/emulator-check/diagnostics
save_diagnostics() {
  local name="$1"
  mkdir -p "$DIAGNOSTICS"
  "$ADB" exec-out screencap -p >"$DIAGNOSTICS/$name.png" 2>/dev/null
  ui_nodes >"$DIAGNOSTICS/$name-ui.txt"
  "$ADB" logcat -d >"$DIAGNOSTICS/$name-logcat.txt" 2>/dev/null
  echo "        saved $DIAGNOSTICS/$name.png, -ui.txt, -logcat.txt"
}

# A failure that makes every later check meaningless: stop here
fatal() {
  fail "$1"
  save_diagnostics "$2"
  echo
  echo "Stopped after $failures failed check(s)."
  exit 1
}

# `input text` needs spaces as %s and shell metacharacters escaped
type_text() {
  local escaped
  escaped="$(printf '%s' "$1" | sed -e 's/[][\\&|;<>()$`"'"'"'*?~#!{}]/\\&/g' -e 's/ /%s/g')"
  "$ADB" shell input text "$escaped"
}

"$ADB" get-state >/dev/null 2>&1 || { echo "No device. Start the emulator first (see docs/ANDROID.md)." >&2; exit 2; }

# The release APK is arm64 only (tool/build_release_apk.sh), so an x86_64
# emulator can't install it, unless it translates ARM code (the nightly
# workflow's lists arm64-v8a after x86_64), which is slower. The APK
# --fake-server --build makes is only for this check, so on an emulator whose
# own ABI is x86_64 it's built for x86_64: R8 and the manifest are the same for
# every ABI. Checked before --build builds it, which takes minutes (make
# check-emulator builds before it runs this script).
target_platform=android-arm64
if $install && ! $apk_given; then
  abi="$("$ADB" shell getprop ro.product.cpu.abi | tr -d '\r')"
  abis="$("$ADB" shell getprop ro.product.cpu.abilist | tr -d '\r')"
  if [ "$abi" = x86_64 ] && $fake_server && $build; then
    target_platform=android-x64
  else
    case ",$abis," in
      *,arm64-v8a,*) ;;
      *)
        remedy=
        [ "$abi" = x86_64 ] && remedy=", or --fake-server --build, which builds for x86_64"
        echo "The release APK is arm64 only; this device supports $abis. Use an arm64 emulator (see docs/ANDROID.md)$remedy." >&2
        exit 2
        ;;
    esac
  fi
fi

if $fake_server; then
  $apk_given || APK="$FAKE_SERVER_APK"
  export VOIDWEAVER_URL="https://localhost:$FAKE_SERVER_PORT"
  export VOIDWEAVER_USER=alice VOIDWEAVER_PASSWORD=secret
fi

if $build && $fake_server; then
  step "Building the release APK that trusts the fake server ($target_platform)"
  ca="$(base64 < android/app/src/fakeServer/res/raw/fake_subsonic_server.pem | tr -d '\n')"
  RELEASE_TARGET_PLATFORM="$target_platform" tool/build_release_apk.sh \
    -PtrustFakeServer=true --dart-define=VOIDWEAVER_TEST_CA="$ca" || exit 1
  mkdir -p "$(dirname "$FAKE_SERVER_APK")"
  # Out of the place of the real release APK
  mv build/app/outputs/flutter-apk/app-release.apk "$FAKE_SERVER_APK"
  rm -f build/app/outputs/flutter-apk/app-release.apk.sha1
elif $build; then
  step "Building release APK"
  tool/build_release_apk.sh || exit 1
fi

server_pid=""
cleanup() {
  if [ -n "$server_pid" ]; then
    kill "$server_pid" 2>/dev/null
    for _ in $(seq 1 20); do
      kill -0 "$server_pid" 2>/dev/null || break
      sleep 0.5
    done
    kill -9 "$server_pid" 2>/dev/null
    wait "$server_pid" 2>/dev/null
    "$ADB" reverse --remove "tcp:$FAKE_SERVER_PORT" >/dev/null 2>&1
  fi
}
trap cleanup EXIT

if $fake_server; then
  step "Starting the fake Subsonic server"
  server_log="$(mktemp "${TMPDIR:-/tmp}/voidweaver-fake-server.XXXXXX")"
  dart run tool/fake_server.dart "$FAKE_SERVER_PORT" >"$server_log" 2>&1 &
  server_pid=$!
  for _ in $(seq 1 120); do
    grep -q 'Fake Subsonic server at' "$server_log" && break
    kill -0 "$server_pid" 2>/dev/null || break
    sleep 0.5
  done
  if ! grep -q 'Fake Subsonic server at' "$server_log"; then
    echo "The fake server didn't start:" >&2
    cat "$server_log" >&2
    exit 2
  fi
  "$ADB" reverse "tcp:$FAKE_SERVER_PORT" "tcp:$FAKE_SERVER_PORT" >/dev/null || exit 2
  pass "$(grep -m1 -o 'Fake Subsonic server at.*' "$server_log")"
fi

if $install; then
  step "Installing $APK"
  [ -f "$APK" ] || { echo "No APK at $APK, run with --build." >&2; exit 2; }
  "$ADB" install -r "$APK" >/dev/null || { echo "Install failed" >&2; exit 1; }
  pass "installed"
fi

if $fake_server; then
  # A fresh start at the login screen
  "$ADB" shell pm clear "$PKG" >/dev/null || exit 2
fi

rm -rf "$DIAGNOSTICS"

# The setup screen and the home screen (its album list order toggle)
SETUP_SCREEN='content-desc="Voidweaver Setup"'
HOME_SCREEN='content-desc="Recently (played|added)"'

step "Starting the app"
"$ADB" shell am start -W -n "$PKG/.MainActivity" >/dev/null
# A slow emulator can take far longer than a few seconds
if $login; then
  wait_ui "$SETUP_SCREEN" 60 || fatal "no setup screen after 60s" start
else
  wait_ui "$HOME_SCREEN" 60 || fatal "no home screen after 60s (logged in?)" start
fi
pass "app started"

if $login; then
  : "${VOIDWEAVER_URL:?set VOIDWEAVER_URL}" "${VOIDWEAVER_USER:?set VOIDWEAVER_USER}"
  : "${VOIDWEAVER_PASSWORD:?set VOIDWEAVER_PASSWORD}"
  step "Logging in"
  # Key sequence from docs/ANDROID.md: tab between the fields. The first text
  # field is the server URL; not found by its hint, which uiautomator's dump
  # leaves out before Android 16 (API 35, the nightly workflow's emulator)
  tap_ui 'class="android.widget.EditText"' || fatal "no server URL field" login
  type_text "$VOIDWEAVER_URL"
  key 61
  type_text "$VOIDWEAVER_USER"
  key 61
  type_text "$VOIDWEAVER_PASSWORD"
  # Enter in the password field submits the form, like the Connect button
  key 66
  wait_ui "$HOME_SCREEN" 60 || fatal "no home screen 60s after submitting the login" login
  pass "logged in"
fi

step "Playback from the app"
# The first album card: its label is "title, artist, n songs • duration"
tap_ui 'content-desc="[^"]*&#10;[0-9]+ songs? ' || fatal "no album on the home screen" home
if ! wait_state PLAYING 30; then
  fatal "after tapping the first album: expected PLAYING, got '$(session_state)' (active=$(session_active))" playback
fi
pass "after tapping the first album: PLAYING"
if [ "$(session_active)" = true ]; then pass "session active"; else fail "session not active (active=$(session_active))"; fi
count="$(session_count)"
if [ "$count" = 1 ]; then pass "one session"; else fail "$count sessions, expected 1"; fi
title="$(session_title)"
if [ -n "$title" ]; then pass "metadata: $title"; else fail "no metadata in the session"; fi

notification="$("$ADB" shell dumpsys notification --noredact | grep -A40 "pkg=$PKG")"
if echo "$notification" | grep -q 'category=transport' &&
  echo "$notification" | grep -q 'Notification$MediaStyle'; then
  pass "media notification posted"
else
  fail "no media notification (MediaStyle, category=transport)"
fi

step "Media keys"
key KEYCODE_MEDIA_PAUSE;      expect_state PAUSED  "MEDIA_PAUSE"
key KEYCODE_MEDIA_PLAY;       expect_state PLAYING "MEDIA_PLAY"
key KEYCODE_MEDIA_PLAY_PAUSE; expect_state PAUSED  "MEDIA_PLAY_PAUSE"
key KEYCODE_MEDIA_PLAY_PAUSE; expect_state PLAYING "MEDIA_PLAY_PAUSE"

title="$(session_title)"
key KEYCODE_MEDIA_NEXT
if wait_title_change "$title"; then
  pass "MEDIA_NEXT: $(session_title)"
else
  fail "MEDIA_NEXT: title stayed '$title'"
fi
expect_state PLAYING "after MEDIA_NEXT"
# Within the first seconds of a track, Previous goes back a track rather
# than restarting it
next_title="$(session_title)"
sleep 1   # past the skip debounce
key KEYCODE_MEDIA_PREVIOUS
if wait_title_change "$next_title" && [ "$(session_title)" = "$title" ]; then
  pass "MEDIA_PREVIOUS: $(session_title)"
else
  fail "MEDIA_PREVIOUS: expected '$title', got '$(session_title)'"
fi
expect_state PLAYING "after MEDIA_PREVIOUS"

step "Gapless move to the next track"
title="$(session_title)"
# Near the end of the seek bar: the last seconds. Its node in the dump is only
# the thumb, but its vertical center is the track's, whatever the system bars
# take; the track spans the screen's width (to about x=1048 at 1080 pixels).
# Read while paused: the moving bar keeps the screen from settling, and
# uiautomator dumps nothing then.
key KEYCODE_MEDIA_PAUSE
wait_state PAUSED
wait_ui 'class="android.widget.SeekBar"' 10
seek_y="$(ui_nodes | grep -m1 'class="android.widget.SeekBar"' |
  grep -o 'bounds="[^"]*"' | tr -c '0-9' ' ' | awk '{print int(($2 + $4) / 2)}')"
key KEYCODE_MEDIA_PLAY
expect_state PLAYING "before seeking to the end"
if [ -n "$seek_y" ]; then
  "$ADB" shell input tap 1035 "$seek_y"
else
  fail "no seek bar on the screen"
fi
if wait_title_change "$title" 30; then
  pass "moved on to: $(session_title)"
else
  fail "still on '$title' after seeking to its end"
fi
expect_state PLAYING "after the track ended"

step "Playing again after Android stopped the idle service"
# Overnight: stopped (or paused for long), Android stops the service about a
# minute after the app went idle in the background; the sessions stay. The
# next play must bring the foreground service and notification back.
service_records() {
  "$ADB" shell dumpsys activity services "$PKG" | grep -c 'ServiceRecord' | tr -d '\r'
}
stale_intents() { "$ADB" logcat -d | grep -c 'stale start intent' | tr -d '\r'; }
stale_before="$(stale_intents)"
key KEYCODE_HOME
sleep 1
key KEYCODE_MEDIA_STOP
sleep 2
"$ADB" shell am make-uid-idle "$PKG"
for _ in $(seq 1 60); do
  [ "$(service_records)" = 0 ] && break
  sleep 3
done
if [ "$(service_records)" = 0 ]; then
  pass "service stopped while idle, process still running ($(app_pid))"
  "$ADB" shell am start -W -n "$PKG/.MainActivity" >/dev/null
  wait_ui "$HOME_SCREEN" 30 || fatal "no home screen after reopening the app" reopen
  tap_ui 'content-desc="[^"]*&#10;[0-9]+ songs? ' || fatal "no album on the home screen" reopen
  expect_state PLAYING "after tapping the first album"
  key KEYCODE_HOME
  sleep 10
  if "$ADB" shell dumpsys activity services "$PKG" | grep -q 'isForeground=true'; then
    pass "foreground service back"
  else
    fail "no foreground service while playing in the background"
  fi
  if "$ADB" shell dumpsys notification | grep -q "pkg=$PKG"; then
    pass "notification back"
  else
    fail "no notification while playing in the background"
  fi
  if [ "$(stale_intents)" = "$stale_before" ]; then
    pass "no stale start intents"
  else
    fail "Media3 stopped the service for a stale start intent"
  fi
else
  fail "the service still runs after the app was idle for 3 minutes"
fi

step "Playback resumption after the process died"
key KEYCODE_MEDIA_PAUSE
expect_state PAUSED "paused"
title="$(session_title)"
old_pid="$(app_pid)"
# Swipe the app away in Recents. The gesture sometimes doesn't register
# (the task stays, the service with it, and am kill never applies), so
# check for the app's task and swipe again.
app_task() { "$ADB" shell dumpsys activity recents | grep -q "$PKG"; }
key KEYCODE_APP_SWITCH
sleep 2
for _ in $(seq 1 6); do
  "$ADB" shell input swipe 540 1300 540 150 300   # swipe the app away
  sleep 2
  app_task || break   # a swipe that registers removes the task
done
key KEYCODE_HOME
sleep 1
# am kill only kills processes with nothing left running, so give the
# service the swipe stopped time to disappear
for _ in $(seq 1 10); do
  [ "$(service_records)" = 0 ] && break
  sleep 1
done
if app_task; then
  fail "swiping the app away in Recents didn't remove the task"
elif [ "$(service_records)" != 0 ]; then
  fail "the service still runs after the app was swiped away"
else
  # Not `am force-stop`: it disables the app's receivers
  for _ in $(seq 1 10); do
    [ -z "$(app_pid)" ] && break
    "$ADB" shell am kill "$PKG"
    sleep 1
  done
  if [ -z "$(app_pid)" ]; then
    pass "process gone (was $old_pid)"
    key KEYCODE_MEDIA_PLAY
    if wait_state PLAYING 20; then
      pass "MEDIA_PLAY started a new process ($(app_pid)) that plays"
    else
      fail "MEDIA_PLAY: no playback (state '$(session_state)', pid '$(app_pid)')"
    fi
    if [ "$(session_title)" = "$title" ]; then
      pass "resumed the saved track: $title"
    else
      fail "resumed '$(session_title)', expected '$title'"
    fi
    sleep 2   # until the app's player took over the `resume` stand-in's session
    count="$(session_count)"
    if [ "$count" = 1 ]; then pass "one session"; else fail "$count sessions, expected 1"; fi
    # Android sends media buttons to that session; released, they'd only
    # reach MediaButtonReceiver, which ignores all but Play while the app runs
    button_session="$("$ADB" shell dumpsys media_session | grep -m1 'Media button session is' | tr -d '\r')"
    if echo "$button_session" | grep -q "$PKG/"; then
      pass "media buttons go to the app's session"
    else
      fail "media buttons don't go to the app's session (${button_session# *})"
    fi
    key KEYCODE_MEDIA_PAUSE; expect_state PAUSED "MEDIA_PAUSE after resuming"
  else
    fail "process still running after am kill"
  fi
fi

step "Errors in the log"
pid="$(app_pid)"
if [ -n "$pid" ]; then
  # The app's warnings and errors (Dart's `W/`/`S/` through the flutter tag,
  # the plugin's tags) and exceptions, without the system's noise
  errors="$("$ADB" logcat -d --pid="$pid" |
    grep -E " flutter *: [WS]/| [EW] (MediaCache|PlaybackService|VoidweaverGain|AndroidRuntime) *:|Exception" || true)"
  if [ -z "$errors" ]; then
    pass "no warnings or errors from the app"
  else
    # Not a failure by itself, but worth reading
    echo "$errors" | tail -20 | sed 's/^/  log   /'
  fi
fi

key KEYCODE_MEDIA_PAUSE

echo
if [ "$failures" -eq 0 ]; then
  echo "All checks passed."
else
  echo "$failures check(s) failed."
  save_diagnostics end
  exit 1
fi
