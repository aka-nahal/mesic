// Global keyboard shortcuts on Windows and macOS: play / pause, next, previous, like and the
// mini player, working while another app has focus. They use Ctrl+Alt+Shift (⌃⌥⇧ on a Mac)
// with one key, a combination other apps rarely take. Registered through nativeapi's
// ShortcutManager; Linux desktops mostly route media keys through MPRIS already, so they are
// left out there.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nativeapi/nativeapi.dart' as native;

import '../player/player_providers.dart';
import '../widgets/track_actions.dart' show likeOverridesProvider;
import 'desktop_window.dart';

enum HotkeyAction { toggle, next, previous, like, mini }

@immutable
class GlobalHotkey {
  const GlobalHotkey(this.action, this.key, this.label);

  final HotkeyAction action;

  /// The key after the modifiers, in nativeapi's (Electron-style) names: "Space", "Right".
  final String key;

  /// What it does, for the settings list.
  final String label;

  /// The string handed to the shortcut manager.
  String get accelerator => 'Ctrl+Alt+Shift+$key';

  /// How the shortcut reads on this kind of computer.
  String display({required bool mac}) {
    final k = switch (key) {
      'Right' => mac ? '→' : 'Right arrow',
      'Left' => mac ? '←' : 'Left arrow',
      _ => key,
    };
    return mac ? '⌃⌥⇧$k' : 'Ctrl+Alt+Shift+$k';
  }
}

const globalHotkeys = [
  GlobalHotkey(HotkeyAction.toggle, 'Space', 'Play or pause'),
  GlobalHotkey(HotkeyAction.next, 'Right', 'Next song'),
  GlobalHotkey(HotkeyAction.previous, 'Left', 'Previous song'),
  GlobalHotkey(HotkeyAction.like, 'L', 'Like the song playing'),
  GlobalHotkey(HotkeyAction.mini, 'M', 'Mini player'),
];

/// Windows and macOS (the platforms global shortcuts are offered on).
bool get globalHotkeysSupported => isDesktopWindow && (Platform.isWindows || Platform.isMacOS);

/// Runs [action] (shared by the native shortcuts and tests).
Future<void> runHotkey(Ref ref, HotkeyAction action) async {
  final p = ref.read(playerProvider.notifier);
  switch (action) {
    case HotkeyAction.toggle:
      await p.toggle();
    case HotkeyAction.next:
      await p.next();
    case HotkeyAction.previous:
      await p.previous();
    case HotkeyAction.like:
      final t = ref.read(playerProvider).track;
      if (t != null) await ref.read(likeOverridesProvider.notifier).toggle(t);
    case HotkeyAction.mini:
      await ref.read(miniPlayerProvider.notifier).toggle();
  }
}

/// Registers and drops shortcuts; the native one by default, a fake in tests.
abstract class HotkeyBackend {
  /// false when the combination couldn't be had (another app holds it, say).
  bool register(String accelerator, void Function() onPressed);
  void unregister(String accelerator);
}

class _NativeHotkeys implements HotkeyBackend {
  @override
  bool register(String accelerator, void Function() onPressed) {
    final m = native.ShortcutManager.instance;
    if (!m.isSupported()) return false;
    return m.registerWithAcceleratorAndCallback(accelerator, onPressed) != null;
  }

  @override
  void unregister(String accelerator) => native.ShortcutManager.instance.unregisterWithAccelerator(accelerator);
}

/// Overridden in tests.
final hotkeyBackendProvider = Provider<HotkeyBackend?>((ref) => globalHotkeysSupported ? _NativeHotkeys() : null);

/// The shortcuts that are registered right now (empty with the setting off, on Linux, or when
/// none could be had). Reading it keeps them registered.
final globalHotkeysProvider = NotifierProvider<GlobalHotkeys, Set<HotkeyAction>>(GlobalHotkeys.new);

class GlobalHotkeys extends Notifier<Set<HotkeyAction>> {
  @override
  Set<HotkeyAction> build() {
    final backend = ref.watch(hotkeyBackendProvider);
    final on = ref.watch(desktopWindowPrefsProvider.select((p) => p.globalHotkeys));
    if (backend == null || !on) return const {};
    final held = <GlobalHotkey>[];
    for (final h in globalHotkeys) {
      try {
        if (backend.register(h.accelerator, () => unawaited(_run(h.action)))) held.add(h);
      } catch (e) {
        debugPrint('Global shortcut ${h.accelerator} unavailable: $e');
      }
    }
    ref.onDispose(() {
      for (final h in held) {
        try {
          backend.unregister(h.accelerator);
        } catch (_) {}
      }
    });
    return {for (final h in held) h.action};
  }

  Future<void> _run(HotkeyAction action) async {
    try {
      await runHotkey(ref, action);
    } catch (e) {
      debugPrint('Global shortcut ${action.name} failed: $e');
    }
  }
}
