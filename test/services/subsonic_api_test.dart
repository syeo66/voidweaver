import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voidweaver/services/network_config.dart';
import 'package:voidweaver/services/subsonic_api.dart';

import '../test_helpers/fake_subsonic_server.dart';

void main() {
  // Initialize Flutter test binding
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SubsonicApi User-Agent', () {
    SubsonicApi apiWith({String? appVersion}) => SubsonicApi(
      serverUrl: 'https://demo.navidrome.org',
      username: 'testuser',
      password: 'testpass',
      appVersion: appVersion,
    );

    test('names the app and its version', () {
      final api = apiWith(appVersion: '1.3.0');
      addTearDown(api.dispose);

      expect(api.userAgent, 'voidweaver/1.3.0');
    });

    test('is just the app name when the version is unknown', () {
      final api = apiWith();
      addTearDown(api.dispose);

      expect(api.userAgent, 'voidweaver');
    });

    test('finds an extension listed with its name as attribute or element', () {
      XmlDocument parse(String body) => SubsonicApi.parseResponse(
        '<subsonic-response status="ok" version="1.16.1">$body'
        '</subsonic-response>',
      );

      expect(
        SubsonicApi.hasExtension(
          parse('<openSubsonicExtensions name="playbackReport" versions="1"/>'),
          'playbackReport',
        ),
        isTrue,
      );
      expect(
        SubsonicApi.hasExtension(
          parse(
            '<openSubsonicExtensions><name>playbackReport</name>'
            '<versions>1</versions></openSubsonicExtensions>',
          ),
          'playbackReport',
        ),
        isTrue,
      );
      expect(
        SubsonicApi.hasExtension(
          parse('<openSubsonicExtensions name="songLyrics" versions="1"/>'),
          'playbackReport',
        ),
        isFalse,
      );
      expect(SubsonicApi.hasExtension(parse(''), 'playbackReport'), isFalse);
    });

    group('against the fake server', () {
      late FakeSubsonicServer server;
      late HttpOverrides? previousOverrides;

      setUp(() async {
        previousOverrides = HttpOverrides.current;
        HttpOverrides.global = FakeSubsonicServer.httpOverrides;
        server = FakeSubsonicServer();
        await server.start();
      });

      tearDown(() async {
        await server.close();
        HttpOverrides.global = previousOverrides;
      });

      test('a now playing carries when the song started, in ms', () async {
        final api = SubsonicApi(
          serverUrl: server.url,
          username: 'alice',
          password: 'secret',
        );
        addTearDown(api.dispose);
        final startedAt = DateTime.utc(2026, 11, 14, 23, 5, 7, 123);

        await api.scrobbleNowPlaying('s-1', startedAt: startedAt);
        await api.scrobbleNowPlaying('s-2');

        final sent = server.requestsTo('scrobble');
        expect(sent[0].params, containsPair('submission', 'false'));
        expect(sent[0].params, containsPair('time', '1794697507123'));
        expect(sent[1].params.containsKey('time'), isFalse);
        expect(server.scrobbles.first.time!.toUtc(), startedAt);
      });

      test('a pause is reported as a status, not a play', () async {
        final api = SubsonicApi(
          serverUrl: server.url,
          username: 'alice',
          password: 'secret',
        );
        addTearDown(api.dispose);

        expect(await api.supportsPlaybackReport(), isTrue);
        await api.reportPlayback(
          's-1',
          state: PlaybackReportState.paused,
          position: const Duration(seconds: 3, milliseconds: 250),
        );

        final report = server.playbackReports.single;
        expect(report.songId, 's-1');
        expect(report.state, 'paused');
        expect(report.position, const Duration(milliseconds: 3250));
        // Navidrome would count a play twice otherwise
        expect(report.ignoreScrobble, isTrue);
        expect(server.scrobbles, isEmpty);
      });

      test('asks the server for playbackReport once', () async {
        final api = SubsonicApi(
          serverUrl: server.url,
          username: 'alice',
          password: 'secret',
        );
        addTearDown(api.dispose);

        await api.supportsPlaybackReport();
        await api.supportsPlaybackReport();

        expect(server.requestsTo('getOpenSubsonicExtensions'), hasLength(1));
      });

      test('a server without the extension is remembered as such', () async {
        server.playbackReportEnabled = false;
        final api = SubsonicApi(
          serverUrl: server.url,
          username: 'alice',
          password: 'secret',
        );
        addTearDown(api.dispose);

        expect(await api.supportsPlaybackReport(), isFalse);
        expect(await api.supportsPlaybackReport(), isFalse);

        expect(server.requestsTo('getOpenSubsonicExtensions'), hasLength(1));
      });

      test('a server that failed to answer is asked again', () async {
        server.failingEndpoints.add('getOpenSubsonicExtensions');
        final api = SubsonicApi(
          serverUrl: server.url,
          username: 'alice',
          password: 'secret',
        );
        addTearDown(api.dispose);

        await expectLater(
          api.supportsPlaybackReport(),
          throwsA(isA<SubsonicException>()),
        );
        server.failingEndpoints.clear();

        expect(await api.supportsPlaybackReport(), isTrue);
      });

      test('is sent with API requests and ReplayGain reads', () async {
        final api = SubsonicApi(
          serverUrl: server.url,
          username: 'alice',
          password: 'secret',
          appVersion: '1.3.0',
        );
        addTearDown(api.dispose);

        await api.ping();
        await api.readReplayGain('s-1');

        expect(server.requests.map((r) => r.endpoint), contains('download'));
        expect(
          server.requests.map((r) => r.userAgent),
          everyElement('voidweaver/1.3.0'),
        );
      });
    });
  });

  group('SubsonicApi HTTPS Enforcement', () {
    test('should accept HTTPS URLs', () async {
      // Mock the SharedPreferences plugin for testing
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/shared_preferences'),
            (MethodCall methodCall) async {
              return <String, dynamic>{};
            },
          );

      expect(
        () => SubsonicApi(
          serverUrl: 'https://demo.navidrome.org',
          username: 'testuser',
          password: 'testpass',
        ),
        returnsNormally,
      );
    });

    test('should reject HTTP URLs', () {
      expect(
        () => SubsonicApi(
          serverUrl: 'http://demo.navidrome.org',
          username: 'testuser',
          password: 'testpass',
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('Server URL must use HTTPS protocol for security'),
          ),
        ),
      );
    });

    test('should reject invalid URLs', () {
      expect(
        () => SubsonicApi(
          serverUrl: 'not-a-url',
          username: 'testuser',
          password: 'testpass',
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('Server URL must use HTTPS protocol for security'),
          ),
        ),
      );
    });

    test('should reject FTP URLs', () {
      expect(
        () => SubsonicApi(
          serverUrl: 'ftp://example.com',
          username: 'testuser',
          password: 'testpass',
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('Server URL must use HTTPS protocol for security'),
          ),
        ),
      );
    });

    test('should dispose properly after creation', () async {
      // Mock the SharedPreferences plugin for testing
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/shared_preferences'),
            (MethodCall methodCall) async {
              return <String, dynamic>{};
            },
          );

      final api = SubsonicApi(
        serverUrl: 'https://demo.navidrome.org',
        username: 'testuser',
        password: 'testpass',
      );

      // Should not throw when disposing
      expect(() => api.dispose(), returnsNormally);
    });
  });

  group('SubsonicApi request errors', () {
    test('keep their type', () async {
      await HttpOverrides.runZoned(() async {
        final api = SubsonicApi(
          serverUrl: 'https://music.example',
          username: 'user',
          password: 'pass',
        );
        addTearDown(api.dispose);
        await expectLater(api.ping(), throwsA(isA<StateError>()));
      }, createHttpClient: (_) => _ThrowingHttpClient());
    });
  });

  group('SubsonicApi retries', () {
    // A connection error, which other requests retry
    final refused = SocketException('Connection refused');
    final config = NetworkConfig.defaultConfig.copyWith(
      initialRetryDelay: Duration.zero,
      maxRetryDelay: Duration.zero,
    );

    Future<int> attemptsOf(Future<void> Function(SubsonicApi api) request) {
      final client = _ThrowingHttpClient(refused);
      return HttpOverrides.runZoned(() async {
        final api = SubsonicApi(
          serverUrl: 'https://music.example',
          username: 'user',
          password: 'pass',
          networkConfig: config,
        );
        addTearDown(api.dispose);
        await expectLater(request(api), throwsA(anything));
        return client.attempts;
      }, createHttpClient: (_) => client);
    }

    test('retry other requests after a connection error', () async {
      expect(await attemptsOf((api) => api.ping()), config.maxRetryAttempts);
    });

    // The server may have counted a submission whose answer was lost;
    // ScrobbleQueue retries it later
    test('send a scrobble submission only once', () async {
      expect(
        await attemptsOf(
          (api) =>
              api.scrobbleSubmission('song1', playedAt: DateTime(2026, 11, 2)),
        ),
        1,
      );
    });

    // ScrobbleQueue retries it itself, like a submission
    test('send a now playing notification only once', () async {
      expect(await attemptsOf((api) => api.scrobbleNowPlaying('song1')), 1);
    });
  });

  group('SubsonicApi network config', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('uses the config it was created with', () {
      final api = SubsonicApi(
        serverUrl: 'https://demo.navidrome.org',
        username: 'testuser',
        password: 'testpass',
        networkConfig: NetworkConfig.slowConfig,
      );
      addTearDown(api.dispose);

      expect(api.networkConfig, NetworkConfig.slowConfig);
    });

    test('applies a changed config and stays usable', () {
      final api = SubsonicApi(
        serverUrl: 'https://demo.navidrome.org',
        username: 'testuser',
        password: 'testpass',
      );

      api.networkConfig = NetworkConfig.fastConfig;

      expect(api.networkConfig, NetworkConfig.fastConfig);
      // The replaced client is closed once; disposing closes the new one
      expect(api.dispose, returnsNormally);
    });
  });

  group('SubsonicApi.coverArtCacheKey', () {
    SubsonicApi apiFor(String serverUrl) {
      final api = SubsonicApi(
        serverUrl: serverUrl,
        username: 'testuser',
        password: 'testpass',
      );
      addTearDown(api.dispose);
      return api;
    }

    test('is stable although the URL changes with every request', () {
      final api = apiFor('https://a.example.com');

      expect(api.getCoverArtUrl('al-1'), isNot(api.getCoverArtUrl('al-1')));
      expect(api.coverArtCacheKey('al-1'), api.coverArtCacheKey('al-1'));
    });

    test('differs between servers for the same id', () {
      expect(
        apiFor('https://a.example.com').coverArtCacheKey('al-1'),
        isNot(apiFor('https://b.example.com').coverArtCacheKey('al-1')),
      );
    });

    test('differs between sizes, which the URL requests', () {
      final api = apiFor('https://a.example.com');

      expect(
        api.coverArtCacheKey('al-1', size: 150),
        isNot(api.coverArtCacheKey('al-1', size: 600)),
      );
      expect(
        Uri.parse(api.getCoverArtUrl('al-1', size: 600))
            .queryParameters['size'],
        '600',
      );
    });
  });

  group('SubsonicApi.sortedArtistsFromXml', () {
    List<String> namesOf(String artists) => [
      for (final artist in SubsonicApi.sortedArtistsFromXml(
        SubsonicApi.parseResponse(
          '<subsonic-response xmlns="http://subsonic.org/restapi" '
          'status="ok" version="1.16.1">$artists</subsonic-response>',
        ),
      ))
        artist.name,
    ];

    test('ignores the articles the server names, case and accents', () {
      expect(
        namesOf(
          '<artists ignoredArticles="The El La">'
          '<index name="A"><artist id="1" name="ABBA"/></index>'
          '<index name="B"><artist id="2" name="The Beatles"/>'
          '<artist id="3" name="beck"/></index>'
          '<index name="E"><artist id="4" name="Élodie"/>'
          '<artist id="5" name="Elton John"/></index>'
          '<index name="Z"><artist id="6" name="Zappa"/></index>'
          '</artists>',
        ),
        ['ABBA', 'The Beatles', 'beck', 'Élodie', 'Elton John', 'Zappa'],
      );
    });

    test('keeps articles the server doesn\'t name', () {
      expect(
        namesOf(
          '<artists><index name="T"><artist id="1" name="The Beatles"/>'
          '</index><index name="C"><artist id="2" name="Cream"/></index>'
          '</artists>',
        ),
        ['Cream', 'The Beatles'],
      );
    });
  });

  group('SubsonicApi.libraryVersionFrom', () {
    String? versionOf(String scanStatus) => SubsonicApi.libraryVersionFrom(
      SubsonicApi.parseResponse(
        '<subsonic-response xmlns="http://subsonic.org/restapi" '
        'status="ok" version="1.16.1">$scanStatus</subsonic-response>',
      ),
    );

    test('combines the last scan and the song count', () {
      expect(
        versionOf(
          '<scanStatus scanning="false" count="1234" '
          'folderCount="12" lastScan="2026-10-19T08:00:00Z"/>',
        ),
        '2026-10-19T08:00:00Z/1234',
      );
    });

    test('is unknown while scanning', () {
      expect(
        versionOf(
          '<scanStatus scanning="true" count="1000" '
          'lastScan="2026-10-19T08:00:00Z"/>',
        ),
        isNull,
      );
    });

    test('is unknown without the last scan', () {
      expect(versionOf('<scanStatus scanning="false" count="1234"/>'), isNull);
    });
  });

  group('SubsonicApi.parseResponse', () {
    test('returns the document for an ok response', () {
      final doc = SubsonicApi.parseResponse(
        '<subsonic-response xmlns="http://subsonic.org/restapi" '
        'status="ok" version="1.16.1"/>',
      );
      expect(doc.rootElement.getAttribute('status'), 'ok');
    });

    test('throws the server error for a failed response', () {
      expect(
        () => SubsonicApi.parseResponse(
          '<subsonic-response xmlns="http://subsonic.org/restapi" '
          'status="failed" version="1.16.1">'
          '<error code="40" message="Wrong username or password"/>'
          '</subsonic-response>',
        ),
        throwsA(
          isA<SubsonicException>()
              .having((e) => e.code, 'code', 40)
              .having((e) => e.isAuthError, 'isAuthError', isTrue)
              .having(
                (e) => e.toString(),
                'message',
                'Wrong username or password',
              ),
        ),
      );
    });

    test('throws for a failed response without an error element', () {
      expect(
        () => SubsonicApi.parseResponse(
          '<subsonic-response status="failed" version="1.16.1"/>',
        ),
        throwsA(isA<SubsonicException>().having((e) => e.code, 'code', null)),
      );
    });

    test('does not treat other errors as auth errors', () {
      expect(const SubsonicException(70, 'Not found').isAuthError, isFalse);
      expect(const SubsonicException(null, 'Unknown').isAuthError, isFalse);
    });
  });

  group('SubsonicApi.parseInBackground', () {
    Uint8List bytes(String body) => Uint8List.fromList(utf8.encode(body));

    test('parses albums on another isolate', () async {
      final albums = await SubsonicApi.parseInBackground(
        bytes(
          '<subsonic-response status="ok"><albumList2>'
          '<album id="1" name="Müde" artist="A" songCount="3"/>'
          '<album id="2" name="Second" artist="B"/>'
          '</albumList2></subsonic-response>',
        ),
        SubsonicApi.albumsFromXml,
      );

      expect(albums.map((a) => a.name), ['Müde', 'Second']);
      expect(albums.first.songCount, 3);
    });

    test('keeps the type and code of a server error', () async {
      await expectLater(
        SubsonicApi.parseInBackground(
          bytes(
            '<subsonic-response status="failed">'
            '<error code="40" message="Wrong username or password"/>'
            '</subsonic-response>',
          ),
          SubsonicApi.albumsFromXml,
        ),
        throwsA(
          isA<SubsonicException>().having(
            (e) => e.isAuthError,
            'isAuthError',
            isTrue,
          ),
        ),
      );
    });
  });

  group('SubsonicApi.fetchAllAlbumPages', () {
    List<Album> albums(int from, int count) => [
      for (var i = from; i < from + count; i++)
        Album(id: 'a$i', name: 'Album $i', artist: 'Artist', songs: []),
    ];

    test('requests pages until one comes back short', () async {
      final offsets = <int>[];
      final result = await SubsonicApi.fetchAllAlbumPages((offset) async {
        offsets.add(offset);
        return albums(offset, offset < 6 ? 3 : 1);
      }, pageSize: 3);

      expect(offsets, [0, 3, 6]);
      expect(result.map((a) => a.id), [for (var i = 0; i < 7; i++) 'a$i']);
    });

    test('stops when the server ignores the offset', () async {
      var requests = 0;
      final result = await SubsonicApi.fetchAllAlbumPages((offset) async {
        requests++;
        return albums(0, 3);
      }, pageSize: 3);

      expect(requests, 2);
      expect(result, hasLength(3));
    });

    test('drops an album seen again after the list shifted', () async {
      final result = await SubsonicApi.fetchAllAlbumPages((offset) async {
        // A new album at the top pushed a2 onto the second page
        return offset == 0 ? albums(0, 3) : albums(2, 2);
      }, pageSize: 3);

      expect(result.map((a) => a.id), ['a0', 'a1', 'a2', 'a3']);
    });
  });

  group('SearchResult.fromXml', () {
    test('parses the artists, albums and songs of a search3 response', () {
      final result = SearchResult.fromXml(
        SubsonicApi.parseResponse('''
<subsonic-response xmlns="http://subsonic.org/restapi" status="ok" version="1.16.1" type="navidrome" serverVersion="0.58.0" openSubsonic="true">
  <searchResult3>
    <artist id="ar-1" name="Mechina" coverArt="ar-ar-1" albumCount="3"></artist>
    <album id="al-1" name="Xenon" artist="Mechina" artistId="ar-1" coverArt="al-al-1" songCount="8" duration="2843" created="2026-02-27T06:28:34.732Z"></album>
    <song id="s-1" parent="al-1" isDir="false" title="Tartarus" album="Xenon" artist="Mechina" track="6" coverArt="mf-s-1" size="12979081" contentType="audio/mpeg" suffix="mp3" duration="354" albumId="al-1" artistId="ar-1" type="music">
      <replayGain trackGain="-12.61" albumGain="-12.97" trackPeak="1" albumPeak="1"></replayGain>
    </song>
  </searchResult3>
</subsonic-response>
'''),
      );

      expect(result.artists.single.id, 'ar-1');
      expect(result.artists.single.albumCount, 3);
      expect(result.albums.single.name, 'Xenon');
      expect(result.albums.single.songCount, 8);
      // Songs of the search aren't taken for the album's
      expect(result.albums.single.songs, isEmpty);
      final song = result.songs.single;
      expect(song.title, 'Tartarus');
      expect(song.albumId, 'al-1');
      expect(song.duration, 354);
      expect(song.replayGainTrackGain, -12.61);
      expect(result.isNotEmpty, isTrue);
    });

    test('is empty for a response without searchResult3', () {
      final result = SearchResult.fromXml(
        SubsonicApi.parseResponse(
          '<subsonic-response xmlns="http://subsonic.org/restapi" status="ok" version="1.16.1"/>',
        ),
      );

      expect(result.isEmpty, isTrue);
    });
  });

  group('Song.copyWith', () {
    test('keeps every field it is not given', () {
      final song = Song(
        id: '1',
        title: 'Title',
        artist: 'Artist',
        album: 'Album',
        albumId: 'al1',
        coverArt: 'cover',
        duration: 200,
        track: 3,
        contentType: 'audio/flac',
        suffix: 'flac',
        replayGainTrackPeak: 0.9,
      );

      expect(
        song.copyWith(replayGainTrackGain: -6.5),
        Song(
          id: '1',
          title: 'Title',
          artist: 'Artist',
          album: 'Album',
          albumId: 'al1',
          coverArt: 'cover',
          duration: 200,
          track: 3,
          contentType: 'audio/flac',
          suffix: 'flac',
          replayGainTrackGain: -6.5,
          replayGainTrackPeak: 0.9,
        ),
      );
    });
  });
}

/// An HTTP client whose requests fail with an error the API doesn't expect.
class _ThrowingHttpClient implements HttpClient {
  _ThrowingHttpClient([Object? error])
    : error = error ?? StateError('unexpected');

  /// What every request fails with
  final Object error;

  /// Requests made so far
  int attempts = 0;

  @override
  Duration? connectionTimeout;
  @override
  int? maxConnectionsPerHost;
  @override
  String? userAgent;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    attempts++;
    return Future.error(error);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
