// Shared track actions: like state (optimistic, app-wide) and the standard track menu.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/session.dart';
import '../models/models.dart';
import '../offline/offline_source.dart';
import '../player/player_providers.dart';
import '../router/routes.dart';
import 'add_to_playlist.dart';
import 'context_menu.dart';
import 'download_button.dart';
import 'toast.dart';

/// Likes changed in this session (track id → liked), layered over `Track.liked` from the
/// server so every heart in the app agrees immediately.
final likeOverridesProvider = NotifierProvider<LikeOverrides, Map<Id, bool>>(LikeOverrides.new);

class LikeOverrides extends Notifier<Map<Id, bool>> {
  @override
  Map<Id, bool> build() {
    ref.watch(sessionProvider.select((s) => s.user?.id));
    return const {};
  }

  bool isLiked(Track t) => state[t.id] ?? t.liked;

  /// Flips the like, optimistic; reverts and rethrows on failure.
  Future<bool> toggle(Track t) async {
    final next = !isLiked(t);
    state = {...state, t.id: next};
    try {
      await ref.read(offlineSourceProvider).setLiked(t.id, next); // queued while offline
      return next;
    } catch (_) {
      state = {...state, t.id: !next};
      rethrow;
    }
  }
}

/// Whether [t] is liked (watching overrides).
bool watchLiked(WidgetRef ref, Track t) => ref.watch(likeOverridesProvider.select((m) => m[t.id])) ?? t.liked;

/// Toggles the like and shows a toast.
Future<void> toggleLike(BuildContext context, WidgetRef ref, Track t) async {
  try {
    final liked = await ref.read(likeOverridesProvider.notifier).toggle(t);
    if (context.mounted) {
      showToast(
        context,
        liked ? 'Added to Liked Songs' : 'Removed from Liked Songs',
        icon: liked ? Icons.favorite_rounded : Icons.heart_broken_rounded,
      );
    }
  } catch (e) {
    if (context.mounted) showToast(context, "Couldn't update Liked Songs", error: true);
  }
}

/// The standard menu for a track. Add feature-specific actions with [extra] (e.g. "Remove
/// from playlist"); they're appended after the defaults.
List<MenuAction> trackMenuActions(BuildContext context, WidgetRef ref, Track t, {List<MenuAction> extra = const []}) {
  final player = ref.read(playerProvider.notifier);
  final liked = ref.read(likeOverridesProvider.notifier).isLiked(t);
  return [
    MenuAction(
      label: 'Play next',
      icon: Icons.playlist_play_rounded,
      onSelected: () {
        player.playNext([t]);
        showToast(context, 'Playing next', icon: Icons.playlist_play_rounded);
      },
    ),
    MenuAction(
      label: 'Add to queue',
      icon: Icons.queue_music_rounded,
      onSelected: () {
        player.enqueue([t]);
        showToast(context, 'Added to queue', icon: Icons.queue_music_rounded);
      },
    ),
    MenuAction(
      label: 'Add to playlist',
      icon: Icons.playlist_add_rounded,
      onSelected: () => showAddToPlaylist(context, [t]),
    ),
    MenuAction(
      label: liked ? 'Remove from Liked Songs' : 'Add to Liked Songs',
      icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
      onSelected: () => toggleLike(context, ref, t),
    ),
    MenuAction(label: 'Go to album', icon: Icons.album_rounded, onSelected: () => context.openAlbum(t.albumId)),
    MenuAction(label: 'Go to artist', icon: Icons.person_rounded, onSelected: () => context.openArtist(t.artistId)),
    ...downloadMenuActions(context, ref, t),
    ...extra,
  ];
}
