// The audio engine seam. PlayerController only talks to [AudioEngine]; [JustAudioEngine] is
// the real one (ExoPlayer on Android, AVPlayer on macOS, libmpv via media_kit on Linux and
// Windows), tests use a fake. The engine holds at most two sources: the current one and the
// next one, preloaded for a gapless transition.
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

/// Set `MESIC_DEBUG_PLAYER=1` (debug builds) to trace engine and controller events.
final bool playerTraceEnabled = kDebugMode && !kIsWeb && Platform.environment.containsKey('MESIC_DEBUG_PLAYER');

void playerTrace(String Function() message) {
  if (playerTraceEnabled) debugPrint('[player] ${message()}');
}

@immutable
class EngineSource {
  const EngineSource({required this.key, required this.url});

  /// Identifies the queue slot (QueueEntry.key) this source plays.
  final int key;
  final Uri url;
}

enum EngineState { idle, loading, buffering, ready, completed }

abstract class AudioEngine {
  Stream<Duration> get positionStream;
  Duration get position;
  Duration? get duration;
  Stream<Duration> get bufferedStream;
  Stream<bool> get playingStream;
  bool get playing;
  Stream<EngineState> get stateStream;

  /// The engine moved on to the preloaded next source by itself (gapless); carries its key.
  Stream<int> get advancedStream;

  /// The current source ended and there was no next source.
  Stream<void> get completedStream;

  /// Load/playback failures (e.g. an expired signed URL answering 403).
  Stream<String> get errorStream;

  /// Replaces everything with [current] (at [position]) and optionally a preloaded [next].
  Future<void> load(EngineSource current, {Duration position = Duration.zero, EngineSource? next});

  /// Sets (or clears) the preloaded next source without touching the current one.
  Future<void> setNext(EngineSource? next);

  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setSpeed(double speed);

  /// Repeat-one: loop the current source.
  Future<void> setLoopOne(bool on);
  Future<void> stop();
  Future<void> dispose();
}

class JustAudioEngine implements AudioEngine {
  JustAudioEngine({AudioPlayer? player}) : _player = player ?? AudioPlayer(handleInterruptions: true) {
    _subs.addAll([
      _player.currentIndexStream.listen(_onIndex),
      _player.processingStateStream.listen((s) {
        playerTrace(() => 'engine state $s at ${_player.position}');
        if (s == ProcessingState.completed) _completed.add(null);
      }),
      _player.errorStream.listen((e) {
        playerTrace(() => 'engine error ${e.code} ${e.message}');
        _errors.add(e.message ?? 'Playback failed (${e.code})');
      }),
    ]);
  }

  final AudioPlayer _player;
  final List<StreamSubscription<Object?>> _subs = [];
  final _advanced = StreamController<int>.broadcast();
  final _completed = StreamController<void>.broadcast();
  final _errors = StreamController<String>.broadcast();
  EngineSource? _current;
  EngineSource? _next;

  /// The raw player, for platform specifics (e.g. Android audio session id).
  AudioPlayer get player => _player;

  AudioSource _src(EngineSource s) => AudioSource.uri(s.url, tag: s.key);

  void _onIndex(int? i) {
    playerTrace(() => 'engine index $i');
    if (i == null || i == 0) return;
    final seq = _player.sequence;
    final next = _next;
    if (next != null && i < seq.length && seq[i].tag == next.key) {
      _current = next;
      _next = null;
      _advanced.add(next.key);
      // Drop the finished source so the window is [current] again.
      unawaited(_player.removeAudioSourceRange(0, i).catchError((_) {}));
    }
  }

  @override
  Stream<Duration> get positionStream => _player.createPositionStream(
    minPeriod: const Duration(milliseconds: 200),
    maxPeriod: const Duration(milliseconds: 200),
  );

  @override
  Duration get position => _player.position;

  @override
  Duration? get duration => _player.duration;

  @override
  Stream<Duration> get bufferedStream => _player.bufferedPositionStream;

  @override
  Stream<bool> get playingStream => _player.playingStream;

  @override
  bool get playing => _player.playing;

  @override
  Stream<EngineState> get stateStream => _player.processingStateStream.map(
    (s) => switch (s) {
      ProcessingState.idle => EngineState.idle,
      ProcessingState.loading => EngineState.loading,
      ProcessingState.buffering => EngineState.buffering,
      ProcessingState.ready => EngineState.ready,
      ProcessingState.completed => EngineState.completed,
    },
  );

  @override
  Stream<int> get advancedStream => _advanced.stream;

  @override
  Stream<void> get completedStream => _completed.stream;

  @override
  Stream<String> get errorStream => _errors.stream;

  @override
  Future<void> load(EngineSource current, {Duration position = Duration.zero, EngineSource? next}) async {
    _current = current;
    _next = next;
    playerTrace(() => 'engine load ${current.key} at $position (next ${next?.key}) ${current.url.path}');
    try {
      await _player.setAudioSources(
        [_src(current), if (next != null) _src(next)],
        initialIndex: 0,
        initialPosition: position,
        preload: true,
      );
    } on PlayerInterruptedException {
      // Superseded by a newer load.
    } on PlayerException catch (e) {
      playerTrace(() => 'engine load failed ${e.code} ${e.message}');
      throw EngineException(e.message ?? 'Playback failed (${e.code})');
    }
  }

  @override
  Future<void> setNext(EngineSource? next) async {
    if (_current == null || next?.key == _next?.key && next?.url == _next?.url) return;
    _next = next;
    final len = _player.sequence.length;
    final at = _player.currentIndex ?? 0;
    if (len > at + 1) await _player.removeAudioSourceRange(at + 1, len);
    if (next != null) await _player.addAudioSource(_src(next));
  }

  @override
  Future<void> play() async {
    // just_audio's play() completes when playback stops; don't hold callers that long.
    unawaited(_player.play().catchError((Object e) => _errors.add(e.toString())));
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume.clamp(0.0, 1.0));

  @override
  Future<void> setSpeed(double speed) => _player.setSpeed(speed);

  @override
  Future<void> setLoopOne(bool on) => _player.setLoopMode(on ? LoopMode.one : LoopMode.off);

  @override
  Future<void> stop() async {
    _current = null;
    _next = null;
    await _player.stop();
  }

  @override
  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
    await _player.dispose();
    await _advanced.close();
    await _completed.close();
    await _errors.close();
  }
}

class EngineException implements Exception {
  const EngineException(this.message);
  final String message;
  @override
  String toString() => message;
}
