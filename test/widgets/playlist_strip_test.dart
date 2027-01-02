import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voidweaver/services/audio_player_service.dart';
import 'package:voidweaver/services/replaygain_reader.dart';
import 'package:voidweaver/services/settings_service.dart';
import 'package:voidweaver/services/subsonic_api.dart';
import 'package:voidweaver/widgets/playlist_strip.dart';

import '../test_helpers/fake_audio_cache.dart';
import '../test_helpers/mock_api.dart';
import '../test_helpers/mock_audio_player.dart';
import '../test_helpers/mocks.mocks.dart';

void main() {
  late MockSubsonicApi mockApi;
  late MockAudioPlayer player;
  late AudioPlayerService service;

  // Without cover art, so no image is loaded
  Song song(int number) => Song(
    id: 's$number',
    title: 'Title $number',
    artist: 'Artist $number',
    album: 'Album',
    duration: 180,
    replayGainTrackGain: -6.0,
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
    final settings = SettingsService();
    await settings.initialize();
    player = MockAudioPlayer();
    service = AudioPlayerService(
      mockApi,
      settings,
      audioPlayer: player,
      audioCache: FakeAudioCache()..reachable = false,
    );
  });

  tearDown(() {
    service.dispose();
  });

  Future<void> pumpStrip(
    WidgetTester tester, {
    required bool isCompact,
    double height = 200,
  }) async {
    await tester.runAsync(
      () => service.playAlbum(
        Album(
          id: 'album1',
          name: 'Album',
          artist: 'Artist',
          songs: [song(1), song(2), song(3)],
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              height: height,
              child: PlaylistStrip(
                playerService: service,
                api: mockApi,
                isCompact: isCompact,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Finder item(int index) => find.byKey(ValueKey('playlist-item-$index'));

  for (final isCompact in [false, true]) {
    final layout = isCompact ? 'compact' : 'full';

    testWidgets('a tap on a cover plays its track ($layout)', (tester) async {
      await pumpStrip(tester, isCompact: isCompact);

      await tester.tap(item(2));
      await tester.pumpAndSettle();

      expect(service.currentIndex, 2);
      expect(player.currentIndex, 2);
      expect(find.text('Playlist: 3 of 3'), findsOneWidget);
    });

    testWidgets('names the covers for screen readers ($layout)', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pumpStrip(tester, isCompact: isCompact);

      expect(
        tester.getSemantics(item(0)),
        isSemantics(
          label: 'Track 1: Title 1 by Artist 1',
          isButton: true,
          isSelected: true,
          hasTapAction: true,
        ),
      );
      expect(
        tester.getSemantics(item(1)),
        isSemantics(label: 'Track 2: Title 2 by Artist 2', isSelected: false),
      );
      semantics.dispose();
    });
  }

  testWidgets('compact covers are a full tap target where there is room', (
    tester,
  ) async {
    await pumpStrip(tester, isCompact: true);

    expect(tester.getSize(item(1)).height, 48);
  });

  testWidgets('compact covers still show with less room than that', (
    tester,
  ) async {
    await pumpStrip(tester, isCompact: true, height: 44);

    expect(tester.getSize(item(1)).height, 44);
    expect(tester.takeException(), isNull);
  });
}
