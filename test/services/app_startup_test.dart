import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voidweaver/services/app_state.dart';

import '../test_helpers/saved_credentials.dart';
import '../test_helpers/waiting.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState appState;
  // The calls on the player plugin's channel, by method
  late List<String> pluginCalls;

  setUp(() async {
    pluginCalls = [];
    // The player AppState creates once it's configured
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('voidweaver_player'), (
          call,
        ) async {
          pluginCalls.add(call.method);
          return null;
        });
    // Nothing listens there, so loading the albums fails after its retries
    FlutterSecureStorage.setMockInitialValues(
      savedCredentials('https://127.0.0.1:1', 'alice', 'secret'),
    );
    SharedPreferences.setMockInitialValues({});

    appState = AppState();
    addTearDown(appState.dispose);
    await appState.initialize();
  });

  Future<void> albumsLoaded() =>
      pumpUntil(() => !appState.isLoading, reason: 'the albums to load');

  test('starts with saved credentials before the albums have loaded', () async {
    expect(appState.isConfigured, isTrue);
    expect(appState.isLoading, isTrue);

    await albumsLoaded();
    expect(appState.albumError, isNotNull);
  });

  test('a logout drops the album load in progress', () async {
    // Logging out clears the cover art cache, which lives there
    final temp = await Directory.systemTemp.createTemp();
    addTearDown(() => temp.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => temp.path,
        );

    var notified = false;
    await appState.clearConfiguration();
    appState.addListener(() => notified = true);
    expect(appState.isLoading, isFalse);

    // Longer than the load takes to fail. Nothing shows that the dropped load
    // ended; too short a wait could only let the check pass (see
    // test/README.md).
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(notified, isFalse);
    expect(appState.albumError, isNull);
  });

  test('a logout removes the downloaded audio, after releasing the '
      'player', () async {
    final temp = await Directory.systemTemp.createTemp();
    addTearDown(() => temp.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => temp.path,
        );

    await appState.clearConfiguration();

    final released = pluginCalls.indexOf('dispose');
    expect(released, isNot(-1));
    expect(pluginCalls.indexOf('cache.clear'), greaterThan(released));
  });

  test('a logout shows as running until its clean-up is done', () async {
    final temp = await Directory.systemTemp.createTemp();
    addTearDown(() => temp.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => temp.path,
        );
    final storage = _SlowDeleteStorage();
    FlutterSecureStoragePlatform.instance = storage;
    var notifications = 0;
    appState.addListener(() => notifications++);

    final loggingOut = appState.clearConfiguration();
    // Before anything is awaited: the screens that use the services are
    // replaced at once, and they're gone
    expect(appState.isLoggingOut, isTrue);
    expect(notifications, 1);
    expect(appState.api, isNull);
    expect(appState.audioPlayerService, isNull);

    // A second request while it runs does nothing
    await appState.clearConfiguration();
    expect(appState.isLoggingOut, isTrue);
    expect(notifications, 1);

    await pumpUntil(
      () => storage.deleteStarted.isCompleted,
      reason: 'the credentials to be removed',
    );
    expect(appState.isLoggingOut, isTrue);
    expect(appState.isConfigured, isTrue);

    storage.release.complete();
    await loggingOut;
    expect(appState.isLoggingOut, isFalse);
    expect(appState.isConfigured, isFalse);
    // The login screen replaces the progress screen only when told
    expect(notifications, 2);
  });

  group('credentials that cannot be read', () {
    late _UnreadableStorage storage;
    late AppState starting;

    setUp(() {
      storage = _UnreadableStorage(
        savedCredentials('https://127.0.0.1:1', 'alice', 'secret'),
      );
      FlutterSecureStoragePlatform.instance = storage;
      starting = AppState();
      addTearDown(starting.dispose);
    });

    test('fail the start and are kept, for another try', () async {
      await expectLater(
        starting.initialize(),
        throwsA(isA<CredentialsUnreadableException>()),
      );
      expect(starting.isConfigured, isFalse);
      // The plugin mustn't delete them either
      expect(storage.readOptions.single['resetOnError'], 'false');
      expect(storage.deleteOptions, isEmpty);

      storage.broken = false;
      await starting.initialize();
      expect(starting.isConfigured, isTrue);
      await pumpUntil(() => !starting.isLoading, reason: 'the albums to load');
    });

    test('are removed when asked, with a reset', () async {
      await expectLater(
        starting.initialize(),
        throwsA(isA<CredentialsUnreadableException>()),
      );

      await starting.discardSavedCredentials();
      await starting.initialize();

      expect(storage.deleteOptions.single['resetOnError'], 'true');
      expect(starting.isConfigured, isFalse);
    });
  });

  test(
    'a logout that cannot remove the credentials still clears the rest',
    () async {
      final temp = await Directory.systemTemp.createTemp();
      addTearDown(() => temp.delete(recursive: true));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => temp.path,
          );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('playbackQueue', '{}');
      FlutterSecureStoragePlatform.instance = _FailingDeleteStorage();

      await appState.clearConfiguration();

      expect(appState.isConfigured, isFalse);
      expect(prefs.containsKey('playbackQueue'), isFalse);
    },
  );
}

/// Secure storage that can't be read while [broken], like a Keystore error.
/// Notes the options it's called with.
class _UnreadableStorage extends TestFlutterSecureStoragePlatform {
  _UnreadableStorage(super.data);

  bool broken = true;
  final readOptions = <Map<String, String>>[];
  final deleteOptions = <Map<String, String>>[];

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async {
    readOptions.add(options);
    if (broken) {
      throw PlatformException(code: 'keystore', message: 'unavailable');
    }
    return super.read(key: key, options: options);
  }

  @override
  Future<void> deleteAll({required Map<String, String> options}) async {
    deleteOptions.add(options);
    broken = false;
    await super.deleteAll(options: options);
  }
}

/// Secure storage whose deleteAll() fails, like a Keystore error
class _FailingDeleteStorage extends TestFlutterSecureStoragePlatform {
  _FailingDeleteStorage() : super({});

  @override
  Future<void> deleteAll({required Map<String, String> options}) async =>
      throw PlatformException(code: 'keystore', message: 'unavailable');
}

/// Secure storage whose deleteAll() waits until [release] completes
class _SlowDeleteStorage extends TestFlutterSecureStoragePlatform {
  _SlowDeleteStorage() : super({});

  final deleteStarted = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> deleteAll({required Map<String, String> options}) async {
    deleteStarted.complete();
    await release.future;
  }
}
