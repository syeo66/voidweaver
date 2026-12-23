import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/app_state.dart';
import '../services/audio_player_service.dart';
import '../services/image_cache_manager.dart';
import '../services/subsonic_api.dart';
import 'playlist_strip.dart';

/// The Now Playing tab: cover, song info and the queue. Expects the
/// [AudioPlayerService] from a provider above it.
class NowPlayingView extends StatelessWidget {
  /// The cover's size, and how far it shrinks on a small screen or with
  /// large text before the portrait layout scrolls instead
  static const _coverSize = 200.0;
  static const _minCoverSize = 96.0;

  final AppState appState;
  final Listenable scrollToCurrentTrackRequest;

  const NowPlayingView({
    super.key,
    required this.appState,
    required this.scrollToCurrentTrackRequest,
  });

  @override
  Widget build(BuildContext context) {
    final isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;

    return Consumer<AudioPlayerService>(
      builder: (context, playerService, child) {
        final currentSong = playerService.currentSong;

        if (currentSong == null) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.music_off,
                  size: 64,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                SizedBox(height: 16),
                Text(
                  'No song playing',
                  style: TextStyle(
                    fontSize: 18,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          );
        }

        // Return child that contains static widgets
        return child!;
      },
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: isLandscape ? _buildLandscapeLayout() : _buildPortraitLayout(),
      ),
    );
  }

  /// The cover takes what the song info and the playlist leave, up to its
  /// full size. If not even the smallest fits, the whole tab scrolls.
  Widget _buildPortraitLayout() {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: IntrinsicHeight(
            child: Column(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: _minCoverSize,
                            maxHeight: _coverSize,
                          ),
                          // Positioned, so IntrinsicHeight counts only the
                          // minimum for the cover
                          child: Stack(
                            children: [Positioned.fill(child: _buildCover())],
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      const _StaticSongInfo(titleLines: 2),
                    ],
                  ),
                ),
                PlaylistStrip(
                  playerService: appState.audioPlayerService!,
                  api: appState.api!,
                  scrollToCurrentTrackRequest: scrollToCurrentTrackRequest,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLandscapeLayout() {
    return Column(
      children: [
        Expanded(
          child: Row(
            children: [
              // Left side: Album art
              Expanded(flex: 1, child: _buildCover()),
              const SizedBox(width: 24),
              // Right side: Song info and controls
              Expanded(
                flex: 1,
                child: LayoutBuilder(
                  builder: (context, constraints) => Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // Scrolls if large text makes it taller than the tab
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: constraints.maxHeight,
                        ),
                        child: const SingleChildScrollView(
                          child: Padding(
                            padding: EdgeInsets.only(bottom: 24),
                            child: _StaticSongInfo(titleLines: 1),
                          ),
                        ),
                      ),
                      // Compact playlist in landscape
                      Flexible(
                        child: PlaylistStrip(
                          playerService: appState.audioPlayerService!,
                          api: appState.api!,
                          isCompact: true,
                          scrollToCurrentTrackRequest:
                              scrollToCurrentTrackRequest,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// The cover, square and as large as fits, centered
  Widget _buildCover() {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: _coverSize,
          maxHeight: _coverSize,
        ),
        child: AspectRatio(
          aspectRatio: 1,
          // Scaled down, not laid out smaller: the image is requested in a
          // size that fits its box, and a change would load it again
          child: FittedBox(
            child: SizedBox.square(
              dimension: _coverSize,
              child: _StaticAlbumArt(
                playerService: appState.audioPlayerService!,
                api: appState.api!,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StaticAlbumArt extends StatefulWidget {
  final AudioPlayerService playerService;
  final SubsonicApi api;

  const _StaticAlbumArt({required this.playerService, required this.api});

  @override
  State<_StaticAlbumArt> createState() => _StaticAlbumArtState();
}

class _StaticAlbumArtState extends State<_StaticAlbumArt> {
  Song? _currentSong;
  String? _currentCoverArt;

  @override
  void initState() {
    super.initState();
    _currentSong = widget.playerService.currentSong;
    _updateCoverArt();
    widget.playerService.addListener(_onPlayerServiceChanged);
  }

  @override
  void dispose() {
    widget.playerService.removeListener(_onPlayerServiceChanged);
    super.dispose();
  }

  void _updateCoverArt() {
    _currentCoverArt = _currentSong?.coverArt;
  }

  void _onPlayerServiceChanged() {
    final newSong = widget.playerService.currentSong;

    // Update the display when the song actually changes
    final songChanged = newSong?.id != _currentSong?.id;

    if (songChanged) {
      setState(() {
        _currentSong = newSong;
        _updateCoverArt();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_currentSong == null) {
      return Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
        ),
        child: Icon(
          Icons.music_note,
          size: 64,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
      ),
      child: _currentCoverArt != null
          ? _buildCoverImage()
          : Icon(
              Icons.music_note,
              size: 64,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
    );
  }

  Widget _buildCoverImage() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: ImageCacheManager.buildCoverArt(
        api: widget.api,
        coverArtId: _currentCoverArt!,
        key: ValueKey('main-$_currentCoverArt'),
        fit: BoxFit.cover,
        placeholder: (context, url) => Container(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ),
        errorWidget: (context, url, error) => Icon(
          Icons.music_note,
          size: 64,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _StaticSongInfo extends StatelessWidget {
  /// How many lines the title gets before it's cut off; artist and album get
  /// one, so a long name doesn't push the rest off the screen
  final int titleLines;

  const _StaticSongInfo({required this.titleLines});

  @override
  Widget build(BuildContext context) {
    return Consumer<AudioPlayerService>(
      builder: (context, playerService, child) {
        final currentSong = playerService.currentSong;

        if (currentSong == null) {
          return const SizedBox.shrink();
        }

        return Column(
          children: [
            Text(
              currentSong.title,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
              maxLines: titleLines,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            Text(
              currentSong.artist,
              style: TextStyle(
                fontSize: 16,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            Text(
              currentSong.album,
              style: TextStyle(
                fontSize: 14,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        );
      },
    );
  }
}
