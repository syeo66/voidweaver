import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    show CacheManager;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:xml/xml.dart';
import 'package:logging/logging.dart';

import '../models/album_list_type.dart';
import '../models/subsonic_models.dart';
import '../utils/sort_key.dart';
import 'api_cache.dart';
import 'cover_art_cache.dart';
import 'network_config.dart';
import 'network_errors.dart';
import 'network_retry.dart';
import 'replaygain_reader.dart';

export '../models/subsonic_models.dart';
export 'api_cache.dart' show CacheResult;

final _log = Logger('subsonic_api');

/// An error the server reported in a `status="failed"` response. Subsonic
/// servers answer with HTTP 200 even then (wrong password, unknown id).
class SubsonicException implements Exception {
  /// Subsonic error code, e.g. 40 for a wrong username or password
  final int? code;
  final String message;

  const SubsonicException(this.code, this.message);

  /// Whether the request was refused because of the credentials (wrong
  /// password, unsupported or conflicting auth), not because of the request
  /// itself.
  bool get isAuthError => code != null && code! >= 40 && code! <= 44;

  /// Whether the server gave no specific reason (code 0, or no code): it
  /// may be the server's trouble of the moment, so the same request can
  /// work later, unlike one refused for itself (code 70, unknown id).
  bool get isGenericError => code == null || code == 0;

  @override
  String toString() => message;
}

/// What [SubsonicApi.reportPlayback] says a song is doing. OpenSubsonic also
/// has `starting` and `stopped`, which the app doesn't send: plays are
/// counted by scrobbling, and a server drops a paused song by itself.
enum PlaybackReportState { playing, paused }

class SubsonicApi implements CoverArtLogin {
  final String serverUrl;
  final String username;
  String _password;
  final String clientName = 'voidweaver';

  /// The app's version, e.g. `1.3.0`, so server logs can tell builds apart.
  /// Null if it isn't known.
  final String? appVersion;
  final String version = '1.16.1';
  // Scoped to the server and user, so another login never sees this one's
  // data; closed in dispose()
  late final ApiCache _cache = ApiCache(
    namespace: '$serverUrl|$username',
    clock: _clock,
  );
  // When cached responses expire is measured against this
  final DateTime Function() _clock;
  // Created on first use, see coverArtCache
  CacheManager? _coverArtCache;
  late HttpClient _innerClient;
  late http.Client _httpClient;
  late NetworkRetryService _retryService;
  NetworkConfig _networkConfig;
  bool _disposed = false;

  /// Whether the server refused the credentials (e.g. the password was
  /// changed on the server). Set by every request the server answers: an
  /// answer other than an auth error clears it. Requests that don't reach
  /// the server leave it as it is.
  final ValueNotifier<bool> credentialsRejected = ValueNotifier(false);

  /// The value of [credentialsRejected]. Requests made on their own
  /// (scrobble retries, background sync, downloads ahead) aren't sent while
  /// it's set: each would fail the same way, and a steady stream of failed
  /// logins can get the device banned (e.g. by fail2ban in front of the
  /// server), which would then refuse the new password too. Requests the
  /// user starts still go out, so a password changed back on the server
  /// clears it.
  @override
  bool get hasRejectedCredentials => credentialsRejected.value;

  SubsonicApi({
    required this.serverUrl,
    required this.username,
    required this._password,
    NetworkConfig? networkConfig,
    this.appVersion,
    this._clock = DateTime.now,
    @visibleForTesting this._coverArtCache,
  }) : _networkConfig = networkConfig ?? NetworkConfig.defaultConfig {
    // Enforce HTTPS for security
    final uri = Uri.tryParse(serverUrl);
    if (uri == null || uri.scheme.toLowerCase() != 'https') {
      throw ArgumentError('Server URL must use HTTPS protocol for security');
    }

    _initializeHttpClient();
  }

  void _initializeHttpClient() {
    _innerClient = HttpClient()
      ..connectionTimeout = _networkConfig.connectionTimeout
      ..maxConnectionsPerHost = 8
      // Also for the requests that don't go through _fetchBody (ReplayGain
      // reads)
      ..userAgent = userAgent;
    _httpClient = IOClient(_innerClient);

    _retryService = NetworkRetryService(
      config: _networkConfig,
      httpClient: _httpClient,
    );
  }

  String get password => _password;

  /// The `User-Agent` of the requests: `voidweaver/1.3.0`, or `voidweaver`
  /// without a known version. The player's streams and downloads, the media
  /// session's artwork and the cover art send it too.
  @override
  String get userAgent =>
      appVersion == null ? clientName : '$clientName/$appVersion';

