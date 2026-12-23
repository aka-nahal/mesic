// Library data (whole catalogue, paged in 500s) and the remembered view settings: tab,
// sort and grid/list per tab.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';
import '../../../core/offline/offline_providers.dart' show offlineModeProvider;
import '../../../core/storage/prefs.dart';

const _page = 500;

/// Fetches every page of a list endpoint ([fetch] gets limit and offset).
Future<List<T>> fetchAll<T>(Future<List<T>> Function(int limit, int offset) fetch, {int pageSize = _page}) async {
  final out = <T>[];
  while (true) {
    final page = await fetch(pageSize, out.length);
    out.addAll(page);
    if (page.length < pageSize) return out;
  }
}

/// [fetchAll] for a list that is kept while the app runs: when it fails, it loads again once
/// the app is back online, instead of keeping the error until someone taps "Try again".
Future<List<T>> _catalogue<T>(Ref ref, Future<List<T>> Function(int limit, int offset) fetch) async {
  try {
    return await fetchAll(fetch);
  } catch (_) {
    if (ref.mounted) {
      ref.listen<bool>(offlineModeProvider, (was, now) {
        if ((was ?? false) && !now) ref.invalidateSelf();
      });
    }
    rethrow;
  }
}

/// Every album, recently added first.
final libraryAlbumsProvider = FutureProvider<List<Album>>((ref) {
  final api = ref.watch(apiProvider);
  return _catalogue(ref, (limit, offset) => api.albums(sort: 'newest', limit: limit, offset: offset));
});

/// Every artist with at least one album, A-Z.
final libraryArtistsProvider = FutureProvider<List<Artist>>((ref) {
  final api = ref.watch(apiProvider);
  return _catalogue(ref, (limit, offset) => api.artists(limit: limit, offset: offset));
});

enum LibraryTab {
  playlists('Playlists'),
  albums('Albums'),
  artists('Artists'),
  songs('Liked songs');

  const LibraryTab(this.label);
  final String label;

  static LibraryTab parse(Object? v) => values.where((t) => t.name == v).firstOrNull ?? playlists;
}

enum PlaylistSort {
  name('Name'),
  songs('Most songs'),
  mine('Made by you first');

  const PlaylistSort(this.label);
  final String label;
}

enum AlbumSort {
  recent('Recently added'),
  name('Name'),
  artist('Artist'),
  year('Release year');

  const AlbumSort(this.label);
  final String label;
}

enum ArtistSort {
  name('Name'),
  albums('Most albums');

  const ArtistSort(this.label);
  final String label;
}

T _parse<T extends Enum>(List<T> values, Object? v, T fallback) =>
    values.where((e) => e.name == v).firstOrNull ?? fallback;

@immutable
class LibraryView {
  const LibraryView({
    this.tab = LibraryTab.playlists,
    this.playlistSort = PlaylistSort.name,
    this.albumSort = AlbumSort.recent,
    this.artistSort = ArtistSort.name,
    this.grid = const {LibraryTab.albums, LibraryTab.artists},
  });

  final LibraryTab tab;
  final PlaylistSort playlistSort;
  final AlbumSort albumSort;
  final ArtistSort artistSort;

  /// Tabs shown as a grid (the rest as a list).
  final Set<LibraryTab> grid;

  bool isGrid(LibraryTab t) => t != LibraryTab.songs && grid.contains(t);

  LibraryView copyWith({
    LibraryTab? tab,
    PlaylistSort? playlistSort,
    AlbumSort? albumSort,
    ArtistSort? artistSort,
    Set<LibraryTab>? grid,
  }) => LibraryView(
    tab: tab ?? this.tab,
    playlistSort: playlistSort ?? this.playlistSort,
    albumSort: albumSort ?? this.albumSort,
    artistSort: artistSort ?? this.artistSort,
    grid: grid ?? this.grid,
  );

  Map<String, dynamic> toJson() => {
    'tab': tab.name,
    'playlistSort': playlistSort.name,
    'albumSort': albumSort.name,
    'artistSort': artistSort.name,
    'grid': [for (final t in grid) t.name],
  };

  factory LibraryView.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const LibraryView();
    return LibraryView(
      tab: LibraryTab.parse(j['tab']),
      playlistSort: _parse(PlaylistSort.values, j['playlistSort'], PlaylistSort.name),
      albumSort: _parse(AlbumSort.values, j['albumSort'], AlbumSort.recent),
      artistSort: _parse(ArtistSort.values, j['artistSort'], ArtistSort.name),
      grid: j['grid'] is List
          ? {
              for (final g in j['grid'] as List)
                if (LibraryTab.values.any((t) => t.name == g)) LibraryTab.parse(g),
            }
          : const {LibraryTab.albums, LibraryTab.artists},
    );
  }
}

final libraryViewProvider = NotifierProvider<LibraryViewSettings, LibraryView>(LibraryViewSettings.new);

class LibraryViewSettings extends Notifier<LibraryView> {
  @override
  LibraryView build() => LibraryView.fromJson(ref.read(sharedPreferencesProvider).getJson(PrefKeys.libraryView));

  void update(LibraryView Function(LibraryView v) f) {
    state = f(state);
    ref.read(sharedPreferencesProvider).setJson(PrefKeys.libraryView, state.toJson());
  }

  void toggleGrid(LibraryTab t) =>
      update((v) => v.copyWith(grid: v.grid.contains(t) ? ({...v.grid}..remove(t)) : {...v.grid, t}));
}

