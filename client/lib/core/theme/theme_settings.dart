// Appearance preferences: theme mode and the true-black dark variant (OLED).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../storage/prefs.dart';

@immutable
class ThemeSettings {
  const ThemeSettings({this.mode = ThemeMode.dark, this.trueBlack = false});
  final ThemeMode mode;
  final bool trueBlack;

  ThemeSettings copyWith({ThemeMode? mode, bool? trueBlack}) =>
      ThemeSettings(mode: mode ?? this.mode, trueBlack: trueBlack ?? this.trueBlack);
}

final themeSettingsProvider = NotifierProvider<ThemeSettingsNotifier, ThemeSettings>(ThemeSettingsNotifier.new);

class ThemeSettingsNotifier extends Notifier<ThemeSettings> {
  @override
  ThemeSettings build() {
    final p = ref.read(sharedPreferencesProvider);
    final mode = ThemeMode.values.asNameMap()[p.getString(PrefKeys.themeMode)] ?? ThemeMode.dark;
    return ThemeSettings(mode: mode, trueBlack: p.getBool(PrefKeys.trueBlack) ?? false);
  }

  void setMode(ThemeMode mode) {
    state = state.copyWith(mode: mode);
    ref.read(sharedPreferencesProvider).setString(PrefKeys.themeMode, mode.name);
  }

  void setTrueBlack(bool on) {
    state = state.copyWith(trueBlack: on);
    ref.read(sharedPreferencesProvider).setBool(PrefKeys.trueBlack, on);
  }
}
