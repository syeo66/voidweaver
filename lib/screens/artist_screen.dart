import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/app_state.dart';
import '../services/image_cache_manager.dart';
import '../services/subsonic_api.dart';
import '../services/network_errors.dart';
import '../utils/format.dart';
import '../widgets/artist_albums_view.dart';
import '../widgets/list_scrollbar.dart';
import '../widgets/refresh_error.dart';
import '../widgets/retry_message.dart';

class ArtistScreen extends StatefulWidget {
  const ArtistScreen({super.key, this.isShown = true});

  /// Whether the user sees the screen: the home screen keeps it while
  /// another tab is shown, where Back isn't meant for it.
  final bool isShown;

  @override
  State<ArtistScreen> createState() => _ArtistScreenState();
}

class _ArtistScreenState extends State<ArtistScreen> {
  List<Artist> _artists = [];
  // Its albums are shown instead of the artists
  Artist? _selectedArtist;
  bool _isLoadingArtists = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    unawaited(_loadArtists());
  }

  /// Loads the artists; with [refresh] from the server, even if the cached
  /// list hasn't expired yet. The artists listed stay until the new ones
  /// are there, or if they can't be loaded.
  Future<void> _loadArtists({bool refresh = false}) async {
    final api = context.read<AppState>().api;
    if (api == null) return;

    setState(() {
      _isLoadingArtists = true;
      _errorMessage = null;
    });

    try {
      final result = refresh
          ? await api.getArtists(forceRefresh: true)
          : await api.getArtists();
      if (!mounted) return;
      setState(() {
        _artists = result.data;
        _isLoadingArtists = false;
      });
      final error = result.fetchError;
      if (refresh && error != null) showRefreshError(context, error);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoadingArtists = false;
        if (_artists.isEmpty) {
          _errorMessage = NetworkErrorHelper.getErrorMessage(
            e,
            context: 'Failed to load artists',
          );
        }
      });
      if (_artists.isNotEmpty) showRefreshError(context, e);
    }
  }

  void _showArtist(Artist? artist) {
    setState(() => _selectedArtist = artist);
  }

  @override
  Widget build(BuildContext context) {
    // Back leads from an artist's albums to the artists, like the button in
    // the app bar, rather than out of the app
    return PopScope<Object?>(
      canPop: !widget.isShown || _selectedArtist == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _showArtist(null);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_selectedArtist?.name ?? 'Artists'),
          leading: _selectedArtist != null
              ? BackButton(onPressed: () => _showArtist(null))
              : null,
        ),
        body: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    final artist = _selectedArtist;
    if (artist != null) {
      // Keyed, so another artist's albums never show up, see
      // ArtistAlbumsView
      return ArtistAlbumsView(key: ValueKey(artist.id), artist: artist);
    }

    if (_errorMessage != null) {
      return RetryMessage(message: _errorMessage!, onRetry: _loadArtists);
    }

    return _buildArtistList();
  }

  Widget _buildArtistList() {
    // On a refresh, the RefreshIndicator shows the progress
    if (_isLoadingArtists && _artists.isEmpty) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('Loading artists...'),
          ],
        ),
      );
    }

    if (_artists.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.person_outline,
              size: 64,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            const Text('No artists found'),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: () => _loadArtists(refresh: true),
              icon: const Icon(Icons.refresh),
              label: const Text('Refresh'),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadArtists(refresh: true),
      child: ListScrollbar(
        builder: (context, controller) => ListView.builder(
          controller: controller,
          // A list that fits the screen can be pulled as well
          physics: const AlwaysScrollableScrollPhysics(),
          itemCount: _artists.length,
          itemBuilder: (context, index) {
            final artist = _artists[index];
            return _buildArtistTile(artist);
          },
        ),
      ),
    );
  }

  Widget _buildArtistTile(Artist artist) {
    return ListTile(
      leading: _buildArtistAvatar(artist),
      title: Text(artist.name),
      subtitle: artist.albumCount != null
          ? Text(formatCount(artist.albumCount!, 'album'))
          : null,
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _showArtist(artist),
    );
  }

  Widget _buildArtistAvatar(Artist artist) {
    final appState = context.read<AppState>();
    final api = appState.api;

    if (artist.coverArt != null && api != null) {
      return CircleAvatar(
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
        backgroundImage: ImageCacheManager.coverArtProvider(
          api,
          artist.coverArt!,
        ),
      );
    }

    return CircleAvatar(
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Text(
        // The first character as it's read, not half of an emoji
        artist.name.isNotEmpty
            ? artist.name.characters.first.toUpperCase()
            : '?',
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}
