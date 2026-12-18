// The desktop tray icon (menu bar icon on macOS): the song playing, play / pause, next,
// previous, the mini player, show Mesic and quit. With "close to tray" on, the window's close
// button hides Mesic here and the music keeps playing. Drawn by tray_manager (nativeapi).
import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tray_manager/tray_manager.dart' as tray;

import '../models/models.dart';
import '../player/player_providers.dart';
import 'desktop_window.dart';
import 'lyrics_overlay.dart';
import 'window_mode.dart';

enum TrayAction { nowPlaying, toggle, next, previous, mini, lyrics, show, quit }

@immutable
class TrayEntry {
  const TrayEntry(this.label, this.action, {this.enabled = true, this.checked});
  const TrayEntry.separator() : label = '', action = null, enabled = false, checked = null;

  final String label;

  /// null for a separator.
  final TrayAction? action;
  final bool enabled;

  /// Non-null for a check item.
  final bool? checked;

  bool get isSeparator => action == null;

  @override
  bool operator ==(Object other) =>
      other is TrayEntry &&
      other.label == label &&
      other.action == action &&
      other.enabled == enabled &&
      other.checked == checked;

  @override
  int get hashCode => Object.hash(label, action, enabled, checked);

  @override
  String toString() => isSeparator ? '---' : '$label${enabled ? '' : ' (off)'}${checked == true ? ' ✓' : ''}';
}

/// Menus truncate long lines badly; keep the song line short.
String _short(String s, [int max = 48]) => s.length <= max ? s : '${s.substring(0, max - 1)}…';

/// The tray menu for the player's state.
List<TrayEntry> trayMenuFor({Track? track, required bool playing, required bool mini, bool? lyrics}) => [
  TrayEntry(
    track == null ? 'Nothing playing' : _short('${track.title} · ${track.artist}'),
    TrayAction.nowPlaying,
    enabled: false,
  ),
  const TrayEntry.separator(),
  TrayEntry(playing ? 'Pause' : 'Play', TrayAction.toggle, enabled: track != null),
  TrayEntry('Next', TrayAction.next, enabled: track != null),
  TrayEntry('Previous', TrayAction.previous, enabled: track != null),
  const TrayEntry.separator(),
  TrayEntry('Mini player', TrayAction.mini, checked: mini),
  if (lyrics != null) TrayEntry('Desktop lyrics', TrayAction.lyrics, checked: lyrics),
  const TrayEntry('Show Mesic', TrayAction.show),
  const TrayEntry.separator(),
  const TrayEntry('Quit Mesic', TrayAction.quit),
];

/// Tooltip on the icon.
String trayTooltipFor(Track? track) =>
    track == null ? 'Mesic' : _short('${track.title} · ${track.artist} — Mesic', 120);

/// Runs [action] (shared by the native menu and tests).
Future<void> runTrayAction(Ref ref, TrayAction action) async {
  final p = ref.read(playerProvider.notifier);
  switch (action) {
    case TrayAction.nowPlaying:
      return;
    case TrayAction.toggle:
      await p.toggle();
    case TrayAction.next:
      await p.next();
    case TrayAction.previous:
      await p.previous();
    case TrayAction.mini:
      await ref.read(miniPlayerProvider.notifier).toggle();
    case TrayAction.lyrics:
      await ref.read(lyricsOverlayProvider.notifier).toggle();
    case TrayAction.show:
      await WindowMode.showWindow();
    case TrayAction.quit:
      await WindowMode.quit();
  }
}

/// Puts the icon up and keeps its menu in step with the player. Sets [trayAvailableProvider]
/// when it worked; on systems without a tray it stays false (and close to tray stays off).
final trayProvider = Provider<void>((ref) {
  if (!isDesktopWindow) return;
  final t = _NativeTray(ref);
  ref.onDispose(t.dispose);
  // After this provider has built: starting marks the tray available (another provider).
  scheduleMicrotask(t.start);
});

class _NativeTray {
  _NativeTray(this._ref);
  final Ref _ref;

  tray.TrayIcon? _icon;
  tray.Image? _image;
  tray.Menu? _menu;
  final _items = <tray.MenuItem>[];
  List<TrayEntry>? _shown;
  final _subs = <ProviderSubscription<Object?>>[];
  bool _disposed = false;

