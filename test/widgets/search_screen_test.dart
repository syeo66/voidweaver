import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import 'package:provider/provider.dart';
import 'package:voidweaver/screens/search_screen.dart';
import 'package:voidweaver/services/app_state.dart';
import 'package:voidweaver/services/audio_player_service.dart';
import 'package:voidweaver/services/network_errors.dart';
import 'package:voidweaver/services/subsonic_api.dart';

import '../test_helpers/mock_api.dart';
import '../test_helpers/mocks.mocks.dart';

/// An [AppState] that hands out the given API and player without logging in.
class _FakeAppState extends AppState {
  final SubsonicApi? _fakeApi;
  final AudioPlayerService? _player;

  _FakeAppState(this._fakeApi, [this._player]);

  @override
  SubsonicApi? get api => _fakeApi;

  @override
  AudioPlayerService? get audioPlayerService => _player;
}

/// Records the songs and albums played; each play finishes when [result] does.
class _FakePlayer extends Fake implements AudioPlayerService {
  final songs = <Song>[];
  final albums = <Album>[];

  // Created on first use, inside the test: a future belongs to the zone it
  // was created in, and one from setUp() would complete outside the test's
  // fake async zone, after the test
  late final result = Completer<void>();

  @override
  Future<void> playSong(Song song) {
    songs.add(song);
    return result.future;
  }

  @override
  Future<void> playAlbum(Album album) {
    albums.add(album);
    return result.future;
  }
}

