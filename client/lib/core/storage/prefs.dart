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
