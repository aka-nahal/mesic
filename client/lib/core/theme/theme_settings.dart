// Appearance preferences: theme mode and the true-black dark variant (OLED).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../storage/prefs.dart';

@immutable
class ThemeSettings {
  const ThemeSettings({this.mode = ThemeMode.dark, this.trueBlack = false, this.dynamicColor = false});
  final ThemeMode mode;
  final bool trueBlack;

  /// Use the system accent (Android 12+ wallpaper colours, desktop accent) instead of brand pink.
  final bool dynamicColor;

  ThemeSettings copyWith({ThemeMode? mode, bool? trueBlack, bool? dynamicColor}) => ThemeSettings(
    mode: mode ?? this.mode,
    trueBlack: trueBlack ?? this.trueBlack,
    dynamicColor: dynamicColor ?? this.dynamicColor,
  );
}

final themeSettingsProvider = NotifierProvider<ThemeSettingsNotifier, ThemeSettings>(ThemeSettingsNotifier.new);

class ThemeSettingsNotifier extends Notifier<ThemeSettings> {
  @override
  ThemeSettings build() {
    final p = ref.read(sharedPreferencesProvider);
    final mode = ThemeMode.values.asNameMap()[p.getString(PrefKeys.themeMode)] ?? ThemeMode.dark;
    return ThemeSettings(
      mode: mode,
      trueBlack: p.getBool(PrefKeys.trueBlack) ?? false,
      dynamicColor: p.getBool(PrefKeys.dynamicColor) ?? false,
    );
  }

  void setMode(ThemeMode mode) {
    state = state.copyWith(mode: mode);
    ref.read(sharedPreferencesProvider).setString(PrefKeys.themeMode, mode.name);
  }

  void setTrueBlack(bool on) {
    state = state.copyWith(trueBlack: on);
    ref.read(sharedPreferencesProvider).setBool(PrefKeys.trueBlack, on);
  }

  void setDynamicColor(bool on) {
    state = state.copyWith(dynamicColor: on);
    ref.read(sharedPreferencesProvider).setBool(PrefKeys.dynamicColor, on);
  }
}
