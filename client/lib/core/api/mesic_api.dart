// Typed client for the Mesic `/api/v1` JSON API (port of crates/api-client): bearer tokens
// with one automatic refresh-and-retry on 401, shared by concurrent requests.
import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/json.dart';
import '../models/models.dart';
import 'api_error.dart';
import 'server_url.dart';

typedef TokensChanged = void Function(TokenPair tokens);

/// Request option: send without the bearer token (login, refresh, public endpoints).
const _noAuth = 'mesic.noAuth';
const _retried = 'mesic.retried';

class MesicApi {
  /// [server] is the server root (see `parseServerUrl`), e.g. `http://192.168.1.5:8080/`.
  MesicApi({
    required Uri server,
    this._tokens,
    this.onTokens,
    this.onSessionExpired,
    HttpClientAdapter? adapter,
    Duration connectTimeout = const Duration(seconds: 10),
    Duration receiveTimeout = const Duration(seconds: 30),
  }) : server = server.path.endsWith('/') ? server : server.replace(path: '${server.path}/') {
    final options = BaseOptions(
      baseUrl: this.server.resolve('api/v1/').toString(),
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      responseType: ResponseType.json,
      headers: {'accept': 'application/json'},
    );
    _dio = Dio(options);
    _plain = Dio(options);
    if (adapter != null) {
      _dio.httpClientAdapter = adapter;
      _plain.httpClientAdapter = adapter;
    }
    _dio.interceptors.add(_AuthInterceptor(this));
  }

  final Uri server;

  /// Called after login and every refresh, so the app can persist the new pair.
  final TokensChanged? onTokens;

  /// Called once when a refresh fails with 401 (the session is over).
  final void Function()? onSessionExpired;

  late final Dio _dio;
  late final Dio _plain;
  TokenPair? _tokens;
  Future<TokenPair>? _refreshing;

  TokenPair? get tokens => _tokens;
  bool get hasSession => _tokens != null;

  /// The underlying dio (auth interceptor included) for calls not covered below.
  Dio get dio => _dio;

  // ---------- URLs ----------

  /// `<server>/api/v1/<path>`
  Uri apiUrl(String path) => server.resolve('api/v1/').resolve(path.replaceFirst(RegExp('^/+'), ''));

  /// Resolves an absolute or server-relative URL (e.g. from [StreamUrl]).
  Uri resolve(String url) {
    final u = Uri.parse(url);
    return u.hasScheme ? u : server.resolve(url.replaceFirst(RegExp('^/+'), ''));
  }

  /// Cover art (public: ids are unguessable content hashes). [size] is rounded up by the
  /// server to 64/128/256/512; null for the original.
  Uri coverUrl(String coverId, {int? size}) =>
      apiUrl('covers/${Uri.encodeComponent(coverId)}${size == null ? '' : '?size=$size'}');

  /// `ws(s)://<server>/api/v1/ws?token=<access>`
  Uri wsUrl() {
    final t = _tokens ?? (throw const NoSessionException());
    final u = apiUrl('ws');
    return u.replace(scheme: u.scheme == 'https' ? 'wss' : 'ws', queryParameters: {'token': t.accessToken});
  }

  // ---------- plumbing ----------

  /// `method <api>/<path>` returning the decoded JSON body. Prefer the typed methods; this is
  /// the escape hatch for endpoints without one.
  Future<T> request<T>(
    String method,
    String path, {
    Object? body,
    Map<String, Object?>? query,
    T Function(Object? json)? parse,
    bool auth = true,
    CancelToken? cancelToken,
  }) => _request(
    method,
    path,
    (res) => parse != null ? parse(res.data) : res.data as T,
    body: body,
    query: query,
    auth: auth,
    cancelToken: cancelToken,
  );

