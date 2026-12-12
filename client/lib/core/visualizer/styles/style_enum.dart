// The visualizer looks (their painters live next to this file, see styles.dart).
import 'package:material_ui/material_ui.dart';

enum VisualizerStyle {
  halo('Halo', Icons.blur_circular_rounded),
  bars('Bars', Icons.equalizer_rounded),
  aurora('Aurora', Icons.auto_awesome_rounded),
  embers('Embers', Icons.local_fire_department_rounded),
  pulse('Pulse', Icons.graphic_eq_rounded),
  // Classic: retro desktop-player visuals (Settings > Classic visualizers shows or hides them).
  scope('Scope', Icons.show_chart_rounded, classic: true),
  kaleido('Kaleido', Icons.filter_vintage_rounded, classic: true),
  tunnel('Tunnel', Icons.cyclone_rounded, classic: true);

  const VisualizerStyle(this.label, this.icon, {this.classic = false});
  final String label;
  final IconData icon;

  /// One of the retro looks (shown only with the classic visualizers on).
  final bool classic;

  /// Saved names of looks that are gone, and what replaced them.
  static const _renamed = {'ribbons': pulse};

  static VisualizerStyle fromName(String? name) => values.asNameMap()[name] ?? _renamed[name] ?? halo;

  /// The looks offered, in order ([classic]: with the retro ones).
  static List<VisualizerStyle> available({required bool classic}) => [
    for (final v in values)
      if (classic || !v.classic) v,
  ];
}
