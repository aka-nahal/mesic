// The playback brain (port of app/src/lib/playback.svelte.ts): queue, gapless preloading of
// the next track, signed-URL lifetime (re-sign on expiry, resume and failed loads), quality
// tiers with seamless mid-track swaps, play reporting, and the persisted queue/position.
// No Flutter widgets or Riverpod in here: everything external is injected, so it is testable.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../api/api_error.dart';
import '../models/models.dart';
import 'engine.dart';
import 'quality.dart';
import 'queue.dart';

typedef StreamResolver = Future<StreamUrl> Function(Track track, Tier tier);
typedef PlayReporter = Future<void> Function(PlayReport report);

/// Content-Type and size of a stream (used to label originals: "FLAC ~ 910 kbps").
typedef MediaProbe = Future<({String? mime, int? bytes})> Function(Uri url);
typedef AutoplayResolver = Future<List<Track>> Function(List<Id> recent);

/// Where the queue and position survive restarts (SharedPreferences in the app).
abstract interface class QueueStore {
  Map<String, dynamic>? load();
  Future<void> save(Map<String, dynamic> data);
}

class MemoryQueueStore implements QueueStore {
  Map<String, dynamic>? data;
  @override
  Map<String, dynamic>? load() => data;
  @override
  Future<void> save(Map<String, dynamic> d) async => data = d;
}

/// Everything the UI shows about playback except the fast-moving position.
@immutable
class PlayerSnapshot {
  const PlayerSnapshot({
    this.queue = const [],
    this.index = -1,
    this.playing = false,
    this.buffering = false,
    this.repeat = QueueRepeat.off,
    this.shuffle = false,
    this.volume = 1.0,
    this.quality,
    this.error,
    this.originalAllowed = true,
    this.ended = false,
    this.switching = false,
    this.speed = 1.0,
    this.sleepAt,
    this.sleepAtEndOfTrack = false,
  });

  final List<QueueEntry> queue;
  final int index;
  final bool playing;

  /// Loading or buffering (show a spinner on the play button).
  final bool buffering;
  final QueueRepeat repeat;
  final bool shuffle;
  final double volume;

  /// What is (or will be) streamed for the current track.
  final StreamQuality? quality;
  final String? error;

  /// False once the server refused `original` (admin setting): disable it in selectors.
  final bool originalAllowed;

  /// The queue ran out; Play restarts the current track.
  final bool ended;

  /// A quality change is swapping the stream mid-track (position is kept).
  final bool switching;

  /// Playback speed (1.0 = normal).
  final double speed;

  /// Sleep timer: playback fades out and pauses at this time (session only).
  final DateTime? sleepAt;

  /// Sleep timer: pause when the current track ends.
  final bool sleepAtEndOfTrack;

  bool get sleepTimerOn => sleepAt != null || sleepAtEndOfTrack;

  QueueEntry? get currentEntry => index >= 0 && index < queue.length ? queue[index] : null;
  Track? get track => currentEntry?.track;
  bool get hasTrack => track != null;
  List<QueueEntry> get nextUp => index < 0 || index + 1 > queue.length ? const [] : queue.sublist(index + 1);
  bool get hasNext => index + 1 < queue.length || repeat != QueueRepeat.off;
}

/// Position, buffered position and duration (ticks ~5x per second while playing).
@immutable
class PositionState {
  const PositionState(this.position, this.buffered, this.duration);
  static const zero = PositionState(Duration.zero, Duration.zero, Duration.zero);

  final Duration position;
  final Duration buffered;
  final Duration duration;

  double get progress =>
      duration.inMilliseconds <= 0 ? 0 : (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
}

class _Resolved {
  _Resolved({required this.key, required this.track, required this.url, required this.tier, required this.quality});
  final int key;
  final Track track;
  final StreamUrl url;
  final Tier tier;
  StreamQuality quality;

  Uri get uri => Uri.parse(url.url);
}

class PlayerController {
  PlayerController({
    required AudioEngine engine,
    required this.resolveStreamUrl,
    required this.reportPlay,
    required this._store,
    this.probe,
    this.autoplayResolver,
    QualityPrefs quality = const QualityPrefs(),
    this._network = NetworkKind.wifi,
    DateTime Function()? clock,
  }) : _engine = engine,
       _prefs = quality,
       _now = clock ?? DateTime.now {
    _subs.addAll([
      engine.positionStream.listen(_onTick),
      engine.bufferedStream.listen((b) => _buffered = b),
      engine.advancedStream.listen(_onAdvanced),
      engine.completedStream.listen((_) => _onCompleted()),
      engine.errorStream.listen(_onEngineError),
      engine.playingStream.listen(_onEnginePlaying),
      engine.stateStream.listen(_onEngineState),
    ]);
    _restore();
  }

  /// Fetches a signed stream URL. Replaceable (a group session hands out its own URLs).
  StreamResolver resolveStreamUrl;
  final PlayReporter reportPlay;

  /// A play that wasn't a skip ended (offline: keep recently played songs on the device).
  void Function(Track track, PlayReport report)? onPlayed;
  final MediaProbe? probe;
  final AutoplayResolver? autoplayResolver;

  final AudioEngine _engine;
  final QueueStore _store;
  final DateTime Function() _now;
  final List<StreamSubscription<Object?>> _subs = [];
  final _states = StreamController<PlayerSnapshot>.broadcast();
  final _positions = StreamController<PositionState>.broadcast();

  static const _skipThreshold = Duration(seconds: 30);
  static const _preloadWindow = Duration(seconds: 45);

