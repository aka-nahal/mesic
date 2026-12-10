// The "mesic/window" channel: OS full screen and keep-the-screen-on for the full-screen player.
// Each runner implements it (linux/runner/my_application.cc, windows/runner/flutter_window.cpp,
// macos/Runner/MainFlutterWindow.swift, android MainActivity.kt). Every call is safe where the
// channel is missing (tests, web): it simply does nothing.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

abstract final class WindowMode {
  static const _channel = MethodChannel('mesic/window');
  static final _changes = StreamController<bool>.broadcast();
  static bool _listening = false;

  /// Every call made, in order (`setFullScreen(true)`, `setKeepScreenOn(false)`, ...).
  @visibleForTesting
  static final List<String> debugCalls = [];

  /// The window entered or left OS full screen (including through the window manager).
  static Stream<bool> get fullScreenChanges {
    if (!_listening) {
      _listening = true;
      try {
        _channel.setMethodCallHandler((call) async {
          if (call.method == 'fullScreenChanged' && call.arguments is bool) _changes.add(call.arguments as bool);
          return null;
        });
      } catch (_) {
        // No binding yet (pure unit tests).
        _listening = false;
      }
    }
    return _changes.stream;
  }

  static Future<void> setFullScreen(bool on) => _call('setFullScreen', on);

  static Future<bool> isFullScreen() async => await _call<bool>('isFullScreen') ?? false;

  /// Keeps the display awake (idle inhibit / wake assertion / FLAG_KEEP_SCREEN_ON).
  static Future<void> setKeepScreenOn(bool on) => _call('setKeepScreenOn', on);

  /// Android battery saver; false everywhere else.
  static Future<bool> isPowerSave() async => await _call<bool>('isPowerSave') ?? false;

  static Future<T?> _call<T>(String method, [Object? arg]) async {
    debugCalls.add(arg == null ? '$method()' : '$method($arg)');
    if (debugCalls.length > 200) debugCalls.removeRange(0, 100);
    try {
      return await _channel.invokeMethod<T>(method, arg);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('mesic/window $method: ${e.message}');
      return null;
    } catch (_) {
      return null; // no binding (pure unit tests)
    }
  }
}
