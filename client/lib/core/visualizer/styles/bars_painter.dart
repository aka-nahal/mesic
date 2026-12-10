// Bars: 48 capsules across the stage on a log axis (lows left), with falling peak caps that
// catch the beat and a faint reflection under the baseline. Where they would stand behind the
// opaque artwork they split around it, so no band is ever hidden.
//
// Photosensitivity: the bands give the shape, but the bars' total area follows the engine's
// slope-limited glow, so a large bright area never pumps at the beat.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/palette.dart';
import '../signal.dart';
import 'styles.dart';

class BarsPainter extends VisualizerPainter {
  BarsPainter({required super.engine, required super.colors, super.focus, super.avoid, super.intensity});

  /// Gap kept on each side of the artwork when the bars split around it.
  static const gapAround = 20.0;

  static const count = 48;

  /// Baseline and reach as parts of the stage height.
  static const baselineAt = 0.78;
  static const reach = 0.34;

  @override
  VisualizerStyle get style => VisualizerStyle.bars;

  final _peak = Float32List(count);
  final _hold = Float32List(count);
  final _vel = Float32List(count);
  final _x = Float32List(count);
  final _v = Float32List(count);
  final _bars = Path();
  final _reflection = Path();
  final _caps = Path();
  final _barPaint = Paint()..isAntiAlias = true;
  final _reflectionPaint = Paint()..isAntiAlias = true;
  final _capPaint = Paint()..isAntiAlias = true;
  final _capGlow = Paint()
    ..isAntiAlias = true
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);

  Size? _shaderSize;
  VisualColors? _shaderColors;
  double? _shaderBase;
  double? _shaderReach;

  void _shaders(Size size, VisualColors c, double baseline, double maxH) {
    if (_shaderSize == size && _shaderColors == c && _shaderBase == baseline && _shaderReach == maxH) return;
    _shaderSize = size;
    _shaderColors = c;
    _shaderBase = baseline;
    _shaderReach = maxH;
    _barPaint.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [c.spark, c.primary, c.secondary],
      stops: const [0, 0.35, 1],
    ).createShader(Rect.fromLTRB(0, baseline - maxH, size.width, baseline));
    _reflectionPaint.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [c.secondary.withValues(alpha: 0.18), c.secondary.withValues(alpha: 0)],
    ).createShader(Rect.fromLTRB(0, baseline, size.width, baseline + maxH * 0.4));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final e = engine;
    final dt = frameDt();
    final colors = this.colors.value;
    final w = size.width;
    final h = size.height;
    final f = focusIn(size);
    final av = avoid;
    // A small artwork (lyrics focus) sits at the top: the bars keep to the bottom.
    final small = f.shortestSide < size.shortestSide * 0.25;
    // With the title right under the cover, the bars stand on the cover's baseline instead,
    // so they never run behind the text.
    final onCover = !small && av != null && av.top >= f.bottom && av.top < h * baselineAt;
    final baseline = onCover ? math.max(f.bottom, av.top - 10) : h * baselineAt;
    // Never up into the top bar.
    final maxH = math.max(h * 0.08, math.min(h * reach, baseline - topIn(size) - 12));
    _shaders(size, colors, baseline, maxH);
    _debugBaseline = baseline;
    _debugTop = baseline - maxH;

    // Lay the bars out left to right over the free width: around the artwork when it stands
    // in their way, or straight across.
    final margin = math.max(16.0, w * 0.04);
    final blocked = !small && f.top < baseline && f.bottom > baseline - maxH;
    final aL = margin;
    var aR = w - margin;
    var bL = w - margin;
    final bR = w - margin;
    if (blocked) {
      aR = math.min(aR, f.left - gapAround);
      bL = math.max(margin, f.right + gapAround);
    }
    var wa = math.max(0.0, aR - aL);
    var wb = math.max(0.0, bR - bL);
    // A sliver beside the cover is not worth a few squeezed bars.
    final minSide = (wa + wb) / count * 4;
    if (wa < minSide) wa = 0;
    if (wb < minSide) wb = 0;
    if (wa + wb <= 0) wa = w - margin * 2; // no room either side: straight across
    final na = wb == 0 ? count : (wa == 0 ? 0 : (count * wa / (wa + wb)).round().clamp(1, count - 1));
    final slotA = na == 0 ? double.infinity : wa / na;
    final slotB = na == count ? double.infinity : wb / (count - na);
    final slot = math.min(slotA, slotB);
    final bw = slot * (1 - 0.22);
    for (var j = 0; j < count; j++) {
      _x[j] = j < na ? aL + j * slotA + (slotA - bw) / 2 : bL + (j - na) * slotB + (slotB - bw) / 2;
    }

    // The shape from the fast bands; the total from the slow glow.
    var sum = 0.0;
    for (var j = 0; j < count; j++) {
      final v = catmullRom(e.bands, j / (count - 1) * (kVisualizerBands - 1));
      _v[j] = v;
      sum += v;
    }
    final mean = sum / count;
    final cap = 0.12 + 0.6 * e.glow;
    final k = mean > cap ? cap / mean : 1.0;

    final radius = Radius.circular(bw / 2);
    // Caps fall at 1.8 stage heights per second², in units of the bar reach.
    final gravity = 1.8 * h / maxH;
    _bars.reset();
    _reflection.reset();
    _caps.reset();
    for (var j = 0; j < count; j++) {
      final v = _v[j] * k;
      final x = _x[j];
      final bh = math.max(bw, v * maxH);
      _bars.addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, baseline - bh, bw, bh), radius));
      if (!onCover) {
        _reflection.addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, baseline + 6, bw, bh * 0.4), radius));
      }

      if (v >= _peak[j]) {
        _peak[j] = v;
        _hold[j] = 0.3;
        _vel[j] = 0;
      } else if (_hold[j] > 0) {
        _hold[j] -= dt;
      } else {
        _vel[j] += gravity * dt;
        _peak[j] = math.max(v, _peak[j] - _vel[j] * dt);
      }
      final capY = baseline - math.max(bw, _peak[j] * maxH) - 7;
      _caps.addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, capY, bw, 3), const Radius.circular(1.5)));
    }
    final a = intensity.clamp(0.0, 1.0);
    _barPaint.color = Color.fromRGBO(255, 255, 255, 0.86 * a);
    canvas.drawPath(_bars, _barPaint);
    _reflectionPaint.color = Color.fromRGBO(255, 255, 255, a);
    canvas.drawPath(_reflection, _reflectionPaint);
    if (e.beat > 0.05) {
      _capGlow.color = colors.spark.withValues(alpha: 0.6 * e.beat * a);
      canvas.drawPath(_caps, _capGlow);
    }
    _capPaint.color = colors.spark.withValues(alpha: (0.55 + 0.45 * e.beat) * a);
    canvas.drawPath(_caps, _capPaint);
  }

  /// Left edges of the bars at the last paint (tests).
  @visibleForTesting
  List<double> get debugBarLefts => List.of(_x);

  /// The baseline and the highest a bar could reach at the last paint (tests).
  @visibleForTesting
  (double, double) get debugSpan => (_debugBaseline, _debugTop);
  double _debugBaseline = 0;
  double _debugTop = 0;
}
