// Ribbons: three silk ribbons drifting across the middle of the stage. The lows swing the
// first, the mids the second, the highs the third; loudness speeds them up, and the slow,
// slope-limited glow thickens them (a bright area that size must never pump at the beat).
// When the artwork fills the width (phones) they flow through the free strip between the title
// and the controls. Behind lyrics or up next they fade right down, baked into their gradients,
// so the text costs nothing per frame.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/palette.dart';
import 'styles.dart';

class RibbonsPainter extends VisualizerPainter {
  RibbonsPainter({required super.engine, required super.colors, super.focus, super.intensity});

  static const points = 96;
  static const ribbons = 3;
  static const strands = 4;

  /// How far a ribbon reaches from the lane's centre, in lane units (the stage height).
  static const reachUnits = 0.31;

  @override
  VisualizerStyle get style => VisualizerStyle.ribbons;

  // Phase per ribbon and sine component, and their speeds (0.15-0.6 rad/s).
  final _phase = Float64List(ribbons * 3);
  static const _speed = [0.15, 0.38, 0.6, 0.22, 0.45, 0.31, 0.27, 0.52, 0.18];
  static const _freq = [1.0, 2.3, 3.7, 0.8, 1.9, 3.1, 1.3, 2.7, 4.2];
  static const _alphas = [0.55, 0.45, 0.35];
  static const _thick = [1.25, 1.0, 0.75];
  static const _offsets = [-0.05, 0.0, 0.06];

  final _top = Float32List(points);
  final _bottom = Float32List(points);
  final _paths = List.generate(ribbons, (_) => Path());
  final _strandPaths = List.generate(ribbons, (_) => Path());
  final _fill = List.generate(
    ribbons,
    (_) => Paint()
      ..isAntiAlias = true
      ..blendMode = BlendMode.plus,
  );
  final _strandPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.9
    ..isAntiAlias = true
    ..blendMode = BlendMode.plus;

  Size? _shaderSize;
  VisualColors? _shaderColors;
  List<Rect>? _shaderText;
  (double, double)? _shaderLane;

  void _shaders(Size size, VisualColors c, double laneTop, double laneBottom) {
    if (_shaderSize == size &&
        _shaderColors == c &&
        identical(_shaderText, text) &&
        _shaderLane == (laneTop, laneBottom)) {
      return;
    }
    _shaderSize = size;
    _shaderColors = c;
    _shaderText = text;
    _shaderLane = (laneTop, laneBottom);
    final sets = [
      [c.primary, c.secondary, c.primary],
      [c.secondary, c.glow.withValues(alpha: 1), c.secondary],
      [c.spark, c.primary, c.secondary],
    ];
    for (var k = 0; k < ribbons; k++) {
      _fill[k].shader = _masked(
        size.width,
        laneTop,
        laneBottom,
        [sets[k][0].withValues(alpha: 0), sets[k][0], sets[k][1], sets[k][2], sets[k][2].withValues(alpha: 0)],
        const [0, 0.14, 0.5, 0.86, 1],
      );
    }
    _strandPaint.shader = _masked(
      size.width,
      laneTop,
      laneBottom,
      [c.spark.withValues(alpha: 0), c.spark, c.spark.withValues(alpha: 0)],
      const [0, 0.5, 1],
    );
  }