  Future<T> _request<T>(
    String method,
    String path,
    T Function(Response<Object?> res) read, {
    Object? body,
    Map<String, Object?>? query,
    bool auth = true,
    CancelToken? cancelToken,
  }) async {
    try {
      final res = await _dio.request<Object?>(
        path.replaceFirst(RegExp('^/+'), ''),
        cancelToken: cancelToken,
        data: body,
        queryParameters: query == null
            ? null
            : {
                for (final e in query.entries)
                  if (e.value != null) e.key: e.value,
              },
        options: Options(method: method, extra: {if (!auth) _noAuth: true}),
      );
      _reach.add(true);
      return read(res);
    } catch (e) {
      final err = ApiException.from(e);
      if (err is NetworkException && !err.certificate) _reach.add(false);
      throw err;
    }
  }

  /// Every answer from a server (true) and every failure to reach one (false), app-wide:
  /// the offline engine (core/offline) flips to offline mode and back from this at once.
  static Stream<bool> get reachability => _reach.stream;
  static final StreamController<bool> _reach = StreamController<bool>.broadcast();

  Future<T> _get<T>(
    String path,
    T Function(Object? json) parse, {
    Map<String, Object?>? query,
    bool auth = true,
    CancelToken? cancelToken,
  }) => request<T>('GET', path, query: query, parse: parse, auth: auth, cancelToken: cancelToken);

  Future<void> _send(String method, String path, {Object? body, Map<String, Object?>? query}) =>
      request<void>(method, path, body: body, query: query, parse: (_) {});

  static T Function(Object?) _obj<T>(T Function(Json) f) => (o) {
    if (o is! Map) throw const InvalidResponseException('Unexpected answer from the server.');
    return f(o.cast<String, dynamic>());
  };

  static List<T> Function(Object?) _list<T>(T Function(Json) f) => (o) {
    if (o is! List) throw const InvalidResponseException('Unexpected answer from the server.');
    return asList(o, f);
  };

  String _ids(Iterable<int> ids) => ids.join(',');

  // ---------- auth ----------

  /// Public: server version.
  Future<VersionInfo> version() => _get('version', _obj(VersionInfo.fromJson), auth: false);

  /// How the onboarding screen checks an address is a Mesic server: its version, and the root
  /// to use from now on, which is another one when the server redirected (see [redirectedServer]).
  Future<(Uri, VersionInfo)> probe() => _request(
    'GET',
    'version',
    (res) =>
        (redirectedServer(server, [for (final r in res.redirects) r.location]), _obj(VersionInfo.fromJson)(res.data)),
    auth: false,
  );

  Future<TokenPair> login(String username, String password, {String? deviceName}) async {
    final TokenPair t;
    try {
      final res = await _plain.post<Object?>(
        'auth/login',
        data: {'username': username, 'password': password, 'device_name': deviceName},
      );
      t = _obj(TokenPair.fromJson)(res.data);
    } on DioException catch (e) {
      final err = ApiException.from(e);
      if (err is UnauthorizedException) {
        throw const WrongCredentialsException();
      }
      throw err;
    }
    _setTokens(t);
    return t;
  }

  /// Exchanges the refresh token for a new pair. Concurrent callers share one request.
  Future<TokenPair> refresh() {
    final current = _tokens;
    if (current == null) return Future.error(const NoSessionException());
    return _refreshing ??= () async {
      try {
        final res = await _plain.post<Object?>('auth/refresh', data: {'refresh_token': current.refreshToken});
        final t = _obj(TokenPair.fromJson)(res.data);
        _setTokens(t);
        return t;
      } catch (e) {
        throw ApiException.from(e);
      } finally {
        _refreshing = null;
      }
    }();
  }