  /// On Wi-Fi: how long a song plays before the next one is made ready (not at once, so a
  /// run of quick skips doesn't load songs nobody hears, and the new song gets the bandwidth).
  static const _earlyPreloadAfter = Duration(seconds: 6);
  static const _restartThreshold = Duration(seconds: 3);

  PlayQueue _q = PlayQueue();
  QualityPrefs _prefs;
  NetworkKind _network;
  bool _originalAllowed = true;
  double _volume = 1.0;
  double _speed = 1.0;

  /// Extra volume factor for fades (quality swap, sleep timer).
  double _fadeFactor = 1.0;
  bool _switching = false;

  /// The tier the running mid-track swap is loading (a newer choice supersedes it).
  Tier? _swapTarget;

  /// Volume to come back to on unmute.
  double _unmuted = 0.7;
  Timer? _persistTimer;

  /// Auto's own ceiling after stalls (null = none).
  Tier? _autoCap;
  final List<DateTime> _stalls = [];
  DateTime? _lastStall;
  Timer? _stallTimer;
  Timer? _recoverTimer;

  /// Buffering right after a load, seek or track change is expected, not a stall.
  DateTime _stallGraceUntil = DateTime.fromMillisecondsSinceEpoch(0);
  static const _stallGrace = Duration(seconds: 3);

  DateTime? _sleepAt;
  bool _sleepEndOfTrack = false;
  Timer? _sleepTimer;

  /// Apply ReplayGain / R128 track gain (see [setNormalize]).
  bool normalize = true;

  /// Volume ramp around a mid-track quality swap (0 in tests).
  Duration swapFade = const Duration(milliseconds: 180);

  /// Fade-out before the sleep timer pauses.
  Duration sleepFade = const Duration(seconds: 8);

  /// The sleep timer ran out while a group session or another Connect device drives playback:
  /// stops this device's part there too (PlaybackRemote.sleep).
  void Function()? sleepRemote;

  /// Auto steps down a tier when one stall lasts this long...
  Duration stallTimeout = const Duration(seconds: 4);

  /// ...or after this many stalls within [stallWindow].
  int stallLimit = 3;
  Duration stallWindow = const Duration(minutes: 1);

  /// Auto tries its usual tier again on a new track after this long without stalls.
  Duration autoRecovery = const Duration(minutes: 10);

  /// Keep playing similar tracks when the queue runs out.
  bool autoplay = true;

  _Resolved? _loaded;
  _Resolved? _preloaded;
  bool _preloading = false;

  /// Signed stream URLs by track and tier, fetched ahead (the songs either side of the
  /// current one), so a skip doesn't wait on the server. Downloads aren't kept: they resolve
  /// on the device anyway.
  final _signed = <(Id, Tier), StreamUrl>{};
  final _signing = <(Id, Tier), Future<StreamUrl>>{};
  static const _signedKeep = 16;

  /// A kept URL is used only while it has at least this long left.
  static const _signedMargin = Duration(seconds: 90);
  bool _engineLoaded = false;
  bool _playing = false;
  bool _buffering = false;
  bool _stopped = false;
  bool _autoplayBusy = false;
  String? _error;
  int _loadSeq = 0;
  int _recoveries = 0;
  Duration _restorePos = Duration.zero;
  Duration _position = Duration.zero;
  Duration _buffered = Duration.zero;
  int _listenedMs = 0;
  int _lastPosMs = 0;
  DateTime _startedAt = DateTime.now();
  DateTime _lastSave = DateTime.fromMillisecondsSinceEpoch(0);
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  bool _disposed = false;

  // ---------- reading ----------

  PlayerSnapshot get state => _snapshot;
  Stream<PlayerSnapshot> get states => _states.stream;
  Stream<PositionState> get positions => _positions.stream;
  Duration get position => _engineLoaded ? _position : _restorePos;
  PositionState get positionState => PositionState(position, _buffered, _duration);
  QualityPrefs get qualityPrefs => _prefs;
  NetworkKind get network => _network;

  Duration get _duration {
    final d = _engineLoaded ? _engine.duration : null;
    if (d != null && d > Duration.zero) return d;
    return _q.current?.duration ?? Duration.zero;
  }

  // ---------- queue actions ----------

  /// Replaces the queue with [tracks] and plays from [start] (optionally shuffled). Shuffled
  /// without a [start] begins on a random track.
  Future<void> playTracks(List<Track> tracks, {int? start, bool shuffle = false}) async {
    if (tracks.isEmpty) return;
    _report(finished: false);
    _q.setTracks(tracks, start: start, shuffle: shuffle);
    await _loadCurrent(Duration.zero, autoplay: true);
  }

  /// Replaces the queue with [tracks] and loads [start] at [position], playing or paused
  /// (Connect hand-over, group sessions joining mid-track).
  Future<void> playTracksAt(
    List<Track> tracks, {
    int start = 0,
    Duration position = Duration.zero,
    bool play = true,
  }) async {
    if (tracks.isEmpty) return;
    _report(finished: false);
    _q.setTracks(tracks, start: start);
    await _loadCurrent(position, autoplay: play);
  }

  /// Inserts right after the current track.
  Future<void> playNext(List<Track> tracks) async {
    final empty = _q.isEmpty;
    _q.playNext(tracks);
    await _afterAdd(empty);
  }

  /// Appends to the end of the queue.
  Future<void> enqueue(List<Track> tracks) async {
    final empty = _q.isEmpty;
    _q.enqueue(tracks);
    await _afterAdd(empty);
  }

  Future<void> _afterAdd(bool wasEmpty) async {
    if (wasEmpty) return _loadCurrent(Duration.zero, autoplay: true);
    if (_stopped && _q.index + 1 < _q.length) {
      _q.jump(_q.index + 1);
      return _loadCurrent(Duration.zero, autoplay: false);
    }
    _changed();
  }

