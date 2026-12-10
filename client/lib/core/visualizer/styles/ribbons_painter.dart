// Ribbons: three silk ribbons drifting across the middle of the stage. The lows swing the
// first, the mids the second, the highs the third; loudness speeds them up, and the slow,
// slope-limited glow thickens them (a bright area that size must never pump at the beat).
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../theme/palette.dart';
import 'styles.dart';

class RibbonsPainter extends VisualizerPainter {
  RibbonsPainter({required super.engine, required super.colors, super.focus, super.intensity});

  static const points = 96;
  static const ribbons = 3;
  static const strands = 4;

  @override
  VisualizerStyle get style => VisualizerStyle.ribbons;

  // Phase per ribbon and sine component, and their speeds (0.15-0.6 rad/s).
  final _phase = Float64List(ribbons * 3);
  static const _speed = [0.15, 0.38, 0.6, 0.22, 0.45, 0.31, 0.27, 0.52, 0.18];
  static const _freq = [1.0, 2.3, 3.7, 0.8, 1.9, 3.1, 1.3, 2.7, 4.2];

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

  void _shaders(Size size, VisualColors c) {
    if (_shaderSize == size && _shaderColors == c) return;
    _shaderSize = size;
    _shaderColors = c;
    final rect = Offset.zero & size;
    final sets = [
      [c.primary, c.secondary, c.primary],
      [c.secondary, c.glow.withValues(alpha: 1), c.secondary],
      [c.spark, c.primary, c.secondary],
    ];
    for (var k = 0; k < ribbons; k++) {
      _fill[k].shader = LinearGradient(
        colors: [sets[k][0].withValues(alpha: 0), sets[k][0], sets[k][1], sets[k][2], sets[k][2].withValues(alpha: 0)],
        stops: const [0, 0.14, 0.5, 0.86, 1],
      ).createShader(rect);
    }
    _strandPaint.shader = LinearGradient(colors: [c.spark.withValues(alpha: 0), c.spark, c.spark.withValues(alpha: 0)])
        .createShader(rect);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final e = engine;
    final dt = frameDt();
    final w = size.width;
    final h = size.height;
    _shaders(size, colors.value);
    final speedUp = 1 + 0.5 * e.level;
    for (var i = 0; i < _phase.length; i++) {
      _phase[i] += _speed[i] * speedUp * dt;
    }
    final drive = [e.bass, e.mid, e.treble];
    const alphas = [0.55, 0.45, 0.35];
    const thick = [1.25, 1.0, 0.75];
    const offsets = [-0.05, 0.0, 0.06];
    final a = intensity.clamp(0.0, 1.0);
    for (var k = 0; k < ribbons; k++) {
      final cy = h * (0.5 + offsets[k]);
      final amp = h * (0.035 + 0.15 * drive[k]);
      final th = h * (0.018 + 0.075 * e.glow) * thick[k];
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
      final step = w / (points - 1);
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
      _fill[k].color = Color.fromRGBO(255, 255, 255, alphas[k] * a);
      canvas.drawPath(path, _fill[k]);

      // Silk: a few fine strands inside the ribbon.
      final s = _strandPaths[k]..reset();
      for (var n = 1; n <= strands; n++) {
        final f = n / (strands + 1);
        double at(int i) => _top[i] + (_bottom[i] - _top[i]) * f;
        s.moveTo(0, at(0));
        for (var i = 0; i < points - 1; i += 2) {
          final j = math.min(points - 1, i + 2);
          s.quadraticBezierTo((i + 1) * step, at(i + 1), j * step, at(j));
        }
      }
      _strandPaint.color = Color.fromRGBO(255, 255, 255, 0.22 * a);
      canvas.drawPath(s, _strandPaint);
    }
  }
}
