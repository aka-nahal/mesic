// Full screen & visualizer preferences (Settings > Appearance), one JSON pref:
// `{"on": true, "style": "halo", "accent": true, "calm": false, "osFullscreen": true}`.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../storage/prefs.dart';
import 'styles/style_enum.dart';

export 'styles/style_enum.dart';

@immutable
class VisualizerSettings {
  const VisualizerSettings({
    this.on = true,
    this.style = VisualizerStyle.halo,
    this.accent = true,
    this.calm = false,
    this.osFullscreen = true,
  });

  /// Visuals in full screen at all.
  final bool on;
  final VisualizerStyle style;

  /// The soft halo around the cover in Now Playing.
  final bool accent;

  /// Reduce motion: slower, smaller, no beat pulses.
  final bool calm;

  /// Desktop: full screen takes the whole screen (off keeps it inside the window).
  final bool osFullscreen;

  VisualizerSettings copyWith({bool? on, VisualizerStyle? style, bool? accent, bool? calm, bool? osFullscreen}) =>
      VisualizerSettings(
        on: on ?? this.on,
        style: style ?? this.style,
        accent: accent ?? this.accent,
        calm: calm ?? this.calm,
        osFullscreen: osFullscreen ?? this.osFullscreen,
      );

  Map<String, dynamic> toJson() => {
    'on': on,
    'style': style.name,
    'accent': accent,
    'calm': calm,
    'osFullscreen': osFullscreen,
  };

  factory VisualizerSettings.fromJson(Map<String, dynamic>? j) => j == null
      ? const VisualizerSettings()
      : VisualizerSettings(
          on: j['on'] != false,
          style: VisualizerStyle.fromName(j['style'] as String?),
          accent: j['accent'] != false,
          calm: j['calm'] == true,
          osFullscreen: j['osFullscreen'] != false,
        );

  @override
  bool operator ==(Object other) =>
      other is VisualizerSettings &&
      other.on == on &&
      other.style == style &&
      other.accent == accent &&
      other.calm == calm &&
      other.osFullscreen == osFullscreen;

  @override
  int get hashCode => Object.hash(on, style, accent, calm, osFullscreen);
}

final visualizerSettingsProvider = NotifierProvider<VisualizerSettingsNotifier, VisualizerSettings>(
  VisualizerSettingsNotifier.new,
);

class VisualizerSettingsNotifier extends Notifier<VisualizerSettings> {
  @override
  VisualizerSettings build() =>
      VisualizerSettings.fromJson(ref.read(sharedPreferencesProvider).getJson(PrefKeys.visualizer));

  void _set(VisualizerSettings s) {
    if (s == state) return;
    state = s;
    unawaited(ref.read(sharedPreferencesProvider).setJson(PrefKeys.visualizer, s.toJson()));
  }

  void setOn(bool on) => _set(state.copyWith(on: on));

  /// Picking a style also turns the visuals on.
  void setStyle(VisualizerStyle style) => _set(state.copyWith(style: style, on: true));
  void setAccent(bool on) => _set(state.copyWith(accent: on));
  void setCalm(bool on) => _set(state.copyWith(calm: on));
  void setOsFullscreen(bool on) => _set(state.copyWith(osFullscreen: on));

  /// `V` / `Shift+V` in full screen: the next (or previous) style; turns the visuals on when off.
  void cycle({bool back = false}) {
    if (!state.on) return _set(state.copyWith(on: true));
    setStyle(back ? state.style.previous : state.style.next);
  }
}

/// Calm visuals: the setting, or the system asking for less motion.
bool calmOf(BuildContext context, VisualizerSettings settings) =>
    settings.calm || MediaQuery.disableAnimationsOf(context);