  /// Plays queue slot [i].
  Future<void> jump(int i) async {
    if (i < 0 || i >= _q.length) return;
    _report(finished: false);
    _q.jump(i);
    await _loadCurrent(Duration.zero, autoplay: true);
  }

  Future<void> remove(int i) async {
    if (i < 0 || i >= _q.length) return;
    if (i != _q.index) {
      _q.remove(i);
      return _changed();
    }
    // The current track goes: count what was heard of it, then move on (or stop).
    _report(finished: false);
    final wasLast = i == _q.length - 1;
    final playing = _playing && !_stopped;
    _q.remove(i);
    if (_q.index < 0) {
      await _engine.stop();
      _engineLoaded = false;
      _loaded = null;
      _playing = false;
      return _changed();
    }
    if (wasLast) {
      if (_q.repeat != QueueRepeat.all) return _stop();
      _q.jump(0);
    }
    await _loadCurrent(Duration.zero, autoplay: playing);
  }

  void move(int from, int to) {
    _q.move(from, to);
    _changed();
  }

  void clearUpcoming() {
    for (var i = _q.length - 1; i > _q.index; i--) {
      _q.remove(i);
    }
    _changed();
  }

  /// Puts [tracks] back at queue position [index] (undo of a removal).
  Future<void> insertAt(int index, List<Track> tracks, {bool queued = false}) async {
    final empty = _q.isEmpty;
    _q.insertAt(index, tracks, origin: queued ? QueueOrigin.queued : QueueOrigin.context);
    await _afterAdd(empty);
  }

  /// Removes only the songs the user queued ("Next up"), keeping the rest of the album/playlist.
  void clearQueued() {
    _q.removeUpcoming((e) => e.isQueued);
    _changed();
  }

  /// Moves slot [i] right after the current track as a queued song ("Play next" from the queue).
  void moveToNext(int i) {
    if (i <= _q.index || i >= _q.length) return;
    final key = _q.items[i].key;
    _q.move(i, _q.index + 1);
    _q.setOrigin(_q.items.indexWhere((e) => e.key == key), QueueOrigin.queued);
    _changed();
  }

  /// Marks slot [i] as queued by the user or as part of the album/playlist (after a drag
  /// between the queue's sections).
  void setQueued(int i, bool queued) {
    _q.setOrigin(i, queued ? QueueOrigin.queued : QueueOrigin.context);
    _changed();
  }

  void setShuffle(bool on) {
    _q.setShuffle(on);
    _changed();
  }

  void toggleShuffle() => setShuffle(!_q.shuffled);

  Future<void> setRepeat(QueueRepeat mode) async {
    _q.repeat = mode;
    if (_engineLoaded) await _engine.setLoopOne(mode == QueueRepeat.one);
    _changed();
  }

  Future<void> cycleRepeat() => setRepeat(_q.repeat.next);

  // ---------- transport ----------

  Future<void> toggle() => _playing ? pause() : play();

  Future<void> play() async {
    if (_q.current == null || _playing) return;
    if (!_engineLoaded && _buffering && !_stopped) {
      // A load is under way (paused during it): it starts playing when it lands.
      _playing = true;
      return _changed(persist: false);
    }
    if (!_engineLoaded || _stopped) {
      return _loadCurrent(_stopped ? Duration.zero : _restorePos, autoplay: true);
    }
    if (_needsResign(_position)) {
      return _reload(_position, play: true);
    }
    _playing = true;
    _changed(persist: false);
    await _engine.play();
  }

  Future<void> pause() async {
    if (!_playing) return;
    _playing = false;
    _changed();
    // During a load the engine has nothing to pause yet; the load honours [_playing].
    await _engine.pause();
  }

  Future<void> next() async {
    _report(finished: false);
    if (await _skipIntoPreloaded()) return;
    if (_q.advance(auto: false)) {
      await _loadCurrent(Duration.zero, autoplay: true);
    } else {
      await _autoplayOrStop();
    }
  }

  /// A skip to the song the engine already holds ready (preloaded for a gapless or
  /// crossfaded hand-over): the engine starts it at once and [_onAdvanced] takes it from
  /// there, as when a song ends. False when there is no such song.
  Future<bool> _skipIntoPreloaded() async {
    final pre = _preloaded;
    final i = _q.nextIndex(auto: false);
    if (pre == null || !_engineLoaded || _switching || i < 0 || i >= _q.length) return false;
    final target = _q.items[i];
    if (target.key != pre.key || pre.tier != effectiveTier || pre.url.expiresSoon(now: _now())) return false;
    if (_q.upcomingEntry?.key != target.key) return false;
    if (!await _engine.skipToNext(target.key)) return false;
    // A skip starts playing, like any other.
    if (!_playing) {
      _playing = true;
      await _engine.play();
      _changed();
    }
    return true;
  }

  Future<void> previous() async {
    if (position > _restartThreshold || (_q.index == 0 && _q.repeat != QueueRepeat.all)) {
      return seek(Duration.zero);
    }
    _report(finished: false);
    _q.back();
    await _loadCurrent(Duration.zero, autoplay: true);
  }

  Future<void> seek(Duration to) async {
    final d = _duration;
    if (d > Duration.zero && to > d) to = d;
    if (to < Duration.zero) to = Duration.zero;
    _lastPosMs = to.inMilliseconds;
    if (!_engineLoaded) {
      _restorePos = to;
      _emitPosition();
      return _changed();
    }
    _position = to;
    _emitPosition();
    _graceStalls();
    if (_needsResign(to)) return _reload(to, play: _playing);
    await _engine.seek(to);
  }

