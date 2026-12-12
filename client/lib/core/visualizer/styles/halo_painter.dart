// Halo: 128 fine rays around the artwork, lows at the bottom and highs at the top on both
// sides, on a slowly turning sweep of the cover's colours, with a soft glow behind. Rays that
// would cross the top of the stage (its top bar) or reach lyrics beside the cover ease off
// before them; above a title under the cover the rays fade out one by one (no offscreen
// layer), and nothing crosses into the title.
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

  static const rays = 96;

  @override
  VisualizerStyle get style => VisualizerStyle.halo;

  // Ray segments (x0, y0, x1, y1 per ray) for one drawRawPoints call: no path to stroke.
  final _rays = Float32List(rays * 4);
  final _outline = Path();
  final _tipX = Float32List(rays);
  final _tipY = Float32List(rays);
  final _fade = Float32List(rays);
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
    final base = accent ? 4.0 : 6.0;
    // Rays reach at most to the screen's sides (a phone's cover leaves little room beside it):
    // every ray is scaled alike so the ring stays round instead of flattening at the edges.
    final room = accent ? double.infinity : math.min(c.dx, size.width - c.dx) - r0 * 1.02 - base - 6;
    final lenScale = math.max(0.04, math.min(accent ? 0.12 : 0.22, room / side));
    // The stage's top bar (or the window's edge): rays going up stay below it.
    final top = accent ? double.negativeInfinity : topIn(size) + 4;
    final outer = r * 1.02 + base + lenScale * side;

    // The title right under the cover: rays fade out over a band above it.
    final av = avoid;
    final fade =
        av != null && av.top >= f.bottom && av.top < c.dy + outer && av.left < c.dx + outer && av.right > c.dx - outer;
    final y1 = fade ? math.max(f.bottom + 8, av.top - 6) : double.infinity;
    final y0 = fade ? f.bottom - (y1 - f.bottom) * 0.5 : double.infinity;

    var highest = double.infinity;
    var faded = 0;
    for (var i = 0; i < rays; i++) {
      final phi = i / rays;
      final d = phi <= 0.5 ? phi * 2 : (1 - phi) * 2; // 0 at the bottom, 1 at the top
      final v = catmullRom(e.bands, d * (kVisualizerBands - 1));
      var len = base + v * lenScale * side;
      // On screen the ray points along (cos, sin) of pi/2 + phi * 2pi: its y part is cos(2 pi phi).
      final down = math.cos(phi * math.pi * 2);
      final across = -math.sin(phi * math.pi * 2);
      final up = -down;
      if (up > 0.05) len = _ease(len, (c.dy - top) / up - r);
      // Lyrics or up next beside the cover: rays ease off before they reach the text.
      for (final t in text) {
        if (identical(t, av) || t == av) continue;
        final y = c.dy + down * r;
        if (y < t.top || y > t.bottom) continue;
        if (across > 0.05 && t.left >= c.dx) len = _ease(len, (t.left - 12 - c.dx) / across - r);
        if (across < -0.05 && t.right <= c.dx) len = _ease(len, (c.dx - t.right - 12) / -across - r);
      }
      highest = math.min(highest, c.dy - up * (r + len));
      // Rays stay put on screen; the canvas turns underneath for the gradient.
      final a = math.pi / 2 + phi * math.pi * 2 - rot;
      final cx = math.cos(a);
      final sy = math.sin(a);
      final j = i * 4;
      _rays[j] = cx * r;
      _rays[j + 1] = sy * r;
      _rays[j + 2] = cx * (r + len);
      _rays[j + 3] = sy * (r + len);
      _tipX[i] = cx * (r + len);
      _tipY[i] = sy * (r + len);
      // How much of the ray shows above the title (its lowest point on screen).
      final low = c.dy + down * (down > 0 ? r + len : r);
      final k = low <= y0 ? 1.0 : (low >= y1 ? 0.0 : 1 - (low - y0) / (y1 - y0));
      _fade[i] = k;
      if (k < 1) faded++;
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
    final rayAlpha = (0.92 * intensity + 0.08).clamp(0.0, 1.0);
    _rayPaint
      ..shader = _sweep
      ..strokeWidth = math.max(1.5, math.pi * 2 * r / rays * 0.42)
      ..color = Color.fromRGBO(255, 255, 255, rayAlpha);
    _outlinePaint
      ..shader = _sweep
      ..color = Color.fromRGBO(255, 255, 255, 0.5 * intensity);

    canvas.save();
    // Nothing reaches into the title; the outline stops where the rays start to fade.
    if (fade) canvas.clipRect(Rect.fromLTRB(c.dx - outer - 8, c.dy - outer - 8, c.dx + outer + 8, y1));
    canvas.translate(c.dx, c.dy);
    canvas.rotate(rot);
    if (faded == 0) {
      canvas.drawRawPoints(ui.PointMode.lines, _rays, _rayPaint);
    } else {
      // Clear rays in one call, the few fading ones one by one.
      final clear = _clearRays(faded);
      if (clear.isNotEmpty) canvas.drawRawPoints(ui.PointMode.lines, clear, _rayPaint);
      for (var i = 0; i < rays; i++) {
        final k = _fade[i];
        if (k >= 1 || k <= 0) continue;
        final j = i * 4;
        _rayPaint.color = Color.fromRGBO(255, 255, 255, rayAlpha * k);
        canvas.drawLine(Offset(_rays[j], _rays[j + 1]), Offset(_rays[j + 2], _rays[j + 3]), _rayPaint);
      }
    }
    if (!accent) {
      if (fade) {
        canvas.restore();
        canvas.save();
        canvas.clipRect(Rect.fromLTRB(c.dx - outer - 8, c.dy - outer - 8, c.dx + outer + 8, y0));
        canvas.translate(c.dx, c.dy);
        canvas.rotate(rot);
      }
      canvas.drawPath(_outline, _outlinePaint);
    }
    canvas.restore();
  }

  final _clear = Float32List(rays * 4);

  /// The rays that show in full, packed for drawRawPoints.
  Float32List _clearRays(int faded) {
    var n = 0;
    for (var i = 0; i < rays; i++) {
      if (_fade[i] < 1) continue;
      final j = i * 4;
      _clear[n] = _rays[j];
      _clear[n + 1] = _rays[j + 1];
      _clear[n + 2] = _rays[j + 2];
      _clear[n + 3] = _rays[j + 3];
      n += 4;
    }
    return Float32List.sublistView(_clear, 0, n);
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
