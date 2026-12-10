// Artist page data: every song of the artist (album by album), a "popular" ranking from your
// own listening, discography groups, appears-on, and the follow toggle.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';

/// The artist's songs on their own albums, in discography order (newest album first).
final artistTracksProvider = FutureProvider.autoDispose.family<List<Track>, Id>((ref, id) async {
  final api = ref.watch(apiProvider);
  final detail = await api.artist(id);
  final albums = await Future.wait(detail.albums.map((a) => api.album(a.id)));
  return [
    for (final a in albums) ...a.tracks.where((t) => t.artistId == id || a.album.artistId == id),
  ];
});

/// Plays per track id in your recent history (up to 200 plays; best effort).
final recentPlayCountsProvider = FutureProvider.autoDispose<Map<Id, int>>((ref) async {
  try {
    final plays = await ref.watch(apiProvider).history(limit: 200);
    return playCounts(plays);
  } catch (_) {
    return const {};
  }
});

Map<Id, int> playCounts(Iterable<HistoryEntry> plays) {
  final out = <Id, int>{};
  for (final p in plays) {
    if (!p.skipped) out.update(p.track.id, (n) => n + 1, ifAbsent: () => 1);
  }
  return out;
}

/// Ranks [tracks] for the "Popular" list: most played by you first, then liked songs, then
/// each album's opening tracks (newest albums first), keeping the original order on ties.
List<Track> rankPopular(List<Track> tracks, Map<Id, int> plays, bool Function(Track) liked, {int take = 10}) {
  final seen = <Id>{};
  final unique = [
    for (final t in tracks)
      if (seen.add(t.id)) t,
  ];
  final order = {for (var i = 0; i < unique.length; i++) unique[i].id: i};
  int score(Track t) => (plays[t.id] ?? 0) * 100 + (liked(t) ? 50 : 0) - ((t.trackNo ?? 99).clamp(1, 20));
  final sorted = [...unique]
    ..sort((a, b) {
      final s = score(b).compareTo(score(a));
      return s != 0 ? s : order[a.id]!.compareTo(order[b.id]!);
    });
  return sorted.take(take).toList();
}

enum ReleaseKind { album, single }

/// Albums with 1-3 songs count as singles, 4-6 short ones as EPs (grouped with singles),
/// anything longer as an album.
ReleaseKind releaseKind(Album a) =>
    a.trackCount > 0 && (a.trackCount <= 3 || (a.trackCount <= 6 && a.durationMs < 30 * 60 * 1000))
    ? ReleaseKind.single
    : ReleaseKind.album;

String releaseLabel(Album a) {
  if (releaseKind(a) == ReleaseKind.album) return 'Album';
  return a.trackCount <= 3 ? 'Single' : 'EP';
}

/// Albums by other artists that hold songs by [artistId], from a library search for the name.
final appearsOnProvider = FutureProvider.autoDispose.family<List<Album>, ({Id id, String name})>((ref, a) async {
  if (a.name.trim().isEmpty) return const [];
  final api = ref.watch(apiProvider);
  final own = {for (final al in (await api.artist(a.id)).albums) al.id};
  try {
    final hits = await api.search(a.name, limit: 50);
    return appearsOn(hits.tracks, a.id, own);
  } catch (_) {
    return const [];
  }
});

/// Distinct albums of [tracks] by [artistId] that aren't in [ownAlbums].
List<Album> appearsOn(Iterable<Track> tracks, Id artistId, Set<Id> ownAlbums) {
  final out = <Id, Album>{};
  for (final t in tracks) {
    if (t.artistId != artistId || ownAlbums.contains(t.albumId) || out.containsKey(t.albumId)) continue;
    out[t.albumId] = Album(
      id: t.albumId,
      title: t.album,
      artistId: -1,
      artist: '',
      year: t.year,
      genre: t.genre,
      coverId: t.coverId,
    );
  }
  return out.values.toList();
}

/// Ids of followed artists, updated optimistically.
final followedArtistIdsProvider = AsyncNotifierProvider<FollowedArtists, Set<Id>>(FollowedArtists.new);

class FollowedArtists extends AsyncNotifier<Set<Id>> {
  @override
  Future<Set<Id>> build() async => {for (final a in await ref.watch(apiProvider).followedArtists()) a.id};

  Future<bool> toggle(Id id) async {
    final now = {...?state.value};
    final follow = !now.contains(id);
    follow ? now.add(id) : now.remove(id);
    state = AsyncData(now);
    try {
      await ref.read(apiProvider).setArtistFollowed(id, follow);
    } catch (_) {
      ref.invalidateSelf();
      rethrow;
    }
    return follow;
  }
}

