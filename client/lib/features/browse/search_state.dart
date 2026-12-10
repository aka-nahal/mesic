// Search state: search-as-you-type (debounced, outdated requests cancelled), filters,
// recent searches and the genre index used to browse when the field is empty.
import 'dart:async';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_error.dart';
import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../collections/library/library_state.dart' show libraryAlbumsProvider;

enum SearchFilter {
  all('All'),
  songs('Songs'),
  artists('Artists'),
  albums('Albums'),
  playlists('Playlists'),
  lyrics('Lyrics');

  const SearchFilter(this.label);
  final String label;
}

/// Lyrics are searched from this many characters (the server's minimum).
const lyricsMinLength = 3;

@immutable
class SearchState {
  const SearchState({
    this.query = '',
    this.results,
    this.resultsFor = '',
    this.lyrics = const [],
    this.loading = false,
    this.error,
    this.filter = SearchFilter.all,
    this.genre,
  });

  /// The trimmed query being searched ('' = idle).
  final String query;

  /// Latest results; while a newer query loads they are for [resultsFor].
  final SearchResults? results;
  final String resultsFor;
  final List<LyricsHit> lyrics;
  final bool loading;
  final Object? error;
  final SearchFilter filter;

  /// Genre key opened from the browse grid (only while idle).
  final String? genre;

  bool get idle => query.isEmpty;

  /// Showing results of an older query while the current one loads.
  bool get stale => results != null && resultsFor != query;

  bool get noResults => !loading && error == null && results != null && !stale && results!.isEmpty && lyrics.isEmpty;

  /// Filters that have something to show (All first).
  List<SearchFilter> get availableFilters {
    final r = results;
    if (r == null) return const [];
    return [
      SearchFilter.all,
      if (r.tracks.isNotEmpty) SearchFilter.songs,
      if (r.artists.isNotEmpty) SearchFilter.artists,
      if (r.albums.isNotEmpty) SearchFilter.albums,
      if (r.playlists.isNotEmpty) SearchFilter.playlists,
      if (lyrics.isNotEmpty) SearchFilter.lyrics,
    ];
  }

  SearchState _with({
    String? query,
    SearchResults? results,
    String? resultsFor,
    List<LyricsHit>? lyrics,
    bool? loading,
    Object? error,
    bool clearError = false,
    SearchFilter? filter,
    String? genre,
    bool clearGenre = false,
  }) => SearchState(
    query: query ?? this.query,
    results: results ?? this.results,
    resultsFor: resultsFor ?? this.resultsFor,
    lyrics: lyrics ?? this.lyrics,
    loading: loading ?? this.loading,
    error: clearError ? null : (error ?? this.error),
    filter: filter ?? this.filter,
    genre: clearGenre ? null : (genre ?? this.genre),
  );
}

/// Pause after the last keystroke before searching.
final searchDebounceProvider = Provider<Duration>((ref) => const Duration(milliseconds: 220));

/// Kept while the app runs (coming back to Search shows the last query); reset on sign-out.
final searchProvider = NotifierProvider<SearchNotifier, SearchState>(SearchNotifier.new);

class SearchNotifier extends Notifier<SearchState> {
  Timer? _debounce;
  CancelToken? _inflight;
  int _seq = 0;

  @override
  SearchState build() {
    ref.watch(sessionProvider.select((s) => s.user?.id));
    ref.onDispose(_stop);
    _seq++;
    return const SearchState();
  }

  void _stop() {
    _debounce?.cancel();
    _inflight?.cancel();
    _inflight = null;
  }

  /// Search-as-you-type: searches [raw] after the debounce, cancelling anything older.
  void setQuery(String raw) {
    final q = raw.trim();
    if (q == state.query) return;
    _debounce?.cancel();
    if (q.isEmpty) {
      _stop();
      _seq++;
      state = const SearchState();
      return;
    }
    state = state._with(query: q, loading: true, clearError: true, clearGenre: true);
    _debounce = Timer(ref.read(searchDebounceProvider), () => _run(q));
  }

  /// Searches now (Enter, a recent search chip).
  Future<void> submit([String? raw]) {
    final q = (raw ?? state.query).trim();
    _debounce?.cancel();
    if (q.isEmpty) {
      setQuery('');
      return Future.value();
    }
    state = state._with(query: q, loading: true, clearError: true, clearGenre: true);
    return _run(q);
  }

  Future<void> retry() => submit();

