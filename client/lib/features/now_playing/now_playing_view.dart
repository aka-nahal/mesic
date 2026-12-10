// The full now-playing view (first version; features/now_playing owns the redesign).
// Phone: the expanded sheet. Desktop: the overlay above the content (the player bar stays).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'quality_sheet.dart';

class NowPlayingView extends ConsumerWidget {
  const NowPlayingView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(currentTrackProvider);
    final desktop = Breakpoints.isDesktop(context);
    return ArtworkBackdrop(
      coverId: track?.coverId,
      child: track == null
          ? const SizedBox.expand()
          : desktop
          ? _DesktopLayout(track: track)
          : _PhoneLayout(track: track),
    );
  }
}

void _collapse(WidgetRef ref) => ref.read(nowPlayingPanelProvider.notifier).collapse();

class _PhoneLayout extends ConsumerWidget {
  const _PhoneLayout({required this.track});
  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.text;
    final c = context.colors;
    final size = MediaQuery.sizeOf(context);
    final art = (size.width - 48).clamp(120.0, size.height * 0.46);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.xxl),
        child: Column(
          children: [
            const SizedBox(height: Space.sm),
            Row(
              children: [
                CircleIconButton(
                  icon: Icons.keyboard_arrow_down_rounded,
                  size: 44,
                  iconSize: 30,
                  tooltip: 'Close',
                  onPressed: () => _collapse(ref),
                ),
                Expanded(
                  child: Column(
                    children: [
                      Text(
                        'PLAYING FROM ALBUM',
                        style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.7), fontSize: 10),
                      ),
                      const SizedBox(height: 2),
                      Text(track.album, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.label),
                    ],
                  ),
                ),
                CircleIconButton(
                  icon: Icons.more_horiz_rounded,
                  size: 44,
                  tooltip: 'More',
                  onPressed: () => showContextMenu(context, actions: trackMenuActions(context, ref, track)),
                ),
              ],
            ),
            const Spacer(flex: 2),
            _SwipeArt(track: track, size: art),
            const Spacer(flex: 2),
            _TitleRow(track: track),
            const SizedBox(height: Space.lg),
            const SeekBar(),
            const SizedBox(height: Space.sm),
            const _Transport(big: true),
            const Spacer(),
            const _BottomRow(),
            const SizedBox(height: Space.md),
          ],
        ),
      ),
    );
  }
}