  /// A horizontal gradient of [colors] at [stops] across [width], dipped to
  /// [VisualizerPainter.textDim] behind the text that crosses the lane.
  Shader _masked(double width, double laneTop, double laneBottom, List<Color> colors, List<double> stops) {
    final at = <double>{...stops};
    const f = VisualizerPainter.textFeather;
    for (final t in text) {
      if (t.top >= laneBottom || t.bottom <= laneTop) continue;
      for (final x in [
        t.left - f,
        t.left - f * 2 / 3,
        t.left - f / 3,
        t.left,
        t.right,
        t.right + f / 3,
        t.right + f * 2 / 3,
        t.right + f,
      ]) {
        if (x > 0 && x < width) at.add(x / width);
      }
    }
    final pos = at.toList()..sort();
    Color base(double u) {
      for (var i = 1; i < stops.length; i++) {
        if (u <= stops[i]) {
          final span = stops[i] - stops[i - 1];
          return Color.lerp(colors[i - 1], colors[i], span <= 0 ? 1 : (u - stops[i - 1]) / span)!;
        }
      }
      return colors.last;
    }

    final out = [
      for (final u in pos)
        () {
          final c = base(u);
          final x = u * width;
          return c.withValues(alpha: c.a * textFade(x, laneTop, x, laneBottom));
        }(),
    ];
    return LinearGradient(colors: out, stops: pos).createShader(Rect.fromLTWH(0, 0, width, 1));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final e = engine;
    final dt = frameDt();
    final w = size.width;
    final h = size.height;
    // The lane: the middle of the stage, or the free strip under a phone's title.
    final f = focus;
    final band = f != null && f.width > w * 0.6 ? floorBand(size, min: 64) : null;
    var laneTop = band?.top ?? h * (0.5 - reachUnits);
    var laneBottom = band?.bottom ?? h * (0.5 + reachUnits);
    // Text just above or below the lane (a title under the cover) narrows it rather than
    // dimming the ribbons along its whole width; text across the middle (lyrics) dims them.
    final c0 = (laneTop + laneBottom) / 2;
    final keep = (laneBottom - laneTop) * 0.6;
    for (final t in text) {
      if (t.top >= laneBottom || t.bottom <= laneTop) continue;
      if (t.top > c0 && t.top - 8 - laneTop >= keep) laneBottom = t.top - 8;
      if (t.bottom < c0 && laneBottom - t.bottom - 8 >= keep) laneTop = t.bottom + 8;
    }
    final unit = (laneBottom - laneTop) / (reachUnits * 2);
    final mid = (laneTop + laneBottom) / 2;
    _shaders(size, colors.value, laneTop, laneBottom);
    final speedUp = 1 + 0.5 * e.level;
    for (var i = 0; i < _phase.length; i++) {
      _phase[i] += _speed[i] * speedUp * dt;
    }
    final a = intensity.clamp(0.0, 1.0);
    final step = w / (points - 1);
    // In a phone's strip the ribbons braid closer and run fuller, so they read as silk, not lines.
    final spread = band == null ? 1.0 : 0.4;
    final body = band == null ? 1.0 : 1.8;
    for (var k = 0; k < ribbons; k++) {
      final drive = k == 0 ? e.bass : (k == 1 ? e.mid : e.treble);
      final cy = mid + unit * _offsets[k] * spread;
      final amp = unit * (0.035 + 0.15 * drive) * (band == null ? 1.0 : 0.85);
      final th = unit * (0.018 + 0.075 * e.glow) * _thick[k] * body;
      final p0 = _phase[k * 3];
      final p1 = _phase[k * 3 + 1];
      final p2 = _phase[k * 3 + 2];
      final f0 = _freq[k * 3];
      final f1 = _freq[k * 3 + 1];
      final f2 = _freq[k * 3 + 2];
      for (var i = 0; i < points; i++) {
        final u = i / (points - 1);
        final x = u * math.pi * 2;
        final y =
            cy + amp * (0.6 * math.sin(x * f0 + p0) + 0.28 * math.sin(x * f1 + p1) + 0.12 * math.sin(x * f2 + p2));
        // Tapered ends and a slow twist along the length.
        final t = th * (0.25 + 0.75 * math.sin(math.pi * u)) * (0.55 + 0.45 * math.sin(x * 0.9 + p1 * 1.3));
        _top[i] = y - t / 2;
        _bottom[i] = y + t / 2;
      }
      final path = _paths[k]..reset();
      path.moveTo(0, _top[0]);
      for (var i = 0; i < points - 1; i++) {
        path.quadraticBezierTo(i * step, _top[i], (i + 0.5) * step, (_top[i] + _top[i + 1]) / 2);
      }
      path.lineTo(w, _top[points - 1]);
      path.lineTo(w, _bottom[points - 1]);
      for (var i = points - 1; i > 0; i--) {
        path.quadraticBezierTo(i * step, _bottom[i], (i - 0.5) * step, (_bottom[i] + _bottom[i - 1]) / 2);
      }
      path.lineTo(0, _bottom[0]);
      path.close();
      _fill[k].color = Color.fromRGBO(255, 255, 255, _alphas[k] * a);
      canvas.drawPath(path, _fill[k]);

      // Silk: a few fine strands inside the ribbon.
      final s = _strandPaths[k]..reset();
      for (var n = 1; n <= strands; n++) {
        final q = n / (strands + 1);
        s.moveTo(0, _top[0] + (_bottom[0] - _top[0]) * q);
        for (var i = 0; i < points - 1; i += 2) {
          final j = math.min(points - 1, i + 2);
          s.quadraticBezierTo(
            (i + 1) * step,
            _top[i + 1] + (_bottom[i + 1] - _top[i + 1]) * q,
            j * step,
            _top[j] + (_bottom[j] - _top[j]) * q,
          );
        }
      }
      _strandPaint.color = Color.fromRGBO(255, 255, 255, 0.22 * a);
      canvas.drawPath(s, _strandPaint);
    }
  }

  /// The ribbons' lane (its top and bottom) at the last paint (tests).
  @visibleForTesting
  (double, double)? get debugLane => _shaderLane;
}
