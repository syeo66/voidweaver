import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    show
        CacheManager,
        Config,
        FileService,
        FileSystem,
        FileServiceResponse,
        IOFileSystem,
        NonStoringObjectProvider;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidweaver/services/cover_art_cache.dart';
import 'package:voidweaver/services/image_cache_manager.dart';
import 'package:voidweaver/services/network_config.dart';
import 'package:voidweaver/services/subsonic_api.dart';

import '../test_helpers/fake_subsonic_server.dart';

/// Never has a file and fails every download, so no platform plugin is needed
class _OfflineFileService extends FileService {
  @override
  Future<FileServiceResponse> get(String url, {Map<String, String>? headers}) =>
      Future.error(const SocketException('offline'));
}

/// Never asked for a file: nothing is downloaded
class _NoFileSystem implements FileSystem {
  @override
  Future<Never> createFile(String name) => Future.error(StateError(name));
}

/// A cache manager whose every cover fails at once
class _FailingManager extends Fake implements CacheManager {
  int fetches = 0;

  @override
  Future<Never> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) {
    fetches++;
    return Future.error(const SocketException('offline'));
  }
}

/// A login the server accepts
class _Login implements CoverArtLogin {
  _Login({required this.coverArtTimeout});

  @override
  final Duration coverArtTimeout;
  @override
  bool get hasRejectedCredentials => false;
  @override
  String get userAgent => 'voidweaver';
  @override
  bool checkRefusal(String body) => false;
}

/// Serves [bytes] for every URL
class _BytesFileService extends FileService {
  _BytesFileService(this.bytes);

  final List<int> bytes;

  @override
  Future<FileServiceResponse> get(String url, {Map<String, String>? headers}) =>
      Future.value(_BytesResponse(bytes));
}

class _BytesResponse implements FileServiceResponse {
  _BytesResponse(this.bytes);

  final List<int> bytes;

  @override
  Stream<List<int>> get content => Stream.value(bytes);
  @override
  int? get contentLength => bytes.length;
  @override
  int get statusCode => 200;
  @override
  DateTime get validTill => DateTime.now().add(const Duration(days: 1));
  @override
  String? get eTag => null;
  @override
  String get fileExtension => '.png';
}

