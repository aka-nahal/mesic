// The visualizer styles and their painters. Every painter repaints from the engine (no widget
// rebuilds per frame), keeps its paths, paints and shaders between frames, and only rebuilds a
// shader when the size, the palette or the layout changes.
//
// Text on the stage (title, lyrics, up next) always reads clearly: a painter keeps out of the
// [VisualizerPainter.text] rects where it can, and fades to [VisualizerPainter.textDim] behind
// them where it can't.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/palette.dart';
import '../signal.dart';
import 'aurora_painter.dart';
import 'bars_painter.dart';
import 'embers_painter.dart';
import 'halo_painter.dart';
import 'kaleido_painter.dart';
import 'pulse_painter.dart';
import 'scope_painter.dart';
import 'style_enum.dart';
import 'tunnel_painter.dart';

export 'style_enum.dart';

abstract class VisualizerPainter extends CustomPainter {
  VisualizerPainter({
    required VisualizerEngine engine,
    required ValueListenable<VisualColors> colors,
    Rect? focus,
    Rect? avoid,
    Rect? bounds,
    double intensity = 1,
  }) : this._(engine, colors, focus, avoid, bounds, intensity, _Layout());

  VisualizerPainter._(this.engine, this.colors, this._focus, this._avoid, this._bounds, this._intensity, this._layout)
    : super(repaint: Listenable.merge([engine, colors, _layout]));

  /// What is left of a shape behind text (and how far beside it the fade starts).
  static const textDim = 0.14;
  static const textFeather = 56.0;

  final VisualizerEngine engine;
  final ValueListenable<VisualColors> colors;
  final _Layout _layout;

  /// The artwork's rect on the stage (Halo rings it, Embers rise around it); null: the centre.
  Rect? get focus => _focus;
  Rect? _focus;

  /// Text under the artwork (the stage's title) that a ring around [focus] fades out above.
  Rect? get avoid => _avoid;
  Rect? _avoid;

  /// Where the visuals may reach (below the stage's top bar, above its dock); null: the whole
  /// canvas.
  Rect? get bounds => _bounds;
  Rect? _bounds;

  /// Where text sits (title, lyrics, up next): shapes keep out of these or fade behind them.
  List<Rect> get text => _text;
  List<Rect> _text = const [];

  /// 0..1 overall strength (0.45 for the Now Playing accent).
  double get intensity => _intensity;
  double _intensity;

  /// Moves the layout without a new painter, so falling caps, phases and particles carry on
  /// through a resize or a lyrics toggle.
  void layout({Rect? focus, Rect? avoid, Rect? bounds, List<Rect> text = const [], double intensity = 1}) {
    if (focus == _focus && avoid == _avoid && bounds == _bounds && listEquals(text, _text) && intensity == _intensity) {
      return;
    }
    _focus = focus;
    _avoid = avoid;
    _bounds = bounds;
    _text = List.unmodifiable(text);
    _intensity = intensity;
    _layout.changed();
  }

  /// Frees what the painter holds (called when it is replaced or its view goes away).
  @mustCallSuper
  void dispose() => _layout.dispose();

  VisualizerStyle get style;

  /// Motion the painter keeps itself (falling peak caps) has come to rest. The view keeps
  /// ticking after the engine goes idle until this is true, so nothing freezes mid-air.
  bool get settled => true;

  double _lastTime = double.nan;
  double _lastClock = double.nan;

  /// Animation seconds since this painter last painted (0..0.1); slows with the music.
  double frameDt() {
    final t = engine.time;
    final dt = _lastTime.isNaN ? 0.0 : (t - _lastTime).clamp(0.0, 0.1);
    _lastTime = t;
    return dt;
  }

  /// Real seconds since this painter last painted (0..0.1), for physics that must not slow
  /// down on a pause (falling caps).
  double wallDt() {
    final t = engine.clock;
    final dt = _lastClock.isNaN ? 0.0 : (t - _lastClock).clamp(0.0, 0.1);
    _lastClock = t;
    return dt;
  }

  /// How much of a shape spanning [l]..[r] × [top]..[bottom] may show: 1 clear of the text,
  /// [textDim] behind it, eased over [textFeather] px beside it (vertical overlap only).
  double textFade(double l, double top, double r, double bottom) {
    var k = 1.0;
    for (final t in _text) {
      if (t.top >= bottom || t.bottom <= top) continue;
      final gap = l >= t.right ? l - t.right : (r <= t.left ? t.left - r : 0.0);
      if (gap >= textFeather) continue;
      final x = gap / textFeather;
      final f = textDim + (1 - textDim) * x * x * (3 - 2 * x);
      if (f < k) k = f;
    }
    return k;
  }

