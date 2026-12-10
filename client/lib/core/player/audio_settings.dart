// Persisted audio preferences: crossfade length and loudness normalisation. The player
// controller applies them (see playerControllerProvider); settings screens just edit them.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../storage/prefs.dart';

@immutable
class AudioSettings {
  const AudioSettings({this.crossfadeSeconds = 0, this.normalize = true});

  /// Overlap between tracks, 0 (gapless) to [maxCrossfade] seconds.
  final int crossfadeSeconds;

  /// ReplayGain / EBU R128 track gain from the server.
  final bool normalize;

  static const maxCrossfade = 12;

  Duration get crossfade => Duration(seconds: crossfadeSeconds);

  AudioSettings copyWith({int? crossfadeSeconds, bool? normalize}) => AudioSettings(
    crossfadeSeconds: (crossfadeSeconds ?? this.crossfadeSeconds).clamp(0, maxCrossfade),
    normalize: normalize ?? this.normalize,
  );

  Map<String, dynamic> toJson() => {'crossfade_s': crossfadeSeconds, 'normalize': normalize};

  factory AudioSettings.fromJson(Map<String, dynamic>? j) => j == null
      ? const AudioSettings()
      : AudioSettings(
          crossfadeSeconds: ((j['crossfade_s'] as num?)?.toInt() ?? 0).clamp(0, maxCrossfade),
          normalize: j['normalize'] != false,
        );

  @override
  bool operator ==(Object other) =>
      other is AudioSettings && other.crossfadeSeconds == crossfadeSeconds && other.normalize == normalize;

  @override
  int get hashCode => Object.hash(crossfadeSeconds, normalize);
}

final audioSettingsProvider = NotifierProvider<AudioSettingsNotifier, AudioSettings>(AudioSettingsNotifier.new);

class AudioSettingsNotifier extends Notifier<AudioSettings> {
  @override
  AudioSettings build() => AudioSettings.fromJson(ref.read(sharedPreferencesProvider).getJson(PrefKeys.audio));

  void _set(AudioSettings s) {
    state = s;
    unawaited(ref.read(sharedPreferencesProvider).setJson(PrefKeys.audio, s.toJson()));
  }

  void setCrossfade(int seconds) => _set(state.copyWith(crossfadeSeconds: seconds));
  void setNormalize(bool on) => _set(state.copyWith(normalize: on));
}