  Future<void> setVolume(double v) async {
    _volume = v.clamp(0.0, 1.0);
    if (_volume > 0.02) _unmuted = _volume;
    await _applyVolume();
    _changed(persist: false);
    // Saved shortly after the last change (a slider drag sends many), paused or not.
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 400), _persist);
  }

  /// Mute, or back to the level before muting.
  Future<void> toggleMute() => setVolume(_volume <= 0.02 ? _unmuted : 0);

  // ---------- quality ----------

  /// Sets the preference for the current network type and swaps the stream if needed.
  Future<void> setTier(TierChoice choice) => setQualityPrefs(_prefs.withChoice(_network, choice));

  Future<void> setQualityPrefs(QualityPrefs prefs) async {
    if (prefs.forNetwork(_network) != _prefs.forNetwork(_network)) _autoCap = null;
    _prefs = prefs;
    await _applyQuality();
  }

  Future<void> setNetwork(NetworkKind network) async {
    if (network == _network) return;
    _network = network;
    forgetSignedUrls();
    _autoCap = null;
    _stalls.clear();
    if (network != NetworkKind.offline) await _applyQuality();
  }

  /// What the server says about originals (`GET me`), so selectors know before any 403.
  Future<void> setOriginalAllowed(bool allowed) async {
    if (allowed == _originalAllowed) return;
    _originalAllowed = allowed;
    await _applyQuality();
  }

  bool get originalAllowed => _originalAllowed;

  /// The tier the current track would stream at right now.
  Tier get effectiveTier => resolveStreamTier(_prefs, _network, originalAllowed: _originalAllowed, autoCap: _autoCap);

  /// The tier the current choice gives without Auto's stall limit.
  Tier get _uncappedTier => resolveStreamTier(_prefs, _network, originalAllowed: _originalAllowed);

  bool get _dataSaverActive => _prefs.dataSaver && _network == NetworkKind.mobile;

  bool get _lowered => effectiveTier != _uncappedTier;

  // ---------- audio ----------

  /// ReplayGain / R128 normalisation on or off (applies at once).
  Future<void> setNormalize(bool on) async {
    normalize = on;
    await _applyVolume();
  }

  /// Overlap between tracks (0 = gapless). No-op on engines without crossfade.
  void setCrossfade(Duration d) {
    if (_engine case final CrossfadeCapable e) e.crossfade = d;
  }

  Duration get crossfade => switch (_engine) {
    final CrossfadeCapable e => e.crossfade,
    _ => Duration.zero,
  };

  bool get supportsCrossfade => _engine is CrossfadeCapable;

  Future<void> setSpeed(double speed) async {
    _speed = speed.clamp(0.5, 2.0);
    await _engine.setSpeed(_speed);
    _changed(persist: false);
  }

  /// Sleep timer: fade out and pause after [after] (null turns it off). Session only.
  void setSleepTimer(Duration? after) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepEndOfTrack = false;
    _sleepAt = after == null ? null : _now().add(after);
    if (after != null) _sleepTimer = Timer(after, () => unawaited(_sleepNow()));
    _changed(persist: false);
  }

  /// Sleep timer: pause when the current track ends ([on] false turns it off).
  void setSleepAtEndOfTrack(bool on) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAt = null;
    _sleepEndOfTrack = on;
    _changed(persist: false);
  }

  Future<void> _sleepNow() async {
    _sleepTimer = null;
    _sleepAt = null;
    if (_playing) await _fadeTo(0, sleepFade);
    sleepRemote?.call();
    if (_playing) {
      await pause();
      _fadeFactor = 1;
      await _applyVolume();
    }
    _changed(persist: false);
  }

  /// Ramps the fade factor to [target] over [d].
  Future<void> _fadeTo(double target, Duration d) async {
    const steps = 12;
    if (d <= Duration.zero) {
      _fadeFactor = target;
      return _applyVolume();
    }
    final from = _fadeFactor;
    for (var i = 1; i <= steps; i++) {
      await Future<void>.delayed(d ~/ steps);
      if (_disposed) return;
      _fadeFactor = from + (target - from) * i / steps;
      await _applyVolume();
    }
  }

  Future<void> _applyQuality() async {
    final entry = _q.currentEntry;
    final loaded = _loaded;
    if (entry == null) return _changed(persist: false);
    final choice = _prefs.forNetwork(_network);
    if (_switching && _swapTarget != null) {
      // A swap is still loading: a different choice supersedes it (the latest pick wins).
      _preloaded = null;
      if (effectiveTier != _swapTarget) return _swapStream(entry);
      return _changed(persist: false);
    }
    if (!_engineLoaded || loaded == null || loaded.key != entry.key) {
      // A track load is under way; it re-checks the tier when it lands.
      return _changed(persist: false);
    }
    // The preloaded next track was signed for the old tier.
    _preloaded = null;
    if (effectiveTier == loaded.tier) {
      loaded.quality = loaded.quality.copyWith(
        choice: choice,
        network: _network,
        lowered: _lowered,
        dataSaver: _dataSaverActive,
        fellBack: !_originalAllowed && choice.tier == Tier.original && !_dataSaverActive,
      );
      await _engine.setNext(null);
      return _changed(persist: false);
    }
    await _swapStream(entry);
  }

  /// Mid-track tier change: sign the new URL while the old stream keeps playing, then load it
  /// at the position reached by then. Not a new play: listen time carries on.
  Future<void> _swapStream(QueueEntry entry) async {
    final seq = ++_loadSeq;
    _switching = true;
    _swapTarget = effectiveTier;
    _changed(persist: false);
    try {
      final r = await _resolve(entry);
      if (seq != _loadSeq || _disposed) return;
      // Seamless: the engine readies the new stream alongside the playing one and blends
      // across at the same moment of the song. No silence, no buffering state.
      if (_engineLoaded && await _engine.swapCurrent(EngineSource(key: entry.key, url: r.uri))) {
        if (seq != _loadSeq || _disposed) return;
        _loaded = r;
        _preloaded = null;
        await _engine.setLoopOne(_q.repeat == QueueRepeat.one);
        _probe(r);
        // After the finally below: a choice made while it ran is applied now.
        scheduleMicrotask(() {
          if (seq == _loadSeq && identical(_loaded, r)) _recheckQuality(r);
        });
        return;
      }
      if (seq != _loadSeq || _disposed) return;
      // Otherwise a short dip instead of a click: fade out, swap at the position reached, fade in.
      if (_playing) await _fadeTo(0, swapFade);
      if (seq != _loadSeq || _disposed) return;
      // An earlier swap may be loading still: then the last position heard is the one to keep.
      final at = _engineLoaded ? _engine.position : _position;
      _buffering = true;
      _engineLoaded = false;
      _restorePos = at;
      _changed(persist: false);
      await _engine.load(
        EngineSource(key: entry.key, url: r.uri),
        position: at,
      );
      if (seq != _loadSeq) return;
      _engineLoaded = true;
      _loaded = r;
      _preloaded = null;
      _position = at;
      _lastPosMs = at.inMilliseconds;
      _graceStalls();
      await _engine.setLoopOne(_q.repeat == QueueRepeat.one);
      await _applyVolume();
      // Play or pause as the user wants now (they may have paused during the swap).
      if (_playing) {
        await _engine.play();
      } else {
        await _engine.pause();
      }
      _probe(r);
      if (_playing) await _fadeTo(1, swapFade);
    } catch (e) {
      if (seq == _loadSeq) _error = _message(e);
    } finally {
      if (seq == _loadSeq) {
        if (_fadeFactor != 1 && !_disposed) {
          _fadeFactor = 1;
          unawaited(_applyVolume());
        }
        _buffering = false;
        _switching = false;
        _swapTarget = null;
      }
      _changed(persist: false);
    }
    if (seq == _loadSeq && _loaded != null) _recheckQuality(_loaded!);
  }

  /// After a load or swap lands: a choice made while it ran is applied now (the latest wins).
  void _recheckQuality(_Resolved r) {
    if (!identical(_loaded, r) || _switching || _disposed) return;
    final q = r.quality;
    if (r.tier != effectiveTier || q.choice != _prefs.forNetwork(_network) || q.network != _network) {
      unawaited(_applyQuality());
    }
  }

  /// Any track load, swap or user action ends a running swap (its flag must not linger).
  void _endSwap() {
    if (!_switching) return;
    _switching = false;
    _swapTarget = null;
    if (_fadeFactor != 1) {
      _fadeFactor = 1;
      unawaited(_applyVolume());
    }
  }

  /// Buffering is expected for a moment after a load, seek or track change: not a stall.
  void _graceStalls() {
    _stallGraceUntil = _now().add(_stallGrace);
    _stallTimer?.cancel();
    _stallTimer = null;
  }

  // ---------- internals ----------

  /// The signed URL is (about to be) expired and the engine may still need to fetch from it.
  bool _needsResign(Duration at) {
    final l = _loaded;
    if (l == null || !l.url.expiresSoon(now: _now())) return false;
    final d = _duration;
    final fullyBuffered = d > Duration.zero && _buffered >= d - const Duration(seconds: 1);
    return !fullyBuffered;
  }

  /// The stream URL of [t] at [tier]: a kept one while it is fresh, else asked for (one
  /// request per song at a time). [fresh]: always ask (a load that failed with a kept URL).
  Future<StreamUrl> _sign(Track t, Tier tier, {bool fresh = false}) {
    final k = (t.id, tier);
    final hit = _signed[k];
    if (!fresh && hit != null && !hit.expiresSoon(now: _now(), margin: _signedMargin)) return SynchronousFuture(hit);
    if (!fresh) {
      final pending = _signing[k];
      if (pending != null) return pending;
    }
    final f = resolveStreamUrl(t, tier).then((u) {
      _signed.remove(k);
      if (!u.downloaded) {
        _signed[k] = u;
        while (_signed.length > _signedKeep) {
          _signed.remove(_signed.keys.first);
        }
      }
      return u;
    });
    _signing[k] = f;
    f.whenComplete(() {
      if (identical(_signing[k], f)) _signing.remove(k);
    }).ignore();
    return f;
  }

  /// Forgets kept stream URLs (another server, another network).
  void forgetSignedUrls() {
    _signed.clear();
    _signing.clear();
  }

  /// Signs the songs a skip would go to (next and previous) at the current tier, in the
  /// background.
  void _warm() {
    if (_disposed || _network == NetworkKind.offline) return;
    final tier = effectiveTier;
    final items = _q.items;
    final at = _q.index;
    for (final i in {_q.nextIndex(auto: false), _q.nextIndex(auto: true), at - 1}) {
      if (i < 0 || i >= items.length || i == at) continue;
      unawaited(_sign(items[i].track, tier).then((_) {}, onError: (_) {}));
    }
  }

  Future<_Resolved> _resolve(QueueEntry entry, {bool fresh = false}) async {
    final choice = _prefs.forNetwork(_network);
    var tier = effectiveTier;
    var fellBack = !_originalAllowed && choice.tier == Tier.original && !_dataSaverActive;
    StreamUrl url;
    try {
      url = await _sign(entry.track, tier, fresh: fresh);
    } on ForbiddenException {
      if (tier != Tier.original) rethrow;
      // The server doesn't allow originals: remember and stream High instead.
      _originalAllowed = false;
      fellBack = true;
      tier = Tier.high;
      url = await _sign(entry.track, tier, fresh: fresh);
    }
    return _Resolved(
      key: entry.key,
      track: entry.track,
      url: url,
      tier: tier,
      quality: StreamQuality.fromStream(
        url,
        tier,
        choice,
        _network,
        fellBack: fellBack,
        lowered: _lowered,
        dataSaver: _dataSaverActive,
      ),
    );
  }

  Future<void> _loadCurrent(Duration start, {required bool autoplay}) async {
    _maybeRecoverAuto();
    playerTrace(() => 'load ${_q.current?.title} at $start (autoplay $autoplay, tier $effectiveTier)');
    final entry = _q.currentEntry;
    if (entry == null) return;
    final seq = ++_loadSeq;
    _endSwap();
    _stopped = false;
    _error = null;
    _recoveries = 0;
    _listenedMs = 0;
    _lastPosMs = start.inMilliseconds;
    _position = start;
    // Until the engine has it, this is the position to show (not one restored at launch).
    _restorePos = start;
    _buffered = Duration.zero;
    _startedAt = _now();
    _buffering = true;
    _playing = autoplay;
    _engineLoaded = false;
    _changed();
    _emitPosition();
    try {
      final pre = _preloaded;
      final r = pre != null && pre.key == entry.key && pre.tier == effectiveTier && !pre.url.expiresSoon(now: _now())
          ? pre
          : await _resolve(entry);
      _preloaded = null;
      if (seq != _loadSeq || _disposed) return;
      await _engine.load(
        EngineSource(key: entry.key, url: r.uri),
        position: start,
      );
      if (seq != _loadSeq || _disposed) return;
      _loaded = r;
      _engineLoaded = true;
      _graceStalls();
      await _engine.setLoopOne(_q.repeat == QueueRepeat.one);
      await _applyVolume();
      // [autoplay] was the wish when the load began; a pause or play since then wins.
      if (_playing) {
        await _engine.play();
      } else {
        await _engine.pause();
      }
      _probe(r);
    } catch (e) {
      if (seq != _loadSeq) return;
      _error = _message(e);
      _playing = false;
    } finally {
      if (seq == _loadSeq) _buffering = false;
      _changed();
    }
    if (seq == _loadSeq && _loaded != null) _recheckQuality(_loaded!);
    unawaited(_preloadNext());
    if (seq == _loadSeq) _warm();
  }

  /// Re-signs the current track's URL and reloads it at [at] (expired URL, failed load).
  Future<void> _reload(Duration at, {required bool play}) async {
    final entry = _q.currentEntry;
    if (entry == null) return;
    final seq = ++_loadSeq;
    _endSwap();
    _buffering = true;
    _playing = play;
    _changed(persist: false);
    try {
      // A reload follows an expired URL or a failed load: never reuse a kept one.
      final r = await _resolve(entry, fresh: true);
      if (seq != _loadSeq || _disposed) return;
      _engineLoaded = false;
      _restorePos = at;
      await _engine.load(
        EngineSource(key: entry.key, url: r.uri),
        position: at,
      );
      if (seq != _loadSeq) return;
      _loaded = r;
      _preloaded = null;
      _engineLoaded = true;
      _position = at;
      _lastPosMs = at.inMilliseconds;
      _graceStalls();
      await _engine.setLoopOne(_q.repeat == QueueRepeat.one);
      await _applyVolume();
      if (_playing) await _engine.play();
      _probe(r);
    } catch (e) {
      if (seq == _loadSeq) {
        _error = _message(e);
        _playing = false;
      }
    } finally {
      if (seq == _loadSeq) _buffering = false;
      _changed(persist: false);
    }
  }

  /// Hands the next queue track to the engine ahead of time, for a gapless transition.
  /// Only within [_preloadWindow] of the end, so its signed URL is still fresh when it starts.
  Future<void> _preloadNext() async {
    if (!_engineLoaded || _stopped || _preloading || _disposed) return;
    final loaded = _loaded;
    final upcoming = _q.repeat == QueueRepeat.one || _sleepEndOfTrack ? null : _q.upcomingEntry;
    final want = upcoming == null || loaded == null || upcoming.key == loaded.key ? null : upcoming;
    final pre = _preloaded;
    if (want == null) {
      if (pre != null) {
        _preloaded = null;
        await _engine.setNext(null);
      }
      return;
    }
    if (pre != null && pre.key == want.key && pre.tier == effectiveTier && !pre.url.expiresSoon(now: _now())) return;
    final remaining = _duration - _position;
    if (pre != null && pre.key != want.key) {
      _preloaded = null;
      await _engine.setNext(null);
    }
    // On Wi-Fi the next song is made ready once this one has settled in, so a skip is
    // instant; on mobile data only near the end (it costs data if the queue changes).
    final early = _network == NetworkKind.wifi && _position >= _earlyPreloadAfter;
    if (_duration > Duration.zero && remaining > _preloadWindow && !early) return;
    _preloading = true;
    try {
      final r = await _resolve(want);
      if (_disposed || _q.upcomingEntry?.key != want.key || _loaded?.key != loaded?.key) return;
      await _engine.setNext(EngineSource(key: want.key, url: r.uri));
      _preloaded = r;
    } catch (_) {
      // Not fatal: the next track loads normally when this one ends.
    } finally {
      _preloading = false;
    }
  }

  void _onTick(Duration pos) {
    if (!_engineLoaded) return;
    _position = pos;
    final ms = pos.inMilliseconds;
    final d = ms - _lastPosMs;
    if (_playing && d > 0 && d < 2000) _listenedMs += d;
    _lastPosMs = ms;
    _emitPosition();
    unawaited(_preloadNext());
    if (_now().difference(_lastSave) > const Duration(seconds: 5)) _persist();
  }

  void _onAdvanced(int key) {
    playerTrace(() => 'advanced to $key at $_position/$_duration');
    final pre = _preloaded;
    _report(finished: true);
    if (_q.upcomingEntry?.key == key) {
      _q.advance(auto: true);
    } else {
      final i = _q.items.indexWhere((e) => e.key == key);
      if (i >= 0) _q.jump(i);
    }
    _loaded = pre != null && pre.key == key ? pre : _loaded;
    _preloaded = null;
    _listenedMs = 0;
    _lastPosMs = 0;
    _position = Duration.zero;
    _buffered = Duration.zero;
    _startedAt = _now();
    _recoveries = 0;
    _graceStalls();
    _maybeRecoverAuto();
    unawaited(_applyVolume());
    if (_loaded != null) _probe(_loaded!);
    _warm();
    if (_sleepEndOfTrack) {
      _sleepEndOfTrack = false;
      _playing = false;
      unawaited(_engine.pause());
    }
    _changed();
  }

  Future<void> _onCompleted() async {
    playerTrace(() => 'completed at $_position/$_duration');
    if (!_engineLoaded || _stopped) return;
    _report(finished: true);
    if (_sleepEndOfTrack) {
      // Sleep timer "end of track": stop here, ready to play the next song.
      _sleepEndOfTrack = false;
      sleepRemote?.call();
      if (_q.advance(auto: false)) return _loadCurrent(Duration.zero, autoplay: false);
      return _stop();
    }
    if (_q.advance(auto: true)) {
      await _loadCurrent(Duration.zero, autoplay: true);
    } else {
      await _autoplayOrStop();
    }
  }

  void _onEngineError(String message) {
    playerTrace(() => 'error "$message" (recoveries $_recoveries)');
    if (!_engineLoaded && !_buffering) return;
    // Most failures mid-track are an expired signature (403) or a dropped connection:
    // re-sign and resume where we were, twice at most per track.
    if (_recoveries < 2 && _q.currentEntry != null) {
      _recoveries++;
      unawaited(_reload(_position, play: _playing));
      return;
    }
    _error = message;
    _playing = false;
    _changed(persist: false);
  }

  void _onEnginePlaying(bool playing) {
    // Paused from outside (audio focus loss, headset unplugged, OS media controls).
    if (!_engineLoaded || _buffering || playing == _playing) return;
    _playing = playing;
    _changed(persist: false);
  }

  void _onEngineState(EngineState s) {
    if (!_engineLoaded) return;
    final b = s == EngineState.loading || s == EngineState.buffering;
    if (b && !_buffering) _onStall();
    if (!b) {
      _stallTimer?.cancel();
      _stallTimer = null;
    }
    if (b != _buffering) {
      _buffering = b;
      _changed(persist: false);
    }
  }

  /// The stream stopped to buffer mid-track. Auto steps down a tier when one stall drags on
  /// or they keep coming; fixed choices are left alone.
  void _onStall() {
    final now = _now();
    if (!_playing || _switching || _position < const Duration(seconds: 1)) return;
    if (_loaded?.url.downloaded ?? false) return; // a local file never stalls on the network
    // Expected waits: just after a load, seek or track change, and the last seconds of a track
    // (the engine moving on to the next one).
    if (now.isBefore(_stallGraceUntil)) return;
    final d = _duration;
    if (d > Duration.zero && d - _position < _stallGrace) return;
    // With plenty already downloaded ahead of the playhead, the network isn't the problem.
    if (_buffered - _position > const Duration(seconds: 10) || (d > Duration.zero && _buffered >= d)) return;
    _lastStall = now;
    _stalls
      ..add(now)
      ..removeWhere((t) => now.difference(t) > stallWindow);
    playerTrace(() => 'stall ${_stalls.length} at $_position');
    if (_stalls.length >= stallLimit) return _stepDown();
    _stallTimer?.cancel();
    _stallTimer = Timer(stallTimeout, () {
      if (_buffering && _playing) _stepDown();
    });
  }

  void _stepDown() {
    _stallTimer?.cancel();
    _stallTimer = null;
    final entry = _q.currentEntry;
    final loaded = _loaded;
    if (_prefs.forNetwork(_network) != TierChoice.auto || entry == null || loaded == null) return;
    final lower = lowerTier(loaded.tier);
    if (lower == null) return;
    playerTrace(() => 'auto steps down to $lower');
    _autoCap = lower;
    _stalls.clear();
    // After a calm while, Auto goes back up (from the next track; [_maybeRecoverAuto]).
    _recoverTimer?.cancel();
    _recoverTimer = Timer(autoRecovery, () {
      _maybeRecoverAuto();
      if (_autoCap == null) _changed(persist: false);
    });
    unawaited(_applyQuality());
  }

  /// A while without stalls: let Auto try its usual tier again (from the next track on).
  void _maybeRecoverAuto() {
    final last = _lastStall;
    if (_autoCap == null || (last != null && _now().difference(last) < autoRecovery)) return;
    _autoCap = null;
  }

  Future<void> _autoplayOrStop() async {
    final resolver = autoplayResolver;
    if (!autoplay || resolver == null || _q.isEmpty || _autoplayBusy) return _stop();
    _autoplayBusy = true;
    try {
      final items = _q.items;
      // Songs from this device mean nothing to the server: they don't seed autoplay, and a
      // queue of only those just ends.
      final recent = [
        for (final e in items.skip(math.max(0, items.length - 10)))
          if (!isLocalId(e.track.id)) e.track.id,
      ];
      if (recent.isEmpty) return await _stop();
      final known = {for (final e in items) e.track.id};
      final more = (await resolver(recent)).where((t) => !known.contains(t.id)).toList();
      if (more.isEmpty) return await _stop();
      _q.append(more);
      _q.advance(auto: false);
      await _loadCurrent(Duration.zero, autoplay: true);
    } catch (_) {
      await _stop();
    } finally {
      _autoplayBusy = false;
    }
  }

  /// Stops on the current track, keeping the queue (Play restarts it).
  Future<void> _stop() async {
    _loadSeq++;
    _endSwap();
    _buffering = false;
    _stopped = true;
    _listenedMs = 0;
    _playing = false;
    _changed();
    await _engine.pause();
  }

  Future<void> _applyVolume() async {
    final gain = _loaded?.track.gainDb;
    final g = normalize && gain != null ? math.pow(10, gain / 20).toDouble() : 1.0;
    await _engine.setVolume((_volume * g * _fadeFactor).clamp(0.0, 1.0));
  }

  /// Labels an original stream with its real codec and bitrate (HEAD request).
  void _probe(_Resolved r) {
    final p = probe;
    if (r.tier != Tier.original || p == null || !r.quality.probing) return;
    unawaited(
      p(r.uri)
          .then((info) {
            final codec = codecFromMime(info.mime);
            final kbps = estimateKbps(info.bytes, r.track.duration);
            r.quality = r.quality.copyWith(codec: codec, kbps: kbps, estimated: kbps != null);
            if (identical(_loaded, r)) _changed(persist: false);
          })
          .catchError((_) {
            r.quality = r.quality.copyWith(codec: 'Original');
            if (identical(_loaded, r)) _changed(persist: false);
          }),
    );
  }

  /// Reports the current play; listens under 30 s that didn't finish count as skips.
  void _report({required bool finished}) {
    final t = _loaded?.track ?? _q.current;
    final listened = _listenedMs;
    _listenedMs = 0;
    if (t == null || listened < 1000) return;
    final report = PlayReport(
      trackId: t.id,
      listenedMs: listened,
      skipped: !finished && listened < _skipThreshold.inMilliseconds,
      playedAt: _startedAt.millisecondsSinceEpoch ~/ 1000,
    );
    unawaited(reportPlay(report).catchError((_) {}));
    if (!report.skipped) onPlayed?.call(t, report);
  }

  String _message(Object e) => switch (e) {
    ApiException a => a.message,
    EngineException x => "Couldn't play this track: ${x.message}",
    _ => "Couldn't play this track.",
  };

  void _restore() {
    final j = _store.load();
    if (j == null) return;
    try {
      final q = j['queue'];
      if (q is Map) _q = PlayQueue.fromJson(q.cast());
      _restorePos = Duration(milliseconds: (j['position'] as num?)?.toInt() ?? 0);
      final v = j['volume'];
      if (v is num) _volume = v.toDouble().clamp(0.0, 1.0);
      final u = j['unmuted'];
      if (u is num && u > 0.02) _unmuted = u.toDouble().clamp(0.0, 1.0);
    } catch (_) {
      _q = PlayQueue();
    }
    _snapshot = _build();
  }

  void _persist() {
    _lastSave = _now();
    unawaited(
      _store
          .save({'queue': _q.toJson(), 'position': position.inMilliseconds, 'volume': _volume, 'unmuted': _unmuted})
          .catchError((_) {}),
    );
  }

  PlayerSnapshot _build() {
    final loaded = _loaded;
    final entry = _q.currentEntry;
    final quality = loaded != null && entry != null && loaded.key == entry.key
        ? loaded.quality
        : entry == null
        ? null
        : StreamQuality.forTier(
            effectiveTier,
            _prefs.forNetwork(_network),
            _network,
            fellBack: !_originalAllowed && _prefs.forNetwork(_network) == TierChoice.original && !_dataSaverActive,
            lowered: _lowered,
            dataSaver: _dataSaverActive,
          );
    return PlayerSnapshot(
      queue: _q.items,
      index: _q.index,
      playing: _playing,
      buffering: _buffering,
      repeat: _q.repeat,
      shuffle: _q.shuffled,
      volume: _volume,
      quality: quality,
      error: _error,
      originalAllowed: _originalAllowed,
      ended: _stopped,
      switching: _switching,
      speed: _speed,
      sleepAt: _sleepAt,
      sleepAtEndOfTrack: _sleepEndOfTrack,
    );
  }

  void _changed({bool persist = true}) {
    if (_disposed) return;
    _snapshot = _build();
    _states.add(_snapshot);
    if (persist) _persist();
    unawaited(_preloadNext());
  }

  void _emitPosition() {
    if (!_disposed) _positions.add(positionState);
  }

  /// Signed out: stop, forget the queue and the saved position.
  Future<void> reset() async {
    _loadSeq++;
    forgetSignedUrls();
    _endSwap();
    _buffering = false;
    _autoCap = null;
    _stalls.clear();
    _report(finished: false);
    _q = PlayQueue();
    _loaded = null;
    _preloaded = null;
    _engineLoaded = false;
    _playing = false;
    _stopped = false;
    _error = null;
    _restorePos = Duration.zero;
    _position = Duration.zero;
    await _engine.stop();
    _changed();
    _emitPosition();
  }

  Future<void> dispose() async {
    _persist();
    _disposed = true;
    _sleepTimer?.cancel();
    _stallTimer?.cancel();
    _recoverTimer?.cancel();
    _persistTimer?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    await _states.close();
    await _positions.close();
  }
}