// ---------- sorting / filtering ----------

/// A-Z collation shared by the name sorts and the scrubber: by index letter ('#' first),
/// then by the name without a leading "The " with accents folded. Sorting and
/// [letterIndex] must agree or the scrubber jumps to the wrong rows.
String collationKey(String name) {
  final rank = alphabet.indexOf(indexLetter(name)).toString().padLeft(2, '0');
  return '$rank${sortName(name).toUpperCase().split('').map(_fold).join()}';
}

/// Compares by [collationKey], computing each key once.
Comparator<T> _byName<T>(Iterable<T> items, String Function(T) name) {
  final keys = <T, String>{for (final x in items) x: collationKey(name(x))};
  return (a, b) => keys[a]!.compareTo(keys[b]!);
}

/// Name without a leading "The " (how people look artists up).
String sortName(String s) {
  final t = s.trim();
  return t.toLowerCase().startsWith('the ') && t.length > 4 ? t.substring(4) : t;
}

bool _matches(String haystack, String q) {
  final words = q.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  final h = haystack.toLowerCase();
  return words.every(h.contains);
}

List<Playlist> sortPlaylists(List<Playlist> list, PlaylistSort sort, Id? me, {String query = ''}) {
  final out = list.where((p) => _matches('${p.name} ${p.owner}', query)).toList();
  final byName = _byName<Playlist>(out, (p) => p.name);
  out.sort(switch (sort) {
    PlaylistSort.name => byName,
    PlaylistSort.songs => (a, b) => b.trackCount != a.trackCount ? b.trackCount.compareTo(a.trackCount) : byName(a, b),
    PlaylistSort.mine => (a, b) {
      final am = a.ownerId == me ? 0 : 1, bm = b.ownerId == me ? 0 : 1;
      return am != bm ? am.compareTo(bm) : byName(a, b);
    },
  });
  return out;
}

/// [list] is in "recently added" order as the server sends it.
List<Album> sortAlbums(List<Album> list, AlbumSort sort, {String query = ''}) {
  final out = list.where((a) => _matches('${a.title} ${a.artist} ${a.year ?? ''}', query)).toList();
  final index = {for (var i = 0; i < list.length; i++) list[i].id: i};
  int stable(Album a, Album b) => index[a.id]!.compareTo(index[b.id]!);
  int cmp(int r, Album a, Album b) => r != 0 ? r : stable(a, b);
  switch (sort) {
    case AlbumSort.recent:
      break;
    case AlbumSort.name:
      final byTitle = _byName<Album>(out, (a) => a.title);
      out.sort((a, b) => cmp(byTitle(a, b), a, b));
    case AlbumSort.artist:
      final byArtist = _byName<Album>(out, (a) => a.artist);
      out.sort((a, b) {
        final r = byArtist(a, b);
        return cmp(r != 0 ? r : (b.year ?? 0).compareTo(a.year ?? 0), a, b);
      });
    case AlbumSort.year:
      out.sort((a, b) => cmp((b.year ?? 0).compareTo(a.year ?? 0), a, b));
  }
  return out;
}

List<Artist> sortArtists(List<Artist> list, ArtistSort sort, {String query = ''}) {
  final out = list.where((a) => _matches(a.name, query)).toList();
  final byName = _byName<Artist>(out, (a) => a.name);
  out.sort(switch (sort) {
    ArtistSort.name => byName,
    ArtistSort.albums => (a, b) => b.albumCount != a.albumCount ? b.albumCount.compareTo(a.albumCount) : byName(a, b),
  });
  return out;
}

// ---------- alphabet index ----------

const alphabet = [
  '#', 'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', //
  'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z',
];

/// The scrubber letter for [name]: A-Z (accents folded), else '#'.
String indexLetter(String name) {
  final s = sortName(name);
  if (s.isEmpty) return '#';
  final ch = _fold(s[0].toUpperCase());
  return RegExp('[A-Z]').hasMatch(ch) ? ch : '#';
}

String _fold(String c) => switch (c) {
  'À' || 'Á' || 'Â' || 'Ã' || 'Ä' || 'Å' => 'A',
  'Ç' => 'C',
  'È' || 'É' || 'Ê' || 'Ë' => 'E',
  'Ì' || 'Í' || 'Î' || 'Ï' => 'I',
  'Ñ' => 'N',
  'Ò' || 'Ó' || 'Ô' || 'Õ' || 'Ö' || 'Ø' => 'O',
  'Ù' || 'Ú' || 'Û' || 'Ü' => 'U',
  'Ý' => 'Y',
  _ => c,
};

/// First index of each letter in [names] (which must be sorted by [sortName]).
Map<String, int> letterIndex(List<String> names) {
  final out = <String, int>{};
  for (var i = 0; i < names.length; i++) {
    out.putIfAbsent(indexLetter(names[i]), () => i);
  }
  return out;
}

/// Index to jump to for [letter]: its first item, else the next letter that has one, else
/// the previous one.
int? jumpIndex(Map<String, int> index, String letter) {
  if (index.isEmpty) return null;
  final at = alphabet.indexOf(letter);
  for (var i = at; i < alphabet.length; i++) {
    final hit = index[alphabet[i]];
    if (hit != null) return hit;
  }
  for (var i = at - 1; i >= 0; i--) {
    final hit = index[alphabet[i]];
    if (hit != null) return hit;
  }
  return null;
}
