import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import 'package:provider/provider.dart';
import 'package:voidweaver/screens/artist_detail_screen.dart';
import 'package:voidweaver/screens/artist_screen.dart';
import 'package:voidweaver/services/app_state.dart';
import 'package:voidweaver/services/subsonic_api.dart';

import '../test_helpers/mock_api.dart';
import '../test_helpers/mocks.mocks.dart';

/// An [AppState] that hands out the given API without logging in.
class _FakeAppState extends AppState {
  final SubsonicApi? _fakeApi;

  _FakeAppState(this._fakeApi);

  @override
  SubsonicApi? get api => _fakeApi;
}

void main() {
  late MockSubsonicApi mockApi;

  final artistA = Artist(id: 'a', name: 'Artist A');
  final artistB = Artist(id: 'b', name: 'Artist B');

  List<Album> albums(String prefix, int count) => [
    for (var i = 0; i < count; i++)
      Album(id: '$prefix$i', name: '$prefix album $i', artist: prefix),
  ];

  Widget app(Widget home, {SubsonicApi? api}) =>
      ChangeNotifierProvider<AppState>(
        create: (_) => _FakeAppState(api),
        child: MaterialApp(home: home),
      );

  setUp(() {
    mockApi = newMockApi();
  });

  /// Pulls the list down to refresh it, up to where the refresh starts
  Future<void> pull(WidgetTester tester) async {
    await tester.fling(
      find.byType(RefreshIndicator),
      const Offset(0, 300),
      1000,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  group('ArtistScreen', () {
    testWidgets('shows a whole emoji as the initial of a name', (tester) async {
      when(mockApi.getArtists()).thenAnswer(
        (_) async => CacheResult([Artist(id: 'e', name: '🎵 Band')]),
      );

      await tester.pumpWidget(app(const ArtistScreen(), api: mockApi));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('🎵'), findsOneWidget);
    });

    testWidgets('lists the artists and shows the albums of a tapped one', (
      tester,
    ) async {
      when(mockApi.getArtists())
          .thenAnswer((_) async => CacheResult([artistA, artistB]));
      when(mockApi.getArtistAlbums('a'))
          .thenAnswer((_) async => CacheResult(albums('A', 2)));
      await tester.pumpWidget(app(const ArtistScreen(), api: mockApi));
      await tester.pump();

      expect(find.text('Artist A'), findsOneWidget);
      expect(find.text('Artist B'), findsOneWidget);

      await tester.tap(find.text('Artist A'));
      // A frame to build the albums view, which starts the request, and one
      // for its answer
      await tester.pump();
      await tester.pump();

      expect(find.text('A album 0'), findsOneWidget);
      expect(find.text('A album 1'), findsOneWidget);
    });

    testWidgets('ignores artists arriving after the screen is gone', (
      tester,
    ) async {
      final artists = Completer<CacheResult<List<Artist>>>();
      when(mockApi.getArtists()).thenAnswer((_) => artists.future);
      await tester.pumpWidget(app(const ArtistScreen(), api: mockApi));

      await tester.pumpWidget(const SizedBox());
      artists.complete(CacheResult([artistA]));
      await tester.pump();

      expect(tester.takeException(), isNull);
    });

    testWidgets('ignores an error arriving after the screen is gone', (
      tester,
    ) async {
      final artists = Completer<CacheResult<List<Artist>>>();
      when(mockApi.getArtists()).thenAnswer((_) => artists.future);
      await tester.pumpWidget(app(const ArtistScreen(), api: mockApi));

      await tester.pumpWidget(const SizedBox());
      artists.completeError(Exception('offline'));
      await tester.pump();

      expect(tester.takeException(), isNull);
    });

    testWidgets('drops the albums of an artist the user went back from', (
      tester,
    ) async {
      final albumsA = Completer<CacheResult<List<Album>>>();
      when(mockApi.getArtists())
          .thenAnswer((_) async => CacheResult([artistA, artistB]));
      when(mockApi.getArtistAlbums('a')).thenAnswer((_) => albumsA.future);
      when(mockApi.getArtistAlbums('b'))
          .thenAnswer((_) async => CacheResult(albums('B', 1)));
      await tester.pumpWidget(app(const ArtistScreen(), api: mockApi));
      await tester.pump();

      await tester.tap(find.text('Artist A'));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pump();
      await tester.tap(find.text('Artist B'));
      await tester.pump();
      await tester.pump();
      expect(find.text('B album 0'), findsOneWidget);

      albumsA.complete(CacheResult(albums('A', 1)));
      await tester.pump();

      expect(find.text('B album 0'), findsOneWidget);
      expect(find.text('A album 0'), findsNothing);
    });

    testWidgets('drops an album error after going back to the artists', (
      tester,
    ) async {
      final albumsA = Completer<CacheResult<List<Album>>>();
      when(mockApi.getArtists())
          .thenAnswer((_) async => CacheResult([artistA]));
      when(mockApi.getArtistAlbums('a')).thenAnswer((_) => albumsA.future);
      await tester.pumpWidget(app(const ArtistScreen(), api: mockApi));
      await tester.pump();

      await tester.tap(find.text('Artist A'));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pump();

      albumsA.completeError(Exception('offline'));
      await tester.pump();

      expect(find.text('Retry'), findsNothing);
      expect(find.text('Artist A'), findsOneWidget);
    });

    testWidgets('pulling fetches the artists, keeping the list meanwhile', (
      tester,
    ) async {
      when(mockApi.getArtists())
          .thenAnswer((_) async => CacheResult([artistA]));
      final fresh = Completer<CacheResult<List<Artist>>>();
      when(mockApi.getArtists(forceRefresh: true))
          .thenAnswer((_) => fresh.future);
      await tester.pumpWidget(app(const ArtistScreen(), api: mockApi));
      await tester.pump();

      await pull(tester);
      verify(mockApi.getArtists(forceRefresh: true)).called(1);
      expect(find.text('Artist A'), findsOneWidget);
      expect(find.text('Loading artists...'), findsNothing);

      fresh.complete(CacheResult([artistA, artistB]));
      await tester.pumpAndSettle();
      expect(find.text('Artist B'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a refresh keeps the place in the list', (tester) async {
      final many = [
        for (var i = 0; i < 100; i++) Artist(id: '$i', name: 'Artist $i'),
      ];
      when(mockApi.getArtists()).thenAnswer((_) async => CacheResult(many));
      when(mockApi.getArtists(forceRefresh: true))
          .thenAnswer((_) async => CacheResult([...many]));
      await tester.pumpWidget(app(const ArtistScreen(), api: mockApi));
      await tester.pump();
      await tester.drag(find.byType(ListView), const Offset(0, -2000));
      await tester.pumpAndSettle();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      final before = position.pixels;
      expect(before, greaterThan(1000));

      final refresh = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator),
      );
      unawaited(refresh.show());
      await tester.pumpAndSettle();

      verify(mockApi.getArtists(forceRefresh: true)).called(1);
      expect(
        tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .pixels,
        before,
      );
    });

    testWidgets('a failed refresh says so and keeps the artists', (
      tester,
    ) async {
      when(mockApi.getArtists())
          .thenAnswer((_) async => CacheResult([artistA]));
      // The cached list, as the fetch failed
      when(mockApi.getArtists(forceRefresh: true)).thenAnswer(
        (_) async => CacheResult([
          artistA,
        ], fetchError: const SubsonicException(0, 'busy')),
      );
      await tester.pumpWidget(app(const ArtistScreen(), api: mockApi));
      await tester.pump();

      await pull(tester);
      await tester.pumpAndSettle();
      expect(
        find.text('Refresh failed: The server reported an error: busy'),
        findsOneWidget,
      );
      expect(find.text('Artist A'), findsOneWidget);
    });

    testWidgets(
      'a refresh that fails without a cached list keeps the artists',
      (tester) async {
        when(mockApi.getArtists())
            .thenAnswer((_) async => CacheResult([artistA]));
        when(mockApi.getArtists(forceRefresh: true))
            .thenAnswer((_) async => throw const SubsonicException(0, 'busy'));
        await tester.pumpWidget(app(const ArtistScreen(), api: mockApi));
        await tester.pump();

        await pull(tester);
        await tester.pumpAndSettle();
        expect(find.textContaining('Refresh failed: '), findsOneWidget);
        expect(find.text('Artist A'), findsOneWidget);
        expect(find.text('Retry'), findsNothing);
      },
    );

    testWidgets('shows no spinner without an API', (tester) async {
      await tester.pumpWidget(app(const ArtistScreen()));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('No artists found'), findsOneWidget);
    });
  });

  group('ArtistDetailScreen', () {
    testWidgets('shows the artist\'s albums', (tester) async {
      when(mockApi.getArtistAlbums('a'))
          .thenAnswer((_) async => CacheResult(albums('A', 2)));
      await tester.pumpWidget(
        app(ArtistDetailScreen(artist: artistA), api: mockApi),
      );
      await tester.pump();

      expect(find.text('A album 0'), findsOneWidget);
      expect(find.text('A album 1'), findsOneWidget);
    });

    testWidgets('ignores albums arriving after the screen is gone', (
      tester,
    ) async {
      final albumsA = Completer<CacheResult<List<Album>>>();
      when(mockApi.getArtistAlbums('a')).thenAnswer((_) => albumsA.future);
      await tester.pumpWidget(
        app(ArtistDetailScreen(artist: artistA), api: mockApi),
      );

      await tester.pumpWidget(const SizedBox());
      albumsA.complete(CacheResult(albums('A', 1)));
      await tester.pump();

      expect(tester.takeException(), isNull);
    });

    testWidgets('ignores an error arriving after the screen is gone', (
      tester,
    ) async {
      final albumsA = Completer<CacheResult<List<Album>>>();
      when(mockApi.getArtistAlbums('a')).thenAnswer((_) => albumsA.future);
      await tester.pumpWidget(
        app(ArtistDetailScreen(artist: artistA), api: mockApi),
      );

      await tester.pumpWidget(const SizedBox());
      albumsA.completeError(Exception('offline'));
      await tester.pump();

      expect(tester.takeException(), isNull);
    });

    testWidgets('shows why the albums failed, and loads them again on Retry', (
      tester,
    ) async {
      var fail = true;
      when(mockApi.getArtistAlbums('a')).thenAnswer((_) async {
        if (fail) throw Exception('offline');
        return CacheResult(albums('A', 1));
      });
      await tester.pumpWidget(
        app(ArtistDetailScreen(artist: artistA), api: mockApi),
      );
      await tester.pump();

      expect(find.textContaining('Failed to load albums'), findsOneWidget);
      expect(find.text('A album 0'), findsNothing);

      fail = false;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Retry'), findsNothing);
      expect(find.text('A album 0'), findsOneWidget);
    });

    testWidgets('pulling fetches the albums, keeping them meanwhile', (
      tester,
    ) async {
      when(mockApi.getArtistAlbums('a'))
          .thenAnswer((_) async => CacheResult(albums('A', 1)));
      var fresh = Completer<CacheResult<List<Album>>>();
      when(mockApi.getArtistAlbums('a', forceRefresh: true))
          .thenAnswer((_) => fresh.future);
      await tester.pumpWidget(
        app(ArtistDetailScreen(artist: artistA), api: mockApi),
      );
      await tester.pump();

      await pull(tester);
      expect(find.text('A album 0'), findsOneWidget);
      expect(find.text('Loading albums...'), findsNothing);
      fresh.complete(CacheResult(albums('A', 2)));
      await tester.pumpAndSettle();
      expect(find.text('A album 1'), findsOneWidget);

      // And a failed one says so
      fresh = Completer<CacheResult<List<Album>>>();
      await pull(tester);
      fresh.complete(
        CacheResult(
          albums('A', 2),
          fetchError: const SubsonicException(0, 'busy'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Refresh failed: The server reported an error: busy'),
        findsOneWidget,
      );
      expect(find.text('A album 1'), findsOneWidget);
    });

    testWidgets('shows no spinner without an API', (tester) async {
      await tester.pumpWidget(app(ArtistDetailScreen(artist: artistA)));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('No albums found for this artist'), findsOneWidget);
    });
  });
}
