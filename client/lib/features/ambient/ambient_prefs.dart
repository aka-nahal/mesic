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
  lyrics('Lyrics', 'Huge lines in the cover’s colour, filling word by word', Icons.lyrics_rounded),
  aura('Aura', 'Slow clouds of the cover’s colours, the line being sung over them', Icons.blur_on_rounded),
  visualizer('Visualizer', 'The music as a ring of light around the cover', Icons.graphic_eq_rounded),
  clock('Clock', 'Giant hours and minutes, the minutes in the cover’s colour', Icons.schedule_rounded),
  cover('Cover', 'The cover big, glowing, with its reflection', Icons.album_rounded),
  disc('Turntable', 'A record that spins, and an arm that swings in when it plays', Icons.radio_button_checked_rounded),
  minimal('Minimal', 'Only the line being sung, as big as it goes', Icons.short_text_rounded);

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
    this.introduced = false,
  });

  final AmbientDesign design;

  /// The designs were shown side by side the first time the display opened.
  final bool introduced;

  /// Stays up over the lock screen: press power, wake the phone, and it is still playing there.
  final bool overLockScreen;

  /// Turns the screen down after a little while without a touch (a tap brings it back).
  final bool dim;

  /// The small clock on top (the Clock design always shows its own).
  final bool clock;

  AmbientPrefs copyWith({AmbientDesign? design, bool? overLockScreen, bool? dim, bool? clock, bool? introduced}) =>
      AmbientPrefs(
        design: design ?? this.design,
        overLockScreen: overLockScreen ?? this.overLockScreen,
        dim: dim ?? this.dim,
        clock: clock ?? this.clock,
        introduced: introduced ?? this.introduced,
      );

  Map<String, dynamic> toJson() => {
    'design': design.name,
    'over_lock_screen': overLockScreen,
    'dim': dim,
    'clock': clock,
    'introduced': introduced,
  };

  factory AmbientPrefs.fromJson(Map<String, dynamic>? j) {
    bool flag(String k) => j?[k] is bool ? j![k] as bool : true;
    return AmbientPrefs(
      design: AmbientDesign.parse(j?['design']),
      overLockScreen: flag('over_lock_screen'),
      dim: flag('dim'),
      clock: flag('clock'),
      introduced: j?['introduced'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AmbientPrefs &&
      other.design == design &&
      other.overLockScreen == overLockScreen &&
      other.dim == dim &&
      other.clock == clock &&
      other.introduced == introduced;

  @override
  int get hashCode => Object.hash(design, overLockScreen, dim, clock, introduced);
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