  /// Revokes the refresh token on the server (best effort) and forgets the tokens.
  ///
  /// From the first line on, this client is closed: a refresh still in flight (or the one
  /// done here) never reaches [onTokens] or [onSessionExpired], so nothing can write the
  /// session back. A stale access token is refreshed once and the logout is sent again with
  /// the *rotated* refresh token; the interceptor's generic retry would resend the old one,
  /// which the server no longer knows, and leave the new one alive.
  Future<void> logout() async {
    _closed = true;
    try {
      // Let a refresh that is already running finish, so we revoke the newest token.
      try {
        await _refreshing;
      } on Object {
        // The refresh failed: logout below works with whatever tokens are left.
      }
      var t = _tokens;
      if (t == null) return;
      try {
        await _revoke(t);
      } on UnauthorizedException {
        t = await refresh();
        await _revoke(t);
      }
    } on ApiException {
      // Signing out locally must work offline too.
    } finally {
      _tokens = null;
    }
  }

  /// `POST auth/logout` without the interceptor's refresh-and-retry.
  Future<void> _revoke(TokenPair t) async {
    try {
      await _plain.post<Object?>(
        'auth/logout',
        data: {'refresh_token': t.refreshToken},
        options: Options(headers: {'authorization': 'Bearer ${t.accessToken}'}),
      );
    } catch (e) {
      throw ApiException.from(e);
    }
  }

  /// Set by [logout]: token changes are no longer reported.
  bool _closed = false;

  void _setTokens(TokenPair t) {
    _tokens = t;
    if (!_closed) onTokens?.call(t);
  }

  Future<User> me() => _get('me', _obj(User.fromJson));

  /// Licence check-in for downloads: this device's download key and limits.
  Future<DeviceCheckin> checkin() => request('POST', 'devices/checkin', parse: _obj(DeviceCheckin.fromJson));

  // ---------- library ----------

  Future<List<HomeSection>> home() => _get('home', _list(HomeSection.fromJson));

  Future<List<Artist>> artists({int? limit, int? offset}) =>
      _get('artists', _list(Artist.fromJson), query: {'limit': limit, 'offset': offset});

  Future<ArtistDetail> artist(Id id) => _get('artists/$id', _obj(ArtistDetail.fromJson));

  /// [sort]: `newest` or `name`.
  Future<List<Album>> albums({String sort = 'name', int? limit, int? offset}) =>
      _get('albums', _list(Album.fromJson), query: {'sort': sort, 'limit': limit, 'offset': offset});

  Future<AlbumDetail> album(Id id) => _get('albums/$id', _obj(AlbumDetail.fromJson));

  Future<Track> track(Id id) => _get('tracks/$id', _obj(Track.fromJson));

  Future<Lyrics> lyrics(Id id) => _get('tracks/$id/lyrics', _obj(Lyrics.fromJson));

  /// Asks the server to look the song up on LRCLIB again (embedded and sidecar lyrics are
  /// never replaced, except unsynced ones by synced lyrics). Null when there are none.
  Future<Lyrics?> refreshLyrics(Id id) async {
    try {
      return await request('POST', 'tracks/$id/lyrics/refresh', parse: _obj(Lyrics.fromJson));
    } on NotFoundException {
      return null;
    }
  }

  /// Songs on LRCLIB whose name is close to track [id]'s, best first, for when no lyrics were
  /// found. Empty when the server doesn't look lyrics up online.
  Future<List<LyricsMatch>> lyricsMatches(Id id) async {
    try {
      return await _get('tracks/$id/lyrics/matches', _list(LyricsMatch.fromJson));
    } on ForbiddenException {
      return const [];
    }
  }

  /// Keeps the lyrics of LRCLIB record [lrclibId] for track [id], for good (the user said
  /// it is the same song).
  Future<Lyrics> attachLyricsMatch(Id id, int lrclibId) =>
      request('PUT', 'tracks/$id/lyrics/match', body: {'lrclib_id': lrclibId}, parse: _obj(Lyrics.fromJson));

  /// Forgets lyrics matched by hand to track [id]; they are looked up as usual again.
  Future<void> detachLyricsMatch(Id id) => _send('DELETE', 'tracks/$id/lyrics/match');

  /// [cancelToken] aborts an outdated search-as-you-type request (throws [CancelledException]).
  Future<SearchResults> search(String q, {int? limit, CancelToken? cancelToken}) =>
      _get('search', _obj(SearchResults.fromJson), query: {'q': q, 'limit': limit}, cancelToken: cancelToken);

