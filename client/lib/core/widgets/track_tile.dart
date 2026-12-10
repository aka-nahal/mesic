// The one track row used everywhere (albums, playlists, search, queue, history).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../player/player_providers.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import '../util/format.dart';
import 'artwork.dart';
import 'buttons.dart';
import 'context_menu.dart';
import 'equalizer_bars.dart';
import 'pressable.dart';
import 'track_actions.dart';

class TrackTile extends ConsumerWidget {
  const TrackTile({
    super.key,
    required this.track,
    this.onTap,
    this.number,
    this.showArtwork = true,
    this.showArtist = true,
    this.showAlbum = false,
    this.trailing,
    this.extraActions = const [],
    this.queueKey,
    this.dense = false,
  });

  final Track track;

  /// Usually: play this track within its list (`playTracks(list, start: i)`).
  final VoidCallback? onTap;

  /// Track/position number shown instead of artwork (album pages).
  final int? number;
  final bool showArtwork;
  final bool showArtist;
  final bool showAlbum;

  /// Replaces the duration + more button (e.g. a drag handle in the queue).
  final Widget? trailing;

  /// Appended to the standard context menu.
  final List<MenuAction> extraActions;

  /// In the queue: the slot key, so "current" means this slot rather than any copy of the track.
  final int? queueKey;
  final bool dense;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final current = ref.watch(playerProvider.select((s) => s.currentEntry));
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    final isCurrent = current != null && (queueKey != null ? current.key == queueKey : current.track.id == track.id);
    final liked = watchLiked(ref, track);
    final desktop = Breakpoints.isDesktop(context);
    List<MenuAction> actions() => trackMenuActions(context, ref, track, extra: extraActions);

    final subtitle = dotJoin([if (showArtist) track.artist, if (showAlbum) track.album]);
    final leadSize = dense ? 40.0 : 48.0;

    Widget leading(bool hovered) {
      if (number != null || !showArtwork) {
        return SizedBox(
          width: 28,
          child: Center(
            child: isCurrent
                ? EqualizerBars(playing: playing, size: 14)
                : hovered && desktop
                ? Icon(Icons.play_arrow_rounded, size: 20, color: c.textPrimary)
                : Text('${number ?? ''}', style: t.numeric.copyWith(fontSize: 13.5)),
          ),
        );
      }
      return Stack(
        alignment: Alignment.center,
        children: [
          Artwork(coverId: track.coverId, size: leadSize, radius: Radii.artSmall, seed: track.album),
          if (isCurrent || (hovered && desktop))
            Container(
              width: leadSize,
              height: leadSize,
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.45),
                borderRadius: Radii.circular(Radii.artSmall),
              ),
              child: Center(
                child: isCurrent
                    ? EqualizerBars(playing: playing, size: 16, color: Colors.white)
                    : const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 24),
              ),
            ),
        ],
      );
    }

    return Pressable(
      onTap: onTap,
      scale: 0.985,
      onLongPress: () => showContextMenu(context, actions: actions()),
      onSecondaryTapUp: (d) => showContextMenu(context, actions: actions(), position: d.globalPosition),
      hoverColor: c.textPrimary.withValues(alpha: 0.06),
      borderRadius: Radii.circular(Radii.sm),
      semanticLabel: '${track.title} by ${track.artist}',
      builder: (context, hovered, _) => Padding(
        padding: EdgeInsets.symmetric(horizontal: Space.sm, vertical: dense ? 5 : 7),
        child: Row(
          children: [
            leading(hovered),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodyStrong.copyWith(color: isCurrent ? c.accentStrong : c.textPrimary),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                  ],
                ],
              ),
            ),
            if (trailing != null)
              trailing!
            else ...[
              if (liked)
                Padding(
                  padding: const EdgeInsets.only(left: Space.sm),
                  child: Icon(Icons.favorite_rounded, size: 16, color: c.accentStrong),
                ),
              if (desktop || track.durationMs > 0)
                SizedBox(
                  width: 52,
                  child: Text(formatMs(track.durationMs), textAlign: TextAlign.right, style: t.numeric),
                ),
              Builder(
                builder: (ctx) => CircleIconButton(
                  icon: Icons.more_horiz_rounded,
                  size: 36,
                  tooltip: 'More',
                  iconColor: c.textSecondary,
                  onPressed: () {
                    final box = ctx.findRenderObject() as RenderBox?;
                    final pos = desktop && box != null ? box.localToGlobal(box.size.bottomLeft(Offset.zero)) : null;
                    showContextMenu(context, actions: actions(), position: pos);
                  },
                ),
              ),
            ],
          ],
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}
