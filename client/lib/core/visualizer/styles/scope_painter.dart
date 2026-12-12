// Scope (classic): a glowing oscilloscope trace across the stage, in the spirit of the old
// desktop players' "scope" visuals. The trace is built from the spectrum (each group of bands
// is a sine at its own pitch, so bass makes long swells and treble fine ripples), and the
// last few traces linger as an afterglow. In the middle of the stage, or the free strip under
// the title on phones; it fades right down behind lyrics or up next.
//
// Photosensitivity: the traces are thin lines; their brightness follows the slow glow.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/palette.dart';
import 'styles.dart';

class ScopePainter extends VisualizerPainter {
  ScopePainter({required super.engine, required super.colors, super.focus, super.intensity});

  static const points = 180;

  /// Traces kept for the afterglow (one added about every 40 ms).
  static const trails = 7;
  static const _groups = 8;

  @override
  VisualizerStyle get style => VisualizerStyle.scope;

  final _hist = List.generate(trails, (_) => Float32List(points));
  int _head = 0;
  int _filled = 0;
  double _since = 1;
  final _trace = Float32List(points);
  final _phase = Float64List(_groups);
  final _path = Path();
  final _glowPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true
    ..blendMode = BlendMode.plus;
  final _linePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true
    ..blendMode = BlendMode.plus;
  final _trailPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2
    ..isAntiAlias = true
    ..blendMode = BlendMode.plus;

  Size? _shaderSize;
  VisualColors? _shaderColors;
  List<Rect>? _shaderText;
  (double, double)? _lane;

  void _shaders(Size size, VisualColors c, double top, double bottom) {
    if (_shaderSize == size && _shaderColors == c && identical(_shaderText, text) && _lane == (top, bottom)) return;
    _shaderSize = size;
    _shaderColors = c;
    _shaderText = text;
    _lane = (top, bottom);
    Shader across(Color a, Color b) => textMaskedShader(
      size.width,
      top,
      bottom,
      [a.withValues(alpha: 0), a, b, a, a.withValues(alpha: 0)],
      const [0, 0.1, 0.5, 0.9, 1],
    );
    _glowPaint.shader = across(c.primary, c.secondary);
    _linePaint.shader = across(c.spark, Color.lerp(c.spark, Colors.white, 0.5)!);
    _trailPaint.shader = across(c.secondary, c.primary);
  }

  void _build(double dt) {
    final e = engine;
    const tau = math.pi * 2;
    for (var g = 0; g < _groups; g++) {
      _phase[g] += dt * (0.8 + g * 0.9) * (0.6 + e.level) * tau * 0.35;
    }
    // Amplitudes per group of four bands, gently compressed so quiet parts still move.
    final amp = List<double>.generate(_groups, (g) {
      var s = 0.0;
      for (var b = g * 4; b < g * 4 + 4; b++) {
        s += e.bands[b];
      }
      return math.pow(s / 4, 0.8).toDouble() / (1 + g * 0.35);
    });
    var total = 0.0;
    for (final a in amp) {
      total += a;
    }
    final norm = total > 1 ? 1 / total : 1.0;
    for (var i = 0; i < points; i++) {
      final u = i / (points - 1);
      final window = math.pow(math.sin(math.pi * u), 0.6).toDouble();
      var y = 0.0;
      for (var g = 0; g < _groups; g++) {
        y += amp[g] * math.sin(tau * (1.2 + g * 2.1) * u + _phase[g]);
      }
      _trace[i] = (y * norm * window).clamp(-1.0, 1.0);
    }
  }

  void _addPath(Path p, Float32List ys, double cy, double half, double w) {
    p.reset();
    final step = w / (points - 1);
    p.moveTo(0, cy - ys[0] * half);
    for (var i = 1; i < points; i++) {
      final x0 = (i - 1) * step;
      final y0 = cy - ys[i - 1] * half;
      final y1 = cy - ys[i] * half;
      p.quadraticBezierTo(x0, y0, x0 + step / 2, (y0 + y1) / 2);
    }
    p.lineTo(w, cy - ys[points - 1] * half);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final e = engine;
    final dt = frameDt();
    final w = size.width;
    final h = size.height;
    final f = focus;
    final band = f != null && f.width > w * 0.6 ? floorBand(size, min: 56) : null;
    final top = band?.top ?? h * 0.3;
    final bottom = band?.bottom ?? h * 0.7;
    final cy = (top + bottom) / 2;
    final half = (bottom - top) / 2 * 0.92;
    _shaders(size, colors.value, top, bottom);
    _build(dt);
    _since += dt;
    if (_since >= 0.04) {
      _since = 0;
      _hist[_head].setAll(0, _trace);
      _head = (_head + 1) % trails;
      _filled = math.min(trails, _filled + 1);
    }
    final a = intensity.clamp(0.0, 1.0);
    final bright = 0.55 + 0.45 * e.glow;
    // The afterglow: older traces fainter.
    for (var k = 1; k <= _filled; k++) {
      final ys = _hist[(_head - k + trails * 2) % trails];
      _addPath(_path, ys, cy, half, w);
      _trailPaint.color = Color.fromRGBO(255, 255, 255, (0.32 * (1 - k / (trails + 1)) * a * bright).clamp(0.0, 1.0));
      canvas.drawPath(_path, _trailPaint);
    }
    _addPath(_path, _trace, cy, half, w);
    // A wide faint stroke under a thin bright one reads as a glowing beam (no blur filter).
    _glowPaint
      ..strokeWidth = 7 + 5 * e.glow
      ..color = Color.fromRGBO(255, 255, 255, (0.22 * a * bright).clamp(0.0, 1.0));
    canvas.drawPath(_path, _glowPaint);
    _linePaint
      ..strokeWidth = 2.2 + (e.calm ? 0 : 0.8 * e.beat)
      ..color = Color.fromRGBO(255, 255, 255, (0.95 * a).clamp(0.0, 1.0));
    canvas.drawPath(_path, _linePaint);
  }

  /// The lane (its top and bottom) at the last paint (tests).
  @visibleForTesting
  (double, double)? get debugLane => _lane;
}
