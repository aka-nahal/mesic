// Seek bar bound to the player: buffered range, hover/drag growth, times.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../player/player_providers.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import '../util/format.dart';

class SeekBar extends ConsumerStatefulWidget {
  const SeekBar({
    super.key,
    this.showTimes = true,
    this.color,
    this.trackColor,
    this.timesInline = false,
    this.height = 28,
  });

  final bool showTimes;

  /// Times left/right of the bar (desktop player bar) instead of under it.
  final bool timesInline;
  final Color? color;
  final Color? trackColor;
  final double height;

  @override
  ConsumerState<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends ConsumerState<SeekBar> {
  double? _drag;
  bool _hover = false;

  void _seekTo(double fraction, Duration duration) {
    ref.read(playerProvider.notifier).seek(duration * fraction.clamp(0.0, 1.0));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final pos = ref.watch(playerPositionProvider);
    final remote = ref.watch(remoteNowPlayingProvider); // another device plays (Connect)
    final enabled = remote != null ? remote.track != null : ref.watch(playerProvider.select((s) => s.hasTrack));
    final d = pos.duration;
    final frac = _drag ?? pos.progress;
    final buffered = d.inMilliseconds <= 0 ? 0.0 : (pos.buffered.inMilliseconds / d.inMilliseconds).clamp(0.0, 1.0);
    // Mesic: progress is brand pink unless a caller tints it (e.g. over artwork).
    final active = widget.color ?? c.accent;
    final shown = _drag != null ? d * _drag! : pos.position;
    final timeStyle = t.numeric.copyWith(
      fontSize: 11.5,
      color: (widget.color ?? c.textPrimary).withValues(alpha: 0.65),
    );

    // Screen readers: a slider that moves in the arrow keys' 5-second steps.
    Duration stepped(int seconds) {
      final to = pos.position + Duration(seconds: seconds);
      return to < Duration.zero
          ? Duration.zero
          : to > d
          ? d
          : to;
    }

    final canStep = enabled && d > Duration.zero;
    String spoken(Duration at) => '${formatDuration(at)} of ${formatDuration(d)}';
    void step(int seconds) => ref.read(playerProvider.notifier).seek(stepped(seconds));

    final slider = LayoutBuilder(
      builder: (context, box) {
        double f(Offset local) => (local.dx / box.maxWidth).clamp(0.0, 1.0);
        final grown = _drag != null || _hover;
        return MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: enabled ? (e) => _seekTo(f(e.localPosition), d) : null,
            onHorizontalDragStart: enabled ? (e) => setState(() => _drag = f(e.localPosition)) : null,
            onHorizontalDragUpdate: enabled ? (e) => setState(() => _drag = f(e.localPosition)) : null,
            onHorizontalDragEnd: enabled
                ? (_) {
                    final v = _drag;
                    setState(() => _drag = null);
                    if (v != null) _seekTo(v, d);
                  }
                : null,
            onHorizontalDragCancel: () => setState(() => _drag = null),
            child: SizedBox(
              width: double.infinity,
              height: widget.height,
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: grown ? 1 : 0),
                duration: Motion.fast,
                builder: (context, g, _) => CustomPaint(
                  painter: _BarPainter(
                    fraction: frac,
                    buffered: buffered,
                    grow: g,
                    active: grown && widget.color == null ? c.accentStrong : active,
                    track: widget.trackColor ?? active.withValues(alpha: 0.18),
                    bufferedColor: active.withValues(alpha: 0.3),
                    thumb: active,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    final bar = Semantics(
      container: true,
      slider: true,
      enabled: canStep,
      label: 'Position in song',
      value: spoken(shown),
      increasedValue: canStep ? spoken(stepped(5)) : null,
      decreasedValue: canStep ? spoken(stepped(-5)) : null,
      onIncrease: canStep ? () => step(5) : null,
      onDecrease: canStep ? () => step(-5) : null,
      child: slider,
    );

    if (!widget.showTimes) return bar;
    if (widget.timesInline) {
      return Row(
        children: [
          SizedBox(
            width: 44,
            child: Text(formatDuration(shown), style: timeStyle, textAlign: TextAlign.right),
          ),
          const SizedBox(width: Space.sm),
          Expanded(child: bar),
          const SizedBox(width: Space.sm),
          SizedBox(width: 44, child: Text(formatDuration(d), style: timeStyle)),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        bar,
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(formatDuration(shown), style: timeStyle),
            Text('-${formatDuration(d - shown)}', style: timeStyle),
          ],
        ),
      ],
    );
  }
}

class _BarPainter extends CustomPainter {
  _BarPainter({
    required this.fraction,
    required this.buffered,
    required this.grow,
    required this.active,
    required this.track,
    required this.bufferedColor,
    required this.thumb,
  });
  final double fraction;
  final double buffered;
  final double grow;
  final Color active;
  final Color track;
  final Color bufferedColor;
  final Color thumb;

  @override
  void paint(Canvas canvas, Size size) {
    final h = 4 + 2 * grow;
    final y = size.height / 2;
    final r = Radius.circular(h / 2);
    RRect seg(double from, double to) =>
        RRect.fromRectAndRadius(Rect.fromLTRB(size.width * from, y - h / 2, size.width * to, y + h / 2), r);
    canvas.drawRRect(seg(0, 1), Paint()..color = track);
    if (buffered > 0) canvas.drawRRect(seg(0, buffered), Paint()..color = bufferedColor);
    canvas.drawRRect(seg(0, fraction), Paint()..color = active);
    final thumbR = 6.5 * grow;
    if (thumbR > 0.5) {
      final center = Offset(size.width * fraction, y);
      canvas.drawCircle(center, thumbR + 2, Paint()..color = Colors.black.withValues(alpha: 0.18 * grow));
      canvas.drawCircle(center, thumbR, Paint()..color = thumb);
    }
  }

  @override
  bool shouldRepaint(_BarPainter o) =>
      o.fraction != fraction || o.buffered != buffered || o.grow != grow || o.active != active || o.track != track;
}

/// Thin, non-interactive progress line (mini player).
class ProgressLine extends ConsumerWidget {
  const ProgressLine({super.key, this.color, this.height = 2});
  final Color? color;
  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(playerPositionProvider.select((p) => p.progress));
    final col = color ?? context.colors.accent;
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned.fill(child: ColoredBox(color: col.withValues(alpha: 0.15))),
          FractionallySizedBox(
            widthFactor: p,
            child: ColoredBox(color: col),
          ),
        ],
      ),
    );
  }
}
