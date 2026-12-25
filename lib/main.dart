import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';

import 'services/app_state.dart';
import 'services/error_handler.dart';
import 'services/launcher_shortcuts.dart';
import 'services/previous_run.dart';
import 'services/session_log.dart';
import 'services/settings_service.dart';
import 'screens/login_screen.dart';
import 'screens/home_screen.dart';
import 'widgets/error_boundary.dart';
import 'widgets/random_songs_button.dart';
import 'utils/log.dart';
import 'utils/test_ca.dart';

final _log = Logger('main');

void main() async {
  // Run the app in a zone to catch async errors
  unawaited(
    runZonedGuarded(
      () async {
        WidgetsFlutterBinding.ensureInitialized();
        setUpLogging();
        // This run's log, for the user to export (Settings → Session Log)
        unawaited(SessionLog.instance.start());
        // Why the last run's log stops, if Android ended it
        unawaited(logPreviousRunEnd());
        // Only in the build of tool/emulator_check.sh --fake-server
        trustTestCa();

        // Initialize global error handling
        ErrorHandler.instance.initialize();
        // Build errors also show the nearest ErrorBoundary's fallback
        ErrorBoundary.install();

        // Add error reporters
        ErrorHandler.instance.addReporter(ConsoleErrorReporter());

        runApp(const MyApp());
      },
      (error, stackTrace) {
        ErrorHandler.instance.reportError(
          error,
          stackTrace,
          context: 'Main zone error',
        );
      },
    ),
  );
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Errors are reported by ErrorHandler through FlutterError.onError
    return ErrorBoundary(
      errorMessage:
          'The app encountered a critical error and needs to restart.',
      child: ChangeNotifierProvider(
        create: (context) => AppState(),
        // Rebuilds only when the settings change, not on every AppState
        // change; the settings exist once AppState is initialized
        child: Selector<AppState, SettingsService?>(
          selector: (context, appState) => appState.settingsService,
          builder: (context, settingsService, child) => ListenableBuilder(
            listenable: Listenable.merge([?settingsService]),
            builder: (context, child) => MaterialApp(
              title: 'Voidweaver',
              theme: ThemeData(
                colorSchemeSeed: Colors.deepPurple,
                brightness: Brightness.light,
              ),
              darkTheme: ThemeData(
                colorSchemeSeed: Colors.deepPurple,
                brightness: Brightness.dark,
              ),
              themeMode: settingsService?.themeMode ?? ThemeMode.system,
              home: const AppRouter().withErrorBoundary(
                errorMessage: 'Failed to load the main application screen.',
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AppRouter extends StatefulWidget {
  const AppRouter({super.key});

  @override
  State<AppRouter> createState() => _AppRouterState();
}

class _AppRouterState extends State<AppRouter> {
  bool _initialized = false;
  // Why the app couldn't start (its storage couldn't be read), until a retry
  bool _initFailed = false;
  // It was the saved credentials: logging in again replaces them
  bool _credentialsUnreadable = false;
  bool _triedToLogInAgain = false;
  late final AppLifecycleListener _lifecycleListener;

  @override
  void initState() {
    super.initState();
    // By state rather than onShow/onHide: with the cached engine the app can
    // return from detached straight to resumed, which calls no onShow
    _lifecycleListener = AppLifecycleListener(
      onStateChange: (state) {
        context.read<AppState>().setVisible(
          state == AppLifecycleState.resumed ||
              state == AppLifecycleState.inactive,
        );
        // A shortcut tap brings the app to the front; before it's
        // initialized, _initializeApp() asks
        if (state == AppLifecycleState.resumed && _initialized) {
          unawaited(_playRandomIfRequested());
        }
      },
    );
    unawaited(_initializeApp());
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  Future<void> _initializeApp() async {
    final appState = context.read<AppState>();
    var failed = false;
    var credentialsUnreadable = false;
    try {
      await appState.initialize();
    } catch (e, stackTrace) {
      _log.severe('The app could not start', e, stackTrace);
      failed = true;
      credentialsUnreadable = e is CredentialsUnreadableException;
    }
    if (mounted) {
      setState(() {
        _initialized = !failed;
        _initFailed = failed;
        _credentialsUnreadable = credentialsUnreadable;
      });
      if (!failed) unawaited(_playRandomIfRequested());
    }
  }

  /// Plays random songs if the launcher shortcut was tapped. The tap is
  /// taken either way: logged out, it's dropped rather than kept for after
  /// the login.
  Future<void> _playRandomIfRequested() async {
    if (!await LauncherShortcuts.takeRandomRequest() || !mounted) return;
    // No player while logged out, or logging out
    if (context.read<AppState>().audioPlayerService == null) {
      _log.info('Random shortcut ignored: not logged in');
      return;
    }
    _log.info('Random shortcut: playing random songs');
    await playRandomWithFeedback(context);
  }

  void _retryInitialization() {
    setState(() => _initFailed = false);
    unawaited(_initializeApp());
  }

  /// Gives up on the saved credentials and goes on to the login screen
  Future<void> _logInAgain() async {
    setState(() {
      _initFailed = false;
      _triedToLogInAgain = true;
    });
    try {
      await context.read<AppState>().discardSavedCredentials();
    } catch (e, stackTrace) {
      // Reading them fails again then, which shows this screen again
      _log.warning('Could not remove the saved credentials', e, stackTrace);
    }
    if (mounted) await _initializeApp();
  }

  @override
  Widget build(BuildContext context) {
    if (_initFailed) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline, size: 48),
                  const SizedBox(height: 16),
                  const Text(
                    'Voidweaver could not read its saved data.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _retryInitialization,
                    child: const Text('Try again'),
                  ),
                  if (_credentialsUnreadable) ...[
                    const SizedBox(height: 24),
                    const Text(
                      'If that keeps failing, log in again. This removes the '
                      'saved login.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: () => unawaited(_logInAgain()),
                      child: const Text('Log in again'),
                    ),
                    if (_triedToLogInAgain) ...[
                      const SizedBox(height: 16),
                      const Text(
                        "If that doesn't help either, clear the app's storage "
                        "in Android's settings.",
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (!_initialized) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return Consumer<AppState>(
      builder: (context, appState, child) {
        // The home screen's services are gone while the logout cleans up
        if (appState.isLoggingOut) {
          return Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  // Announced by screen readers when it appears
                  Semantics(
                    liveRegion: true,
                    child: const Text('Logging out…'),
                  ),
                ],
              ),
            ),
          );
        }
        return appState.isConfigured ? const HomeScreen() : const LoginScreen();
      },
    );
  }
}
