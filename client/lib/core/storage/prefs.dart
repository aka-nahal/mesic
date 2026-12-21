// Non-secret local settings (SharedPreferences). Tokens never go here: see session_store.dart.
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Overridden in `main()` with the loaded instance (and in tests with a mock).
final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('sharedPreferencesProvider must be overridden in main()'),
);

/// All preference keys in one place, so features don't collide.
abstract final class PrefKeys {
  static const lastServer = 'mesic.lastServer';
  static const lastUsername = 'mesic.lastUsername';
  static const quality = 'mesic.quality';
  static const queue = 'mesic.queue';
  static const volume = 'mesic.volume';
  static const themeMode = 'mesic.themeMode';
  static const trueBlack = 'mesic.trueBlack';
  static const autoplay = 'mesic.autoplay';

  /// Feature agents: add your keys here as `mesic.<feature>.<name>`.

  /// Audio settings: `{crossfade_s: int, normalize: bool}` (now playing).
  static const audio = 'mesic.nowPlaying.audio';

  /// The group session this device is in (`{"code": "K7M2PQ"}`), rejoined on launch.
  static const groupSession = 'mesic.social.group';

  /// Output latency (ms) applied to group sync on this device (int).
  static const syncLatencyMs = 'mesic.social.latencyMs';

  /// The name last used to join a group session as a guest (prefills the join page).
  static const guestName = 'mesic.social.guestName';

  /// Settings & onboarding: first-run setup done on this device; a fresh sign-in still owes it;
  /// the user flipped autoplay (server default no longer applies); system accent instead of
  /// brand pink.
  static const onboarded = 'mesic.settings.onboarded';
  static const setupPending = 'mesic.settings.setupPending';
  static const autoplaySet = 'mesic.settings.autoplaySet';
  static const dynamicColor = 'mesic.settings.dynamicColor';
  static const lastfmPending = 'mesic.settings.lastfmPending';

  /// Update checks: `{auto: bool, lastCheck: ms}` (same key and shape as the old app).
  static const updates = 'mesic.updates';

  /// Smart shuffle on/off per playlist, this device only: `{"<playlist id>": bool}` (same key
  /// and shape as the old app).
  static const smartShuffle = 'mesic.smartShuffle';

  /// Library view: tab, sort per tab, grid/list per tab (JSON).
  static const libraryView = 'mesic.collections.libraryView';

  /// Liked Songs sort (string).
  static const likedSort = 'mesic.collections.likedSort';

  /// Full screen & visualizer: `{on, style, accent, calm, osFullscreen}` (JSON).
  static const visualizer = 'mesic.visualizer.settings';

  /// Android: the camera flash pulses on the beat (bool, core/lights/flash_lights.dart).
  static const flash = 'mesic.lights.flash';

  /// Desktop window: close to tray, mini player on top (core/platform/desktop_window.dart).
  static const desktopWindow = 'mesic.desktop.window';
  static const discord = 'mesic.discord';

  /// Lyrics look: `{dynamic: bool}` (core/lyrics/lyrics_prefs.dart).
  static const lyrics = 'mesic.lyrics';

  /// Desktop lyrics overlay: on, snapped, where, and its look (core/platform/lyrics_overlay.dart).
  static const lyricsOverlay = 'mesic.desktop.lyricsOverlay';

  /// Ambient display on phones: lock screen, dimming, clock (features/ambient/ambient_prefs.dart).
  static const ambient = 'mesic.ambient';
  static const deviceOnly = 'mesic.device_only';
}

extension PrefsJson on SharedPreferences {
  Map<String, dynamic>? getJson(String key) {
    final s = getString(key);
    if (s == null) return null;
    try {
      final v = jsonDecode(s);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> setJson(String key, Map<String, dynamic> value) => setString(key, jsonEncode(value));
}