  Future<void> _run(String q) async {
    _inflight?.cancel();
    final token = _inflight = CancelToken();
    final seq = ++_seq;
    final api = ref.read(apiProvider);
    final lyricsF = q.length >= lyricsMinLength
        ? api.searchLyrics(q, limit: 20, cancelToken: token).catchError((Object _) => <LyricsHit>[])
        : Future.value(<LyricsHit>[]);
    try {
      final results = withBestTop(await api.search(q, limit: 30, cancelToken: token), q);
      final lyrics = await lyricsF;
      if (!ref.mounted || seq != _seq) return;
      final next = state._with(results: results, resultsFor: q, lyrics: lyrics, loading: false, clearError: true);
      // A filter with nothing to show for this query falls back to All instead of an empty page.
      state = next.availableFilters.contains(next.filter) ? next : next._with(filter: SearchFilter.all);
    } on CancelledException {
      // A newer query took over.
    } catch (e) {
      if (!ref.mounted || seq != _seq) return;
      state = state._with(loading: false, error: e);
    } finally {
      if (identical(_inflight, token)) _inflight = null;
    }
  }

  void setFilter(SearchFilter f) => state = state._with(filter: f);

  /// The Search page closed: the next visit starts on All (the query is kept).
  void leave() {
    if (ref.mounted && state.filter != SearchFilter.all) state = state._with(filter: SearchFilter.all);
  }

  /// Opens (or with null closes) a genre from the browse grid.
  void openGenre(String? key) => state = key == null ? state._with(clearGenre: true) : state._with(genre: key);
}

// ---------- top result ----------

/// How well [name] matches [q]: exact 4, prefix 3, a word starts with it 2, contains 1.
int nameScore(String name, String q) {
  final n = name.toLowerCase().trim();
  final k = q.toLowerCase().trim();
  if (k.isEmpty) return 0;
  if (n == k) return 4;
  if (n.startsWith(k)) return 3;
  if (n.split(RegExp(r'[\s\-_/&,.(]+')).any((w) => w.startsWith(k))) return 2;
  return n.contains(k) ? 1 : 0;
}

/// The server picks an exact artist/album name, else the first song (which may match only
/// through its artist or lyrics). Prefer whatever's *name* matches the query best; on a tie
/// keep the server's pick, then artists, albums, songs, playlists.
SearchResults withBestTop(SearchResults r, String q) {
  final candidates = <LibraryItem>[
    ?r.top,
    ...r.artists.take(5).map(ArtistItem.new),
    ...r.albums.take(5).map(AlbumItem.new),
    ...r.tracks.take(5).map(TrackItem.new),
    ...r.playlists.take(5).map(PlaylistItem.new),
  ];
  if (candidates.isEmpty) return r;
  String name(LibraryItem i) => switch (i) {
    AlbumItem(:final album) => album.title,
    ArtistItem(:final artist) => artist.name,
    PlaylistItem(:final playlist) => playlist.name,
    MixItem(:final mix) => mix.title,
    TrackItem(:final track) => track.title,
  };
  var best = candidates.first;
  var bestScore = nameScore(name(best), q);
  for (final c in candidates.skip(1)) {
    final sc = nameScore(name(c), q);
    if (sc > bestScore) {
      best = c;
      bestScore = sc;
    }
  }
  if (identical(best, r.top)) return r;
  return SearchResults(top: best, tracks: r.tracks, artists: r.artists, albums: r.albums, playlists: r.playlists);
}

// ---------- recent searches ----------

/// Search-as-you-type makes the server remember partial queries ("ne", "neo", "neon"):
/// keep a query only if the more recent one kept just before it doesn't extend it.
/// Case-insensitive, de-duplicated, at most [max].
List<String> cleanRecents(Iterable<String> raw, {int max = 12}) {
  final out = <String>[];
  final seen = <String>{};
  String? last;
  for (final r in raw) {
    final q = r.trim();
    final k = q.toLowerCase();
    if (q.isEmpty || seen.contains(k)) continue;
    if (last != null && last.startsWith(k)) continue;
    seen.add(k);
    out.add(q);
    last = k;
    if (out.length >= max) break;
  }
  return out;
}

final recentSearchesProvider = FutureProvider.autoDispose<List<String>>(
  (ref) async => cleanRecents(await ref.watch(apiProvider).recentSearches()),
);

// ---------- genres ----------

@immutable
class Genre {
  const Genre({required this.key, required this.name, required this.albums});

  /// Lower-case identity.
  final String key;

  /// Display name (the most common spelling in the library).
  final String name;

  /// Newest first.
  final List<Album> albums;

  int get trackCount => albums.fold(0, (n, a) => n + a.trackCount);

  /// Up to [max] distinct covers.
  List<String> coverIds({int max = 3}) {
    final out = <String>[];
    for (final a in albums) {
      final id = a.coverId;
      if (id != null && !out.contains(id)) out.add(id);
      if (out.length == max) break;
    }
    return out;
  }

  /// Distinct artists in album order.
  List<({Id id, String name})> get artists {
    final seen = <Id>{};
    return [
      for (final a in albums)
        if (seen.add(a.artistId)) (id: a.artistId, name: a.artist),
    ];
  }
}

