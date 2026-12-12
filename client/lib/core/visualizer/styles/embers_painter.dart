// Embers: glowing sparks rising from the bottom of the stage, thickest around the artwork.
// Loudness sets how many rise, the mids how fast, the highs add tiny bright sparks and a beat
// lets out a small burst. One pooled particle set, drawn in a single atlas call.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/palette.dart';
import 'styles.dart';

class EmbersPainter extends VisualizerPainter {
  EmbersPainter({required super.engine, required super.colors, super.focus, super.intensity, this.capacity = 360})
    : _x = Float32List(capacity),
      _y = Float32List(capacity),
      _vx = Float32List(capacity),
      _vy = Float32List(capacity),
      _life = Float32List(capacity),
      _max = Float32List(capacity),
      _size = Float32List(capacity),
      _phase = Float32List(capacity),
      _kind = Uint8List(capacity),
      _xform = Float32List(capacity * 4),
      _rects = Float32List(capacity * 4),
      _colors = Int32List(capacity);

  /// Most particles alive at once (160 in battery saver).
  final int capacity;

  static const _sprite = 64.0;

  @override
  VisualizerStyle get style => VisualizerStyle.embers;

  final Float32List _x, _y, _vx, _vy, _life, _max, _size, _phase;
  final Uint8List _kind; // 0 primary, 1 secondary, 2 spark
  final Float32List _xform, _rects;
  final Int32List _colors;
  int _n = 0;
  double _spawn = 0;
  double _sparks = 0;
  bool _beatLatch = false;
  bool _warmed = false;
  final _rng = math.Random(7);
  final _paint = Paint()
    ..blendMode = BlendMode.plus
    ..filterQuality = FilterQuality.low;
  final _fallback = Paint()..isAntiAlias = true;
  // RGB of the primary, secondary and spark colours (alpha goes on per particle, no Color objects).
  final _rgb = Int32List(3);
  VisualColors? _rgbFor;
  static ui.Image? _dot;

  /// A soft round dot: bright core, wide halo.
  static ui.Image? _spriteImage() {
    if (_dot != null) return _dot;
    try {
      final rec = ui.PictureRecorder();
      const r = _sprite / 2;
      Canvas(rec).drawCircle(
        const Offset(r, r),
        r,
        Paint()
          ..shader = const RadialGradient(
            colors: [Color(0xFFFFFFFF), Color(0xCCFFFFFF), Color(0x26FFFFFF), Color(0x00FFFFFF)],
            stops: [0, 0.16, 0.42, 1],
          ).createShader(Rect.fromCircle(center: const Offset(r, r), radius: r)),
      );
      final pic = rec.endRecording();
      _dot = pic.toImageSync(_sprite.toInt(), _sprite.toInt());
      pic.dispose();
    } catch (_) {
      _dot = null;
    }
    return _dot;
  }

  void _emit(Size size, Rect f, {double speed = 1, bool spark = false}) {
    if (_n >= capacity) return;
    final i = _n++;
    final w = size.width;
    // Most rise around the artwork, the rest anywhere along the bottom.
    double x;
    if (_rng.nextDouble() < 0.6) {
      final g = (_rng.nextDouble() + _rng.nextDouble() + _rng.nextDouble() - 1.5) / 1.5;
      x = f.center.dx + g * w * 0.35;
    } else {
      x = _rng.nextDouble() * w;
    }
    _x[i] = x;
    // They rise from the top of the controls (never through them); a quarter fade in
    // mid-air over the lower two thirds, so the field fills the stage.
    final floor = _floor(size);
    final top = topIn(size);
    final h = floor - top;
    _y[i] = !spark && _rng.nextDouble() < 0.25 ? top + h * (0.35 + _rng.nextDouble() * 0.6) : floor - 4;
    _vx[i] = (_rng.nextDouble() - 0.5) * 16;
    _vy[i] = (0.05 + _rng.nextDouble() * 0.11) * size.height * speed * (spark ? 1.6 : 1);
    _max[i] = _life[i] = spark ? 1.2 + _rng.nextDouble() * 1.4 : 3 + _rng.nextDouble() * 3.5;
    final bucket = _rng.nextInt(3);
    _size[i] = spark ? 1.6 : const [2.4, 3.8, 5.6][bucket] * (0.85 + _rng.nextDouble() * 0.3);
    _phase[i] = _rng.nextDouble() * math.pi * 2;
    _kind[i] = spark ? 2 : (_rng.nextDouble() < 0.62 ? 0 : 1);
  }

