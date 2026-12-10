// The one WebSocket to the server (`/api/v1/ws`) shared by Connect and group play: port of the
// old client's app/src-tauri/src/ws.rs. It authenticates with the bearer token in the URL,
// says Hello, keeps a clock offset (bursts of NTP-style probes every 30 s), watches for a dead
// link (no frames for 45 s; dart:io pings underneath) and reconnects with exponential backoff.
// Messages are typed (protocol.dart); anything sent while offline is dropped (callers re-send
// their state after the next Welcome, as the old client did).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'clock_sync.dart';
import 'protocol.dart';

/// A connected socket. Abstract so tests can script the server side.
abstract interface class WsSocket {
  /// Incoming frames (text frames are `String`).
  Stream<Object?> get frames;
  void send(String text);
  Future<void> close();
}

typedef WsConnector = Future<WsSocket> Function(Uri url);

/// The real connector (dart:io; Android, Linux, Windows, macOS).
Future<WsSocket> ioWsConnector(Uri url) async {
  final ws = await WebSocket.connect(url.toString()).timeout(const Duration(seconds: 12));
  ws.pingInterval = const Duration(seconds: 20);
  return _IoSocket(ws);
}

class _IoSocket implements WsSocket {
  _IoSocket(this._ws);
  final WebSocket _ws;
  @override
  Stream<Object?> get frames => _ws;
  @override
  void send(String text) => _ws.add(text);
  @override
  Future<void> close() => _ws.close(WebSocketStatus.normalClosure);
}

enum RealtimeStatus {
  /// Not started (signed out, or disabled).
  idle,

  /// Opening the socket / waiting for Welcome.
  connecting,
  connected,

  /// Lost the link; retrying after a backoff.
  waiting,
}

@immutable
class RealtimeState {
  const RealtimeState({
    this.status = RealtimeStatus.idle,
    this.deviceId,
    this.offsetMs = 0,
    this.rttMs = 0,
    this.clockKnown = false,
    this.attempt = 0,
    this.retryAt,
    this.error,
  });

  final RealtimeStatus status;

  /// This device's id (from Welcome).
  final String? deviceId;

  /// server − local (ms); meaningful once [clockKnown].
  final int offsetMs;
  final int rttMs;
  final bool clockKnown;

  /// Failed attempts since the last good connection.
  final int attempt;

  /// When the next attempt starts (local time) while [RealtimeStatus.waiting].
  final DateTime? retryAt;
  final String? error;

  bool get connected => status == RealtimeStatus.connected;

  RealtimeState copyWith({
    RealtimeStatus? status,
    String? deviceId,
    int? offsetMs,
    int? rttMs,
    bool? clockKnown,
    int? attempt,
    DateTime? retryAt,
    String? error,
    bool clearRetry = false,
    bool clearError = false,
  }) => RealtimeState(
    status: status ?? this.status,
    deviceId: deviceId ?? this.deviceId,
    offsetMs: offsetMs ?? this.offsetMs,
    rttMs: rttMs ?? this.rttMs,
    clockKnown: clockKnown ?? this.clockKnown,
    attempt: attempt ?? this.attempt,
    retryAt: clearRetry ? null : (retryAt ?? this.retryAt),
    error: clearError ? null : (error ?? this.error),
  );
}

/// Reconnect delay after [attempt] failures: 1 s, 2 s, 4 s ... capped at 30 s, ±20 % jitter.
Duration reconnectDelay(int attempt, {math.Random? random}) {
  final base = math.min(30000, 1000 * math.pow(2, math.max(0, attempt - 1)).toInt());
  final jitter = 0.8 + (random ?? math.Random()).nextDouble() * 0.4;
  return Duration(milliseconds: (base * jitter).round());
}

class RealtimeClient {
  RealtimeClient({
    required this._url,
    required this._connector,
    required this.deviceName,
    required this.platform,
    int Function()? now,
    Duration Function(int attempt)? backoff,
    this.idleTimeout = const Duration(seconds: 45),
  }) : _now = now ?? monotonicNow(),
       _backoff = backoff ?? reconnectDelay;

  /// Wall-clock ms at the start, then advanced by a monotonic stopwatch: a wall-clock jump
  /// (NTP step, manual change, sleep/resume adjustments) can't skew the offset or schedules.
  static int Function() monotonicNow() {
    final base = DateTime.now().millisecondsSinceEpoch;
    final sw = Stopwatch()..start();
    return () => base + sw.elapsedMilliseconds;
  }

  final Future<Uri> Function() _url;
  final WsConnector _connector;
  final String deviceName;
  final String platform;
  final int Function() _now;
  final Duration Function(int attempt) _backoff;

  /// No frame for this long: the link is considered dead and reopened.
  final Duration idleTimeout;

  final _messages = StreamController<ServerMsg>.broadcast();
  final _states = StreamController<RealtimeState>.broadcast();
  final clock = ClockEstimator();

