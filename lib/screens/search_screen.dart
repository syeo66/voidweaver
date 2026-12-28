import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/app_state.dart';
import '../services/image_cache_manager.dart';
import '../services/subsonic_api.dart';
import 'artist_detail_screen.dart';
import '../widgets/album_tile.dart';
import '../widgets/retry_message.dart';
import '../services/network_errors.dart';
import '../utils/format.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen>
    with SingleTickerProviderStateMixin {
  final TextEditingController _searchController = TextEditingController();
  SearchResult? _searchResult;
  // What _searchResult was searched for, and how many results per type it
  // may have, see _showMore()
  String _query = '';
  int _limit = SubsonicApi.defaultSearchLimit;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  String _errorMessage = '';
  late TabController _tabController;
  // Runs the search once typing pauses, see _onQueryChanged()
  Timer? _debounce;
  // Incremented for every search; a response to an older one is dropped
  int _searchGeneration = 0;
  // The result (an Album or a Song) whose playback is starting. A tap on any
  // result meanwhile is ignored, see _startPlaying().
  Object? _starting;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _tabController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String query) {
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 500),
      () => _performSearch(query),
    );
  }

  Future<void> _performSearch(String query) async {
    _debounce?.cancel();
    final generation = ++_searchGeneration;
    // One still running is dropped, like an older search
    _isLoadingMore = false;
    if (query.trim().isEmpty) {
      setState(() {
        _searchResult = null;
        _errorMessage = '';
        // A search still running is dropped, see _searchGeneration
        _isLoading = false;
      });
      return;
    }

    final api = context.read<AppState>().api;
    if (api == null) {
      // Logged out: there's nothing to search, and nothing that would end a
      // load
      setState(() => _isLoading = false);
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = '';
    });

    try {
      final result = await api.search(query.trim());
      if (mounted && generation == _searchGeneration) {
        setState(() {
          _searchResult = result;
          _query = query.trim();
          _limit = SubsonicApi.defaultSearchLimit;
          _isLoading = false;
          _showResults(result);
        });
      }
    } catch (e) {
      if (mounted && generation == _searchGeneration) {
        setState(() {
          _isLoading = false;
          _errorMessage = NetworkErrorHelper.getErrorMessage(
            e,
            context: 'Search failed',
          );
        });
      }
    }
  }

  /// Goes to the first tab with results, if the one shown has none
  void _showResults(SearchResult result) {
    final tabs = [result.artists, result.albums, result.songs];
    if (tabs[_tabController.index].isNotEmpty) return;
    final first = tabs.indexWhere((results) => results.isNotEmpty);
    if (first >= 0) _tabController.index = first;
  }

  static const _maxLimit = 500;

  /// Whether the server may have more than these [results] of one type
  bool _mayHaveMore(List<Object> results) => results.length >= _limit;

  String _tabLabel(String type, List<Object> results) =>
      '$type (${results.length}${_mayHaveMore(results) ? '+' : ''})';

  /// Searches for the same again with a higher limit. The results so far
  /// stay until the answer is there, so the list keeps its place.
  Future<void> _showMore() async {
    final api = context.read<AppState>().api;
    if (api == null || _isLoadingMore) return;
    final generation = _searchGeneration;
    final limit = math.min(_limit * 5, _maxLimit);
    setState(() => _isLoadingMore = true);
    try {
      final result = await api.search(_query, limit: limit);
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _searchResult = result;
        _limit = limit;
        _isLoadingMore = false;
      });
    } catch (e) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() => _isLoadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            NetworkErrorHelper.getErrorMessage(e, context: 'Search failed'),
          ),
        ),
      );
    }
  }

  /// An [icon] and [text] instead of results. Scrolls: the keyboard leaves
  /// little room for it in landscape.
  Widget _buildMessage(IconData icon, String text) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 64, color: color),
            const SizedBox(height: 16),
            Text(
              text,
              style: TextStyle(fontSize: 16, color: color),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  /// The [results] of one type, and a button for more if there may be some
  Widget _buildResults<T extends Object>(
    List<T> results,
    Widget Function(T result) buildItem,
  ) {
    final showMore = _mayHaveMore(results) && _limit < _maxLimit;
    return ListView.builder(
      itemCount: results.length + (showMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index < results.length) return buildItem(results[index]);
        return Padding(
          padding: const EdgeInsets.all(8),
          child: Center(
            child: _isLoadingMore
                ? const SizedBox(
                    height: 48,
                    child: Center(child: _startingIndicator),
                  )
                : TextButton(
                    onPressed: _showMore,
                    child: const Text('Show more'),
                  ),
          ),
        );
      },
    );
  }

  /// Plays a tapped [result], showing a spinner on it, and returns to the
  /// home screen once [play] says it started, unless the user has left the
  /// search meanwhile (Back, or a screen opened over it). A tap on any result
  /// while one is starting is ignored.
  Future<void> _startPlaying(
    Object result,
    Future<bool> Function() play,
  ) async {
    if (_starting != null) return;
    setState(() => _starting = result);
    try {
      // Still mounted while it closes after Back: pop() would then close
      // the home screen
      if (await play() && mounted && ModalRoute.of(context)!.isCurrent) {
        Navigator.of(context).pop(); // Return to home screen
      }
    } finally {
      if (mounted) setState(() => _starting = null);
    }
  }

  /// Plays [song], showing a snack bar if that fails. Returns whether it
  /// started.
  Future<bool> _playSongWithFeedback(Song song) async {
    final player = context.read<AppState>().audioPlayerService;
    final messenger = ScaffoldMessenger.of(context);
    final errorColor = Theme.of(context).colorScheme.error;
    try {
      await player?.playSong(song);
      return true;
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            NetworkErrorHelper.getErrorMessage(
              e,
              context: 'Failed to play song',
            ),
          ),
          backgroundColor: errorColor,
        ),
      );
      return false;
    }
  }

  static const _startingIndicator = SizedBox(
    width: 20,
    height: 20,
    child: CircularProgressIndicator(strokeWidth: 2),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Search'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(110.0),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16.0),
                // Rebuilt with the text, for the clear button
                child: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _searchController,
                  builder: (context, query, _) => TextField(
                    controller: _searchController,
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: 'Search artists, albums, songs...',
                      prefixIcon: _isLoading
                          ? const Padding(
                              padding: EdgeInsets.all(14.0),
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          : const Icon(Icons.search),
                      suffixIcon: query.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear),
                              tooltip: 'Clear search',
                              onPressed: () {
                                _searchController.clear();
                                unawaited(_performSearch(''));
                              },
                            )
                          : null,
                      border: const OutlineInputBorder(),
                      filled: true,
                      fillColor: Theme.of(context).colorScheme.surface,
                    ),
                    onChanged: _onQueryChanged,
                    onSubmitted: _performSearch,
                  ),
                ),
              ),
              if (_searchResult != null && _searchResult!.isNotEmpty)
                TabBar(
                  controller: _tabController,
                  tabs: [
                    Tab(text: _tabLabel('Artists', _searchResult!.artists)),
                    Tab(text: _tabLabel('Albums', _searchResult!.albums)),
                    Tab(text: _tabLabel('Songs', _searchResult!.songs)),
                  ],
                ),
            ],
          ),
        ),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_errorMessage.isNotEmpty) {
      return RetryMessage(
        message: _errorMessage,
        onRetry: () => _performSearch(_searchController.text),
      );
    }

    if (_searchResult == null) {
      return _buildMessage(
        Icons.search,
        'Enter a search term to find artists, albums, and songs',
      );
    }

    if (_searchResult!.isEmpty) {
      return _buildMessage(Icons.search_off, 'No results found');
    }

    return TabBarView(
      controller: _tabController,
      children: [_buildArtistsList(), _buildAlbumsList(), _buildSongsList()],
    );
  }

  Widget _buildArtistsList() {
    if (_searchResult!.artists.isEmpty) {
      return _buildMessage(Icons.person_search, 'No artists found');
    }

    return _buildResults(_searchResult!.artists, _buildArtistItem);
  }

  Widget _buildAlbumsList() {
    if (_searchResult!.albums.isEmpty) {
      return _buildMessage(Icons.album, 'No albums found');
    }

    return _buildResults(_searchResult!.albums, _buildAlbumItem);
  }

  Widget _buildSongsList() {
    if (_searchResult!.songs.isEmpty) {
      return _buildMessage(Icons.music_note, 'No songs found');
    }

    return _buildResults(_searchResult!.songs, _buildSongItem);
  }

  Widget _buildArtistItem(Artist artist) {
    return ListTile(
      leading: CircleAvatar(
        backgroundImage: artist.coverArt != null
            ? ImageCacheManager.coverArtProvider(
                context.read<AppState>().api!,
                artist.coverArt!,
              )
            : null,
        child: artist.coverArt == null ? const Icon(Icons.person) : null,
      ),
      title: Text(artist.name),
      subtitle: artist.albumCount != null
          ? Text(formatCount(artist.albumCount!, 'album'))
          : null,
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (context) => ArtistDetailScreen(artist: artist),
          ),
        );
      },
    );
  }

  Widget _buildAlbumItem(Album album) {
    return ListTile(
      leading: album.coverArt != null
          ? ImageCacheManager.buildCoverArt(
              api: context.read<AppState>().api!,
              coverArtId: album.coverArt!,
              width: 50,
              height: 50,
              fit: BoxFit.cover,
              placeholder: (context, url) => const Icon(Icons.album),
              errorWidget: (context, url, error) => const Icon(Icons.album),
            )
          : const Icon(Icons.album),
      title: Text(album.name),
      subtitle: Text(album.artist),
      trailing: identical(_starting, album) ? _startingIndicator : null,
      // Search results have no songs: playAlbum() fetches them
      onTap: () =>
          _startPlaying(album, () => playAlbumWithFeedback(context, album)),
    );
  }

  Widget _buildSongItem(Song song) {
    return ListTile(
      leading: song.coverArt != null
          ? ImageCacheManager.buildCoverArt(
              api: context.read<AppState>().api!,
              coverArtId: song.coverArt!,
              width: 50,
              height: 50,
              fit: BoxFit.cover,
              placeholder: (context, url) => const Icon(Icons.music_note),
              errorWidget: (context, url, error) =>
                  const Icon(Icons.music_note),
            )
          : const Icon(Icons.music_note),
      title: Text(song.title),
      subtitle: Text('${song.artist} • ${song.album}'),
      trailing: identical(_starting, song)
          ? _startingIndicator
          : song.duration != null
          ? Text(formatClock(Duration(seconds: song.duration!)))
          : null,
      onTap: () => _startPlaying(song, () => _playSongWithFeedback(song)),
    );
  }
}