  Future<List<String>> recentSearches() => _get('search/recent', asStringList);

  Future<void> clearRecentSearches() => _send('DELETE', 'search/recent');

  /// Songs whose lyrics contain [q] (at least 3 characters).
  Future<List<LyricsHit>> searchLyrics(String q, {int? limit, CancelToken? cancelToken}) =>
      _get('search/lyrics', _list(LyricsHit.fromJson), query: {'q': q, 'limit': limit}, cancelToken: cancelToken);

  Future<void> setLiked(Id trackId, bool liked) => _send(liked ? 'PUT' : 'DELETE', 'tracks/$trackId/like');

  Future<List<Track>> liked() => _get('me/liked', _list(Track.fromJson));

  Future<void> setAlbumSaved(Id albumId, bool saved) => _send(saved ? 'PUT' : 'DELETE', 'albums/$albumId/save');

  Future<List<Album>> savedAlbums() => _get('me/albums', _list(Album.fromJson));

  Future<void> setArtistFollowed(Id artistId, bool followed) =>
      _send(followed ? 'PUT' : 'DELETE', 'artists/$artistId/follow');

  Future<List<Artist>> followedArtists() => _get('me/artists', _list(Artist.fromJson));

  /// 0 = no rating, 1-5 stars.
  Future<int> rating(Id trackId) => _get('tracks/$trackId/rating', (o) => asInt(asJson(o)['rating']));

  Future<void> setRating(Id trackId, int rating) => _send('PUT', 'tracks/$trackId/rating', body: {'rating': rating});

  // ---------- playlists ----------

  Future<List<Playlist>> playlists() => _get('playlists', _list(Playlist.fromJson));

  Future<PlaylistDetail> playlist(Id id) => _get('playlists/$id', _obj(PlaylistDetail.fromJson));

  Future<Playlist> createPlaylist(
    String name, {
    bool collaborative = false,
    Object? smartRules,
    Id? folderId,
    String? description,
  }) => request(
    'POST',
    'playlists',
    body: {
      'name': name,
      'collaborative': collaborative,
      'smart_rules': smartRules,
      'folder_id': folderId,
      'description': ?description,
    },
    parse: _obj(Playlist.fromJson),
  );

  /// Only the given fields change. An empty [description] clears it.
  Future<Playlist> updatePlaylist(
    Id id, {
    String? name,
    bool? collaborative,
    Object? smartRules,
    String? description,
  }) => request(
    'PATCH',
    'playlists/$id',
    body: {'name': ?name, 'collaborative': ?collaborative, 'smart_rules': ?smartRules, 'description': ?description},
    parse: _obj(Playlist.fromJson),
  );

  /// Sets a custom cover (owner only): JPEG, PNG or WebP up to [maxCoverBytes]. The server
  /// checks and re-encodes it; read the new `coverId` from [playlist] afterwards.
  Future<void> uploadPlaylistCover(Id id, List<int> bytes, {String filename = 'cover.jpg'}) => _send(
    'POST',
    'playlists/$id/cover',
    body: FormData.fromMap({'file': MultipartFile.fromBytes(bytes, filename: filename)}),
  );

  /// Back to the collage of album covers (owner only).
  Future<void> deletePlaylistCover(Id id) => _send('DELETE', 'playlists/$id/cover');

  /// Largest cover upload the server takes.
  static const maxCoverBytes = 5 * 1024 * 1024;

  Future<void> deletePlaylist(Id id) => _send('DELETE', 'playlists/$id');

  /// Appends (or inserts at [position]).
  Future<void> playlistAdd(Id id, List<Id> trackIds, {int? position}) =>
      _send('POST', 'playlists/$id/tracks', body: {'track_ids': trackIds, 'position': position});