  void start() {
    if (_disposed) return;
    try {
      if (!tray.TrayManager.instance.isSupported()) return;
      final icon = tray.TrayIcon.create();
      if (icon == null) return;
      _icon = icon;
      // macOS: a black-and-clear template the menu bar tints; elsewhere the app icon.
      _image = Platform.isMacOS
          ? tray.ImageAsset.fromAsset('assets/brand/tray_template.png')
          : tray.ImageAsset.fromAsset('assets/brand/icon.png');
      icon.icon = _image;
      if (Platform.isMacOS) icon.isIconTemplate = true;
      // macOS opens the menu on a click (as menu bar icons do); Linux panels show the menu
      // themselves; on Windows a click shows the window and a right click the menu.
      icon.setContextMenuTrigger(
        Platform.isMacOS ? tray.ContextMenuTrigger.clicked : tray.ContextMenuTrigger.rightClicked,
      );
      icon.addListener((e) {
        if (e is tray.TrayIconClickedEvent && !Platform.isMacOS) unawaited(_toggleWindow());
      });
      icon.setVisible(true);
      _sync();
      _subs
        ..add(_ref.listen(currentTrackProvider, (_, _) => _sync()))
        ..add(_ref.listen(playerProvider.select((s) => s.playing), (_, _) => _sync()))
        ..add(_ref.listen(miniPlayerProvider, (_, _) => _sync()))
        ..add(_ref.listen(lyricsOverlayProvider.select((p) => p.enabled), (_, _) => _sync()));
      unawaited(
        _hasTrayHost().then((ok) {
          if (!_disposed) _ref.read(trayAvailableProvider.notifier).set(ok);
        }),
      );
    } catch (e) {
      debugPrint('Tray icon unavailable: $e');
      dispose();
    }
  }

  /// Whether the icon can actually be seen. Linux panels show it through a
  /// StatusNotifierWatcher (KDE, Cinnamon, XFCE, GNOME with the AppIndicator extension); stock
  /// GNOME has none, and closing to an invisible tray would strand the window.
  static Future<bool> _hasTrayHost() async {
    if (!Platform.isLinux) return true;
    if (Platform.environment['DBUS_SESSION_BUS_ADDRESS'] == null) return false;
    DBusClient? client;
    try {
      client = DBusClient.session();
      final names = await client.listNames().timeout(const Duration(seconds: 2));
      return names.contains('org.kde.StatusNotifierWatcher');
    } catch (_) {
      return false;
    } finally {
      unawaited(client?.close());
    }
  }

  Future<void> _toggleWindow() async {
    if (await WindowMode.isWindowVisible()) {
      await WindowMode.hideWindow();
    } else {
      await WindowMode.showWindow();
    }
  }

  void _sync() {
    final icon = _icon;
    if (icon == null) return;
    final track = _ref.read(currentTrackProvider);
    final entries = trayMenuFor(
      track: track,
      playing: _ref.read(playerProvider).playing,
      mini: _ref.read(miniPlayerProvider),
      lyrics: lyricsOverlaySupported ? _ref.read(lyricsOverlayProvider).enabled : null,
    );
    icon.setTooltip(trayTooltipFor(track));
    if (listEquals(entries, _shown)) return;
    _shown = entries;
    final menu = tray.Menu.create();
    if (menu == null) return;
    final items = <tray.MenuItem>[];
    for (final e in entries) {
      if (e.isSeparator) {
        menu.addSeparator();
        continue;
      }
      final item = tray.MenuItem.createWithLabelAndType(
        e.label,
        e.checked == null ? tray.MenuItemType.normal : tray.MenuItemType.checkbox,
      );
      if (item == null) continue;
      item.isEnabled = e.enabled;
      if (e.checked != null) item.state = e.checked! ? tray.MenuItemState.checked : tray.MenuItemState.unchecked;
      final action = e.action!;
      item.addListener((ev) {
        if (ev is tray.MenuItemClickedEvent) unawaited(runTrayAction(_ref, action));
      });
      menu.addItem(item);
      items.add(item);
    }
    icon.setContextMenu(menu);
    _disposeMenu();
    _menu = menu;
    _items.addAll(items);
  }

  void _disposeMenu() {
    for (final i in _items) {
      i.dispose();
    }
    _items.clear();
    _menu?.dispose();
    _menu = null;
  }

  void dispose() {
    _disposed = true;
    for (final s in _subs) {
      s.close();
    }
    _subs.clear();
    _icon?.setVisible(false);
    _disposeMenu();
    _icon?.dispose();
    _icon = null;
    _image?.dispose();
    _image = null;
  }
}
