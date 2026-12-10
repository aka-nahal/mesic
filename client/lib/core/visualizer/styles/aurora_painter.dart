// Aurora: a full-stage fragment shader (shaders/aurora.frag) that replaces the backdrop. Large
// stages render it at half resolution and scale it up; the soft image hides the difference.
// The half-resolution image is only re-rendered every other frame (the curtains drift slowly),
// which halves the offscreen renders and their texture allocations.
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_color_utilities/material_color_utilities.dart' show Hct;
import 'package:material_ui/material_ui.dart';

import '../../theme/palette.dart';
import 'styles.dart';

/// Loads the shader once. Null where it can't (old GPUs, tests): Aurora then falls back to
/// Ribbons over the artwork backdrop.
abstract final class AuroraShader {
  static Future<ui.FragmentProgram?>? _program;
  static ui.FragmentProgram? _loaded;

  /// Tests take the fallback path.
  @visibleForTesting
  static bool debugDisable = !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  static ui.FragmentProgram? get loaded => debugDisable ? null : _loaded;

  static Future<ui.FragmentProgram?> load() {
    if (debugDisable) return SynchronousFuture(null);
    return _program ??= () async {
      try {
        return _loaded = await ui.FragmentProgram.fromAsset('shaders/aurora.frag');
      } catch (e) {
        debugPrint('Aurora shader unavailable: $e');
        return null;
      }
    }();
  }
}

final auroraProgramProvider = FutureProvider<ui.FragmentProgram?>((ref) => AuroraShader.load());

class AuroraPainter extends VisualizerPainter {
  AuroraPainter({
    required super.engine,
    required super.colors,
    super.focus,
    super.intensity,
    required ui.FragmentProgram program,
  }) : _shader = program.fragmentShader();

  /// Above this many pixels the shader runs at half resolution.
  static const halfResAbove = 1.5e6;

  @override
  VisualizerStyle get style => VisualizerStyle.aurora;

  final ui.FragmentShader _shader;
  final _paint = Paint();
  final _imagePaint = Paint()..filterQuality = FilterQuality.low;
  ui.Image? _image;
  int _frame = 0;
  double _phase = 0;
  double _slowMid = 0;
  VisualColors? _forColors;
  final _uColors = List<double>.filled(12, 0);

  /// Full-field colours stay at chroma 55 or less (photosensitivity), dark sky from the second hue.
  void _colours(VisualColors c) {
    if (_forColors == c) return;
    _forColors = c;
    List<double> soft(Color x, double tone) {
      final h = Hct.fromInt(x.toARGB32());
      final out = Color(Hct.from(h.hue, math.max(math.min(h.chroma, 55), 30), tone).toInt());
      return [out.r, out.g, out.b];
    }

    final sky = Hct.fromInt(c.secondary.toARGB32());
    final base = Color(Hct.from(sky.hue, math.min(sky.chroma, 24), 7).toInt());
    _uColors.setAll(0, [...soft(c.primary, 62), ...soft(c.secondary, 52), ...soft(c.glow, 58), base.r, base.g, base.b]);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final e = engine;
    final dt = frameDt();
    _slowMid += (e.mid - _slowMid) * (1 - math.exp(-dt / 1.0));
    _phase += dt * (0.55 + 0.9 * _slowMid);
    _colours(colors.value);
    final half = size.width * size.height > halfResAbove;
    final w = half ? (size.width / 2).ceilToDouble() : size.width;
    final h = half ? (size.height / 2).ceilToDouble() : size.height;
    var i = 0;
    _shader
      ..setFloat(i++, w)
      ..setFloat(i++, h)
      ..setFloat(i++, _phase)
      ..setFloat(i++, e.bass)
      ..setFloat(i++, _slowMid)
      ..setFloat(i++, e.treble)
      ..setFloat(i++, e.glow);
    for (final v in _uColors) {
      _shader.setFloat(i++, v);
    }
    _shader.setFloat(i++, e.calm ? 1 : 0);
    _paint.shader = _shader;
    if (!half) {
      _image?.dispose();
      _image = null;
      canvas.drawRect(Offset.zero & size, _paint);
      return;
    }
    var image = _image;
    final stale = image == null || image.width != w.toInt() || image.height != h.toInt();
    if (stale || (_frame++ & 1) == 0) {
      final rec = ui.PictureRecorder();
      Canvas(rec).drawRect(Rect.fromLTWH(0, 0, w, h), _paint);
      final picture = rec.endRecording();
      image = picture.toImageSync(w.toInt(), h.toInt());
      picture.dispose();
      _image?.dispose();
      _image = image;
    }
    canvas.drawImageRect(image, Rect.fromLTWH(0, 0, w, h), Offset.zero & size, _imagePaint);
  }

  @override
  void dispose() {
    _image?.dispose();
    _image = null;
    _shader.dispose();
    super.dispose();
  }
}