  /// Removes entries by 0-based position (a playlist may hold a track twice).
  Future<void> playlistRemove(Id id, List<int> positions) =>
      _send('DELETE', 'playlists/$id/tracks', body: {'positions': positions});

  Future<void> playlistReorder(Id id, int from, int to) =>
      _send('POST', 'playlists/$id/reorder', body: {'from': from, 'to': to});

  Future<List<User>> playlistCollaborators(Id id) => _get('playlists/$id/collaborators', _list(User.fromJson));

  Future<void> addPlaylistCollaborator(Id id, String username) =>
      _send('POST', 'playlists/$id/collaborators', body: {'username': username});

  Future<void> removePlaylistCollaborator(Id id, Id userId) => _send('DELETE', 'playlists/$id/collaborators/$userId');

  /// Smart shuffle: the playlist shuffled with recommended songs mixed in.
  Future<List<ShuffleItem>> smartShuffle(Id playlistId) =>
      request('POST', 'playlists/$playlistId/smart-shuffle', parse: _list(ShuffleItem.fromJson));

  // ---------- recommendations ----------

  Future<List<Mix>> mixes() => _get('mixes', _list(Mix.fromJson));

  Future<Mix> mix(String id) => _get('mixes/${Uri.encodeComponent(id)}', _obj(Mix.fromJson));

  /// Endless radio from one seed.
  Future<List<Track>> radio({Id? seedTrack, Id? seedArtist, Id? seedAlbum, int? limit, Iterable<Id>? exclude}) => _get(
    'radio',
    _list(Track.fromJson),
    query: {
      'seed_track': seedTrack,
      'seed_artist': seedArtist,
      'seed_album': seedAlbum,
      'limit': limit,
      'exclude': exclude == null ? null : _ids(exclude),
    },
  );

  /// Similar tracks to keep playing after [after] (most recent last).
  Future<List<Track>> autoplay(Iterable<Id> after, {int? limit, Iterable<Id>? exclude}) => _get(
    'autoplay',
    _list(Track.fromJson),
    query: {'after': _ids(after), 'limit': limit, 'exclude': exclude == null ? null : _ids(exclude)},
  );

  /// Server-wide defaults (`{autoplay_default: bool}`).
  Future<bool> autoplayDefault() => _get('recommend/settings', (o) => asBool(asJson(o)['autoplay_default'], true));

  // ---------- playback ----------

  Future<void> reportPlay(PlayReport report) => _send('POST', 'plays', body: report.toJson());

  /// Signed stream URL (valid 10 minutes), resolved to an absolute URL.
  /// [Tier.original] answers 403 unless the server admin allows originals.
  Future<StreamUrl> streamUrl(Id trackId, Tier tier) async {
    final s = await _get('tracks/$trackId/stream-url', _obj(StreamUrl.fromJson), query: {'tier': tier.wire});
    return s.withUrl(resolve(s.url).toString());
  }

  /// A group session track's stream URL (works for tracks other members queued).
  Future<StreamUrl> groupStreamUrl(String code, Id trackId, Tier tier) async {
    final s = await _get(
      'group/${Uri.encodeComponent(code)}/stream-url/$trackId',
      _obj(StreamUrl.fromJson),
      query: {'tier': tier.wire},
    );
    return s.withUrl(resolve(s.url).toString());
  }

  /// The visualizer's spectrum timeline of a track ("MSPC" bytes; 404 until it can be analysed).
  Future<Uint8List> spectrum(Id trackId) => _bytes('tracks/$trackId/spectrum');

  /// The same for a group session's track (guests too).
  Future<Uint8List> groupSpectrum(String code, Id trackId) =>
      _bytes('group/${Uri.encodeComponent(code)}/spectrum/$trackId');

  /// The server analyses a song on its first request (up to a minute, more when others queue
  /// ahead of it), so the answer may take longer than any JSON call.
  static const spectrumTimeout = Duration(seconds: 150);

