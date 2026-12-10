// Phone mini player: palette-tinted floating card; tap or drag up to expand, swipe sideways
// to skip.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/social/connect/device_picker.dart';
import '../player/player_providers.dart';
import '../theme/app_theme.dart';
import '../theme/palette.dart';
import '../theme/tokens.dart';
import '../widgets/widgets.dart';

class MiniPlayer extends ConsumerWidget {
  const MiniPlayer({super.key, required this.onExpand, this.onDragUpdate, this.onDragEnd});

  final VoidCallback onExpand;

  /// Vertical drag (to pull the full player up); dy in logical pixels.
  final void Function(double dy)? onDragUpdate;
  final void Function(double velocity)? onDragEnd;

  static const height = 64.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(currentTrackProvider);
    if (track == null) return const SizedBox.shrink();
    final s = ref.watch(playerProvider);
    final p = ref.read(playerProvider.notifier);
    // Another device plays (Connect) or a group session drives playback.
    final remote = ref.watch(remoteNowPlayingProvider);
    final remoteOn = ref.watch(playbackRemoteProvider.select((r) => r != null));
    final playing = remote?.playing ?? s.playing;
    final c = context.colors;
    final t = context.text;
    final palette = ref.watch(artworkPaletteProvider(track.coverId)).value;
    final bg = palette == null ? c.surfaceRaised : Color.lerp(c.surfaceRaised, palette.backdrop(c.brightness), 0.75)!;

    return GestureDetector(
      onTap: onExpand,
      onVerticalDragUpdate: onDragUpdate == null ? null : (d) => onDragUpdate!(d.delta.dy),
      onVerticalDragEnd: onDragEnd == null ? null : (d) => onDragEnd!(d.primaryVelocity ?? 0),
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (v < -400) p.next();
        if (v > 400) p.previous();
      },
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: bg),
        duration: Motion.colour,
        builder: (context, color, child) => Container(
          height: height,
          decoration: BoxDecoration(
            color: color,
            borderRadius: Radii.circular(Radii.md),
            boxShadow: Elevation.floating,
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 4, 6),
                child: Row(
                  children: [
                    Artwork(coverId: track.coverId, size: 44, radius: Radii.artSmall, seed: track.album),
                    const SizedBox(width: Space.md),
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: Motion.medium,
                        layoutBuilder: (current, previous) =>
                            Stack(alignment: Alignment.centerLeft, children: [...previous, ?current]),
                        child: Column(
                          key: ValueKey(track.id),
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.bodyStrong.copyWith(fontSize: 14),
                            ),
                            const SizedBox(height: 1),
                            if (remoteOn)
                              const RemoteBadge()
                            else
                              Text(
                                track.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: t.bodySmall.copyWith(color: c.textPrimary.withValues(alpha: 0.7)),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (remote == null && s.buffering)
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    else
                      CircleIconButton(
                        icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        size: 44,
                        iconSize: 30,
                        tooltip: playing ? 'Pause' : 'Play',
                        onPressed: p.toggle,
                      ),
                    CircleIconButton(
                      icon: Icons.skip_next_rounded,
                      size: 44,
                      iconSize: 28,
                      tooltip: 'Next',
                      onPressed: p.next,
                    ),
                  ],
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 10),
              child: ClipRRect(borderRadius: BorderRadius.all(Radius.circular(1)), child: ProgressLine()),
            ),
            const SizedBox(height: 4),
          ],
        ),
      ),
    );
  }
}
