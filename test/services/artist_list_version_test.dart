import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:voidweaver/services/subsonic_api.dart';

import '../test_helpers/fake_subsonic_server.dart';

/// The artist list is large and only a library scan changes it, so once it
/// expires the server's scan status is checked before it's fetched again.
/// Against the fake server over real HTTPS.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeSubsonicServer server;
  late HttpOverrides? previousOverrides;
  late DateTime now;
  late SubsonicApi api;

  setUp(() async {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = FakeSubsonicServer.httpOverrides;
    server = FakeSubsonicServer();
    await server.start();
    now = DateTime(2026, 11, 16, 12);
    api = SubsonicApi(
      serverUrl: server.url,
      username: 'alice',
      password: 'secret',
      clock: () => now,
    );
    addTearDown(api.dispose);
  });

  tearDown(() async {
    await server.close();
    HttpOverrides.global = previousOverrides;
  });

  int fetches() => server.requestsTo('getArtists').length;

  test('an expired list is kept while the library is unscanned', () async {
    final artists = (await api.getArtists()).data;
    expect(fetches(), 1);

    now = now.add(const Duration(minutes: 16));
    expect((await api.getArtists()).data, artists);
    expect(fetches(), 1);
    expect(server.requestsTo('getScanStatus'), hasLength(2));
  });

  test('an expired list is fetched again after a scan', () async {
    await api.getArtists();

    server.lastScan = '2026-02-02T00:00:00Z';
    now = now.add(const Duration(minutes: 16));
    await api.getArtists();
    expect(fetches(), 2);
  });

  test('a refresh fetches a list that has not expired', () async {
    final artists = (await api.getArtists()).data;

    final refreshed = await api.getArtists(forceRefresh: true);
    expect(fetches(), 2);
    expect(refreshed.isStale, isFalse);

    // The list fetched before is the fallback, and says so
    server.failingEndpoints.add('getArtists');
    final failed = await api.getArtists(forceRefresh: true);
    expect(fetches(), 3);
    expect(failed.isStale, isTrue);
    expect(failed.data.map((a) => a.id), artists.map((a) => a.id));
  });

  test('a refresh fetches the albums of an artist again', () async {
    final artist = (await api.getArtists()).data.first;
    final albums = (await api.getArtistAlbums(artist.id)).data;
    await api.getArtistAlbums(artist.id);
    expect(server.requestsTo('getArtist'), hasLength(1));

    await api.getArtistAlbums(artist.id, forceRefresh: true);
    expect(server.requestsTo('getArtist'), hasLength(2));

    server.failingEndpoints.add('getArtist');
    final failed = await api.getArtistAlbums(artist.id, forceRefresh: true);
    expect(failed.isStale, isTrue);
    expect(failed.data.map((a) => a.id), albums.map((a) => a.id));
  });

  test(
    'an expired list is fetched when the server has no scan status',
    () async {
      await api.getArtists();

      server.failingEndpoints.add('getScanStatus');
      now = now.add(const Duration(minutes: 16));
      await api.getArtists();
      expect(fetches(), 2);
    },
  );
}
