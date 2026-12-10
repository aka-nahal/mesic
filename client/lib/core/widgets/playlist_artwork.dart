// Playlist artwork: the custom cover when one is set, otherwise a collage of the first four
// album covers inside it. Also the app-wide "this playlist changed" signal.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/session.dart';
import '../models/models.dart';
import '../shell/sidebar.dart' show sidebarPlaylistsProvider;
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import 'artwork.dart';

/// Bumped whenever a playlist's contents change anywhere in the app (add, remove, reorder,
/// rename). Screens showing a playlist watch their entry and refetch.
final playlistRevisionProvider = NotifierProvider<PlaylistRevisions, Map<Id, int>>(PlaylistRevisions.new);

class PlaylistRevisions extends Notifier<Map<Id, int>> {
  @override
  Map<Id, int> build() => const {};

  void bump(Id id) => state = {...state, id: (state[id] ?? 0) + 1};
}

/// Up to four distinct album covers of a playlist (for the collage), refreshed on edits.
final playlistCoverIdsProvider = FutureProvider.family<List<String>, Id>((ref, id) async {
  ref.watch(playlistRevisionProvider.select((m) => m[id]));
  final detail = await ref.watch(apiProvider).playlist(id);
  return coverIdsOf(detail.tracks);
});

/// The first [max] distinct cover ids of [tracks], in order.
List<String> coverIdsOf(Iterable<Track> tracks, {int max = 4}) {
  final out = <String>[];
  for (final t in tracks) {
    final id = t.coverId;
    if (id != null && !out.contains(id)) out.add(id);
    if (out.length == max) break;
  }
  return out;
}

class PlaylistArtwork extends ConsumerWidget {
  const PlaylistArtwork({
    super.key,
    required this.playlist,
    this.size,
    this.radius = Radii.artCard,
    this.coverIds,
    this.badge = true,
  });

  final Playlist playlist;
  final double? size;
  final double radius;

  /// Known covers (e.g. from the loaded tracks); skips the lookup.
  final List<String>? coverIds;

  /// Marks smart playlists with a small sparkle.
  final bool badge;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A cover changed on the playlist page reaches copies held elsewhere (home tiles, search)
    // through the user's playlist list, which is refetched after every change.
    final fresh = ref.watch(
      sidebarPlaylistsProvider.select((v) {
        if (v.isLoading) return null; // mid-refresh: the copy we were given may be newer
        for (final p in v.value ?? const <Playlist>[]) {
          if (p.id == playlist.id) return (p.coverId,);
        }
        return null;
      }),
    );
    final coverId = fresh == null ? playlist.coverId : fresh.$1;
    final Widget art;
    if (coverId != null) {
      art = Artwork(coverId: coverId, size: size, radius: radius, seed: playlist.name);
    } else {
      final ids = coverIds ?? ref.watch(playlistCoverIdsProvider(playlist.id)).value ?? const <String>[];
      art = ids.isEmpty
          ? Artwork(
              coverId: null,
              size: size,
              radius: radius,
              seed: playlist.name,
              icon: playlist.isSmart ? Icons.auto_awesome_rounded : Icons.queue_music_rounded,
            )
          : MosaicArtwork(coverIds: ids, size: size, radius: radius, seed: playlist.name);
    }
    if (!badge || !playlist.isSmart) return art;
    final c = context.colors;
    return Stack(
      children: [
        art,
        Positioned(
          right: Space.xs,
          bottom: Space.xs,
          child: Container(
            padding: const EdgeInsets.all(Space.xxs + 1),
            decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle, boxShadow: Elevation.floating),
            child: Icon(Icons.auto_awesome_rounded, size: 12, color: c.onAccent),
          ),
        ),
      ],
    );
  }
}
