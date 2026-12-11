// The visualizer looks (their painters live next to this file, see styles.dart).
import 'package:material_ui/material_ui.dart';

enum VisualizerStyle {
  halo('Halo', Icons.blur_circular_rounded),
  bars('Bars', Icons.equalizer_rounded),
  ribbons('Ribbons', Icons.waves_rounded),
  aurora('Aurora', Icons.auto_awesome_rounded),
  embers('Embers', Icons.local_fire_department_rounded),
  pulse('Pulse', Icons.graphic_eq_rounded);

  const VisualizerStyle(this.label, this.icon);
  final String label;
  final IconData icon;

  static VisualizerStyle fromName(String? name) => values.asNameMap()[name] ?? halo;

  VisualizerStyle get next => values[(index + 1) % values.length];
  VisualizerStyle get previous => values[(index - 1 + values.length) % values.length];
}
