// What sits on the stage: the big artwork, the title block, and the lyrics / up next panels,
// placed by StageGeometry. It stays on screen when the controls fade.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/visualizer/signal.dart';
import '../../core/widgets/widgets.dart';
import '../now_playing/lyrics_view.dart';
import 'stage_geometry.dart';

/// Lyrics with text to show (null while loading or when there are none).
bool stageHasLyrics(WidgetRef ref, Track? track) {
  if (track == null) return false;
  final l = ref.watch(lyricsProvider(track.id));
  return l.hasValue && l.value != null;
}

/// The current song's lyrics are loaded right now (the L key acts like the dock's button).
bool stageLyricsLoaded(WidgetRef ref) {
  final track = ref.read(currentTrackProvider);
  return track != null && ref.read(lyricsProvider(track.id)).value != null;
}

class StageContent extends ConsumerWidget {
  const StageContent({
    super.key,
    required this.geometry,
    required this.track,
    required this.engine,
    required this.pulse,
    required this.panel,
  });

  final StageGeometry geometry;
  final Track? track;
  final VisualizerEngine engine;

  /// Breathe the artwork with the lows (Halo, not in calm mode).
  final bool pulse;

  /// What [StageGeometry.side] shows.
  final StagePanel panel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final g = geometry;
    final t = track;
    return Stack(
      children: [
        Positioned.fromRect(
          rect: g.art,
          child: _StageArt(track: t, size: g.art.width, engine: engine, pulse: pulse && !g.focus),
        ),
        Positioned.fromRect(
          rect: g.meta,
          child: _Meta(track: t, geometry: g),
        ),
        if (g.side != null && t != null && panel != StagePanel.none)
          Positioned.fromRect(
            rect: g.side!,
            child: AnimatedSwitcher(
              duration: Motion.medium,
              child: panel == StagePanel.lyrics
                  ? LyricsView(
                      key: ValueKey('lyrics${t.id}${g.lyricSize}'),
                      track: t,
                      fontSize: g.lyricSize,
                      stage: true,
                      // Lyrics focus: the lines sit in the middle of the stage, not at its left.
                      centered: g.focus && !g.phone,
                      showSource: false,
                      padding: EdgeInsets.symmetric(
                        horizontal: g.phone ? Space.lg : Space.sm,
                        vertical: g.mode == StageMode.phoneLandscape ? Space.sm : Space.x4,
                      ),
                    )
                  : UpNextPanel(key: const ValueKey('next'), max: g.focus ? 8 : 4, large: !g.phone),
            ),
          ),
        if (g.side2 != null && t != null)
          Positioned.fromRect(rect: g.side2!, child: const UpNextPanel(max: 6, large: true)),
      ],
    );
  }
}

enum StagePanel { none, lyrics, upNext }

class _StageArt extends ConsumerWidget {
  const _StageArt({required this.track, required this.size, required this.engine, required this.pulse});
  final Track? track;
  final double size;
  final VisualizerEngine engine;
  final bool pulse;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    final radius = size < 140 ? Radii.artCard : Radii.artHero;
    final art = AnimatedSwitcher(
      duration: Motion.slow,
      switchInCurve: Motion.emphasized,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: ScaleTransition(scale: Tween(begin: 0.97, end: 1.0).animate(a), child: child),
      ),
      child: Artwork(
        key: ValueKey(track?.coverId ?? track?.album),
        coverId: track?.coverId,
        size: size,
        radius: radius,
        shadow: true,
        seed: track?.album,
      ),
    );
    return Semantics(
      label: track == null ? 'Nothing playing' : 'Artwork for ${track!.title}. Tap to ${playing ? 'pause' : 'play'}.',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: track == null ? null : () => ref.read(playerProvider.notifier).toggle(),
        child: AnimatedScale(
          scale: playing || track == null ? 1 : 0.94,
          duration: Motion.slow,
          curve: Motion.soft,
          // The pulse repaints every frame: its own layer, with the artwork cached inside it, so
          // only a transform changes and the rest of the stage's content stays put.
          child: pulse
              ? RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: engine,
                    builder: (context, child) => Transform.scale(scale: 1 + 0.015 * engine.bass, child: child),
                    child: RepaintBoundary(child: art),
                  ),
                )
              : art,
        ),
      ),
    );
  }
}