void main() {
  late MockSubsonicApi mockApi;
  late _FakePlayer player;

  SearchResult resultWithArtists(int count) => SearchResult(
    artists: [
      for (var i = 0; i < count; i++) Artist(id: 'a$i', name: 'Artist $i'),
    ],
    albums: [],
    songs: [],
  );

  Widget screen() => ChangeNotifierProvider<AppState>(
    create: (_) => _FakeAppState(mockApi),
    child: const MaterialApp(home: SearchScreen()),
  );

  setUp(() {
    mockApi = newMockApi();
    player = _FakePlayer();
  });

  testWidgets('a failed search says so, and Retry searches again', (
    tester,
  ) async {
    var fail = true;
    when(mockApi.search(any)).thenAnswer((_) async {
      if (fail) throw const SubsonicException(0, 'busy');
      return resultWithArtists(1);
    });
    await tester.pumpWidget(screen());

    await tester.enterText(find.byType(TextField), 'abc');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(
      find.text('Search failed: The server reported an error: busy'),
      findsOneWidget,
    );
    expect(find.text('Artist 0'), findsNothing);

    fail = false;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Retry'), findsNothing);
    expect(find.text('Artist 0'), findsOneWidget);
  });

  testWidgets('searches once typing pauses', (tester) async {
    when(mockApi.search(any)).thenAnswer((_) async => resultWithArtists(1));
    await tester.pumpWidget(screen());

    await tester.enterText(find.byType(TextField), 'a');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField), 'ab');
    await tester.pump(const Duration(milliseconds: 300));
    verifyNever(mockApi.search(any));

    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    verify(mockApi.search('ab')).called(1);
    verifyNever(mockApi.search('a'));
    expect(find.text('Artists (1)'), findsOneWidget);
  });

  testWidgets('can be typed in at once, and cleared', (tester) async {
    when(mockApi.search(any)).thenAnswer((_) async => resultWithArtists(1));
    await tester.pumpWidget(screen());
    await tester.pump();

    expect(tester.testTextInput.hasAnyClients, isTrue);
    expect(find.byTooltip('Clear search'), findsNothing);

    // Without tapping the field, and before the search starts
    tester.testTextInput.enterText('ab');
    await tester.pump();
    expect(find.byTooltip('Clear search'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear search'));
    await tester.pump();
    expect(find.text('ab'), findsNothing);
    expect(find.byTooltip('Clear search'), findsNothing);

    await tester.pump(const Duration(seconds: 1));
    verifyNever(mockApi.search(any));
  });

  testWidgets('fits a phone in landscape with the keyboard open', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2.625;
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.viewInsets = const FakeViewPadding(bottom: 520);
    addTearDown(tester.view.reset);
    when(mockApi.search(any)).thenAnswer((_) async => resultWithArtists(0));
    await tester.pumpWidget(screen());
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byType(TextField), 'ab');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.text('No results found'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('more results than the limit', () {
    Future<void> search(WidgetTester tester) async {
      when(mockApi.search(any)).thenAnswer((_) async => resultWithArtists(20));
      await tester.pumpWidget(screen());
      await tester.enterText(find.byType(TextField), 'ab');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    }

    testWidgets('are not counted as all, and can be shown', (tester) async {
      await search(tester);
      expect(find.text('Artists (20+)'), findsOneWidget);
      expect(find.text('Albums (0)'), findsOneWidget);

      final more = Completer<SearchResult>();
      when(mockApi.search('ab', limit: 100)).thenAnswer((_) => more.future);
      await tester.scrollUntilVisible(
        find.text('Show more'),
        300,
        scrollable: find.descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(find.text('Show more'));
      await tester.pump();
      // The results stay meanwhile
      expect(find.text('Artist 19'), findsOneWidget);
      expect(find.text('Show more'), findsNothing);

      more.complete(resultWithArtists(37));
      await tester.pumpAndSettle();
      expect(find.text('Artists (37)'), findsOneWidget);
      expect(find.text('Artist 19'), findsOneWidget);
      expect(find.text('Artist 0'), findsNothing);
    });

    testWidgets('that fail to load can be tried again', (tester) async {
      await search(tester);
      when(mockApi.search('ab', limit: 100))
          .thenAnswer((_) async => throw const SubsonicException(0, 'busy'));
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();

      expect(
        find.text('Search failed: The server reported an error: busy'),
        findsOneWidget,
      );
      expect(find.text('Artists (20+)'), findsOneWidget);
      expect(find.text('Show more'), findsOneWidget);
    });

    testWidgets('are dropped for a newer search', (tester) async {
      await search(tester);
      final more = Completer<SearchResult>();
      when(mockApi.search('ab', limit: 100)).thenAnswer((_) => more.future);
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show more'));
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'abc');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      more.complete(resultWithArtists(37));
      await tester.pump();

      expect(find.text('Artists (20+)'), findsOneWidget);
      expect(find.text('Artists (37)'), findsNothing);
    });
  });

  testWidgets('drops the response to an older query', (tester) async {
    final older = Completer<SearchResult>();
    final newer = Completer<SearchResult>();
    when(mockApi.search('ab')).thenAnswer((_) => older.future);
    when(mockApi.search('abc')).thenAnswer((_) => newer.future);
    await tester.pumpWidget(screen());

    await tester.enterText(find.byType(TextField), 'ab');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(find.byType(TextField), 'abc');
    await tester.pump(const Duration(milliseconds: 500));
    verify(mockApi.search('ab')).called(1);
    verify(mockApi.search('abc')).called(1);

    newer.complete(resultWithArtists(1));
    await tester.pump();
    older.complete(resultWithArtists(2));
    await tester.pump();

    expect(find.text('Artists (1)'), findsOneWidget);
    expect(find.text('Artists (2)'), findsNothing);
  });

  testWidgets('drops a response that arrives after clearing the query', (
    tester,
  ) async {
    final pending = Completer<SearchResult>();
    when(mockApi.search(any)).thenAnswer((_) => pending.future);
    await tester.pumpWidget(screen());

    await tester.enterText(find.byType(TextField), 'ab');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(find.byType(TextField), '');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    pending.complete(resultWithArtists(1));
    await tester.pump();

    expect(find.textContaining('Artists ('), findsNothing);
    expect(
      find.text('Enter a search term to find artists, albums, and songs'),
      findsOneWidget,
    );
  });

  testWidgets('does not search after the screen is closed', (tester) async {
    when(mockApi.search(any)).thenAnswer((_) async => resultWithArtists(1));
    await tester.pumpWidget(screen());

    await tester.enterText(find.byType(TextField), 'ab');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));

    verifyNever(mockApi.search(any));
    expect(tester.takeException(), isNull);
  });

  group('playing a result', () {
    final album = Album(id: 'al-1', name: 'Some Album', artist: 'Some Artist');
    final song = Song(
      id: 's-1',
      title: 'Some Song',
      artist: 'Some Artist',
      album: 'Some Album',
      duration: 185,
    );

    /// The search screen on top of a home page, with [album] and [song] found
    Future<void> openSearch(WidgetTester tester) async {
      when(mockApi.search(any)).thenAnswer(
        (_) async => SearchResult(artists: [], albums: [album], songs: [song]),
      );
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>(
          create: (_) => _FakeAppState(mockApi, player),
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: [
                    const Text('Home'),
                    TextButton(
                      onPressed: () => unawaited(
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const SearchScreen(),
                          ),
                        ),
                      ),
                      child: const Text('Open search'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'some');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
    }

    Future<void> showTab(WidgetTester tester, String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    bool onHome(WidgetTester tester) =>
        find.byType(SearchScreen).evaluate().isEmpty &&
        find.text('Home').evaluate().isNotEmpty;

    testWidgets('shows a spinner on the song, and ignores more taps', (
      tester,
    ) async {
      await openSearch(tester);
      await showTab(tester, 'Songs (1)');
      expect(find.text('3:05'), findsOneWidget);

      await tester.tap(find.text('Some Song'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('3:05'), findsNothing);

      await tester.tap(find.text('Some Song'));
      await tester.pump();
      // Another result meanwhile is ignored as well
      await showTab(tester, 'Albums (1)');
      await tester.tap(find.text('Some Album'));
      await tester.pump();
      expect(player.songs, [song]);
      expect(player.albums, isEmpty);

      player.result.complete();
      await tester.pumpAndSettle();
      expect(onHome(tester), isTrue);
    });

    testWidgets('shows a spinner on the album, and ignores more taps', (
      tester,
    ) async {
      await openSearch(tester);
      await showTab(tester, 'Albums (1)');

      await tester.tap(find.text('Some Album'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.tap(find.text('Some Album'));
      await tester.pump();
      expect(player.albums, [album]);

      player.result.complete();
      await tester.pumpAndSettle();
      expect(onHome(tester), isTrue);
    });

    testWidgets('closes only itself, not the screen below after Back', (
      tester,
    ) async {
      await openSearch(tester);
      await showTab(tester, 'Songs (1)');
      await tester.tap(find.text('Some Song'));
      await tester.pump();

      // The song starts while the search screen is still closing
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pump(const Duration(milliseconds: 50));
      player.result.complete();
      await tester.pumpAndSettle();

      expect(onHome(tester), isTrue);
    });

    testWidgets('leaves a screen opened over it while the song started', (
      tester,
    ) async {
      await openSearch(tester);
      await showTab(tester, 'Songs (1)');
      await tester.tap(find.text('Some Song'));
      await tester.pump();

      unawaited(
        tester
            .state<NavigatorState>(find.byType(Navigator))
            .push(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('Other screen')),
              ),
            ),
      );
      await tester.pumpAndSettle();
      player.result.complete();
      await tester.pumpAndSettle();

      expect(find.text('Other screen'), findsOneWidget);
    });

    testWidgets('a failed song shows why, in the error colour', (tester) async {
      await openSearch(tester);
      await showTab(tester, 'Songs (1)');

      await tester.tap(find.text('Some Song'));
      await tester.pump();
      player.result.completeError(const UserFacingException('No such song'));
      await tester.pump();

      expect(find.text('Failed to play song: No such song'), findsOneWidget);
      final snackBar = tester.widget<SnackBar>(find.byType(SnackBar));
      expect(
        snackBar.backgroundColor,
        Theme.of(tester.element(find.byType(SnackBar))).colorScheme.error,
      );
      // Stays on the results, with the spinner gone and the duration back
      expect(find.byType(SearchScreen), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('3:05'), findsOneWidget);

      // Another try is possible
      await tester.tap(find.text('Some Song'));
      await tester.pump();
      expect(player.songs, [song, song]);
    });
  });

  testWidgets('opens the first tab with results, and keeps the chosen one', (
    tester,
  ) async {
    final album = Album(id: 'al-1', name: 'Some Album', artist: 'Someone');
    final song = Song(
      id: 's-1',
      title: 'Some Song',
      artist: 'Someone',
      album: 'Some Album',
    );
    when(mockApi.search('songs')).thenAnswer(
      (_) async => SearchResult(artists: [], albums: [], songs: [song]),
    );
    when(mockApi.search('both')).thenAnswer(
      (_) async => SearchResult(artists: [], albums: [album], songs: [song]),
    );
    when(mockApi.search('albums')).thenAnswer(
      (_) async => SearchResult(artists: [], albums: [album], songs: []),
    );
    await tester.pumpWidget(screen());
    Future<void> search(String query) async {
      await tester.enterText(find.byType(TextField), query);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
    }

    await search('songs');
    expect(find.text('Some Song'), findsOneWidget);

    // Albums match too now: the tab with results stays
    await search('both');
    expect(find.text('Some Song'), findsOneWidget);

    // No songs any more: on to what there is
    await search('albums');
    expect(find.text('Some Album'), findsOneWidget);
    expect(find.text('No songs found'), findsNothing);
  });

  testWidgets('stops loading when logged out', (tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>(
        create: (_) => _FakeAppState(null),
        child: const MaterialApp(home: SearchScreen()),
      ),
    );

    await tester.enterText(find.byType(TextField), 'ab');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(
      find.text('Enter a search term to find artists, albums, and songs'),
      findsOneWidget,
    );
  });
}