  Future<Uint8List> _bytes(String path) async {
    try {
      final res = await _dio.get<List<int>>(
        path,
        options: Options(
          responseType: ResponseType.bytes,
          receiveTimeout: spectrumTimeout,
          headers: {'accept': 'application/octet-stream'},
        ),
      );
      _reach.add(true);
      final d = res.data ?? const <int>[];
      return d is Uint8List ? d : Uint8List.fromList(d);
    } catch (e) {
      // No "unreachable" from here: a slow analysis is a busy server, not an offline one.
      throw ApiException.from(e);
    }
  }

  // ---------- stats and social ----------

  /// Newest first; page with [before] = the last entry's `playedAt`.
  Future<List<HistoryEntry>> history({int? before, int? limit}) =>
      _get('me/history', _list(HistoryEntry.fromJson), query: {'before': before, 'limit': limit});

  Future<Wrapped> wrapped({int? year, int? month, int? limit}) =>
      _get('me/wrapped', _obj(Wrapped.fromJson), query: {'year': year, 'month': month, 'limit': limit});

  Future<PrivacySettings> privacy() => _get('me/privacy', _obj(PrivacySettings.fromJson));

  Future<PrivacySettings> setPrivacy(PrivacySettings p) =>
      request('PUT', 'me/privacy', body: p.toJson(), parse: _obj(PrivacySettings.fromJson));

  /// 403 when the caller hasn't opted in to sharing activity.
  Future<List<FriendActivity>> friendsActivity() => _get('friends/activity', _list(FriendActivity.fromJson));

  Future<ShareLink> createShare(ShareKind kind, Id id, {int? expiresInDays}) => request(
    'POST',
    'shares',
    body: {'kind': kind.name, 'id': id, 'expires_in_days': expiresInDays},
    parse: _obj(ShareLink.fromJson),
  );

  Future<List<ShareLink>> shares() => _get('shares', _list(ShareLink.fromJson));

  Future<void> deleteShare(String token) => _send('DELETE', 'shares/${Uri.encodeComponent(token)}');

  Future<ScrobbleStatus> scrobbleStatus() => _get('me/scrobble', _obj(ScrobbleStatus.fromJson));

  /// Connect devices of this account.
  Future<List<DeviceInfo>> devices() => _get('devices', _list(DeviceInfo.fromJson));
}

class _AuthInterceptor extends Interceptor {
  _AuthInterceptor(this.api);
  final MesicApi api;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final t = api._tokens;
    if (t != null && options.extra[_noAuth] != true) {
      options.headers['authorization'] = 'Bearer ${t.accessToken}';
    }
    handler.next(options);
  }

  @override
  Future<void> onError(DioException err, ErrorInterceptorHandler handler) async {
    final opts = err.requestOptions;
    final used = (opts.headers['authorization'] as String?)?.replaceFirst('Bearer ', '');
    if (err.response?.statusCode != 401 ||
        opts.extra[_noAuth] == true ||
        opts.extra[_retried] == true ||
        used == null) {
      return handler.next(err);
    }
    try {
      // Another request may already have refreshed while this one was in flight.
      final current = api._tokens;
      final fresh = current != null && current.accessToken != used ? current : await api.refresh();
      final retry = opts.copyWith(
        headers: {...opts.headers, 'authorization': 'Bearer ${fresh.accessToken}'},
        extra: {...opts.extra, _retried: true},
        // A multipart body can only be sent once.
        data: opts.data is FormData ? (opts.data as FormData).clone() : opts.data,
      );
      handler.resolve(await api._plain.fetch<Object?>(retry));
    } catch (e) {
      final apiErr = ApiException.from(e);
      if (apiErr is UnauthorizedException || apiErr is NoSessionException) {
        api._tokens = null;
        if (!api._closed) api.onSessionExpired?.call();
        return handler.reject(
          DioException(requestOptions: opts, response: err.response, error: const UnauthorizedException()),
        );
      }
      handler.reject(e is DioException ? e : DioException(requestOptions: opts, error: apiErr));
    }
  }
}
