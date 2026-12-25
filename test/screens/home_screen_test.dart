import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    show CacheManager;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voidweaver/screens/home_screen.dart';
import 'package:voidweaver/services/app_state.dart';
import 'package:voidweaver/services/image_cache_manager.dart';
import 'package:voidweaver/services/audio_player_service.dart';
import 'package:voidweaver/services/network_errors.dart';
import 'package:voidweaver/services/settings_service.dart';
import 'package:voidweaver/services/subsonic_api.dart';
import 'package:voidweaver/services/replaygain_reader.dart';
import 'package:voidweaver/widgets/album_tile.dart';
import 'package:voidweaver/widgets/now_playing_view.dart';

import '../test_helpers/fake_audio_cache.dart';
import '../test_helpers/mock_audio_player.dart';
import '../test_helpers/mock_api.dart';
import '../test_helpers/mocks.mocks.dart';

/// An [AppState] that is logged in with the given API and player, without
/// a server.
class _FakeAppState extends AppState {
  final SubsonicApi _fakeApi;
  final AudioPlayerService _fakePlayer;
  final List<Album> _fakeAlbums;
  bool loggedOut = false;
  int pending = 0;

  _FakeAppState(this._fakeApi, this._fakePlayer, this._fakeAlbums);

  @override
  int get pendingScrobbles => pending;

  @override
  SubsonicApi? get api => _fakeApi;

  @override
  AudioPlayerService? get audioPlayerService => _fakePlayer;

  @override
  List<Album> get albums => _fakeAlbums;

  @override
  bool get isConfigured => true;

  @override
  Future<void> clearConfiguration() async => loggedOut = true;
}

/// A cover art cache that fails every download, and counts them by key
class _CountingCovers extends Fake implements CacheManager {
  final fetched = <String>[];

  @override
  Future<Never> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) {
    fetched.add(key!);
    return Future.error(Exception('offline'));
  }
}

/// Sets the screen to a phone's size (Pixel 8) in [orientation].
void _setOrientation(WidgetTester tester, Orientation orientation) {
  tester.view.devicePixelRatio = 2.625;
  tester.view.physicalSize = orientation == Orientation.portrait
      ? const Size(1080, 2400)
      : const Size(2400, 1080);
  addTearDown(tester.view.reset);
}

