// The ambient display's settings (Android): its design, over the lock screen, dimming, the clock.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show IconData, Icons;

import '../../core/storage/prefs.dart';

/// The ambient display exists on Android phones and tablets.
bool get ambientSupported => !kIsWeb && Platform.isAndroid;

/// The looks the ambient display comes in. Every one is mostly black (an OLED screen lights
/// only what is drawn), drifts, and dims the same way.
enum AmbientDesign {
  lyrics('Lyrics', 'Big synced lines and the floating cover', Icons.lyrics_rounded),
  clock('Clock', 'A large clock, the date and the song', Icons.schedule_rounded),
  cover('Cover', 'The cover in its own glow, the line being sung under it', Icons.album_rounded),
  disc('Disc', 'The cover as a record turning while it plays', Icons.radio_button_checked_rounded),
  minimal('Minimal', 'Only the line being sung and a thin progress line', Icons.short_text_rounded);

  const AmbientDesign(this.label, this.description, this.icon);
  final String label;
  final String description;
  final IconData icon;

  /// The design [step] places along (wrapping around).
  AmbientDesign shift(int step) => values[(index + step) % values.length];

  static AmbientDesign parse(Object? name) =>
      values.firstWhere((d) => d.name == name, orElse: () => AmbientDesign.lyrics);
}

@immutable
class AmbientPrefs {
  const AmbientPrefs({
    this.design = AmbientDesign.lyrics,
    this.overLockScreen = true,
    this.dim = true,
    this.clock = true,
  });

  final AmbientDesign design;

  /// Stays up over the lock screen: press power, wake the phone, and it is still playing there.
  final bool overLockScreen;

  /// Turns the screen down after a little while without a touch (a tap brings it back).
  final bool dim;

  /// The small clock on top (the Clock design always shows its own).
  final bool clock;

  AmbientPrefs copyWith({AmbientDesign? design, bool? overLockScreen, bool? dim, bool? clock}) => AmbientPrefs(
    design: design ?? this.design,
    overLockScreen: overLockScreen ?? this.overLockScreen,
    dim: dim ?? this.dim,
    clock: clock ?? this.clock,
  );

  Map<String, dynamic> toJson() => {
    'design': design.name,
    'over_lock_screen': overLockScreen,
    'dim': dim,
    'clock': clock,
  };

  factory AmbientPrefs.fromJson(Map<String, dynamic>? j) {
    bool flag(String k) => j?[k] is bool ? j![k] as bool : true;
    return AmbientPrefs(
      design: AmbientDesign.parse(j?['design']),
      overLockScreen: flag('over_lock_screen'),
      dim: flag('dim'),
      clock: flag('clock'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AmbientPrefs &&
      other.design == design &&
      other.overLockScreen == overLockScreen &&
      other.dim == dim &&
      other.clock == clock;

  @override
  int get hashCode => Object.hash(design, overLockScreen, dim, clock);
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
