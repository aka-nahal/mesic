// Halo: 128 fine rays around the artwork, lows at the bottom and highs at the top on both
// sides, on a slowly turning sweep of the cover's colours, with a soft glow behind. Rays that
// would cross the top of the stage (its top bar) ease off before it; above a title under the
// cover the ring fades out, through a layer only as tall as the fade.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/palette.dart';
import '../signal.dart';
import 'styles.dart';

class HaloPainter extends VisualizerPainter {
  HaloPainter({
    required super.engine,
    required super.colors,
    super.focus,
    super.avoid,
    super.intensity,
    this.accent = false,
  });

  /// The Now Playing accent: rays and glow only, shorter rays.
  final bool accent;

  static const rays = 128;

  @override
  VisualizerStyle get style => VisualizerStyle.halo;

  final _rays = Path();
  final _outline = Path();
  final _tipX = Float32List(rays);
  final _tipY = Float32List(rays);
  final _rayPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;
  final _outlinePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;
  final _glowPaint = Paint();
  final _fadePaint = Paint()..blendMode = BlendMode.dstIn;
  final _layerPaint = Paint();
  double? _fadeFrom;
  double? _fadeTo;

  Shader? _sweep;
  Shader? _glow;
  VisualColors? _shaderColors;
  Rect? _shaderFocus;

  void _shaders(VisualColors c, Rect f, double r0) {
    if (_shaderColors == c && _shaderFocus == f) return;
    _shaderColors = c;
    _shaderFocus = f;
    _sweep = SweepGradient(
      colors: [c.primary, c.secondary, c.spark, c.secondary, c.primary],
      stops: const [0, 0.3, 0.5, 0.7, 1],
    ).createShader(Rect.fromCircle(center: Offset.zero, radius: r0 * 2));
    final glow = c.glow;
    _glow = RadialGradient(
      colors: [
        glow.withValues(alpha: 0),
        glow,
        glow.withValues(alpha: glow.a * 0.35),
        glow.withValues(alpha: 0),
      ],
      stops: const [0.32, 0.55, 0.78, 1],
    ).createShader(Rect.fromCircle(center: f.center, radius: r0 * 1.6));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final e = engine;
    final f = focusIn(size);
    final side = f.shortestSide;
    final c = f.center;
    final r0 = 0.62 * side;
    final r = r0 * (1 + 0.02 * e.beat);
    final colors = this.colors.value;
    _shaders(colors, f, r0);

    // Soft glow behind the cover; brightness only through the slow, slope-limited glow.
    _glowPaint
      ..shader = _glow
      ..color = Color.fromRGBO(255, 255, 255, ((0.30 + 0.12 * e.glow) * intensity).clamp(0.0, 1.0));
    canvas.drawCircle(c, r0 * 1.6, _glowPaint);

    final rot = e.time * 0.02 * math.pi * 2;
    final lenScale = accent ? 0.12 : 0.22;
    final base = accent ? 4.0 : 6.0;
    // The stage's top bar (or the window's edge): rays going up stay below it.
    final top = accent ? double.negativeInfinity : topIn(size) + 4;

    _rays.reset();
    var highest = double.infinity;
    for (var i = 0; i < rays; i++) {
      final phi = i / rays;
      final d = phi <= 0.5 ? phi * 2 : (1 - phi) * 2; // 0 at the bottom, 1 at the top
      final v = catmullRom(e.bands, d * (kVisualizerBands - 1));
      var len = base + v * lenScale * side;
      // On screen the ray points along (cos, sin) of pi/2 + phi * 2pi: its y part is cos(2 pi phi).
      final up = -math.cos(phi * math.pi * 2);
      if (up > 0.05) len = _ease(len, (c.dy - top) / up - r);
      highest = math.min(highest, c.dy - up * (r + len));
      // Rays stay put on screen; the canvas turns underneath for the gradient.
      final a = math.pi / 2 + phi * math.pi * 2 - rot;
      final cx = math.cos(a);
      final sy = math.sin(a);
      _rays
        ..moveTo(cx * r, sy * r)
        ..lineTo(cx * (r + len), sy * (r + len));
      _tipX[i] = cx * (r + len);
      _tipY[i] = sy * (r + len);
    }
    _debugHighest = highest;
    if (!accent) {
      // A smooth closed line through the tips (midpoint quadratic curves).
      _outline.reset();
      const n = rays;
      _outline.moveTo((_tipX[n - 1] + _tipX[0]) / 2, (_tipY[n - 1] + _tipY[0]) / 2);
      for (var i = 0; i < n; i++) {
        final j = (i + 1) % n;
        _outline.quadraticBezierTo(_tipX[i], _tipY[i], (_tipX[i] + _tipX[j]) / 2, (_tipY[i] + _tipY[j]) / 2);
      }
      _outline.close();
    }
    _rayPaint
      ..shader = _sweep
      ..strokeWidth = math.max(1.0, math.pi * 2 * r / rays * 0.3)
      ..color = Color.fromRGBO(255, 255, 255, (0.92 * intensity + 0.08).clamp(0.0, 1.0));
    _outlinePaint
      ..shader = _sweep
      ..color = Color.fromRGBO(255, 255, 255, 0.5 * intensity);

    void ring() {
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(rot);
      canvas.drawPath(_rays, _rayPaint);
      if (!accent) canvas.drawPath(_outline, _outlinePaint);
      canvas.restore();
    }

    // The title sits right under the cover: the ring fades out before it reaches the text.
    final outer = r * 1.02 + base + lenScale * side;
    final av = avoid;
    final fade =
        av != null && av.top >= f.bottom && av.top < c.dy + outer && av.left < c.dx + outer && av.right > c.dx - outer;
    if (!fade) {
      ring();
      return;
    }
    final y1 = math.max(f.bottom + 8, av.top - 6);
    final y0 = f.bottom - (y1 - f.bottom) * 0.5;
    final wide = outer + 8;
    // Above the fade, as is.
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(c.dx - wide, c.dy - wide, c.dx + wide, y0));
    ring();
    canvas.restore();
    // The fade band only: a layer a few dozen pixels tall, faded with a cached gradient.
    final band = Rect.fromLTRB(c.dx - wide, y0, c.dx + wide, y1);
    if (_fadeFrom != y0 || _fadeTo != y1) {
      _fadeFrom = y0;
      _fadeTo = y1;
      _fadePaint.shader = ui.Gradient.linear(Offset(0, y0), Offset(0, y1), const [
        Color(0xFFFFFFFF),
        Color(0x00FFFFFF),
      ]);
    }
    canvas.save();
    canvas.clipRect(band);
    canvas.saveLayer(band, _layerPaint);
    ring();
    canvas.drawRect(band, _fadePaint);
    canvas.restore();
    canvas.restore();
  }

  /// The highest ray tip at the last paint, on the canvas (tests).
  @visibleForTesting
  double get debugHighestTip => _debugHighest;
  double _debugHighest = 0;

  /// [len] eased off so it never passes [room] (a soft knee, no flat top).
  static double _ease(double len, double room) {
    if (room <= 0) return 0;
    final knee = room * 0.6;
    if (len <= knee) return len;
    final x = 2 * (len - knee) / (room - knee);
    if (x > 20) return room;
    final t = math.exp(x);
    return knee + (room - knee) * (t - 1) / (t + 1);
  }
}