class _Meta extends StatelessWidget {
  const _Meta({required this.track, required this.geometry});
  final Track? track;
  final StageGeometry geometry;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final g = geometry;
    final track = this.track;
    final align = g.centered ? CrossAxisAlignment.center : CrossAxisAlignment.start;
    final textAlign = g.centered ? TextAlign.center : TextAlign.start;
    final shadow = [Shadow(color: Colors.black.withValues(alpha: 0.45), blurRadius: 18)];
    final small = g.focus || g.mode == StageMode.phoneLandscape;
    return Column(
      crossAxisAlignment: align,
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: g.focus && g.mode != StageMode.phoneLandscape
          ? MainAxisAlignment.center
          : MainAxisAlignment.start,
      children: [
        AnimatedSwitcher(
          duration: Motion.medium,
          layoutBuilder: (cur, prev) =>
              Stack(alignment: g.centered ? Alignment.topCenter : Alignment.topLeft, children: [...prev, ?cur]),
          child: Text(
            track?.title ?? 'Nothing playing',
            key: ValueKey(track?.id),
            maxLines: small && g.phone ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            textAlign: textAlign,
            style: t.display.copyWith(
              fontSize: g.titleSize,
              height: 1.08,
              fontWeight: FontWeight.w800,
              letterSpacing: -g.titleSize * 0.025,
              color: c.textPrimary,
              shadows: shadow,
            ),
          ),
        ),
        SizedBox(height: small ? 2 : 6),
        if (track != null)
          Text(
            g.focus && !g.phone
                ? track.artist
                : dotJoin([track.artist, if (!g.phone || g.mode == StageMode.phoneLandscape) track.album]),
            maxLines: g.focus && !g.phone ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            textAlign: textAlign,
            style: t.title.copyWith(
              fontSize: g.artistSize,
              fontWeight: FontWeight.w600,
              color: c.textPrimary.withValues(alpha: 0.72),
              shadows: shadow,
            ),
          ),
        if (track != null && g.focus && !g.phone) ...[
          const SizedBox(height: 2),
          Text(
            dotJoin([track.album, track.year?.toString()]),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: t.bodySmall.copyWith(color: c.textPrimary.withValues(alpha: 0.55)),
          ),
        ],
      ],
    );
  }
}

/// The next few songs as big rows; tapping one plays it.
class UpNextPanel extends ConsumerWidget {
  const UpNextPanel({super.key, this.max = 4, this.large = true});
  final int max;
  final bool large;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final s = ref.watch(playerProvider);
    final p = ref.read(playerProvider.notifier);
    final next = [for (var i = s.index + 1; i < s.queue.length && i <= s.index + max; i++) (i, s.queue[i].track)];
    final art = large ? 64.0 : 52.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: Space.sm, bottom: Space.md),
          child: Text('UP NEXT', style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.6))),
        ),
        if (next.isEmpty)
          Padding(
            padding: const EdgeInsets.all(Space.sm),
            child: Text(
              'Nothing after this song. Autoplay keeps the music going when it’s on.',
              style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.6)),
            ),
          ),
        for (final (i, track) in next)
          Pressable(
            onTap: () => p.jump(i),
            borderRadius: Radii.circular(Radii.md),
            builder: (context, hovered, child) => AnimatedContainer(
              duration: Motion.fast,
              decoration: BoxDecoration(
                color: hovered ? Colors.white.withValues(alpha: 0.07) : Colors.transparent,
                borderRadius: Radii.circular(Radii.md),
              ),
              child: child,
            ),
            child: Padding(
              padding: const EdgeInsets.all(Space.sm),
              child: Row(
                children: [
                  Artwork(coverId: track.coverId, size: art, radius: Radii.artSmall + 2, seed: track.album),
                  const SizedBox(width: Space.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: (large ? t.titleLarge : t.bodyStrong).copyWith(fontSize: large ? 19 : 15),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.62)),
                        ),
                      ],
                    ),
                  ),
                  if (large)
                    Text(
                      formatDuration(Duration(milliseconds: track.durationMs)),
                      style: t.numeric.copyWith(color: c.textPrimary.withValues(alpha: 0.5)),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