  RealtimeState _state = const RealtimeState();
  WsSocket? _socket;
  StreamSubscription<Object?>? _sub;
  Timer? _ticker;
  Timer? _retry;
  int _ticks = 0;
  int _lastRx = 0;
  int _generation = 0;
  bool _running = false;
  bool _disposed = false;

  Stream<ServerMsg> get messages => _messages.stream;
  Stream<RealtimeState> get states => _states.stream;
  RealtimeState get state => _state;
  bool get connected => _state.connected;
  String? get deviceId => _state.deviceId;

  /// Server clock now (ms).
  int serverNow() => clock.serverAt(_now());

  /// Local clock (ms since epoch) for a server time.
  int localFor(int serverMs) => clock.localAt(serverMs);

  int localNow() => _now();

  void start() {
    if (_running || _disposed) return;
    _running = true;
    unawaited(_open());
  }

  /// Skips the backoff (app resumed, network back, user tapped "Reconnect").
  void reconnectNow() {
    if (!_running || _state.status == RealtimeStatus.connected || _state.status == RealtimeStatus.connecting) return;
    _retry?.cancel();
    unawaited(_open());
  }

  /// Sends [msg]; false when not connected (the message is dropped).
  bool send(ClientMsg msg) {
    final s = _socket;
    if (s == null || !_state.connected) return false;
    try {
      s.send(jsonEncode(msg.toJson()));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> stop() async {
    _running = false;
    _generation++;
    _retry?.cancel();
    await _teardown();
    _set(const RealtimeState());
  }

  Future<void> dispose() async {
    await stop();
    _disposed = true;
    await _messages.close();
    await _states.close();
  }

  // ---------- internals ----------

  void _set(RealtimeState s) {
    _state = s;
    if (!_states.isClosed) _states.add(s);
  }

  Future<void> _open() async {
    final gen = ++_generation;
    await _teardown();
    _set(_state.copyWith(status: RealtimeStatus.connecting, clearRetry: true));
    try {
      final url = await _url();
      if (gen != _generation) return;
      final socket = await _connector(url);
      if (gen != _generation) {
        unawaited(socket.close());
        return;
      }
      _socket = socket;
      _lastRx = _now();
      _sub = socket.frames.listen(
        (f) => _onFrame(gen, f),
        onError: (Object e) => _lost(gen, e.toString()),
        onDone: () => _lost(gen, 'closed'),
        cancelOnError: true,
      );
      socket.send(jsonEncode(HelloMsg(deviceName: deviceName, platform: platform).toJson()));
    } catch (e) {
      _lost(gen, e.toString());
    }
  }

  void _onFrame(int gen, Object? frame) {
    if (gen != _generation || frame is! String) return;
    _lastRx = _now();
    Object? decoded;
    try {
      decoded = jsonDecode(frame);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final msg = ServerMsg.fromJson(decoded.cast<String, dynamic>());
    switch (msg) {
      case WelcomeMsg(:final deviceId):
        clock.startOver();
        _set(
          _state.copyWith(
            status: RealtimeStatus.connected,
            deviceId: deviceId,
            attempt: 0,
            clearError: true,
            clearRetry: true,
          ),
        );
        _startTicker(gen);
      case TimeSyncReply(:final t0, :final t1):
        if (clock.add(ClockSample(t0, t1, _now()))) {
          _set(_state.copyWith(offsetMs: clock.offsetMs, rttMs: clock.rttMs, clockKnown: true));
        }
        return; // internal; not forwarded
      default:
        break;
    }
    if (!_messages.isClosed) _messages.add(msg);
  }

  /// Every second: a probe during the first [probesUsed] seconds of each 30 s window, and the
  /// idle watchdog.
  void _startTicker(int gen) {
    _ticker?.cancel();
    _ticks = 0;
    final burstEvery = resyncIntervalMs ~/ 1000;
    void tick() {
      if (gen != _generation) return;
      if (_now() - _lastRx > idleTimeout.inMilliseconds) {
        _lost(gen, 'timeout');
        return;
      }
      if (_ticks % burstEvery < probesUsed) send(TimeSyncMsg(_now()));
      _ticks++;
    }

    tick();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => tick());
  }

  void _lost(int gen, String why) {
    if (gen != _generation) return;
    _generation++;
    unawaited(_teardown());
    if (!_running) return;
    final attempt = _state.attempt + 1;
    final delay = _backoff(attempt);
    _set(
      _state.copyWith(
        status: RealtimeStatus.waiting,
        attempt: attempt,
        retryAt: DateTime.fromMillisecondsSinceEpoch(_now()).add(delay),
        error: why,
      ),
    );
    _retry?.cancel();
    _retry = Timer(delay, () {
      if (_running) unawaited(_open());
    });
  }

  Future<void> _teardown() async {
    _ticker?.cancel();
    _ticker = null;
    final sub = _sub;
    final socket = _socket;
    _sub = null;
    _socket = null;
    // Not awaited: the cancel future of a plain stream may complete in another zone, and a dead
    // link may never answer the close handshake.
    unawaited(sub?.cancel());
    try {
      await socket?.close().timeout(const Duration(seconds: 2));
    } catch (_) {}
  }
}