  /// A horizontal gradient of [colors] at [stops] across [width], dipped to
  /// [VisualizerPainter.textDim] behind the text that crosses the lane.
  Shader textMaskedShader(double width, double laneTop, double laneBottom, List<Color> colors, List<double> stops) {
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

  /// Inside a saveLayer covering the stage: takes the visuals right down behind the text
  /// (to [textDim]), with a soft [textFeather] edge. For looks that fill the whole stage.
  void dimBehindText(Canvas canvas) {
    if (_text.isEmpty) return;
    final p = Paint()
      ..blendMode = BlendMode.dstOut
      ..color = const Color.fromRGBO(0, 0, 0, 1 - textDim)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, textFeather / 3);
    for (final t in _text) {
      canvas.drawRRect(RRect.fromRectAndRadius(t.inflate(textFeather / 3), const Radius.circular(24)), p);
    }
  }

  /// Inside a saveLayer covering [stage]: fades the visuals out over [edge] at the stage's
  /// top and bottom, so a look that fills it has no hard line at the top bar or controls.
  void fadeStageEdges(Canvas canvas, Rect stage, {double edge = 56}) {
    final e = math.min(edge, stage.height / 3);
    canvas.drawRect(
      stage,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [Color(0x00000000), Color(0xFF000000), Color(0xFF000000), Color(0x00000000)],
          stops: [0, e / stage.height, 1 - e / stage.height, 1],
        ).createShader(stage),
    );
  }

  /// The part of the stage the visuals may use: below the top bar, above the controls.
  Rect stageIn(Size size) {
    final b = bounds;
    return Rect.fromLTRB(0, topIn(size), size.width, b == null ? size.height : math.min(size.height, b.bottom));
  }

  /// A full-width strip under the artwork and all the text, above the bottom of [bounds] (the
  /// dock), at least [min] tall; null when there isn't one. Phones use it when the artwork
  /// fills the width.
  Rect? floorBand(Size size, {double min = 56}) {
    final b = bounds;
    if (b == null || b.bottom >= size.height) return null;
    var top = focus?.bottom ?? 0.0;
    for (final t in _text) {
      top = math.max(top, t.bottom);
    }
    top += 12;
    final bottom = b.bottom - 8;
    if (bottom - top < min) return null;
    return Rect.fromLTRB(0, top, size.width, bottom);
  }

  Rect focusIn(Size size) =>
      focus ??
      Rect.fromCenter(
        center: size.center(Offset.zero),
        width: size.shortestSide * 0.5,
        height: size.shortestSide * 0.5,
      );

  /// The top edge the visuals keep below.
  double topIn(Size size) => math.max(0.0, bounds?.top ?? 0.0);

  @override
  bool shouldRepaint(covariant VisualizerPainter old) => !identical(old, this);
}

class _Layout extends ChangeNotifier {
  void changed() => notifyListeners();
}

/// The painter for [style]. [aurora] is the loaded shader program (null: Aurora falls back to
/// Pulse over the artwork backdrop). [powerSave] caps Embers, Kaleido and Tunnel and drops Aurora.
VisualizerPainter createVisualizerPainter(
  VisualizerStyle style, {
  required VisualizerEngine engine,
  required ValueListenable<VisualColors> colors,
  Rect? focus,
  Rect? avoid,
  Rect? bounds,
  List<Rect> text = const [],
  double intensity = 1,
  bool accent = false,
  bool powerSave = false,
  ui.FragmentProgram? aurora,
}) {
  final VisualizerPainter p = accent
      ? HaloPainter(engine: engine, colors: colors, accent: true)
      : switch (style) {
          VisualizerStyle.halo => HaloPainter(engine: engine, colors: colors),
          VisualizerStyle.bars => BarsPainter(engine: engine, colors: colors),
          VisualizerStyle.aurora when powerSave => HaloPainter(engine: engine, colors: colors),
          VisualizerStyle.aurora when aurora != null => AuroraPainter(engine: engine, colors: colors, program: aurora),
          VisualizerStyle.aurora => PulsePainter(engine: engine, colors: colors),
          VisualizerStyle.embers => EmbersPainter(engine: engine, colors: colors, capacity: powerSave ? 160 : 360),
          VisualizerStyle.pulse => PulsePainter(engine: engine, colors: colors),
          VisualizerStyle.scope => ScopePainter(engine: engine, colors: colors),
          VisualizerStyle.kaleido => KaleidoPainter(engine: engine, colors: colors, powerSave: powerSave),
          VisualizerStyle.tunnel => TunnelPainter(engine: engine, colors: colors, powerSave: powerSave),
        };
  return p..layout(
    focus: focus,
    avoid: accent ? null : avoid,
    bounds: bounds,
    text: accent ? const [] : text,
    intensity: intensity,
  );
}
