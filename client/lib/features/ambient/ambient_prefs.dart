// The ambient display's settings (Android): over the lock screen, dimming, the clock.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/storage/prefs.dart';

/// The ambient display exists on Android phones and tablets.
bool get ambientSupported => !kIsWeb && Platform.isAndroid;

@immutable
class AmbientPrefs {
  const AmbientPrefs({this.overLockScreen = true, this.dim = true, this.clock = true});

  /// Stays up over the lock screen: press power, wake the phone, and it is still playing there.
  final bool overLockScreen;

  /// Turns the screen down after a little while without a touch (a tap brings it back).
  final bool dim;
  final bool clock;

  AmbientPrefs copyWith({bool? overLockScreen, bool? dim, bool? clock}) => AmbientPrefs(
    overLockScreen: overLockScreen ?? this.overLockScreen,
    dim: dim ?? this.dim,
    clock: clock ?? this.clock,
  );

  Map<String, dynamic> toJson() => {'over_lock_screen': overLockScreen, 'dim': dim, 'clock': clock};

  factory AmbientPrefs.fromJson(Map<String, dynamic>? j) {
    bool flag(String k) => j?[k] is bool ? j![k] as bool : true;
    return AmbientPrefs(overLockScreen: flag('over_lock_screen'), dim: flag('dim'), clock: flag('clock'));
  }

  @override
  bool operator ==(Object other) =>
      other is AmbientPrefs && other.overLockScreen == overLockScreen && other.dim == dim && other.clock == clock;

  @override
  int get hashCode => Object.hash(overLockScreen, dim, clock);
}

final ambientPrefsProvider = NotifierProvider<AmbientPrefsNotifier, AmbientPrefs>(AmbientPrefsNotifier.new);

class AmbientPrefsNotifier extends Notifier<AmbientPrefs> {
  @override
  AmbientPrefs build() => AmbientPrefs.fromJson(ref.read(sharedPreferencesProvider).getJson(PrefKeys.ambient));

  void set(AmbientPrefs next) {
    state = next;
    unawaited(ref.read(sharedPreferencesProvider).setJson(PrefKeys.ambient, next.toJson()));
  }
}
