import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/app_state.dart';
import '../services/network_errors.dart';
import '../services/subsonic_api.dart';
import 'album_tile.dart';
import 'refresh_error.dart';
import 'retry_message.dart';

/// The albums of [artist] in a grid, loaded when shown; tapping one plays
/// it. A response arriving after the view is gone is dropped, so give it a
/// key per artist where it can be switched to another artist.
class ArtistAlbumsView extends StatefulWidget {
  final Artist artist;

  const ArtistAlbumsView({super.key, required this.artist});

  @override
  State<ArtistAlbumsView> createState() => _ArtistAlbumsViewState();
}

class _ArtistAlbumsViewState extends State<ArtistAlbumsView> {
  List<Album> _albums = [];
  bool _isLoading = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  /// Loads the albums; with [refresh] from the server, even if the cached
  /// list hasn't expired yet. The albums shown stay until the new ones are
  /// there, or if they can't be loaded.
  Future<void> _load({bool refresh = false}) async {
    final api = context.read<AppState>().api;
    if (api == null) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final id = widget.artist.id;
      final result = refresh
          ? await api.getArtistAlbums(id, forceRefresh: true)
          : await api.getArtistAlbums(id);
      if (!mounted) return;
      setState(() {
        _albums = result.data;
        _isLoading = false;
      });
      final error = result.fetchError;
      if (refresh && error != null) showRefreshError(context, error);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        if (_albums.isEmpty) {
          _errorMessage = NetworkErrorHelper.getErrorMessage(
            e,
            context: 'Failed to load albums for ${widget.artist.name}',
          );
        }
      });
      if (_albums.isNotEmpty) showRefreshError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mutedColor = Theme.of(context).colorScheme.onSurfaceVariant;

    if (_errorMessage != null) {
      return RetryMessage(message: _errorMessage!, onRetry: _load);
    }

    // On a refresh, the RefreshIndicator shows the progress
    if (_isLoading && _albums.isEmpty) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('Loading albums...'),
          ],
        ),
      );
    }

    if (_albums.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.album_outlined, size: 64, color: mutedColor),
            const SizedBox(height: 16),
            const Text('No albums found for this artist'),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: () => _load(refresh: true),
              icon: const Icon(Icons.refresh),
              label: const Text('Refresh'),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _load(refresh: true),
      child: GridView.builder(
        padding: const EdgeInsets.all(16),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          childAspectRatio: 0.8,
          crossAxisSpacing: 16,
          mainAxisSpacing: 16,
        ),
        itemCount: _albums.length,
        itemBuilder: (context, index) =>
            AlbumGridTile(album: _albums[index], showArtist: false),
      ),
    );
  }
}
