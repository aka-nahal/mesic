// Kaleido (classic): a kaleidoscope around the cover in the spirit of the old desktop players'
// swirling visuals. One petal, shaped by the spectrum (lows near the middle, highs at the
// tips), is mirrored into sixteen slices that slowly turn; the last few petals linger as
// trails, and the colours drift around the palette's hue. It fills the stage between the top
// bar and the controls, and fades right down behind text.
//
// Photosensitivity: the whole field's brightness follows the slow, slope-limited glow; the
// beat only nudges the petals' size a little, never their brightness.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../signal.dart';
import 'styles.dart';

class KaleidoPainter extends VisualizerPainter {
  KaleidoPainter({required super.engine, required super.colors, super.focus, super.intensity, bool powerSave = false})
    : segments = powerSave ? 6 : 8,
      trails = powerSave ? 3 : 6;

  /// Mirror pairs around the circle (each pair is two mirrored slices).
  final int segments;

  /// Earlier petals kept as trails.
  final int trails;

  static const _steps = 28;

  @override
  VisualizerStyle get style => VisualizerStyle.kaleido;

  final List<Path> _hist = [];
  final List<double> _histRot = [];
  final List<double> _histHue = [];
  double _since = 1;
  final _paint = Paint()
    ..isAntiAlias = true
    ..blendMode = BlendMode.plus;
  final _edge = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.3
    ..isAntiAlias = true
    ..blendMode = BlendMode.plus;

  Path _petal(double reach) {
    final e = engine;
    final wedge = math.pi / segments;
    final p = Path();
    // Outer edge from the slice's centre line out along the spectrum, then back along an
    // inner edge shaped by the mirror image of the spectrum.
    for (var i = 0; i <= _steps; i++) {
      final u = i / _steps;
      final v = catmullRom(e.bands, u * (kVisualizerBands - 1));
      final r = reach * (0.22 + 0.72 * v) * (1 + (e.calm ? 0 : 0.04 * e.beat));
      final th = u * wedge;
      final o = Offset(math.cos(th) * r, math.sin(th) * r);
      i == 0 ? p.moveTo(o.dx, o.dy) : p.lineTo(o.dx, o.dy);
    }
    for (var i = _steps; i >= 0; i--) {
      final u = i / _steps;
      final v = catmullRom(e.bands, (1 - u) * (kVisualizerBands - 1));
      final r = reach * (0.08 + 0.3 * v);
      final th = u * wedge * 0.85;
      p.lineTo(math.cos(th) * r, math.sin(th) * r);
    }
    p.close();
    return p;
  }

  Color _hue(Color base, double shift, double light) {
    final h = HSLColor.fromColor(base);
    return h.withHue((h.hue + shift) % 360).withSaturation(math.max(0.8, h.saturation)).withLightness(light).toColor();
  }

  void _draw(Canvas canvas, Path petal, double rot, Color fill, Color edge, double alpha) {
    _paint.color = fill.withValues(alpha: alpha);
    _edge.color = edge.withValues(alpha: (alpha * 1.6).clamp(0.0, 1.0));
    final step = math.pi * 2 / segments;
    for (var k = 0; k < segments; k++) {
      canvas.save();
      canvas.rotate(rot + k * step);
      canvas.drawPath(petal, _paint);
      canvas.drawPath(petal, _edge);
      canvas.scale(1, -1);
      canvas.drawPath(petal, _paint);
      canvas.drawPath(petal, _edge);
      canvas.restore();
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final e = engine;
    final dt = frameDt();
    final stage = stageIn(size);
    if (stage.isEmpty) return;
    final c = focusIn(size).center;
    // Far enough to reach the stage's corners.
    var reach = 0.0;
    for (final p in [stage.topLeft, stage.topRight, stage.bottomLeft, stage.bottomRight]) {
      reach = math.max(reach, (p - c).distance);
    }
    reach *= 0.92;
    final rot = e.time * 0.12;
    final hue = e.time * 14;
    final petal = _petal(reach);
    _since += dt;
    if (_since >= 0.09) {
      _since = 0;
      _hist.add(Path.from(petal));
      _histRot.add(rot);
      _histHue.add(hue);
      while (_hist.length > trails) {
        _hist.removeAt(0);
        _histRot.removeAt(0);
        _histHue.removeAt(0);
      }
    }
    final pal = colors.value;
    final a = intensity.clamp(0.0, 1.0) * (0.35 + 0.4 * e.glow);
    canvas.save();
    canvas.clipRect(stage);
    canvas.saveLayer(stage, Paint());
    canvas.translate(c.dx, c.dy);
    for (var k = 0; k < _hist.length; k++) {
      final age = (_hist.length - k) / (_hist.length + 1);
      final shift = _histHue[k] + 30;
      _draw(
        canvas,
        _hist[k],
        _histRot[k] - 0.05 * (_hist.length - k),
        _hue(pal.secondary, shift, 0.58),
        _hue(pal.primary, shift, 0.7),
        0.13 * (1 - age) * a,
      );
    }
    _draw(canvas, petal, rot, _hue(pal.primary, hue, 0.62), _hue(pal.spark, hue, 0.78), 0.26 * a);
    canvas.translate(-c.dx, -c.dy);
    dimBehindText(canvas);
    fadeStageEdges(canvas, stage);
    canvas.restore();
    canvas.restore();
  }
}
