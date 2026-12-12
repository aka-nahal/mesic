// Tunnel (classic): rings shaped by the spectrum fly out from behind the cover towards the
// viewer, in the spirit of the old desktop players' warp visuals. Louder music sends them
// out more often and the mids speed them up; each ring keeps the shape of the moment it was
// born, so the tunnel's walls are the song's recent history. It fills the stage between the
// top bar and the controls, and fades right down behind text.
//
// Photosensitivity: rings are outlines; their brightness follows the slow glow, and none
// flashes on the beat.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../signal.dart';
import 'styles.dart';

class TunnelPainter extends VisualizerPainter {
  TunnelPainter({required super.engine, required super.colors, super.focus, super.intensity, bool powerSave = false})
    : capacity = powerSave ? 18 : 32,
      _z = Float32List(powerSave ? 18 : 32),
      _energy = Float32List(powerSave ? 18 : 32),
      _turn = Float32List(powerSave ? 18 : 32),
      _shape = Float32List((powerSave ? 18 : 32) * kVisualizerBands);

  final int capacity;
  static const _sides = 48;

  @override
  VisualizerStyle get style => VisualizerStyle.tunnel;

  final Float32List _z, _energy, _turn, _shape;
  int _n = 0;
  double _spawn = 0;
  int _born = 0;
  bool _warmed = false;
  final _path = Path();
  final _paint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true
    ..blendMode = BlendMode.plus;
  final _glow = Paint()
    ..style = PaintingStyle.stroke
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true
    ..blendMode = BlendMode.plus;
  final _xs = Float32List(_sides);
  final _ys = Float32List(_sides);

  void _emit() {
    if (_n >= capacity) return;
    final i = _n++;
    final e = engine;
    _z[i] = 0;
    _energy[i] = e.level;
    _turn[i] = (_born++ % 2 == 0 ? 1 : -1) * (0.4 + (_born % 5) * 0.08);
    _shape.setRange(i * kVisualizerBands, (i + 1) * kVisualizerBands, e.bands);
  }

  void _step(double dt) {
    final e = engine;
    _spawn += dt * (2.2 + 6 * e.level);
    while (_spawn >= 1) {
      _spawn -= 1;
      _emit();
    }
    final speed = 0.2 + 0.45 * e.mid;
    var i = 0;
    while (i < _n) {
      _z[i] += dt * speed;
      if (_z[i] >= 1) {
        final last = --_n;
        if (i != last) {
          _z[i] = _z[last];
          _energy[i] = _energy[last];
          _turn[i] = _turn[last];
          _shape.setRange(i * kVisualizerBands, (i + 1) * kVisualizerBands, _shape, last * kVisualizerBands);
        }
        continue;
      }
      i++;
    }
  }

  /// Ring depths at the last paint, nearest last (tests).
  @visibleForTesting
  List<double> get debugDepths => [for (var i = 0; i < _n; i++) _z[i]];

  @override
  void paint(Canvas canvas, Size size) {
    final e = engine;
    var dt = frameDt();
    final stage = stageIn(size);
    if (stage.isEmpty) return;
    if (!_warmed) {
      _warmed = true;
      for (var k = 0; k < 60; k++) {
        _step(1 / 30);
      }
      dt = 0;
    }
    _step(dt);
    final f = focusIn(size);
    final t = e.time;
    final c = f.center + Offset(math.sin(t * 0.31) * 14, math.cos(t * 0.23) * 10);
    var reach = 0.0;
    for (final p in [stage.topLeft, stage.topRight, stage.bottomLeft, stage.bottomRight]) {
      reach = math.max(reach, (p - c).distance);
    }
    final pal = colors.value;
    final hues = [pal.primary, pal.secondary, pal.spark];
    final a = intensity.clamp(0.0, 1.0) * (0.45 + 0.4 * e.glow);
    final bands = Float32List(kVisualizerBands);
    canvas.save();
    canvas.clipRect(stage);
    canvas.saveLayer(stage, Paint());
    // Far rings first, so nearer ones draw over them.
    final order = List<int>.generate(_n, (i) => i)..sort((x, y) => _z[x].compareTo(_z[y]));
    for (final i in order) {
      final z = _z[i];
      final r = reach * (0.03 + 0.97 * math.pow(z, 2.2));
      final rot = _turn[i] * z * 1.4 + t * 0.05;
      bands.setRange(0, kVisualizerBands, _shape, i * kVisualizerBands);
      for (var k = 0; k < _sides; k++) {
        final u = k / _sides;
        // Lows on the right and left, highs at top and bottom: a symmetric shape.
        final d = (math.cos(u * math.pi * 2)).abs();
        final v = catmullRom(bands, (1 - d) * (kVisualizerBands - 1));
        final rr = r * (1 + 0.22 * v);
        final th = u * math.pi * 2 + rot;
        _xs[k] = c.dx + math.cos(th) * rr;
        _ys[k] = c.dy + math.sin(th) * rr;
      }
      // A smooth closed curve through the points (midpoint quadratics), not a jagged polygon.
      _path
        ..reset()
        ..moveTo((_xs[_sides - 1] + _xs[0]) / 2, (_ys[_sides - 1] + _ys[0]) / 2);
      for (var k = 0; k < _sides; k++) {
        final j = (k + 1) % _sides;
        _path.quadraticBezierTo(_xs[k], _ys[k], (_xs[k] + _xs[j]) / 2, (_ys[k] + _ys[j]) / 2);
      }
      _path.close();
      final life = math.pow(math.sin(math.pi * z), 0.8).toDouble();
      final alpha = (life * (0.3 + 0.6 * _energy[i]) * a).clamp(0.0, 1.0);
      final width = 1.2 + 5 * z * z;
      // A wide faint stroke under the line: a glowing ring without a blur filter.
      _glow
        ..strokeWidth = width * 4
        ..color = hues[i % 3].withValues(alpha: alpha * 0.18);
      canvas.drawPath(_path, _glow);
      _paint
        ..strokeWidth = width
        ..color = hues[i % 3].withValues(alpha: alpha);
      canvas.drawPath(_path, _paint);
    }
    dimBehindText(canvas);
    fadeStageEdges(canvas, stage);
    canvas.restore();
    canvas.restore();
  }
}