/// Splits tags like "Rock; Pop" or "Electronic/Ambient".
List<String> splitGenres(String? raw) => [
  for (final p in (raw ?? '').split(RegExp(r'\s*[;,/|]\s*')))
    if (p.trim().isNotEmpty) p.trim(),
];

/// Groups [albums] by genre: biggest first, then by name.
List<Genre> buildGenres(Iterable<Album> albums) {
  final groups = <String, List<Album>>{};
  final spellings = <String, Map<String, int>>{};
  for (final a in albums) {
    for (final g in splitGenres(a.genre)) {
      final k = g.toLowerCase();
      final list = groups.putIfAbsent(k, () => []);
      if (!list.any((x) => x.id == a.id)) list.add(a);
      final s = spellings.putIfAbsent(k, () => {});
      s[g] = (s[g] ?? 0) + 1;
    }
  }
  final out = [
    for (final e in groups.entries)
      Genre(
        key: e.key,
        name: spellings[e.key]!.entries.reduce((a, b) => b.value > a.value ? b : a).key,
        albums: e.value,
      ),
  ];
  out.sort((a, b) {
    final c = b.albums.length.compareTo(a.albums.length);
    return c != 0 ? c : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return out;
}

/// The library's genres (from album tags; the API has no genre endpoint). Built from every
/// album, paged in (the server caps a page at 500), shared with the Library's album list.
final genresProvider = FutureProvider.autoDispose<List<Genre>>(
  (ref) async => buildGenres(await ref.watch(libraryAlbumsProvider.future)),
);

// ---------- keyboard navigation ----------

/// One keyboard-reachable result, in on-screen order.
sealed class SearchEntry {
  const SearchEntry(this.key);

  /// Stable id ("top", "track:3", "lyric:9").
  final String key;
}

final class ItemEntry extends SearchEntry {
  const ItemEntry(super.key, this.item, {this.siblings});
  final LibraryItem item;

  /// Songs play within this list.
  final List<Track>? siblings;
}

final class LyricEntry extends SearchEntry {
  const LyricEntry(super.key, this.hit, this.siblings);
  final LyricsHit hit;
  final List<Track> siblings;
}

/// How many songs the "All" view lists before "See all".
int allSongsShown({required bool desktop}) => desktop ? 4 : 5;

/// How many lyric hits the "All" view lists.
const allLyricsShown = 4;

/// The results in the order the screen shows them for [filter].
List<SearchEntry> searchEntries(SearchResults r, List<LyricsHit> lyrics, SearchFilter filter, {required bool desktop}) {
  final lyricTracks = [for (final h in lyrics) h.track];
  Iterable<SearchEntry> songs(int max) =>
      r.tracks.take(max).map((t) => ItemEntry('track:${t.id}', TrackItem(t), siblings: r.tracks));
  Iterable<SearchEntry> artists() => r.artists.map((a) => ItemEntry('artist:${a.id}', ArtistItem(a)));
  Iterable<SearchEntry> albums() => r.albums.map((a) => ItemEntry('album:${a.id}', AlbumItem(a)));
  Iterable<SearchEntry> playlists() => r.playlists.map((p) => ItemEntry('playlist:${p.id}', PlaylistItem(p)));
  Iterable<SearchEntry> lyricHits(int max) =>
      lyrics.take(max).map((h) => LyricEntry('lyric:${h.track.id}', h, lyricTracks));
  return switch (filter) {
    SearchFilter.all => [
      if (r.top != null) ItemEntry('top', r.top!, siblings: r.top is TrackItem ? [(r.top! as TrackItem).track] : null),
      ...songs(allSongsShown(desktop: desktop)),
      ...artists(),
      ...albums(),
      ...playlists(),
      ...lyricHits(allLyricsShown),
    ],
    SearchFilter.songs => [...songs(r.tracks.length)],
    SearchFilter.artists => [...artists()],
    SearchFilter.albums => [...albums()],
    SearchFilter.playlists => [...playlists()],
    SearchFilter.lyrics => [...lyricHits(lyrics.length)],
  };
}

/// Splits a lyrics snippet whose matches are marked with `[` `]`.
List<({String text, bool match})> parseSnippet(String s) {
  final out = <({String text, bool match})>[];
  var i = 0;
  while (i < s.length) {
    final open = s.indexOf('[', i);
    if (open < 0) break;
    final close = s.indexOf(']', open + 1);
    if (close < 0) break;
    if (open > i) out.add((text: s.substring(i, open), match: false));
    if (close > open + 1) out.add((text: s.substring(open + 1, close), match: true));
    i = close + 1;
  }
  if (i < s.length) out.add((text: s.substring(i), match: false));
  return out;
}
