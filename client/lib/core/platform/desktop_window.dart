// Desktop window extras: the mini player (a small window with just the song and its
// controls, optionally above other windows) and closing to the tray. The window work is done
// by each runner through the "mesic/window" channel (window_mode.dart); this keeps the
// settings and the app-wide "mini player is showing" state.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../storage/prefs.dart';
import 'window_mode.dart';

/// Linux, Windows or macOS (not the web, not tests).
bool get isDesktopWindow =>
    !kIsWeb &&
    (Platform.isLinux || Platform.isWindows || Platform.isMacOS) &&
    !Platform.environment.containsKey('FLUTTER_TEST');

@immutable
class DesktopWindowPrefs {
  const DesktopWindowPrefs({this.closeToTray = true, this.miniOnTop = true, this.globalHotkeys = true});

  /// The close button hides Mesic to the tray (music keeps playing) instead of quitting.
  final bool closeToTray;

  /// The mini player stays above other windows.
  final bool miniOnTop;

  /// Keyboard shortcuts that work while another app has focus (Windows and macOS).
  final bool globalHotkeys;

  DesktopWindowPrefs copyWith({bool? closeToTray, bool? miniOnTop, bool? globalHotkeys}) => DesktopWindowPrefs(
    closeToTray: closeToTray ?? this.closeToTray,
    miniOnTop: miniOnTop ?? this.miniOnTop,
    globalHotkeys: globalHotkeys ?? this.globalHotkeys,
  );

  Map<String, dynamic> toJson() => {
    'close_to_tray': closeToTray,
    'mini_on_top': miniOnTop,
    'global_hotkeys': globalHotkeys,
  };

  factory DesktopWindowPrefs.fromJson(Map<String, dynamic>? j) => DesktopWindowPrefs(
    closeToTray: j?['close_to_tray'] is bool ? j!['close_to_tray'] as bool : true,
    miniOnTop: j?['mini_on_top'] is bool ? j!['mini_on_top'] as bool : true,
    globalHotkeys: j?['global_hotkeys'] is bool ? j!['global_hotkeys'] as bool : true,
  );

  @override
  bool operator ==(Object other) =>
      other is DesktopWindowPrefs &&
      other.closeToTray == closeToTray &&
      other.miniOnTop == miniOnTop &&
      other.globalHotkeys == globalHotkeys;

  @override
  int get hashCode => Object.hash(closeToTray, miniOnTop, globalHotkeys);
}

final desktopWindowPrefsProvider = NotifierProvider<DesktopWindowPrefsNotifier, DesktopWindowPrefs>(
  DesktopWindowPrefsNotifier.new,
);

class DesktopWindowPrefsNotifier extends Notifier<DesktopWindowPrefs> {
  @override
  DesktopWindowPrefs build() =>
      DesktopWindowPrefs.fromJson(ref.read(sharedPreferencesProvider).getJson(PrefKeys.desktopWindow));

  void set(DesktopWindowPrefs next) {
    state = next;
    unawaited(ref.read(sharedPreferencesProvider).setJson(PrefKeys.desktopWindow, next.toJson()));
  }
}

/// Whether the tray icon is up (closing to the tray only makes sense with one).
final trayAvailableProvider = NotifierProvider<TrayAvailable, bool>(TrayAvailable.new);

class TrayAvailable extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool up) => state = up;
}

/// Tells the runner whether the close button hides to the tray: only with the setting on and
/// a tray icon to come back from.
final closeToTrayBindingProvider = Provider<void>((ref) {
  final on = ref.watch(desktopWindowPrefsProvider.select((p) => p.closeToTray)) && ref.watch(trayAvailableProvider);
  unawaited(WindowMode.setCloseToTray(on));
});

/// The mini player window is showing.
final miniPlayerProvider = NotifierProvider<MiniPlayer, bool>(MiniPlayer.new);

class MiniPlayer extends Notifier<bool> {
  @override
  bool build() {
    // Keep on top follows the setting while the mini player shows.
    ref.listen(desktopWindowPrefsProvider.select((p) => p.miniOnTop), (_, onTop) {
      if (state) unawaited(WindowMode.setAlwaysOnTop(onTop));
    });
    return false;
  }

  Future<void> enter() async {
    if (state) return;
    state = true;
    await WindowMode.setMiniMode(true);
    await WindowMode.setAlwaysOnTop(ref.read(desktopWindowPrefsProvider).miniOnTop);
    await WindowMode.showWindow();
  }

  Future<void> exit() async {
    if (!state) return;
    state = false;
    await WindowMode.setAlwaysOnTop(false);
    await WindowMode.setMiniMode(false);
    await WindowMode.showWindow();
  }

  Future<void> toggle() => state ? exit() : enter();
}