void main() {
  late MockSubsonicApi mockApi;
  late SettingsService settings;
  late AudioPlayerService service;
  late _FakeAppState appState;

  // Without cover art, so no image is loaded, and with ReplayGain data, so
  // it isn't read from the file
  Song song(String id) => Song(
    id: id,
    title: 'Title $id',
    artist: 'Artist $id',
    album: 'Album $id',
    duration: 180,
    replayGainTrackGain: -6.0,
  );

  final album = Album(
    id: 'album1',
    name: 'First Album',
    artist: 'Album Artist',
    songs: [song('s1'), song('s2')],
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    mockApi = newMockApi();
    when(mockApi.getStreamUrl(any)).thenAnswer(
      (invocation) =>
          'https://music.test/rest/stream?id=${invocation.positionalArguments.first}',
    );
    when(mockApi.readReplayGain(any))
        .thenAnswer((_) async => const ReplayGainData());

    settings = SettingsService();
    await settings.initialize();
    // Offline: preloading downloads nothing
    service = AudioPlayerService(
      mockApi,
      settings,
      audioPlayer: MockAudioPlayer(),
      audioCache: FakeAudioCache()..reachable = false,
    );
    appState = _FakeAppState(mockApi, service, [album]);
  });

  tearDown(() {
    service.dispose();
  });

  Future<void> pumpHome(WidgetTester tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: appState,
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump();
  }

  Future<void> playAlbum(WidgetTester tester) async {
    await tester.runAsync(() => service.playAlbum(album));
    await tester.pump();
  }

  Future<void> openNowPlaying(WidgetTester tester) async {
    await tester.tap(find.text('Now Playing'));
    // Lets the scroll to the current track run
    await tester.pumpAndSettle();
  }

  for (final orientation in Orientation.values) {
    group('in ${orientation.name}', () {
      testWidgets('shows the albums first', (tester) async {
        _setOrientation(tester, orientation);
        await pumpHome(tester);

        expect(find.text('First Album'), findsOneWidget);
        expect(find.text('No song playing'), findsNothing);
      });

      testWidgets('Now Playing says so when nothing plays', (tester) async {
        _setOrientation(tester, orientation);
        await pumpHome(tester);
        await openNowPlaying(tester);

        expect(find.text('No song playing'), findsOneWidget);
      });

      testWidgets('Now Playing shows the song and the playlist', (
        tester,
      ) async {
        _setOrientation(tester, orientation);
        await pumpHome(tester);
        await playAlbum(tester);
        await openNowPlaying(tester);

        final portrait = orientation == Orientation.portrait;
        // The song info and the player controls; in portrait also under its
        // cover in the playlist
        expect(find.text('Title s1'), findsNWidgets(portrait ? 3 : 2));
        expect(find.text('Album s1'), findsOneWidget);
        expect(find.text('Title s2'), portrait ? findsOneWidget : findsNothing);
        expect(find.text('Playlist: 1 of 2'), findsOneWidget);
        expect(find.byKey(const ValueKey('playlist-item-0')), findsOneWidget);
        expect(find.byKey(const ValueKey('playlist-item-1')), findsOneWidget);
      });

      testWidgets('Now Playing shows a song that is in the queue twice', (
        tester,
      ) async {
        _setOrientation(tester, orientation);
        await pumpHome(tester);
        final repeated = Album(
          id: 'album2',
          name: 'Second Album',
          artist: 'Album Artist',
          songs: [song('s1'), song('s2'), song('s1')],
        );
        await tester.runAsync(() => service.playAlbum(repeated));
        await tester.pump();
        await openNowPlaying(tester);

        expect(tester.takeException(), isNull);
        for (var i = 0; i < 3; i++) {
          expect(find.byKey(ValueKey('playlist-item-$i')), findsOneWidget);
        }
      });

      testWidgets('Now Playing follows a skip', (tester) async {
        _setOrientation(tester, orientation);
        await pumpHome(tester);
        await playAlbum(tester);
        await openNowPlaying(tester);

        await tester.runAsync(() async {
          await service.next();
        });
        await tester.pumpAndSettle();

        expect(find.text('Album s2'), findsOneWidget);
        if (orientation == Orientation.portrait) {
          expect(find.text('Playlist: 2 of 2'), findsOneWidget);
        }
      });
    });
  }

  testWidgets('Now Playing keeps its cover while the album plays on', (
    tester,
  ) async {
    final covers = _CountingCovers();
    when(mockApi.coverArtCache).thenReturn(covers);
    when(mockApi.getCoverArtUrl(any, size: anyNamed('size')))
        .thenReturn('https://music.test/cover');
    when(mockApi.coverArtCacheKey(any, size: anyNamed('size'))).thenAnswer(
      (invocation) =>
          '${invocation.positionalArguments.first}@${invocation.namedArguments[#size]}',
    );
    Song withCover(String id, String cover) => Song(
      id: id,
      title: 'Title $id',
      artist: 'Artist',
      album: 'Album',
      duration: 180,
      coverArt: cover,
      replayGainTrackGain: -6.0,
    );
    final covered = Album(
      id: 'covered',
      name: 'Covered',
      artist: 'Album Artist',
      songs: [
        withCover('c1', 'cover-a'),
        withCover('c2', 'cover-a'),
        withCover('c3', 'cover-b'),
      ],
    );
    // The size of the large cover; the playlist's are smaller
    int largeFetches(String cover) =>
        covers.fetched.where((key) => key.startsWith('$cover@6')).length;
    _setOrientation(tester, Orientation.portrait);
    await pumpHome(tester);
    await tester.runAsync(() => service.playAlbum(covered));
    await tester.pump();
    await openNowPlaying(tester);
    expect(largeFetches('cover-a'), 1);

    // Same cover: no new request, and the placeholder doesn't come back
    await tester.runAsync(() => service.next());
    await tester.pumpAndSettle();
    expect(service.currentSong?.id, 'c2');
    expect(largeFetches('cover-a'), 1);
    expect(largeFetches('cover-b'), 0);

    // Another cover is loaded. Skips closer than the debounce are dropped.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.runAsync(() => service.next());
    await tester.pumpAndSettle();
    expect(service.currentSong?.id, 'c3');
    expect(largeFetches('cover-b'), 1);
    expect(tester.takeException(), isNull);
  });

  group('Now Playing fits', () {
    // Long enough to be cut off everywhere
    const longName =
        'Symphony No. 9 in D minor, Op. 125 "Choral": IV. Finale, Presto and '
        'Allegro assai with the closing chorus on Schiller\'s Ode to Joy';
    final longSong = Song(
      id: 'long',
      title: longName,
      artist: longName,
      album: longName,
      duration: 180,
      coverArt: 'long-cover',
      replayGainTrackGain: -6.0,
    );
    final longAlbum = Album(
      id: 'long',
      name: 'Long',
      artist: 'A',
      songs: [longSong, song('s2')],
    );

    // The big title and cover of the tab, not those of the player controls
    final title = find.byWidgetPredicate(
      (w) => w is Text && w.data == longName && w.style?.fontSize == 20,
    );
    final cover = find.byType(AspectRatio);

    // Layout errors of the tab and what's around it. Not of the Albums tab,
    // which is laid out behind it and overflows on its own at 800x360 with
    // text at 2x.
    final errors = <String>[];
    setUp(errors.clear);
    void collectErrors() {
      final report = FlutterError.onError;
      FlutterError.onError = (details) {
        final text = details.toString();
        if (!text.contains('lib/widgets/album_list.dart')) errors.add(text);
      };
      addTearDown(() => FlutterError.onError = report);
    }

    Future<void> openWithLongSong(
      WidgetTester tester,
      Size size,
      double textScale,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final covers = _CountingCovers();
      when(mockApi.coverArtCache).thenReturn(covers);
      when(mockApi.getCoverArtUrl(any, size: anyNamed('size')))
          .thenReturn('https://music.test/cover');
      when(mockApi.coverArtCacheKey(any, size: anyNamed('size'))).thenAnswer(
        (invocation) =>
            '${invocation.positionalArguments.first}@'
            '${invocation.namedArguments[#size]}',
      );
      await tester.runAsync(() => service.playAlbum(longAlbum));
      final report = FlutterError.onError;
      collectErrors();
      await pumpHome(tester);
      await tester.tap(find.text('Now Playing'));
      await tester.pumpAndSettle();
      // Back before the test expects anything: its failures go through it
      FlutterError.onError = report;
    }

    for (final size in const [
      Size(360, 640),
      Size(360, 800),
      Size(411, 914),
      Size(800, 360),
      Size(914, 411),
    ]) {
      for (final textScale in [1.0, 1.3, 2.0]) {
        testWidgets(
          'on ${size.width.toInt()}x${size.height.toInt()} with text at '
          '${textScale}x',
          (tester) async {
            await openWithLongSong(tester, size, textScale);

            expect(errors, isEmpty);
            // The same image however small the cover gets
            final image = tester.widget<CoverArtImage>(
              find.descendant(of: cover, matching: find.byType(CoverArtImage)),
            );
            expect(image.cacheKey, 'long-cover@300');
            // Cut off on screen, but not for a screen reader
            expect(tester.getSemantics(title).label, contains(longName));
            final coverSize = tester.getSize(cover);
            expect(coverSize.width, coverSize.height);
            expect(coverSize.width, lessThanOrEqualTo(200));
            if (size.height > size.width) {
              expect(coverSize.width, greaterThanOrEqualTo(96));
              // Below one another, not on top of each other
              expect(
                tester.getRect(title).top,
                greaterThanOrEqualTo(tester.getRect(cover).bottom),
              );
              expect(
                tester.getRect(find.textContaining('Playlist:')).top,
                greaterThanOrEqualTo(tester.getRect(title).bottom),
              );
            }
          },
        );
      }
    }

    testWidgets('the cover keeps its full size on a large phone', (
      tester,
    ) async {
      await openWithLongSong(tester, const Size(411, 914), 1);

      expect(tester.getSize(cover), const Size(200, 200));
    });

    // How far the tab can be scrolled, if it can be at all
    double scrollExtent(WidgetTester tester) {
      final tab = find.descendant(
        of: find.byType(NowPlayingView),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      return tab.evaluate().isEmpty
          ? 0
          : tester.state<ScrollableState>(tab).position.maxScrollExtent;
    }

    testWidgets('the cover makes room for the rest on a small phone', (
      tester,
    ) async {
      await openWithLongSong(tester, const Size(360, 640), 1);

      expect(tester.getSize(cover).width, lessThan(200));
      expect(scrollExtent(tester), 0);
      expect(find.textContaining('Playlist:').hitTestable(), findsOneWidget);
    });

    testWidgets('scrolls on a small phone with a sleep timer', (tester) async {
      await openWithLongSong(tester, const Size(360, 640), 1);
      final report = FlutterError.onError;
      collectErrors();
      service.startSleepTimer(const Duration(minutes: 20));
      addTearDown(service.cancelSleepTimer);
      await tester.pump();

      // What doesn't fit can be scrolled to
      final extent = scrollExtent(tester);
      await tester.ensureVisible(find.textContaining('Playlist:'));
      await tester.pumpAndSettle();
      FlutterError.onError = report;

      expect(errors, isEmpty);
      expect(extent, greaterThan(0));
      expect(find.textContaining('Playlist:').hitTestable(), findsOneWidget);

      service.cancelSleepTimer();
      await tester.pumpAndSettle();
    });
  });

  testWidgets('a tablet in landscape has room for the playlist label', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2.0;
    tester.view.physicalSize = const Size(2560, 1600);
    addTearDown(tester.view.reset);
    await pumpHome(tester);
    await playAlbum(tester);
    await openNowPlaying(tester);

    expect(find.text('Playlist: 1 of 2'), findsOneWidget);
    expect(find.byKey(const ValueKey('playlist-item-1')), findsOneWidget);
  });

  testWidgets('loads the artists only once the Artists tab is opened', (
    tester,
  ) async {
    when(mockApi.getArtists()).thenAnswer(
      (_) async => CacheResult([Artist(id: 'a', name: 'Some Artist')]),
    );
    await pumpHome(tester);
    verifyNever(mockApi.getArtists());

    await tester.tap(find.text('Artists'));
    await tester.pumpAndSettle();
    expect(find.text('Some Artist'), findsOneWidget);

    // Kept while another tab is shown, not loaded again
    await tester.tap(find.text('Albums'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Artists'));
    await tester.pumpAndSettle();
    expect(find.text('Some Artist'), findsOneWidget);
    verify(mockApi.getArtists()).called(1);
  });

  for (final orientation in Orientation.values) {
    testWidgets('Back leads from an artist to the artists, but only while '
        'they are shown (${orientation.name})', (tester) async {
      _setOrientation(tester, orientation);
      when(mockApi.getArtists()).thenAnswer(
        (_) async => CacheResult([Artist(id: 'a', name: 'Some Artist')]),
      );
      when(mockApi.getArtistAlbums('a')).thenAnswer(
        (_) async => CacheResult([
          Album(id: 'al', name: 'Their Album', artist: 'Some Artist'),
        ]),
      );
      // Whether Back was left to the system, which closes the app
      var left = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemNavigator.pop') left++;
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      await pumpHome(tester);
      await tester.tap(find.text('Artists'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Some Artist'));
      await tester.pumpAndSettle();
      expect(find.text('Their Album'), findsOneWidget);

      await back();
      expect(find.text('Their Album'), findsNothing);
      expect(find.text('Some Artist'), findsOneWidget);
      expect(left, 0);

      // From the artists it leaves, as from the other tabs
      await back();
      expect(left, 1);

      // With an artist open in the hidden tab as well
      await tester.tap(find.text('Some Artist'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Albums'));
      await tester.pumpAndSettle();
      await back();
      expect(left, 2);
      await tester.tap(find.byIcon(Icons.person));
      await tester.pumpAndSettle();
      expect(find.text('Their Album'), findsOneWidget);
    });
  }

  group('a phone in landscape', () {
    List<Album> many() => [
      for (var i = 0; i < 20; i++)
        Album(id: 'many$i', name: 'Album $i', artist: 'Somebody'),
    ];

    /// The first tile is all there, between the bars
    void expectWholeTile(WidgetTester tester) {
      final grid = tester.getRect(find.byType(GridView).hitTestable());
      final tile = tester.getRect(
        find
            .descendant(
              of: find.byType(GridView).hitTestable(),
              matching: find.byType(AlbumGridTile),
            )
            .first,
      );
      expect(tile.top, greaterThanOrEqualTo(grid.top));
      expect(tile.bottom, lessThanOrEqualTo(grid.bottom));
    }

    testWidgets('shows whole albums above the player', (tester) async {
      _setOrientation(tester, Orientation.landscape);
      appState = _FakeAppState(mockApi, service, many());
      await pumpHome(tester);
      await playAlbum(tester);

      expectWholeTile(tester);
    });

    testWidgets('shows whole albums of an artist', (tester) async {
      _setOrientation(tester, Orientation.landscape);
      when(mockApi.getArtists()).thenAnswer(
        (_) async => CacheResult([Artist(id: 'a', name: 'Some Artist')]),
      );
      when(mockApi.getArtistAlbums('a'))
          .thenAnswer((_) async => CacheResult(many()));
      await pumpHome(tester);
      await playAlbum(tester);
      await tester.tap(find.text('Artists'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Some Artist'));
      await tester.pumpAndSettle();

      expectWholeTile(tester);
    });

    testWidgets('has the tabs at the side, and keeps them as they are when '
        'turned', (tester) async {
      _setOrientation(tester, Orientation.portrait);
      when(mockApi.getArtists()).thenAnswer(
        (_) async => CacheResult([Artist(id: 'a', name: 'Some Artist')]),
      );
      when(mockApi.getArtistAlbums('a'))
          .thenAnswer((_) async => CacheResult(many()));
      await pumpHome(tester);
      await tester.tap(find.text('Artists'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Some Artist'));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsNothing);

      _setOrientation(tester, Orientation.landscape);
      await tester.pumpAndSettle();

      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byType(BottomNavigationBar), findsNothing);
      expect(find.text('Album 0'), findsOneWidget);
      verify(mockApi.getArtists()).called(1);
    });
  });

  testWidgets('the sleep timer can be started and cancelled', (tester) async {
    await pumpHome(tester);
    expect(find.byIcon(Icons.bedtime_outlined), findsOneWidget);

    await tester.tap(find.byIcon(Icons.bedtime_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ElevatedButton, '30m'));
    await tester.pumpAndSettle();

    expect(service.isSleepTimerActive, isTrue);
    expect(service.sleepTimerDuration, const Duration(minutes: 30));
    // In the app bar; the player controls are hidden without a song
    expect(find.byIcon(Icons.bedtime), findsOneWidget);

    await tester.tap(find.byIcon(Icons.bedtime));
    await tester.pumpAndSettle();
    expect(find.text('Timer Active'), findsOneWidget);

    await tester.tap(find.widgetWithText(ElevatedButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(service.isSleepTimerActive, isFalse);
    expect(find.byIcon(Icons.bedtime_outlined), findsOneWidget);
  });

  testWidgets('shows why random songs could not be played', (tester) async {
    when(mockApi.getRandomSongs(any)).thenAnswer(
      (_) async => throw const UserFacingException('Server is down'),
    );
    await pumpHome(tester);

    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.shuffle));
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();

    expect(
      find.text('Failed to play random songs: Server is down'),
      findsOneWidget,
    );
    // The button is enabled again
    expect(
      tester
          .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.shuffle))
          .onPressed,
      isNotNull,
    );
  });

  Future<void> openLogout(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Logout'));
    await tester.pumpAndSettle();
  }

  testWidgets('logs out from the menu once confirmed', (tester) async {
    await pumpHome(tester);
    await openLogout(tester);

    expect(find.text('Log out?'), findsOneWidget);
    expect(find.textContaining('sent to the server'), findsNothing);
    expect(appState.loggedOut, isFalse);

    await tester.tap(find.widgetWithText(TextButton, 'Log out'));
    await tester.pumpAndSettle();

    expect(appState.loggedOut, isTrue);
  });

  testWidgets('cancelling the logout keeps the login', (tester) async {
    await pumpHome(tester);
    await openLogout(tester);

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Log out?'), findsNothing);
    expect(appState.loggedOut, isFalse);
  });

  testWidgets('the logout warns about plays not yet scrobbled', (tester) async {
    appState.pending = 3;
    await pumpHome(tester);
    await openLogout(tester);

    expect(
      find.textContaining(
        '3 plays haven\'t been sent to the server yet and will be lost.',
      ),
      findsOneWidget,
    );
  });
}
