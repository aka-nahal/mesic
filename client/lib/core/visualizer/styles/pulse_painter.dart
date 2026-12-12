// Pulse: the spectrum as a mirrored silhouette across the stage, the lows in the middle and
// the highs out at the edges, in three layers: a quick bright core, a body, and a slow outer
// echo that trails behind it, which gives the shape depth as the music moves. It sits in
// the middle of the stage, or in the free strip under the title when the artwork fills a
// phone's width. Behind lyrics or up next it fades right down (baked into its gradients).
//
// Photosensitivity: the bands shape it, but its total area follows the engine's
// slope-limited glow; the beat only thickens the thin core.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/palette.dart';
import '../signal.dart';
import 'styles.dart';

class PulsePainter extends VisualizerPainter {
  PulsePainter({required super.engine, required super.colors, super.focus, super.intensity});

  static const points = 112;
  static const layers = 3;

  /// Half the lane's height a full band reaches, per layer (outer echo, body, core).
  static const _reach = [1.0, 0.66, 0.3];
  static const _alphas = [0.26, 0.4, 0.62];

  /// How slowly each layer lets go (seconds): the echo trails, the core is instant.
  static const _release = [0.42, 0.14, 0.0];

  @override
  VisualizerStyle get style => VisualizerStyle.pulse;

  final _shape = List.generate(layers, (_) => Float32List(points));
  final _raw = Float32List(points);
  final _paths = List.generate(layers, (_) => Path());
  // Layered normally (not added together): three bright layers on top of each other would
  // add up to a flat white core.
  final _fill = List.generate(layers, (_) => Paint()..isAntiAlias = true);
  final _line = Paint()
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
    final sets = [
      [c.secondary, c.primary, c.secondary],
      [c.primary, c.glow.withValues(alpha: 1), c.primary],
      [c.spark, Color.lerp(c.spark, Colors.white, 0.35)!, c.spark],
    ];
    for (var k = 0; k < layers; k++) {
      final s = sets[k];
      _fill[k].shader = textMaskedShader(
        size.width,
        top,
        bottom,
        [s[0].withValues(alpha: 0), s[0], s[1], s[2], s[2].withValues(alpha: 0)],
        const [0, 0.12, 0.5, 0.88, 1],
      );
    }
    _line.shader = textMaskedShader(
      size.width,
      top,
      bottom,
      [c.spark.withValues(alpha: 0), c.spark, c.spark.withValues(alpha: 0)],
      const [0, 0.5, 1],
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final e = engine;
    final dt = wallDt();
    final w = size.width;
    final h = size.height;
    // The lane: the middle of the stage, or the free strip under a phone's title.
    final f = focus;
    final band = f != null && f.width > w * 0.6 ? floorBand(size, min: 56) : null;
    var top = band?.top ?? h * 0.22;
    var bottom = band?.bottom ?? h * 0.78;
    // A title just above or below narrows the lane instead of dimming it all along.
    final mid0 = (top + bottom) / 2;
    final keep = (bottom - top) * 0.55;
    for (final t in text) {
      if (t.top >= bottom || t.bottom <= top) continue;
      if (t.top > mid0 && t.top - 8 - top >= keep) bottom = t.top - 8;
      if (t.bottom < mid0 && bottom - t.bottom - 8 >= keep) top = t.bottom + 8;
    }
    final cy = (top + bottom) / 2;
    final half = (bottom - top) / 2;
    _shaders(size, colors.value, top, bottom);

    // The shape: lows in the middle, highs at the edges, tapered to nothing at the sides, with a
    // slow shimmer so a held chord still breathes.
    var sum = 0.0;
    for (var i = 0; i < points; i++) {
      final u = i / (points - 1);
      final d = (2 * u - 1).abs();
      final v = catmullRom(e.bands, math.pow(d, 0.85) * (kVisualizerBands - 1));
      final taper = math.pow(math.sin(math.pi * u), 0.55).toDouble();
      final shimmer = 1 + 0.06 * math.sin(u * 19 + e.time * 2.1) * (0.3 + e.level);
      final x = (v * taper * shimmer).clamp(0.0, 1.0);
      _raw[i] = x;
      sum += x;
    }
    // The total from the slow glow (a large area never pumps at the beat).
    final mean = sum / points;
    final cap = 0.1 + 0.55 * e.glow;
    final k = mean > cap ? cap / mean : 1.0;

    final a = intensity.clamp(0.0, 1.0);
    final step = w / (points - 1);
    for (var layer = 0; layer < layers; layer++) {
      final s = _shape[layer];
      final rel = _release[layer];
      final kr = rel <= 0 ? 1.0 : 1 - math.exp(-dt / rel);
      for (var i = 0; i < points; i++) {
        final target = _raw[i] * k;
        s[i] = target >= s[i] ? target : s[i] + (target - s[i]) * kr;
      }
      // The core swells a little on the beat (thin: a small area).
      final reach = half * _reach[layer] * (layer == layers - 1 ? 1 + 0.25 * e.beat : 1.0);
      const floor = 1.2; // a hairline even in silence, so the shape never vanishes mid-song
      final path = _paths[layer]..reset();
      path.moveTo(0, cy - floor);
      for (var i = 0; i < points - 1; i++) {
        final y0 = cy - floor - s[i] * reach;
        final y1 = cy - floor - s[i + 1] * reach;
        path.quadraticBezierTo(i * step, y0, (i + 0.5) * step, (y0 + y1) / 2);
      }
      path.lineTo(w, cy - floor);
      path.lineTo(w, cy + floor);
      for (var i = points - 1; i > 0; i--) {
        final y0 = cy + floor + s[i] * reach;
        final y1 = cy + floor + s[i - 1] * reach;
        path.quadraticBezierTo(i * step, y0, (i - 0.5) * step, (y0 + y1) / 2);
      }
      path.lineTo(0, cy + floor);
      path.close();
      _fill[layer].color = Color.fromRGBO(255, 255, 255, _alphas[layer] * a);
      canvas.drawPath(path, _fill[layer]);
    }
    _line.color = Color.fromRGBO(255, 255, 255, (0.35 + 0.3 * e.glow) * a);
    canvas.drawLine(Offset(0, cy), Offset(w, cy), _line);
  }

  /// The lane (its top and bottom) at the last paint (tests).
  @visibleForTesting
  (double, double)? get debugLane => _lane;
}
