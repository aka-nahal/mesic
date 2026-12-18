// Shared track actions: like state (optimistic, app-wide) and the standard track menu.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/local/local_actions.dart' show localTrackMenuActions;
import '../../features/now_playing/lyrics_match.dart' show showLyricsMatches;
import '../../features/now_playing/lyrics_view.dart' show lyricsProvider;
import '../../features/social/group/group_controller.dart' show groupProvider;
import '../../features/social/group/lobby.dart' show showStartGroupSheet;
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
  // A feature's own version of a default (e.g. its "Share") replaces it.
  final own = {for (final e in extra) e.label};
  return [
    for (final a in _defaultActions(context, ref, t, player, liked))
      if (!own.contains(a.label)) a,
    ...extra,
  ];
}

List<MenuAction> _defaultActions(BuildContext context, WidgetRef ref, Track t, PlayerNotifier player, bool liked) {
  final local = isLocalId(t.id);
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
    // Playlists, downloads, radio, sharing and groups live on the server: not for songs that
    // are only on this device.
    if (!local)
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
    if (local)
      MenuAction(label: 'On this device', icon: Icons.devices_rounded, onSelected: () => context.open(AppRoutes.device))
    else ...[
      MenuAction(label: 'Go to album', icon: Icons.album_rounded, onSelected: () => context.openAlbum(t.albumId)),
      MenuAction(label: 'Go to artist', icon: Icons.person_rounded, onSelected: () => context.openArtist(t.artistId)),
      ...downloadMenuActions(context, ref, t),
    ],
    if (local) ...localTrackMenuActions(context, ref, t),
    MenuAction(
      label: 'Choose lyrics…',
      icon: Icons.manage_search_rounded,
      onSelected: () => showLyricsMatches(context, ref, t, current: ref.read(lyricsProvider(t.id)).value?.source),
    ),
    if (!local) ...[
      // Same mix id as browse's openRadio (features/browse/browse_cards.dart radioMixId).
      MenuAction(
        label: 'Start radio',
        icon: Icons.sensors_rounded,
        onSelected: () => context.openMix('radio-track-${t.id}'),
      ),
      MenuAction(label: 'Share', icon: Icons.ios_share_rounded, onSelected: () => _shareTrack(context, ref, t)),
      if (!ref.read(groupProvider).active)
        MenuAction(
          label: 'Start group session',
          icon: Icons.groups_rounded,
          onSelected: () => showStartGroupSheet(context, tracks: [t], from: t.title),
        ),
    ],
  ];
}

/// Creates a public link for [t] and copies it.
Future<void> _shareTrack(BuildContext context, WidgetRef ref, Track t) async {
  try {
    final s = await ref.read(apiProvider).createShare(ShareKind.track, t.id);
    await Clipboard.setData(ClipboardData(text: s.url));
    if (context.mounted) showToast(context, 'Link to "${t.title}" copied', icon: Icons.link_rounded);
  } catch (e) {
    if (context.mounted) showToast(context, "Couldn't create a share link", error: true);
  }
}
