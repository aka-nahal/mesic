// Android: the camera flash pulses on the beat. Off by default and asked for in Settings with a
// photosensitivity warning. The beats come from the same engine as the visualizer (the server's
// analysis, read at the playback position), so it needs no microphone, follows the song while
// the screen is off, and fires a little early to make up for the flash's own delay and the
// output latency the group-sync calibration measured. Songs without an analysis (and songs on
// this device) have no beats: the flash stays dark.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/models.dart';
import '../player/player_providers.dart';
import '../realtime/sync_settings.dart';
import '../storage/prefs.dart';
import '../visualizer/playback_clock.dart';
import '../visualizer/signal.dart';
import '../visualizer/spectrum.dart';
import '../visualizer/visualizer_providers.dart';
import '../visualizer/visualizer_settings.dart';
import '../visualizer/visualizer_view.dart' show visualPlayingProvider;
import 'flash_pulse.dart';

const _channel = MethodChannel('mesic/torch');

/// The flash's brightness steps: 0 = no flash (or not Android), 1 = on/off only.
final torchLevelsProvider = FutureProvider<int>((ref) async {
  if (kIsWeb || !Platform.isAndroid) return 0;
  try {
    return await _channel.invokeMethod<int>('levels') ?? 0;
  } catch (_) {
    return 0;
  }
});

/// The setting (off by default).
final flashOnBeatProvider = NotifierProvider<FlashOnBeatNotifier, bool>(FlashOnBeatNotifier.new);

class FlashOnBeatNotifier extends Notifier<bool> {
  @override
  bool build() => ref.read(sharedPreferencesProvider).getBool(PrefKeys.flash) ?? false;

  void set(bool on) {
    if (on == state) return;
    state = on;
    unawaited(ref.read(sharedPreferencesProvider).setBool(PrefKeys.flash, on));
  }
}

/// Listened to from main() for the whole run: drives the flash while the setting is on.
final flashLightsProvider = Provider<void>((ref) {
  if (!ref.watch(flashOnBeatProvider)) return;
  final levels = ref.watch(torchLevelsProvider).value ?? 0;
  if (levels <= 0) return;
  final driver = FlashDriver(levels: levels, send: (l) => _channel.invokeMethod<void>('set', l));
  ref.onDispose(driver.dispose);

  ref.listen(visualizerSettingsProvider.select((s) => s.calm), (_, c) => driver.calm = c, fireImmediately: true);
  ref.listen(syncLatencyProvider, (_, ms) => driver.latency = ms / 1000, fireImmediately: true);
  ref.listen(playerProvider.select((s) => s.speed), (_, v) => driver.speed = v, fireImmediately: true);
  ref.listen(visualPlayingProvider, (_, playing) {
    driver.setPlaying(playing, ref.read(playerPositionProvider));
  }, fireImmediately: true);
  ref.listen(playerPositionProvider, (_, p) => driver.position(p), fireImmediately: true);

  ProviderSubscription<AsyncValue<SpectrumData?>>? spectrum;
  ref.listen(currentTrackProvider.select((t) => t?.id), (_, Id? id) {
    spectrum?.close();
    spectrum = null;
    driver.setTrack(id);
    if (id == null) return;
    spectrum = ref.listen(spectrumProvider(id), (_, v) {
      if (v is AsyncData<SpectrumData?>) driver.setData(id, v.value);
    }, fireImmediately: true);
  }, fireImmediately: true);
  ref.onDispose(() => spectrum?.close());
});

/// The flash's clock and engine, apart from Riverpod (tests drive it by hand).
class FlashDriver {
  FlashDriver({
    required this.levels,
    required this.send,
    bool Function()? osCalm,
    this.tickEvery = _tickEvery,
    double Function()? wallSeconds,
  }) : _osCalm = osCalm ?? (() => PlatformDispatcher.instance.accessibilityFeatures.disableAnimations),
       _clock = PlaybackClock(wallSeconds: wallSeconds);

  /// How often the flash is updated while playing (the analysis has 25 frames a second).
  static const _tickEvery = Duration(milliseconds: 30);

  /// How much earlier than the sound the flash is told (it takes a moment to light).
  static const lead = 0.05;

  final int levels;
  final Future<void> Function(int level) send;
  final bool Function() _osCalm;
  final Duration tickEvery;

  final _engine = VisualizerEngine();
  final PlaybackClock _clock;
  final pulse = FlashPulse();
  final _watch = Stopwatch();
  Timer? _timer;
  bool _playing = false;
  bool _calm = false;
  int _sent = 0;
  bool _disposed = false;

  /// Output latency (seconds): the sound is heard this long after the player's position.
  double latency = 0;
  double speed = 1;

  set calm(bool on) {
    _calm = on;
    _sync();
  }

  void setPlaying(bool playing, PositionState p) {
    _playing = playing;
    _clock.update(p.position, playing: playing, speed: speed, duration: p.duration);
    _sync();
  }

  void position(PositionState p) {
    _clock.update(p.position, playing: _playing, speed: speed, duration: p.duration);
  }

  void setTrack(Id? id) {
    _clock.reset();
    _engine.setTrack(id);
    pulse.reset();
    _out(0);
  }

  void setData(Id id, SpectrumData? data) => _engine.setData(id, data);

  bool get _calmNow => _calm || _osCalm();

  /// Ticking while the music plays (calm: no beats, so nothing to do).
  void _sync() {
    if (_disposed) return;
    _engine.calm = _calmNow;
    if (_playing && !_engine.calm) {
      if (_timer != null) return;
      _watch
        ..reset()
        ..start();
      _timer = Timer.periodic(tickEvery, (_) => tick());
    } else {
      _timer?.cancel();
      _timer = null;
      pulse.reset();
      _out(0);
    }
  }

  /// One step: where the listener is in the song, a beat there or not, the flash's level.
  @visibleForTesting
  void tick([double? dtOverride]) {
    final dt = dtOverride ?? _watch.elapsedMicroseconds / 1e6;
    _watch
      ..reset()
      ..start();
    final heard = _clock.now() - latency + lead;
    _engine.tick(dt, position: heard < 0 ? 0 : heard, playing: true);
    pulse.tick(dt, beat: _engine.beat >= 1, strength: 0.4 + 0.6 * _engine.level);
    _out(pulse.output(levels));
  }

  void _out(int level) {
    if (level == _sent) return;
    _sent = level;
    unawaited(send(level).catchError((Object _) {}));
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _out(0);
    _disposed = true;
    _engine.dispose();
  }
}