class _DesktopLayout extends ConsumerWidget {
  const _DesktopLayout({required this.track});
  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.text;
    final c = context.colors;
    final size = MediaQuery.sizeOf(context);
    final art = (size.height * 0.56).clamp(200.0, 560.0);
    final nextUp = ref.watch(playerProvider.select((s) => s.nextUp));
    return Stack(
      children: [
        Positioned(
          top: Space.xl,
          left: Space.xl,
          child: CircleIconButton(
            icon: Icons.keyboard_arrow_down_rounded,
            filled: true,
            color: Colors.black.withValues(alpha: 0.25),
            size: 44,
            iconSize: 30,
            tooltip: 'Close (Esc)',
            onPressed: () => _collapse(ref),
          ),
        ),
        Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.x6, vertical: Space.x4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _SwipeArt(track: track, size: art),
                const SizedBox(width: Space.x5),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: (size.width - art - 220).clamp(280.0, 560.0)),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('NOW PLAYING', style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.7))),
                      const SizedBox(height: Space.md),
                      Text(
                        track.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.display.copyWith(fontSize: 48),
                      ),
                      const SizedBox(height: Space.sm),
                      Pressable(
                        onTap: () => context.openArtist(track.artistId),
                        child: Text(
                          track.artist,
                          style: t.titleLarge.copyWith(color: c.textPrimary.withValues(alpha: 0.8)),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Pressable(
                        onTap: () => context.openAlbum(track.albumId),
                        child: Text(
                          dotJoin([track.album, track.year?.toString()]),
                          style: t.body.copyWith(color: c.textSecondary),
                        ),
                      ),
                      const SizedBox(height: Space.xl),
                      Consumer(
                        builder: (context, ref, _) {
                          final q = ref.watch(currentQualityProvider);
                          return QualityChip(quality: q, onTap: () => showQualitySheet(context));
                        },
                      ),
                      if (nextUp.isNotEmpty) ...[
                        const SizedBox(height: Space.x3),
                        Text('NEXT UP', style: t.overline),
                        const SizedBox(height: Space.sm),
                        for (final e in nextUp.take(4))
                          TrackTile(
                            track: e.track,
                            queueKey: e.key,
                            dense: true,
                            onTap: () {
                              final i = ref.read(playerProvider).queue.indexWhere((x) => x.key == e.key);
                              if (i >= 0) ref.read(playerProvider.notifier).jump(i);
                            },
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Big artwork; swipe sideways for next/previous; cross-fades between tracks.
class _SwipeArt extends ConsumerWidget {
  const _SwipeArt({required this.track, required this.size});
  final Track track;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    return GestureDetector(
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (v < -300) ref.read(playerProvider.notifier).next();
        if (v > 300) ref.read(playerProvider.notifier).previous();
      },
      child: AnimatedScale(
        scale: playing ? 1 : 0.9,
        duration: Motion.slow,
        curve: Motion.soft,
        child: AnimatedSwitcher(
          duration: Motion.medium,
          switchInCurve: Motion.emphasized,
          transitionBuilder: (child, a) => FadeTransition(
            opacity: a,
            child: ScaleTransition(scale: Tween(begin: 0.96, end: 1.0).animate(a), child: child),
          ),
          child: Artwork(
            key: ValueKey(track.coverId ?? track.id),
            coverId: track.coverId,
            size: size,
            radius: Radii.artHero,
            shadow: true,
            seed: track.album,
          ),
        ),
      ),
    );
  }
}

class _TitleRow extends ConsumerWidget {
  const _TitleRow({required this.track});
  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.text;
    final c = context.colors;
    final liked = watchLiked(ref, track);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AnimatedSwitcher(
                duration: Motion.medium,
                child: Text(
                  track.title,
                  key: ValueKey(track.id),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.titleLarge.copyWith(fontSize: 24, fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(height: 2),
              Pressable(
                onTap: () => context.openArtist(track.artistId),
                child: Text(
                  track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.72)),
                ),
              ),
            ],
          ),
        ),
        CircleIconButton(
          icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          iconColor: liked ? c.accentStrong : c.textPrimary,
          size: 44,
          tooltip: liked ? 'Remove from Liked Songs' : 'Add to Liked Songs',
          onPressed: () => toggleLike(context, ref, track),
        ),
      ],
    );
  }
}

/// Shuffle · previous · play · next · repeat.
class _Transport extends ConsumerWidget {
  const _Transport({this.big = false});
  final bool big;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(playerProvider);
    final p = ref.read(playerProvider.notifier);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        CircleIconButton(
          icon: Icons.shuffle_rounded,
          active: s.shuffle,
          tooltip: 'Shuffle',
          size: 48,
          onPressed: p.toggleShuffle,
        ),
        CircleIconButton(
          icon: Icons.skip_previous_rounded,
          size: 56,
          iconSize: 38,
          tooltip: 'Previous',
          onPressed: p.previous,
        ),
        PlayButton(playing: s.playing, buffering: s.buffering, size: big ? 72 : 56, onPressed: p.toggle),
        CircleIconButton(icon: Icons.skip_next_rounded, size: 56, iconSize: 38, tooltip: 'Next', onPressed: p.next),
        CircleIconButton(
          icon: s.repeat == QueueRepeat.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
          active: s.repeat != QueueRepeat.off,
          tooltip: 'Repeat',
          size: 48,
          onPressed: p.cycleRepeat,
        ),
      ],
    );
  }
}

class _BottomRow extends ConsumerWidget {
  const _BottomRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = ref.watch(currentQualityProvider);
    final error = ref.watch(playerProvider.select((s) => s.error));
    final c = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.sm),
            child: Text(
              error,
              style: context.text.caption.copyWith(color: c.danger),
              textAlign: TextAlign.center,
            ),
          ),
        Row(
          children: [
            QualityChip(
              quality: q,
              onTap: () => showQualitySheet(context),
              foreground: c.textPrimary.withValues(alpha: 0.8),
            ),
            const Spacer(),
            CircleIconButton(
              icon: Icons.lyrics_rounded,
              tooltip: 'Lyrics',
              onPressed: () => context.open(AppRoutes.lyrics),
            ),
            CircleIconButton(
              icon: Icons.queue_music_rounded,
              tooltip: 'Queue',
              onPressed: () => context.open(AppRoutes.queue),
            ),
          ],
        ),
      ],
    );
  }
}