CacheManager _offlineManager() => CacheManager(
  Config(
    'test',
    repo: NonStoringObjectProvider(),
    fileSystem: _NoFileSystem(),
    fileService: _OfflineFileService(),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ImageCacheManager.coverArtSizeFor', () {
    test('picks the smallest size covering the box in physical pixels', () {
      expect(ImageCacheManager.coverArtSizeFor(50, 2.625), 150);
      expect(ImageCacheManager.coverArtSizeFor(56, 3), 300);
      // The now-playing art on a Pixel 8
      expect(ImageCacheManager.coverArtSizeFor(200, 2.625), 600);
      expect(ImageCacheManager.coverArtSizeFor(200, 1), 300);
    });

    test('takes the largest size for a box bigger than all sizes', () {
      expect(ImageCacheManager.coverArtSizeFor(800, 3), 1200);
    });

    test('takes a medium size for an unbounded box', () {
      expect(ImageCacheManager.coverArtSizeFor(null, 3), 600);
      expect(ImageCacheManager.coverArtSizeFor(double.infinity, 3), 600);
    });
  });

  group('ImageCacheManager cache', () {
    test('keeps far more than the default 200 images', () {
      // Scrolling through a library's album grid must not push covers out
      expect(maxCachedCoverArt, greaterThan(1000));
      expect(cachedCoverArtLifetime, greaterThan(const Duration(days: 30)));
    });

    test('each login has its own disk cache, made on first use', () {
      final one = SubsonicApi(
        serverUrl: 'https://one.example.com',
        username: 'testuser',
        password: 'testpass',
        coverArtCache: _offlineManager(),
      );
      final other = SubsonicApi(
        serverUrl: 'https://two.example.com',
        username: 'testuser',
        password: 'testpass',
        coverArtCache: _offlineManager(),
      );
      addTearDown(one.dispose);
      addTearDown(other.dispose);

      expect(one.coverArtCache, same(one.coverArtCache));
      expect(one.coverArtCache, isNot(same(other.coverArtCache)));
    });

    testWidgets('a cover is decoded at the size asked for, but not enlarged', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      // The file system of the cache manager asks for the temporary directory
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => dir.path,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      // Made where real file operations run: its file system starts at once.
      // It serves a 2x2 PNG.
      final manager = (await tester.runAsync(
        () async => CacheManager(
          Config(
            'test',
            repo: NonStoringObjectProvider(),
            fileSystem: IOFileSystem('covers'),
            fileService: _BytesFileService(
              base64Decode(
                'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGNIM54JRAwQCgAg'
                'ugTJFh6ueAAAAABJRU5ErkJggg==',
              ),
            ),
          ),
        ),
      ))!;

      Future<ui.Image> decode(int width, int height) {
        final provider = CoverArtImageProvider(
          'https://music.example.com/cover',
          cacheKey: 'k$width',
          cacheManager: manager,
          decodeWidth: width,
          decodeHeight: height,
        );
        final done = Completer<ui.Image>();
        final stream = provider.resolve(ImageConfiguration.empty);
        late ImageStreamListener listener;
        listener = ImageStreamListener((info, _) {
          stream.removeListener(listener);
          done.complete(info.image);
        });
        stream.addListener(listener);
        return done.future;
      }

      final enlarged = (await tester.runAsync(() => decode(300, 300)))!;
      final shrunk = (await tester.runAsync(() => decode(1, 1)))!;

      expect([enlarged.width, enlarged.height], [2, 2]);
      expect([shrunk.width, shrunk.height], [1, 1]);
    });

    test('cover art providers use it', () {
      final manager = _offlineManager();
      final api = SubsonicApi(
        serverUrl: 'https://music.example.com',
        username: 'testuser',
        password: 'testpass',
        coverArtCache: manager,
      );
      addTearDown(api.dispose);

      final provider = ImageCacheManager.coverArtProvider(
        api,
        'al-1',
      ) as CoverArtImageProvider;

      expect(provider.cacheManager, same(manager));
      expect(provider.cacheKey, api.coverArtCacheKey('al-1', size: 150));
    });
  });

  group('ImageCacheManager.buildCoverArt', () {
    late SubsonicApi api;

    late CacheManager manager;

    setUp(() {
      manager = _offlineManager();
      api = SubsonicApi(
        serverUrl: 'https://music.example.com',
        username: 'testuser',
        password: 'testpass',
        coverArtCache: manager,
      );
    });

    tearDown(() => api.dispose());

    Future<CoverArtImage> pumpCover(
      WidgetTester tester,
      Widget cover, {
      double pixelRatio = 3,
    }) async {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(devicePixelRatio: pixelRatio),
          child: Center(child: cover),
        ),
      );
      return tester.widget<CoverArtImage>(find.byType(CoverArtImage));
    }

    testWidgets('fetches the size of the given width and height', (
      tester,
    ) async {
      final image = await pumpCover(
        tester,
        ImageCacheManager.buildCoverArt(
          api: api,
          coverArtId: 'al-1',
          width: 50,
          height: 50,
        ),
      );

      expect(Uri.parse(image.url).queryParameters['size'], '150');
      expect(image.cacheKey, api.coverArtCacheKey('al-1', size: 150));
      expect(image.cacheManager, same(manager));
    });

    testWidgets('fetches the size of the box it is laid out in', (
      tester,
    ) async {
      final image = await pumpCover(
        tester,
        SizedBox(
          width: 200,
          height: 200,
          child: ImageCacheManager.buildCoverArt(api: api, coverArtId: 'al-1'),
        ),
      );

      expect(Uri.parse(image.url).queryParameters['size'], '600');
      expect(image.cacheKey, api.coverArtCacheKey('al-1', size: 600));
    });

    testWidgets('a cover that failed is fetched again when shown next', (
      tester,
    ) async {
      addTearDown(() => PaintingBinding.instance.imageCache.clear());
      final failing = _FailingManager();
      Future<void> show() async {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Image(
              image: CoverArtImageProvider(
                'https://music.example.com/cover',
                cacheKey: 'failing',
                cacheManager: failing,
              ),
              errorBuilder: (context, error, stack) => const Text('broken'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('broken'), findsOneWidget);
      }

      await show();
      expect(failing.fetches, 1);

      await tester.pumpWidget(const SizedBox());
      await show();
      expect(failing.fetches, 2);
    });

    group('a cover Flutter\'s image cache holds', () {
      const placeholderKey = Key('placeholder');
      const errorKey = Key('error');

      // A 2x2 PNG
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGNIM54JRAwQCgAg'
        'ugTJFh6ueAAAAABJRU5ErkJggg==',
      );

      Widget cover() => ImageCacheManager.buildCoverArt(
        api: api,
        coverArtId: 'al-1',
        width: 50,
        height: 50,
        placeholder: (context, url) => const SizedBox(key: placeholderKey),
        errorWidget: (context, url, error) => const SizedBox(key: errorKey),
      );

      /// What [cover] asks the image cache for, at a pixel ratio of 3
      CoverArtImageProvider coverProvider() => CoverArtImageProvider(
        api.getCoverArtUrl('al-1', size: 150),
        cacheKey: api.coverArtCacheKey('al-1', size: 150),
        cacheManager: manager,
        decodeWidth: 150,
        decodeHeight: 150,
      );

      tearDown(() => PaintingBinding.instance.imageCache.clear());

      testWidgets('shows on the first frame, without the placeholder', (
        tester,
      ) async {
        final decoded = (await tester.runAsync(
          () async => (await (await ui.instantiateImageCodec(
            png,
          )).getNextFrame()).image,
        ))!;
        PaintingBinding.instance.imageCache.putIfAbsent(
          coverProvider(),
          () => OneFrameImageStreamCompleter(
            SynchronousFuture(ImageInfo(image: decoded)),
          ),
        );

        await pumpCover(tester, cover());
        expect(find.byKey(placeholderKey), findsNothing);
        expect(find.byKey(errorKey), findsNothing);
        expect(find.byType(RawImage), findsOneWidget);
        // No fade-in for a cover that was there at once
        expect(find.byType(Opacity), findsNothing);
      });

      testWidgets('shows the placeholder while a cover loads, then the error '
          'when it fails', (tester) async {
        final failing = SubsonicApi(
          serverUrl: 'https://music.example.com',
          username: 'testuser',
          password: 'testpass',
          coverArtCache: _FailingManager(),
        );
        addTearDown(failing.dispose);
        await pumpCover(
          tester,
          ImageCacheManager.buildCoverArt(
            api: failing,
            coverArtId: 'al-1',
            width: 50,
            height: 50,
            placeholder: (context, url) => const SizedBox(key: placeholderKey),
            errorWidget: (context, url, error) => const SizedBox(key: errorKey),
          ),
        );

        expect(find.byKey(placeholderKey), findsOneWidget);

        await tester.pump();

        expect(find.byKey(placeholderKey), findsNothing);
        expect(find.byKey(errorKey), findsOneWidget);
      });
    });
  });

  group('CoverArtFileService', () {
    late FakeSubsonicServer server;
    late HttpOverrides? previousOverrides;

    setUp(() async {
      // After the test binding, which installs overrides that fail every
      // request
      previousOverrides = HttpOverrides.current;
      HttpOverrides.global = FakeSubsonicServer.httpOverrides;
      server = FakeSubsonicServer();
      await server.start();
    });

    tearDown(() async {
      await server.close();
      HttpOverrides.global = previousOverrides;
    });

    SubsonicApi login({String password = 'secret'}) {
      final api = SubsonicApi(
        serverUrl: server.url,
        username: 'alice',
        password: password,
        appVersion: '1.3.0',
      );
      addTearDown(api.dispose);
      return api;
    }

    String rejection() =>
        '<subsonic-response status="failed">'
        '<error code="40" message="Wrong username or password"/>'
        '</subsonic-response>';

    test('fetches a cover with the API\'s user agent', () async {
      final api = login();
      final response = await CoverArtFileService(api)
          .get(api.getCoverArtUrl('al-1'));
      await response.content.drain<void>();

      expect(response.statusCode, 200);
      expect(response.fileExtension, '.png');
      expect(
        server.requestsTo('getCoverArt').single.userAgent,
        'voidweaver/1.3.0',
      );
    });

    test('a cover refused for the credentials is an error, and rejects '
        'them', () async {
      // The server answers with HTTP 200 and XML, as Navidrome does
      final api = login(password: 'old');

      await expectLater(
        CoverArtFileService(api).get(api.getCoverArtUrl('al-1')),
        throwsA(isA<HttpException>()),
      );
      expect(api.credentialsRejected.value, isTrue);
    });

    group('a server that stalls', () {
      late HttpServer stalling;
      final connections = <Socket>[];

      setUp(() async {
        stalling = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      });

      tearDown(() async {
        for (final socket in connections) {
          socket.destroy();
        }
        connections.clear();
        await stalling.close(force: true);
      });

      CoverArtFileService service() => CoverArtFileService(
        _Login(coverArtTimeout: const Duration(milliseconds: 200)),
      );

      String url() => 'http://127.0.0.1:${stalling.port}/cover';

      test('before it answers is given up on', () async {
        // Accepts the request and never answers
        stalling.listen((request) {});

        await expectLater(
          service().get(url()),
          throwsA(isA<TimeoutException>()),
        );
      });

      test('in the middle of a cover is given up on', () async {
        stalling.listen((request) async {
          request.response
            ..headers.contentType = ContentType('image', 'png')
            ..contentLength = 100;
          final socket = await request.response.detachSocket();
          connections.add(socket);
          socket.add([1, 2, 3]);
          await socket.flush();
        });

        final response = await service().get(url());
        expect(response.statusCode, 200);
        expect(response.contentLength, 100);
        await expectLater(
          response.content,
          emitsInOrder([
            [1, 2, 3],
            emitsError(isA<TimeoutException>()),
            emitsDone,
          ]),
        );
      });

      test('slowly but steadily sends the whole cover', () async {
        // Longer than the timeout in all, but never that long without data
        stalling.listen((request) async {
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.bufferOutput = false;
          for (var i = 0; i < 6; i++) {
            request.response.add([i]);
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          await request.response.close();
        });

        final response = await service().get(url());
        final bytes = await response.content.expand((chunk) => chunk).toList();
        expect(bytes, [0, 1, 2, 3, 4, 5]);
      });
    });

    test('covers time out after the request timeout of the settings', () {
      final api = login();
      expect(api.coverArtTimeout, NetworkConfig.defaultConfig.requestTimeout);

      api.networkConfig = NetworkConfig.slowConfig;
      expect(api.coverArtTimeout, NetworkConfig.slowConfig.requestTimeout);
    });

    test('fetches nothing while the credentials are rejected', () async {
      final api = login();
      api.checkRefusal(rejection());

      await expectLater(
        CoverArtFileService(api).get(api.getCoverArtUrl('al-1')),
        throwsA(isA<HttpException>()),
      );
      expect(server.requestsTo('getCoverArt'), isEmpty);
    });

    test(
      'another document is an error, leaving the credentials alone',
      () async {
        final api = login();
        final service = CoverArtFileService(
          api,
          httpClient: MockClient(
            (request) async => http.Response(
              '<html>Maintenance</html>',
              200,
              headers: {'content-type': 'text/html'},
            ),
          ),
        );

        await expectLater(
          service.get(api.getCoverArtUrl('al-1')),
          throwsA(isA<HttpException>()),
        );
        expect(api.credentialsRejected.value, isFalse);
      },
    );

    test('the cache manager stores no file for a refused cover', () async {
      final api = login();
      final manager = CacheManager(
        Config(
          'test',
          repo: NonStoringObjectProvider(),
          // Throws if the manager tried to store a file
          fileSystem: _NoFileSystem(),
          fileService: CoverArtFileService(
            api,
            httpClient: MockClient(
              (request) async => http.Response(
                rejection(),
                200,
                headers: {'content-type': 'application/xml'},
              ),
            ),
          ),
        ),
      );

      await expectLater(
        manager.downloadFile(api.getCoverArtUrl('al-1')),
        throwsA(isA<HttpException>()),
      );
      expect(api.credentialsRejected.value, isTrue);
    });

    test('tells documents from images', () {
      for (final type in [
        'application/xml',
        'text/xml; charset=utf-8',
        'application/json',
        'text/html',
        'text/plain',
      ]) {
        expect(CoverArtFileService.isDocument(type), isTrue, reason: type);
      }
      for (final type in [
        'image/jpeg',
        'image/png',
        'image/svg+xml; charset=utf-8',
        'application/octet-stream',
      ]) {
        expect(CoverArtFileService.isDocument(type), isFalse, reason: type);
      }
    });
  });
}
