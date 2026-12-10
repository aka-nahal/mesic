// The visualizer styles and their painters. Every painter repaints from the engine (no widget
// rebuilds per frame), keeps its paths, paints and shaders between frames, and only rebuilds a
// shader when the size or the palette changes.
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
import 'ribbons_painter.dart';
import 'style_enum.dart';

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

  final VisualizerEngine engine;
  final ValueListenable<VisualColors> colors;
  final _Layout _layout;

  /// The artwork's rect on the stage (Halo rings it, Embers rise around it); null: the centre.
  Rect? get focus => _focus;
  Rect? _focus;

  /// Text under the artwork (the stage's title) that a ring around [focus] fades out above.
  Rect? get avoid => _avoid;
  Rect? _avoid;

  /// Where the visuals may reach (below the stage's top bar); null: the whole canvas.
  Rect? get bounds => _bounds;
  Rect? _bounds;

  /// 0..1 overall strength (0.45 for the Now Playing accent).
  double get intensity => _intensity;
  double _intensity;

  /// Moves the layout without a new painter, so falling caps, phases and particles carry on
  /// through a resize or a lyrics toggle.
  void layout({Rect? focus, Rect? avoid, Rect? bounds, double intensity = 1}) {
    if (focus == _focus && avoid == _avoid && bounds == _bounds && intensity == _intensity) return;
    _focus = focus;
    _avoid = avoid;
    _bounds = bounds;
    _intensity = intensity;
    _layout.changed();
  }

  /// Frees what the painter holds (called when it is replaced or its view goes away).
  @mustCallSuper
  void dispose() => _layout.dispose();

  VisualizerStyle get style;

  double _lastTime = double.nan;

  /// Animation seconds since this painter last painted (0..0.1).
  double frameDt() {
    final t = engine.time;
    final dt = _lastTime.isNaN ? 0.0 : (t - _lastTime).clamp(0.0, 0.1);
    _lastTime = t;
    return dt;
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
/// Ribbons over the artwork backdrop). [powerSave] caps Embers and drops Aurora.
VisualizerPainter createVisualizerPainter(
  VisualizerStyle style, {
  required VisualizerEngine engine,
  required ValueListenable<VisualColors> colors,
  Rect? focus,
  Rect? avoid,
  Rect? bounds,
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
          VisualizerStyle.ribbons => RibbonsPainter(engine: engine, colors: colors),
          VisualizerStyle.aurora when powerSave => HaloPainter(engine: engine, colors: colors),
          VisualizerStyle.aurora when aurora != null => AuroraPainter(engine: engine, colors: colors, program: aurora),
          VisualizerStyle.aurora => RibbonsPainter(engine: engine, colors: colors),
          VisualizerStyle.embers => EmbersPainter(engine: engine, colors: colors, capacity: powerSave ? 160 : 360),
        };
  return p..layout(focus: focus, avoid: accent ? null : avoid, bounds: bounds, intensity: intensity);
}
