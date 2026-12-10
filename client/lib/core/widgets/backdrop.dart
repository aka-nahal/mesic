// Album-art-driven animated backdrops: the palette of a cover as a slowly drifting gradient.
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../shell/shell_state.dart';
import '../theme/app_theme.dart';
import '../theme/palette.dart';
import '../theme/tokens.dart';

/// Full-bleed animated gradient from [coverId]'s palette. Colours cross-fade when the cover
/// changes. [fadeToBackground] blends the bottom into the page background (headers).
class ArtworkBackdrop extends ConsumerWidget {
  const ArtworkBackdrop({
    super.key,
    required this.coverId,
    this.child,
    this.fadeToBackground = false,
    this.intensity = 1.0,
    this.animate = true,
  });

  final String? coverId;
  final Widget? child;
  final bool fadeToBackground;

  /// 0..1: how much colour (0.6 for subtle page headers).
  final double intensity;

  /// Drift the blobs (false: hold still and draw no frames).
  final bool animate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette =
        ref.watch(artworkPaletteProvider(coverId)).value ??
        (coverId == null ? ArtworkPalette.brand : PaletteExtractor.cached(coverId!));
    return PaletteBackdrop(
      palette: palette,
      fadeToBackground: fadeToBackground,
      intensity: intensity,
      animate: animate,
      child: child,
    );
  }
}

/// [ArtworkBackdrop] for an already-known palette (null: neutral surface).
class PaletteBackdrop extends StatefulWidget {
  const PaletteBackdrop({
    super.key,
    required this.palette,
    this.child,
    this.fadeToBackground = false,
    this.intensity = 1.0,
    this.animate = true,
  });
  final ArtworkPalette? palette;
  final Widget? child;
  final bool fadeToBackground;
  final double intensity;
  final bool animate;

  @override
  State<PaletteBackdrop> createState() => _PaletteBackdropState();
}

class _PaletteBackdropState extends State<PaletteBackdrop> with SingleTickerProviderStateMixin {
  late final AnimationController _drift = AnimationController(vsync: this, duration: const Duration(seconds: 24));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDrift();
  }

  @override
  void didUpdateWidget(PaletteBackdrop old) {
    super.didUpdateWidget(old);
    if (old.animate != widget.animate) _syncDrift();
  }

  void _syncDrift() {
    final still = !widget.animate || MediaQuery.disableAnimationsOf(context);
    if (still) {
      _drift.stop();
    } else if (!_drift.isAnimating) {
      _drift.repeat();
    }
  }

  @override
  void dispose() {
    _drift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final b = c.brightness;
    final p = widget.palette;
    final base = context.pageColor;
    Color mix(Color? x) => x == null ? base : Color.lerp(base, x, widget.intensity)!;
    final target = _BackdropColors(
      top: mix(p?.backdrop(b)),
      bottom: mix(p?.backdropDeep(b)),
      glow: p == null ? base : Color.lerp(base, p.glow(b), widget.intensity * 0.9)!,
    );
    return TweenAnimationBuilder<_BackdropColors>(
      tween: _BackdropTween(end: target),
      duration: Motion.colour,
      curve: Curves.easeInOut,
      builder: (context, colors, child) =>
          CustomPaint(painter: _BackdropPainter(colors, _drift, widget.fadeToBackground ? base : null), child: child),
      child: widget.child,
    );
  }
}

@immutable
class _BackdropColors {
  const _BackdropColors({required this.top, required this.bottom, required this.glow});
  final Color top;
  final Color bottom;
  final Color glow;

  static _BackdropColors lerp(_BackdropColors a, _BackdropColors b, double t) => _BackdropColors(
    top: Color.lerp(a.top, b.top, t)!,
    bottom: Color.lerp(a.bottom, b.bottom, t)!,
    glow: Color.lerp(a.glow, b.glow, t)!,
  );
}

class _BackdropTween extends Tween<_BackdropColors> {
  _BackdropTween({super.end});
  @override
  _BackdropColors lerp(double t) => _BackdropColors.lerp(begin ?? end!, end!, t);
}

class _BackdropPainter extends CustomPainter {
  _BackdropPainter(this.colors, this.drift, this.fadeTo) : super(repaint: drift);
  final _BackdropColors colors;
  final Animation<double> drift;
  final Color? fadeTo;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // Blobs are larger than the box: keep them inside it.
    canvas.save();
    canvas.clipRect(rect);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [colors.top, colors.bottom],
        ).createShader(rect),
    );
    final t = drift.value * 2 * math.pi;
    final r = size.longestSide;
    void blob(double cx, double cy, double radius, double alpha) {
      final center = Offset(cx * size.width, cy * size.height);
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = RadialGradient(
            colors: [
              colors.glow.withValues(alpha: alpha),
              colors.glow.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: center, radius: radius)),
      );
    }

    blob(0.22 + 0.12 * math.sin(t), 0.18 + 0.08 * math.cos(t * 1.3), r * 0.55, 0.55);
    blob(0.82 + 0.10 * math.cos(t * 0.8), 0.42 + 0.12 * math.sin(t * 1.1), r * 0.45, 0.35);
    blob(0.45 + 0.15 * math.sin(t * 0.6 + 1), 0.85 + 0.05 * math.cos(t), r * 0.4, 0.22);
    if (fadeTo != null) {
      canvas.drawRect(
        rect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [fadeTo!.withValues(alpha: 0), fadeTo!.withValues(alpha: 0.55), fadeTo!],
            stops: const [0.35, 0.72, 1.0],
          ).createShader(rect),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BackdropPainter old) => old.colors != colors || old.fadeTo != fadeTo;
}
