// How lyrics move: "dynamic" lines that follow one another in a wave with depth of field,
// or a plain scroll.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../storage/prefs.dart';

@immutable
class LyricsPrefs {
  const LyricsPrefs({this.motion = true});

  /// Lines glide into place one after another and the ones further from the line being sung
  /// soften; off: the whole page scrolls as one.
  final bool motion;

  LyricsPrefs copyWith({bool? motion}) => LyricsPrefs(motion: motion ?? this.motion);

  Map<String, dynamic> toJson() => {'dynamic': motion};

  factory LyricsPrefs.fromJson(Map<String, dynamic>? j) =>
      LyricsPrefs(motion: j?['dynamic'] is bool ? j!['dynamic'] as bool : true);

  @override
  bool operator ==(Object other) => other is LyricsPrefs && other.motion == motion;

  @override
  int get hashCode => motion.hashCode;
}

final lyricsPrefsProvider = NotifierProvider<LyricsPrefsNotifier, LyricsPrefs>(LyricsPrefsNotifier.new);

class LyricsPrefsNotifier extends Notifier<LyricsPrefs> {
  @override
  LyricsPrefs build() => LyricsPrefs.fromJson(ref.read(sharedPreferencesProvider).getJson(PrefKeys.lyrics));

  void set(LyricsPrefs next) {
    state = next;
    unawaited(ref.read(sharedPreferencesProvider).setJson(PrefKeys.lyrics, next.toJson()));
  }
}
