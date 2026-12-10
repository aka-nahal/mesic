// Liked Songs: the server list (newest like first) with this session's likes and unlikes
// applied immediately, plus sort and filter helpers shared with the Library.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';
import '../../../core/offline/offline_source.dart';
import '../../../core/storage/prefs.dart';
import '../../../core/widgets/track_actions.dart';

/// `GET me/liked`. Refetches when a song is liked elsewhere in the app.
final likedTracksProvider = FutureProvider.autoDispose<List<Track>>((ref) async {
  var known = const <Id>{};
  ref.listen(likeOverridesProvider, (prev, next) {
    final added = next.entries.where((e) => e.value && prev?[e.key] != true && !known.contains(e.key));
    if (added.isNotEmpty) ref.invalidateSelf();
  });
  ref.watch(apiProvider); // refetch per session
  final list = await ref.read(offlineSourceProvider).liked(); // offline: the last list seen (core/offline)
  known = {for (final t in list) t.id};
  return list;
});

/// What Liked Songs shows: the server list minus songs unliked in this session.
List<Track> visibleLiked(List<Track> server, Map<Id, bool> overrides) => [
  for (final t in server)
    if (overrides[t.id] ?? true) t,
];

enum TrackSort {
  recent('Recently added'),
  title('Title'),
  artist('Artist'),
  album('Album'),
  duration('Duration');

  const TrackSort(this.label);
  final String label;

  static TrackSort parse(String? v) => values.where((s) => s.name == v).firstOrNull ?? recent;
}

int _cmp(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());

/// Sorted copy of [tracks] ([TrackSort.recent] keeps the given order).
List<Track> sortTracks(List<Track> tracks, TrackSort sort) {
  if (sort == TrackSort.recent) return tracks;
  final indexed = [for (var i = 0; i < tracks.length; i++) (i, tracks[i])];
  int by((int, Track) a, (int, Track) b) {
    final (ia, x) = a;
    final (ib, y) = b;
    final r = switch (sort) {
      TrackSort.title => _cmp(x.title, y.title),
      TrackSort.artist => _cmp(x.artist, y.artist) != 0 ? _cmp(x.artist, y.artist) : _cmp(x.album, y.album),
      TrackSort.album =>
        _cmp(x.album, y.album) != 0 ? _cmp(x.album, y.album) : (x.trackNo ?? 0).compareTo(y.trackNo ?? 0),
      TrackSort.duration => x.durationMs.compareTo(y.durationMs),
      TrackSort.recent => 0,
    };
    return r != 0 ? r : ia.compareTo(ib);
  }

  indexed.sort(by);
  return [for (final (_, t) in indexed) t];
}

/// Songs whose title, artist or album contains every word of [query].
List<Track> filterTracks(List<Track> tracks, String query) {
  final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return tracks;
  return [
    for (final t in tracks)
      if (words.every((w) => '${t.title} ${t.artist} ${t.album}'.toLowerCase().contains(w))) t,
  ];
}

/// Liked Songs sort, remembered on this device.
final likedSortProvider = NotifierProvider<LikedSort, TrackSort>(LikedSort.new);

class LikedSort extends Notifier<TrackSort> {
  @override
  TrackSort build() => TrackSort.parse(ref.read(sharedPreferencesProvider).getString(PrefKeys.likedSort));

  void set(TrackSort s) {
    state = s;
    ref.read(sharedPreferencesProvider).setString(PrefKeys.likedSort, s.name);
  }
}