  void _step(Size size, Rect f, double dt) {
    final e = engine;
    final calm = e.calm;
    _spawn += (20 + 140 * e.level) * dt * (calm ? 0.6 : 1);
    while (_spawn >= 1) {
      _spawn -= 1;
      _emit(size, f);
    }
    if (e.treble > 0.3) {
      _sparks += (e.treble - 0.3) * 40 * dt;
      while (_sparks >= 1) {
        _sparks -= 1;
        _emit(size, f, spark: true);
      }
    }
    if (!calm && e.beat > 0.95 && !_beatLatch) {
      for (var k = 0; k < 24; k++) {
        _emit(size, f, speed: 1.3);
      }
    }
    _beatLatch = e.beat > 0.95;
    final rise = 0.6 + e.mid;
    final t = e.time;
    var i = 0;
    while (i < _n) {
      _life[i] -= dt;
      if (_life[i] <= 0 || _y[i] < topIn(size) - 20) {
        final last = --_n;
        if (i != last) {
          _x[i] = _x[last];
          _y[i] = _y[last];
          _vx[i] = _vx[last];
          _vy[i] = _vy[last];
          _life[i] = _life[last];
          _max[i] = _max[last];
          _size[i] = _size[last];
          _phase[i] = _phase[last];
          _kind[i] = _kind[last];
        }
        continue;
      }
      final sway = math.sin(t * 0.9 + _phase[i]) * 14 + math.sin(t * 2.3 + _phase[i] * 1.7) * 6;
      _x[i] += (_vx[i] + sway) * dt;
      _y[i] -= _vy[i] * rise * dt;
      i++;
    }
  }

  /// Heights of the live sparks at the last paint (tests).
  @visibleForTesting
  List<double> get debugYs => [for (var i = 0; i < _n; i++) _y[i]];

  /// Where the sparks start: the top of the controls, or the bottom of the canvas.
  double _floor(Size size) => math.min(size.height, bounds?.bottom ?? size.height);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final f = focusIn(size);
    var dt = frameDt();
    if (!_warmed) {
      _warmed = true;
      // Start mid-flight (and give thumbnails a full field) rather than from an empty stage.
      for (var k = 0; k < 90; k++) {
        _step(size, f, 1 / 30);
      }
      dt = 0;
    }
    _step(size, f, dt);
    final c = colors.value;
    if (_rgbFor != c) {
      _rgbFor = c;
      _rgb[0] = c.primary.toARGB32() & 0xFFFFFF;
      _rgb[1] = c.secondary.toARGB32() & 0xFFFFFF;
      _rgb[2] = c.spark.toARGB32() & 0xFFFFFF;
    }
    final a = intensity.clamp(0.0, 1.0);
    final sprite = _spriteImage();
    final anyText = text.isNotEmpty;
    for (var i = 0; i < _n; i++) {
      final age = _max[i] - _life[i];
      final env = math.min(1.0, math.min(age / 0.4, _life[i] / (_max[i] * 0.45)));
      final x = _x[i];
      final y = _y[i];
      // Sparks behind lyrics or the title fade right down.
      final halo = _size[i] * 3;
      final fade = anyText ? textFade(x - halo, y - halo, x + halo, y + halo) : 1.0;
      // Fade in off the controls' edge and out under the top bar.
      final floor = _floor(size);
      final top = topIn(size);
      final edges = math.min(1.0, math.min((floor - y) / 36, (y - top) / 48)).clamp(0.0, 1.0);
      final alpha = (env * 0.9 * a * fade * edges).clamp(0.0, 1.0);
      _colors[i] = ((alpha * 255).round() << 24) | _rgb[_kind[i]];
      // Halo about three times the core: the sprite's core is a sixth of its width.
      final scale = _size[i] * 6 / _sprite;
      final j = i * 4;
      _xform[j] = scale;
      _xform[j + 1] = 0;
      _xform[j + 2] = x - _sprite / 2 * scale;
      _xform[j + 3] = y - _sprite / 2 * scale;
      _rects[j] = 0;
      _rects[j + 1] = 0;
      _rects[j + 2] = _sprite;
      _rects[j + 3] = _sprite;
    }
    if (_n == 0) return;
    if (sprite != null) {
      canvas.drawRawAtlas(
        sprite,
        Float32List.sublistView(_xform, 0, _n * 4),
        Float32List.sublistView(_rects, 0, _n * 4),
        Int32List.sublistView(_colors, 0, _n),
        BlendMode.modulate,
        null,
        _paint,
      );
    } else {
      for (var i = 0; i < _n; i++) {
        _fallback.color = Color(_colors[i]);
        canvas.drawCircle(Offset(_x[i], _y[i]), _size[i], _fallback);
      }
    }
  }
}
