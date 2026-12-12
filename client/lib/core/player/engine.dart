// The audio engine seam. PlayerController only talks to [AudioEngine]; [JustAudioEngine] is
// the real one (ExoPlayer on Android, AVPlayer on macOS, libmpv via media_kit on Linux and
// Windows), tests use a fake. The engine holds at most two sources: the current one and the
// next one, preloaded for a gapless transition.
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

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

  /// Enough of the current source is loaded to play without waiting.
  bool get isReady;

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

  /// A skip: starts the preloaded next source (key [key]) right away, which is far quicker
  /// than a fresh [load]. Announced on [advancedStream] like a natural hand-over. False when
  /// [key] isn't the preloaded source (then the caller loads it).
  Future<bool> skipToNext(int key);

  /// Replaces the current source with [source] (the same song at another quality) at the
  /// moment playing now, without a gap: the new stream is made ready alongside and blended in
  /// over [fade]. False when the engine can't (then the caller reloads).
  Future<bool> swapCurrent(EngineSource source, {Duration fade = const Duration(milliseconds: 250)});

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
  JustAudioEngine({AudioPlayer? player})
    : _player = player ?? AudioPlayer(handleInterruptions: true, audioLoadConfiguration: loadConfiguration) {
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

  /// Start sooner. ExoPlayer waits for 2.5 s of audio before it starts (5 s after a stall)
  /// and AVPlayer waits until it thinks it will never stall; for songs encoded ahead of time
  /// on a server nearby, half a second is plenty and makes play, skip and seek feel instant.
  static const loadConfiguration = AudioLoadConfiguration(
    androidLoadControl: AndroidLoadControl(
      minBufferDuration: Duration(seconds: 30),
      maxBufferDuration: Duration(seconds: 50),
      bufferForPlaybackDuration: Duration(milliseconds: 500),
      bufferForPlaybackAfterRebufferDuration: Duration(milliseconds: 1500),
    ),
    darwinLoadControl: DarwinLoadControl(
      automaticallyWaitsToMinimizeStalling: false,
      preferredForwardBufferDuration: Duration(seconds: 30),
    ),
  );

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
  bool get isReady => _player.processingState == ProcessingState.ready;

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
  Future<bool> skipToNext(int key) async {
    final next = _next;
    if (_current == null || next == null || next.key != key) return false;
    final at = _player.currentIndex ?? 0;
    if (at + 1 >= _player.sequence.length || _player.sequence[at + 1].tag != key) return false;
    playerTrace(() => 'engine skip to preloaded $key');
    // [_onIndex] announces the hand-over, as for a gapless one.
    await _player.seekToNext();
    return true;
  }

  @override
  Future<bool> swapCurrent(EngineSource source, {Duration fade = const Duration(milliseconds: 250)}) async => false;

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

/// Engines that can overlap the end of a track with the start of the next one.
abstract interface class CrossfadeCapable {
  /// 0 = gapless hand-over (no overlap).
  Duration get crossfade;
  set crossfade(Duration value);
}

/// Two decks behind one [AudioEngine]: with [crossfade] off it is the primary deck (gapless
/// through its own playlist); with it on, the next source is preloaded paused on the other
/// deck, started [crossfade] before the end and blended with an equal-power curve (port of
/// the desktop engine's crossfade, the old client's audio_deck.rs). Only the active deck's
/// events reach the controller; the second deck is created on first use.
class CrossfadeEngine implements AudioEngine, CrossfadeCapable {
  CrossfadeEngine(AudioEngine primary, {required this.createDeck, this.tick = const Duration(milliseconds: 40)}) {
    _attach(primary);
  }

  /// Builds the second deck (another just_audio player in the app; a fake in tests).
  final AudioEngine Function() createDeck;

  /// Volume ramp step.
  final Duration tick;

  final List<AudioEngine> _decks = [];
  final List<StreamSubscription<Object?>> _subs = [];
  final _positions = StreamController<Duration>.broadcast();
  final _bufferedCtl = StreamController<Duration>.broadcast();
  final _playingCtl = StreamController<bool>.broadcast();
  final _statesCtl = StreamController<EngineState>.broadcast();
  final _advanced = StreamController<int>.broadcast();
  final _completed = StreamController<void>.broadcast();
  final _errors = StreamController<String>.broadcast();

  int _active = 0;
  Duration _crossfade = Duration.zero;

  /// A quality swap is getting the idle deck ready ([swapCurrent]); bumped to cancel it.
  int _swapSeq = 0;
  bool _swapping = false;
  Completer<void>? _swapCancel;

  /// A next source asked for during a swap ([_swapNextSet]: asked at all; null clears).
  EngineSource? _swapNext;
  bool _swapNextSet = false;
  double _volume = 1;
  double _speed = 1;

  /// The next source the controller asked for (either mode).
  EngineSource? _want;

  /// Crossfade mode: [_want] is loaded, paused and silent, on the idle deck.
  bool _prepared = false;
  int _prepareSeq = 0;
  _Fade? _fade;

  AudioEngine get _deck => _decks[_active];
  int get _idleIndex => 1 - _active;

  /// Overlap in progress (for tests and traces).
  bool get fading => _fade != null;

  void _attach(AudioEngine d) {
    final i = _decks.length;
    _decks.add(d);
    bool on() => i == _active;
    _subs.addAll([
      d.positionStream.listen((p) {
        if (!on()) return;
        _positions.add(p);
        _maybeStartFade(p);
      }),
      d.bufferedStream.listen((b) => on() ? _bufferedCtl.add(b) : null),
      d.playingStream.listen((v) => on() ? _playingCtl.add(v) : null),
      d.stateStream.listen((s) => on() ? _statesCtl.add(s) : null),
      d.advancedStream.listen((k) => on() ? _advanced.add(k) : null),
      d.completedStream.listen((_) => on() ? _completed.add(null) : null),
      d.errorStream.listen((e) {
        if (on()) {
          _errors.add(e);
        } else if (_prepared && _want != null) {
          // The silent next track failed to load: fall back to a plain gapless hand-over.
          _prepared = false;
          unawaited(_deck.setNext(_want).catchError((_) {}));
        }
      }),
    ]);
  }

  AudioEngine _idleDeck() {
    if (_decks.length < 2) {
      final d = createDeck();
      _attach(d);
      unawaited(d.setSpeed(_speed).catchError((_) {}));
    }
    return _decks[_idleIndex];
  }

  @override
  Duration get crossfade => _crossfade;

  @override
  set crossfade(Duration value) {
    final v = value < Duration.zero ? Duration.zero : value;
    if (v == _crossfade) return;
    final wasOn = _crossfade > Duration.zero;
    _crossfade = v;
    final want = _want;
    _want = null;
    if (wasOn && v == Duration.zero) {
      _cancelPrepared();
    }
    // Re-route the pending next track through the new mode.
    unawaited(setNext(want).catchError((_) {}));
  }

  void _cancelPrepared() {
    _prepareSeq++;
    if (_prepared && _decks.length > 1 && _fade == null) {
      unawaited(_decks[_idleIndex].stop().catchError((_) {}));
    }
    _prepared = false;
  }

  void _maybeStartFade(Duration pos) {
    if (_crossfade <= Duration.zero || _fade != null || !_prepared || _want == null) return;
    final d = _deck.duration;
    if (d == null || d <= Duration.zero || !_deck.playing) return;
    final remaining = d - pos;
    if (remaining > _crossfade || remaining < const Duration(milliseconds: 300)) return;
    _startFade(remaining);
  }

  void _startFade(Duration length) {
    final next = _want!;
    _startOverlap(next, length);
  }

  /// Hands over to [next] (already loaded, paused and silent on the idle deck) with an
  /// equal-power blend over [length].
  void _startOverlap(EngineSource next, Duration length) {
    final outIndex = _active;
    final f = _Fade(outIndex, _volume, length);
    _want = null;
    _prepared = false;
    _fade = f;
    _active = _idleIndex;
    playerTrace(() => 'crossfade ${length.inMilliseconds} ms into ${next.key}');
    unawaited(_deck.setVolume(0).catchError((_) {}));
    unawaited(_deck.play().catchError((_) {}));
    _advanced.add(next.key);
    f.timer = Timer.periodic(tick, (_) => _step(f));
  }

  void _step(_Fade f) {
    if (!identical(_fade, f)) return;
    final t = f.length.inMilliseconds <= 0
        ? 1.0
        : (f.watch.elapsedMilliseconds / f.length.inMilliseconds).clamp(0.0, 1.0);
    unawaited(_decks[f.out].setVolume(f.outVolume * math.cos(t * math.pi / 2)).catchError((_) {}));
    unawaited(_deck.setVolume(_volume * math.sin(t * math.pi / 2)).catchError((_) {}));
    if (t >= 1) _finishFade();
  }

  /// Ends an overlap at once (pause, seek, load, or the ramp finished).
  void _finishFade() {
    final f = _fade;
    if (f == null) return;
    _fade = null;
    f.timer?.cancel();
    unawaited(_decks[f.out].stop().catchError((_) {}));
    unawaited(_deck.setVolume(_volume).catchError((_) {}));
    // A next track requested during the overlap waits for the outgoing deck to free up.
    final want = _want;
    if (want != null && _crossfade > Duration.zero && !_prepared) {
      _want = null;
      unawaited(setNext(want).catchError((_) {}));
    }
  }

  @override
  Stream<Duration> get positionStream => _positions.stream;
  @override
  Duration get position => _deck.position;
  @override
  Duration? get duration => _deck.duration;
  @override
  Stream<Duration> get bufferedStream => _bufferedCtl.stream;
  @override
  Stream<bool> get playingStream => _playingCtl.stream;
  @override
  bool get playing => _deck.playing;
  @override
  bool get isReady => _deck.isReady;
  @override
  Stream<EngineState> get stateStream => _statesCtl.stream;
  @override
  Stream<int> get advancedStream => _advanced.stream;
  @override
  Stream<void> get completedStream => _completed.stream;
  @override
  Stream<String> get errorStream => _errors.stream;

  @override
  Future<void> load(EngineSource current, {Duration position = Duration.zero, EngineSource? next}) async {
    _abortSwap();
    _finishFade();
    _cancelPrepared();
    _want = null;
    if (_crossfade <= Duration.zero) {
      _want = next;
      await _deck.setVolume(_volume);
      return _deck.load(current, position: position, next: next);
    }
    await _deck.setVolume(_volume);
    await _deck.load(current, position: position);
    if (next != null) await setNext(next);
  }

  @override
  Future<void> setNext(EngineSource? next) async {
    if (_swapping) {
      // The idle deck is busy with a swap: this applies to the new deck once it takes over.
      _swapNext = next;
      _swapNextSet = true;
      return;
    }
    if (_crossfade <= Duration.zero) {
      _want = next;
      return _deck.setNext(next);
    }
    if (next?.key == _want?.key && next?.url == _want?.url && (_prepared || next == null)) return;
    await _deck.setNext(null);
    _cancelPrepared();
    _want = next;
    if (next == null || _fade != null) return;
    final seq = _prepareSeq;
    final idle = _idleDeck();
    try {
      await idle.setVolume(0);
      await idle.load(next);
      await idle.pause();
      if (seq == _prepareSeq && identical(_want, next)) _prepared = true;
    } catch (e) {
      playerTrace(() => 'crossfade prepare failed: $e');
      if (seq == _prepareSeq && identical(_want, next)) await _deck.setNext(next);
    }
  }

  @override
  Future<void> play() => _deck.play();

  @override
  Future<bool> skipToNext(int key) async {
    if (_swapping || _fade != null) return false;
    final want = _want;
    if (want == null || want.key != key) return false;
    if (_crossfade <= Duration.zero) return _deck.skipToNext(key);
    if (!_prepared) return false;
    // The next song waits ready on the other deck: a quick blend instead of a reload.
    _want = null;
    _prepared = false;
    playerTrace(() => 'skip into prepared $key');
    _startOverlap(want, skipFade);
    return true;
  }

  /// The blend when skipping into a prepared song (short: it should feel immediate).
  static const skipFade = Duration(milliseconds: 160);

  /// How far ahead of the playing position a swap loads the new stream, so it is ready by the
  /// time the music gets there.
  static const swapLead = Duration(milliseconds: 1800);

  /// Longest wait for the new stream to be ready before a swap gives up.
  static const swapReadyTimeout = Duration(seconds: 6);

  void _abortSwap() {
    if (!_swapping) return;
    _swapSeq++;
    _swapping = false;
    final c = _swapCancel;
    if (c != null && !c.isCompleted) c.complete();
    _swapNextSet = false;
    _swapNext = null;
    if (_decks.length > 1) unawaited(_decks[_idleIndex].stop().catchError((_) {}));
  }

  @override
  Future<bool> swapCurrent(EngineSource source, {Duration fade = const Duration(milliseconds: 250)}) async {
    if (_swapping) _abortSwap();
    _finishFade();
    // The idle deck is needed: a next song prepared there is let go (asked for again after).
    final pending = _want;
    _cancelPrepared();
    _want = null;
    await _deck.setNext(null);
    final seq = ++_swapSeq;
    _swapping = true;
    final cancel = _swapCancel = Completer<void>();
    _swapNext = pending;
    _swapNextSet = pending != null;
    final out = _deck;
    final outIndex = _active;
    final idle = _idleDeck();
    final wasPlaying = out.playing;
    final start = out.position + (wasPlaying ? swapLead * _speed : Duration.zero);
    playerTrace(() => 'swap ${source.key} at $start');
    bool alive() => seq == _swapSeq && _swapping;
    try {
      await idle.setVolume(0);
      await idle.load(source, position: start);
      await idle.pause();
      // Ready means enough is buffered to play at once (the player's state streams repeat
      // the latest state to a new listener, so this can't miss it).
      if (!idle.isReady && alive()) {
        await Future.any([
          idle.stateStream.firstWhere((s) => s == EngineState.ready).timeout(swapReadyTimeout),
          cancel.future,
        ]);
      }
    } catch (e) {
      playerTrace(() => 'swap failed: $e');
      if (alive()) _abortSwap();
      return false;
    }
    if (!alive()) return false;
    if (out.playing) {
      final now = out.position;
      if (now < start) {
        // Ready early: wait until the music reaches the point the new stream starts at.
        final wait = Duration(microseconds: ((start - now).inMicroseconds / _speed).round());
        await Future.any([Future<void>.delayed(wait), cancel.future]);
        if (!alive()) return false;
      } else {
        // The new stream took longer than the lead: catch it up to the music.
        await idle.seek(out.position + const Duration(milliseconds: 120));
        if (!alive()) return false;
      }
    } else {
      await idle.seek(out.position);
      if (!alive()) return false;
    }
    _swapping = false;
    final nextSet = _swapNextSet;
    final next = _swapNext;
    _swapNextSet = false;
    _swapNext = null;
    if (out.playing) {
      _active = 1 - outIndex;
      final f = _Fade(outIndex, _volume, fade);
      _fade = f;
      unawaited(_deck.play().catchError((_) {}));
      f.timer = Timer.periodic(tick, (_) => _step(f));
    } else {
      _active = 1 - outIndex;
      unawaited(out.stop().catchError((_) {}));
      await _deck.setVolume(_volume);
    }
    if (nextSet) unawaited(setNext(next).catchError((_) {}));
    return true;
  }

  @override
  Future<void> pause() async {
    _finishFade();
    await _deck.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    _abortSwap();
    _finishFade();
    await _deck.seek(position);
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, 1.0);
    if (_fade == null) await _deck.setVolume(_volume);
  }

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
    for (final d in _decks) {
      await d.setSpeed(speed);
    }
  }

  @override
  Future<void> setLoopOne(bool on) => _deck.setLoopOne(on);

  @override
  Future<void> stop() async {
    _abortSwap();
    _finishFade();
    _cancelPrepared();
    _want = null;
    for (final d in _decks) {
      await d.stop();
    }
  }

  @override
  Future<void> dispose() async {
    _fade?.timer?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    for (final d in _decks) {
      await d.dispose();
    }
    for (final c in [_positions, _bufferedCtl, _playingCtl, _statesCtl, _advanced, _completed, _errors]) {
      await c.close();
    }
  }
}

class _Fade {
  _Fade(this.out, this.outVolume, this.length);
  final int out;
  final double outVolume;
  final Duration length;
  final Stopwatch watch = Stopwatch()..start();
  Timer? timer;
}

class EngineException implements Exception {
  const EngineException(this.message);
  final String message;
  @override
  String toString() => message;
}