  @override
  Duration get coverArtTimeout =>
      _networkConfig.getTimeoutForRequestType(NetworkRequestType.general);

  /// Uses [password] for every request from now on, for a password changed
  /// on the server. The caller has checked it (see [ping]), so
  /// [credentialsRejected] is cleared. URLs made before (see [getStreamUrl])
  /// still carry the old one.
  void usePassword(String password) {
    _password = password;
    _setCredentialsRejected(false);
  }

  String _generateSalt() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (i) => random.nextInt(256));
    return base64Encode(bytes);
  }

  String _generateToken(String salt) {
    final combined = password + salt;
    final bytes = utf8.encode(combined);
    final digest = md5.convert(bytes);
    return digest.toString();
  }

  Map<String, String> _getAuthParams() {
    final salt = _generateSalt();
    final token = _generateToken(salt);

    return {
      'u': username,
      't': token,
      's': salt,
      'v': version,
      'c': clientName,
      'f': 'xml',
    };
  }

  /// Without [retry], a failed request isn't sent again, see
  /// [scrobbleSubmission].
  Future<XmlDocument> _makeRequest(
    String endpoint, {
    Map<String, String>? params,
    NetworkRequestType requestType = NetworkRequestType.metadata,
    bool retry = true,
  }) async {
    return _watchCredentials(
      () async => _parseBody(
        await _fetchBody(endpoint, params, requestType, retry: retry),
      ),
    );
  }

  /// Runs [request], updating [credentialsRejected] from its outcome
  Future<T> _watchCredentials<T>(Future<T> Function() request) async {
    try {
      final result = await request();
      _setCredentialsRejected(false);
      return result;
    } on SubsonicException catch (e) {
      // The server checks the credentials first: any other error means it
      // accepted them
      _setCredentialsRejected(e.isAuthError);
      rethrow;
    }
  }

  void _setCredentialsRejected(bool rejected) {
    if (_disposed || credentialsRejected.value == rejected) return;
    if (rejected) _log.warning('The server rejected the credentials');
    credentialsRejected.value = rejected;
  }

  /// Like [_makeRequest], but decodes and parses the response with [parse]
  /// on a background isolate. For responses that can be large (the whole
  /// library), which would otherwise stall the UI. [parse] must be a static
  /// or top-level function.
  Future<T> _makeLargeRequest<T>(
    String endpoint,
    Map<String, String>? extraParams,
    NetworkRequestType requestType,
    T Function(XmlDocument doc) parse,
  ) async {
    return _watchCredentials(
      () async => parseInBackground(
        await _fetchBody(endpoint, extraParams, requestType),
        parse,
      ),
    );
  }

  /// Parses [body] with [parse] on a background isolate. Static, so the
  /// closure sent to the isolate can't capture an API (and its HTTP client).
  @visibleForTesting
  static Future<T> parseInBackground<T>(
    Uint8List body,
    T Function(XmlDocument doc) parse,
  ) => Isolate.run(() => parse(_parseBody(body)));

  static XmlDocument _parseBody(Uint8List body) =>
      parseResponse(utf8.decode(body, allowMalformed: true));

  /// The body of a successful response to [endpoint]
  Future<Uint8List> _fetchBody(
    String endpoint,
    Map<String, String>? extraParams,
    NetworkRequestType requestType, {
    bool retry = true,
  }) async {
    final params = _getAuthParams();
    if (extraParams != null) {
      params.addAll(extraParams);
    }

    final uri = Uri.parse('$serverUrl/rest/$endpoint')
        .replace(queryParameters: params);

    try {
      final response = await _retryService.getWithRetry(
        uri,
        headers: {'User-Agent': userAgent},
        requestType: requestType,
        contextDescription: 'Subsonic API: $endpoint',
        retry: retry,
      );
      return response.bodyBytes;
    } catch (e) {
      // The one log line per failed request (the retry service logs each
      // attempt); callers only log what they do about it. Rethrown as it is,
      // so callers can still tell it by its type. Its message can contain the
      // request URL, which the log redacts; the UI shows errors through
      // NetworkErrorHelper, never their message.
      _log.warning('Request failed: $uri', e);
      rethrow;
    }
  }

  /// Parses a response body, throwing [SubsonicException] if the server
  /// reported an error.
  @visibleForTesting
  static XmlDocument parseResponse(String body) {
    final doc = XmlDocument.parse(body);
    final root = doc.rootElement;
    if (root.getAttribute('status') == 'failed') {
      final error = root.getElement('error');
      throw SubsonicException(
        int.tryParse(error?.getAttribute('code') ?? ''),
        error?.getAttribute('message') ?? 'The server reported an error',
      );
    }
    return doc;
  }

  /// Checks that the server is reachable and accepts the credentials.
  Future<void> ping() async {
    await _makeRequest('ping', requestType: NetworkRequestType.connection);
  }

  static Object? _albumsToJson(List<Album> albums) =>
      albums.map((a) => a.toJson()).toList();

  @visibleForTesting
  static List<Album> albumsFromXml(XmlDocument doc) => [
    for (final element in doc.findAllElements('album')) Album.fromXml(element),
  ];

  static List<Album> _albumsFromJson(dynamic json) => (json as List<dynamic>)
      .map((a) => Album.fromJson(a as Map<String, dynamic>))
      .toList();

  /// Albums per getAlbumList2 request, the most the Subsonic API allows
  static const _albumPageSize = 500;

  /// Albums in the order of [type]. With [forceRefresh] they're fetched from
  /// the server even if the cached list hasn't expired yet. If the fetch
  /// fails, the cached list is returned, marked stale
  /// ([CacheResult.isStale]), so the caller can tell it isn't up to date.
  ///
  /// [AlbumListType.newest] is every album, fetched page by page. An expired
  /// list is only fetched again if the server scanned the library since, see
  /// [getLibraryVersion].
  ///
  /// [AlbumListType.recent] is only the first page: its order changes with
  /// every play, so it's fetched again whenever it expires, and nobody
  /// scrolls past the last 500 albums played.
  Future<CacheResult<List<Album>>> getAlbumList({
    AlbumListType type = AlbumListType.recent,
    bool forceRefresh = false,
  }) async {
    Future<List<Album>> fetchPage(int offset) => _makeLargeRequest(
      'getAlbumList2',
      {'type': type.name, 'size': '$_albumPageSize', 'offset': '$offset'},
      NetworkRequestType.metadata,
      albumsFromXml,
    );

    return await _cache.getOrFetchResult<List<Album>>(
      'getAlbumList2',
      {'type': type.name, 'size': '$_albumPageSize'},
      () => type == AlbumListType.newest
          ? fetchAllAlbumPages(fetchPage)
          : fetchPage(0),
      cacheDuration: const Duration(minutes: 3),
      usePersistentCache: true,
      forceRefresh: forceRefresh,
      toJson: _albumsToJson,
      fromJson: _albumsFromJson,
      version: type == AlbumListType.newest ? getLibraryVersion : null,
    );
  }

  /// Identifies the state of the library on the server; it changes whenever
  /// a scan finishes. Null if the server doesn't tell (only Navidrome and
  /// some others report the last scan) or is scanning right now.
  Future<String?> getLibraryVersion() async {
    final XmlDocument doc;
    try {
      doc = await _makeRequest('getScanStatus');
    } on SubsonicException catch (e) {
      // Not supported, or not allowed for this user
      _log.fine('getScanStatus failed', e);
      return null;
    }
    return libraryVersionFrom(doc);
  }

  @visibleForTesting
  static String? libraryVersionFrom(XmlDocument doc) {
    final status = doc.findAllElements('scanStatus').firstOrNull;
    final lastScan = status?.getAttribute('lastScan');
    if (status == null ||
        lastScan == null ||
        status.getAttribute('scanning') == 'true') {
      return null;
    }
    return '$lastScan/${status.getAttribute('count')}';
  }

  /// Requests pages of albums from [fetchPage] (given the offset) until one
  /// comes back short. Albums already seen are dropped: a server that ignores
  /// the offset returns the first page again, which ends the loop, and an
  /// album added between requests shifts the pages by one.
  @visibleForTesting
  static Future<List<Album>> fetchAllAlbumPages(
    Future<List<Album>> Function(int offset) fetchPage, {
    int pageSize = _albumPageSize,
  }) async {
    final albums = <Album>[];
    final seen = <String>{};
    while (true) {
      final page = await fetchPage(albums.length);
      final added = [
        for (final album in page)
          if (seen.add(album.id)) album,
      ];
      albums.addAll(added);
      if (page.length < pageSize || added.isEmpty) return albums;
    }
  }

  Future<Album> getAlbum(String id) async {
    return await _cache.getOrFetch<Album>(
      'getAlbum',
      {'id': id},
      () async {
        final doc = await _makeRequest('getAlbum', params: {'id': id});
        final albumElements = doc.findAllElements('album');
        if (albumElements.isEmpty) {
          _log.fine(() => 'getAlbum response for ID $id: ${doc.toXmlString()}');
          throw const UserFacingException('Album not found');
        }
        return Album.fromXml(albumElements.first);
      },
      cacheDuration: const Duration(minutes: 10),
      usePersistentCache: true,
      toJson: (album) => album.toJson(),
      fromJson: (json) => Album.fromJson(json as Map<String, dynamic>),
    );
  }

  /// A fresh pick of random songs on every call. Not cached: subsoxy weights
  /// each pick by the listening history, so a repeated call must reach it.
  Future<List<Song>> getRandomSongs([int count = 50]) async {
    final doc = await _makeRequest(
      'getRandomSongs',
      params: {'size': count.toString()},
    );
    return [
      for (final element in doc.findAllElements('song')) Song.fromXml(element),
    ];
  }

  String getStreamUrl(String id) {
    final params = _getAuthParams();
    params['id'] = id;

    final uri = Uri.parse('$serverUrl/rest/stream')
        .replace(queryParameters: params);
    return uri.toString();
  }

  /// URL of the original file of the song [id], never transcoded. Servers
  /// can refuse it (Navidrome with downloads disabled, or for a user without
  /// the permission), unlike [getStreamUrl].
  String getDownloadUrl(String id) {
    final params = _getAuthParams();
    params['id'] = id;

    final uri = Uri.parse('$serverUrl/rest/download')
        .replace(queryParameters: params);
    return uri.toString();
  }

  /// ReplayGain tags of the song [id], read from the start of its file, for
  /// songs the server sends no ReplayGain data for. Read from the original
  /// file ([getDownloadUrl]): a stream the server transcodes may have lost
  /// the tags. From the stream if the server refuses the download. No data
  /// after a few seconds, see [ReplayGainReader.readFromUrl].
  ///
  /// Never sent while [hasRejectedCredentials]: no data then
  /// ([ReplayGainData.unavailable], so it's read again later). A read the
  /// server refuses for the credentials sets [credentialsRejected] and
  /// doesn't try the stream, which would be refused the same way.
  Future<ReplayGainData> readReplayGain(String id) async {
    if (hasRejectedCredentials) return const ReplayGainData.unavailable();
    return ReplayGainReader.readFromUrl(
      getDownloadUrl(id),
      fallbackUrl: getStreamUrl(id),
      client: _httpClient,
      onRefusal: tryOtherUrlAfterRefusal,
    );
  }

  /// Whether a ReplayGain read refused with the Subsonic response [body]
  /// goes on with another URL: not if the credentials were refused. Yes for
  /// any other error (e.g. downloads disabled), and for a body that can't be
  /// parsed (JSON, a proxy's page).
  @visibleForTesting
  bool tryOtherUrlAfterRefusal(String body) => !checkRefusal(body);

  /// Whether [body], a document the server answered with instead of a file
  /// (ReplayGain tags, cover art), refuses the credentials. Sets
  /// [credentialsRejected] then, so nothing else is sent on its own. False
  /// for any other error, and for a body that can't be parsed (JSON, a
  /// proxy's page).
  @override
  bool checkRefusal(String body) {
    try {
      parseResponse(body);
    } on SubsonicException catch (e) {
      if (e.isAuthError) {
        _setCredentialsRejected(true);
        return true;
      }
    } on Exception catch (e) {
      _log.fine('Unreadable refusal', e);
    }
    return false;
  }

  /// URL of the cover art [id], scaled by the server to [size] pixels
  String getCoverArtUrl(String id, {int size = 300}) {
    final params = _getAuthParams();
    params['id'] = id;
    params['size'] = '$size';

    final uri = Uri.parse('$serverUrl/rest/getCoverArt')
        .replace(queryParameters: params);
    return uri.toString();
  }

  /// The disk cache of this login's cover art, which fetches nothing while
  /// the credentials are rejected (see [CoverArtFileService]). Created on
  /// first use. Never closed: successive logins open the same files, and
  /// closing one's connection asynchronously could cut the next one's off.
  CacheManager get coverArtCache =>
      _coverArtCache ??= createCoverArtCache(this);

  /// Image cache key (disk and memory) for the cover art [id] at [size]. Not
  /// the URL, whose token changes with every request, and not the id alone,
  /// because ids like `al-1` repeat across servers.
  String coverArtCacheKey(String id, {int size = 300}) =>
      '$serverUrl#$id@$size';

  /// Notifies the server that a song is now playing, since [startedAt]
  /// (sent as `time`, in milliseconds since the epoch, like a submission's).
  /// This updates the "now playing" status but doesn't affect play counts.
  /// subsoxy tells skips from it: a "now playing" followed by another song
  /// within twice its length, measured with the `time` of both when they
  /// have one, so one delivered late still counts as when it happened.
  /// Navidrome ignores `time` here. Throws on failure; use [ScrobbleQueue]
  /// rather than calling this directly.
  ///
  /// Sent once, without the retries of other requests: the queue retries it
  /// itself, like a submission, so retries here would only send it twice.
  Future<void> scrobbleNowPlaying(String songId, {DateTime? startedAt}) async {
    final params = {'id': songId, 'submission': 'false'};
    if (startedAt != null) {
      params['time'] = startedAt.millisecondsSinceEpoch.toString();
    }

    await _makeRequest('scrobble', params: params, retry: false);
    _log.fine('Now playing notification sent for song: $songId');
  }

  /// Submits a scrobble for a played song.
  /// This updates play counts and last played timestamp.
  /// Throws on failure, so [ScrobbleQueue] can keep the request and retry.
  ///
  /// Sent once, without the retries of other requests: after a timeout the
  /// server may have counted the play already, and Navidrome counts every
  /// submission it receives (subsoxy drops a repeat within half the song's
  /// length, but passes it on). The queue's own retry is the only one, so a
  /// lost answer costs one extra submission at most.
  Future<void> scrobbleSubmission(String songId, {DateTime? playedAt}) async {
    final params = {'id': songId, 'submission': 'true'};

    // Add timestamp if provided (milliseconds since epoch)
    if (playedAt != null) {
      params['time'] = playedAt.millisecondsSinceEpoch.toString();
    }

    await _makeRequest('scrobble', params: params, retry: false);
    _log.info('Scrobble submission sent for song: $songId');
  }

  bool? _playbackReportSupported;

  /// Whether the server has OpenSubsonic's `playbackReport` extension, i.e.
  /// [reportPlayback]. Asked once per login and remembered; a server that
  /// doesn't know `getOpenSubsonicExtensions` (code 70 and the like) is
  /// remembered as without it. Throws when the server can't be asked (no
  /// connection, rejected credentials, a generic server error), which isn't
  /// remembered.
  Future<bool> supportsPlaybackReport() async {
    final known = _playbackReportSupported;
    if (known != null) return known;
    final bool supported;
    try {
      final doc = await _makeRequest('getOpenSubsonicExtensions', retry: false);
      supported = hasExtension(doc, 'playbackReport');
    } on SubsonicException catch (e) {
      if (e.isAuthError || e.isGenericError) rethrow;
      _playbackReportSupported = false;
      return false;
    }
    _playbackReportSupported = supported;
    _log.info('Server supports playbackReport: $supported');
    return supported;
  }

  /// Whether the `getOpenSubsonicExtensions` response [doc] lists the
  /// extension [name]. The name is read as an attribute or as a child element,
  /// since the spec only shows the JSON form.
  @visibleForTesting
  static bool hasExtension(XmlDocument doc, String name) => doc
      .findAllElements('openSubsonicExtensions')
      .any(
        (e) =>
            e.getAttribute('name') == name ||
            e.getElement('name')?.innerText.trim() == name,
      );

  /// Tells the server that [songId] is [state] at [position]: the pause
  /// signal the classic `scrobble` doesn't have. Needs
  /// [supportsPlaybackReport]. `ignoreScrobble` keeps it a status update:
  /// plays are still counted by [scrobbleSubmission] only, or Navidrome
  /// would count both. Throws on failure; use [ScrobbleQueue] rather than
  /// calling this directly.
  Future<void> reportPlayback(
    String songId, {
    required PlaybackReportState state,
    required Duration position,
  }) async {
    await _makeRequest(
      'reportPlayback',
      params: {
        'mediaId': songId,
        'mediaType': 'song',
        'positionMs': position.inMilliseconds.toString(),
        'state': state.name,
        'ignoreScrobble': 'true',
      },
      retry: false,
    );
    _log.fine('Playback report sent for song $songId: ${state.name}');
  }

  /// Results per type of a [search] that doesn't ask for more
  static const defaultSearchLimit = 20;

  /// Searches for artists, albums, and songs.
  /// Returns a SearchResult containing separate lists for each type, each
  /// with at most [limit] entries: the server doesn't tell whether it has
  /// more.
  Future<SearchResult> search(
    String query, {
    int limit = defaultSearchLimit,
  }) async {
    final params = {
      'query': query,
      'artistCount': '$limit',
      'albumCount': '$limit',
      'songCount': '$limit',
    };
    return await _cache.getOrFetch<SearchResult>(
      'search3',
      params,
      () async =>
          SearchResult.fromXml(await _makeRequest('search3', params: params)),
      // Only in memory: every query would add an entry that's never read
      // again
      cacheDuration: const Duration(minutes: 5),
    );
  }

  /// Gets all artists from the server.
  /// Returns a list of Artist objects ordered alphabetically. With
  /// [forceRefresh] and for a failed fetch, see [getAlbumList].
  Future<CacheResult<List<Artist>>> getArtists({
    bool forceRefresh = false,
  }) async {
    return await _cache.getOrFetchResult<List<Artist>>(
      'getArtists',
      // Not the key of the cached lists sorted by plain name (articles and
      // accents included), which would otherwise stay until the next scan
      const {'order': 'sortKey'},
      () => _makeLargeRequest(
        'getArtists',
        null,
        NetworkRequestType.metadata,
        sortedArtistsFromXml,
      ),
      cacheDuration: const Duration(minutes: 15),
      usePersistentCache: true,
      forceRefresh: forceRefresh,
      toJson: (artists) => artists.map((a) => a.toJson()).toList(),
      fromJson: (json) => (json as List<dynamic>)
          .map((a) => Artist.fromJson(a as Map<String, dynamic>))
          .toList(),
      // The whole library's artists, which only a scan changes
      version: getLibraryVersion,
    );
  }

  /// The artists of a `getArtists` response, sorted by name the way the
  /// server's index is: ignoring the articles it names (`ignoredArticles`,
  /// so "The Beatles" sorts under B), case and accents. One list rather than
  /// the server's index groups, whose order differs between servers.
  @visibleForTesting
  static List<Artist> sortedArtistsFromXml(XmlDocument doc) {
    final articles = parseIgnoredArticles(
      doc
          .findAllElements('artists')
          .firstOrNull
          ?.getAttribute('ignoredArticles'),
    );
    final keyed = [
      for (final element in doc.findAllElements('artist'))
        Artist.fromXml(element),
    ].map((artist) => (artist, artistSortKey(artist.name, articles))).toList();
    keyed.sort((a, b) {
      final byKey = a.$2.compareTo(b.$2);
      return byKey != 0 ? byKey : a.$1.name.compareTo(b.$1.name);
    });
    return [for (final (artist, _) in keyed) artist];
  }

  /// Gets all albums for a specific artist.
  /// Returns a list of Album objects for the given artist ID. With
  /// [forceRefresh] and for a failed fetch, see [getAlbumList].
  Future<CacheResult<List<Album>>> getArtistAlbums(
    String artistId, {
    bool forceRefresh = false,
  }) async {
    return await _cache.getOrFetchResult<List<Album>>(
      'getArtist',
      {'id': artistId},
      () async => albumsFromXml(
        await _makeRequest('getArtist', params: {'id': artistId}),
      ),
      forceRefresh: forceRefresh,
      cacheDuration: const Duration(minutes: 10),
      usePersistentCache: true,
      toJson: _albumsToJson,
      fromJson: _albumsFromJson,
    );
  }

  /// Clear all cached data
  Future<void> clearCache() async {
    await _cache.clearAll();
  }

  /// Timeouts and retry settings of the requests
  NetworkConfig get networkConfig => _networkConfig;

  /// Applies new timeouts and retry settings to the requests from now on.
  /// The connection timeout belongs to the HTTP client, so it's replaced;
  /// closing the old one lets requests that are already running finish.
  set networkConfig(NetworkConfig config) {
    if (config == _networkConfig) return;
    final oldClient = _innerClient;
    final oldRetryService = _retryService;
    _networkConfig = config;
    _initializeHttpClient();
    oldRetryService.dispose();
    // Not IOClient.close(), which aborts the running requests
    oldClient.close();
  }

  /// Dispose the HTTP client and clean up resources. Requests still running
  /// fail or finish without caching their results; [clearCache] still works.
  void dispose() {
    _disposed = true;
    credentialsRejected.dispose();
    _cache.close();
    _retryService.dispose();
    _httpClient.close();
  }
}
