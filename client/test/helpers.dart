// Shared fakes for tests: canned server JSON, a scriptable dio adapter and an audio engine.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/engine.dart';

Json trackJson(int id, {int albumId = 1, int durationMs = 200000, String? cover = 'c1'}) => {
  'id': id,
  'title': 'Track $id',
  'artist_id': 7,
  'artist': 'Artist',
  'album_id': albumId,
  'album': 'Album $albumId',
  'track_no': id,
  'disc_no': 1,
  'year': 2001,
  'genre': 'Electronic',
  'duration_ms': durationMs,
  'cover_id': cover,
  'gain_db': -3.5,
  'liked': false,
};

Track track(int id, {int durationMs = 200000}) => Track.fromJson(trackJson(id, durationMs: durationMs));

Json albumJson(int id) => {
  'id': id,
  'title': 'Album $id',
  'artist_id': 7,
  'artist': 'Artist',
  'year': 2001,
  'genre': 'Electronic',
  'track_count': 2,
  'duration_ms': 400000,
  'cover_id': 'cover$id',
};

Json tokensJson({String access = 'a1', String refresh = 'r1'}) => {
  'access_token': access,
  'refresh_token': refresh,
  'expires_in': 900,
  'device_id': 'dev',
  'user': {'id': 1, 'username': 'admin', 'role': 'admin'},
};

typedef Handler = FutureOr<(int, Object?)> Function(RequestOptions req);

/// Answers requests by "METHOD path" (path relative to api/v1, without query).
class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.routes);
  final Map<String, Handler> routes;
  final List<RequestOptions> requests = [];

  int count(String route) => requests.where((r) => '${r.method} ${_path(r)}' == route).length;

  static String _path(RequestOptions r) => r.uri.path.replaceFirst(RegExp(r'^.*/api/v1/'), '');

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancel) async {
    requests.add(options);
    final key = '${options.method} ${_path(options)}';
    final h = routes[key];
    final (status, body) = h == null ? (404, {'error': 'no route $key'}) : await h(options);
    if (body is Uint8List) {
      return ResponseBody.fromBytes(
        body,
        status,
        headers: {
          Headers.contentTypeHeader: ['application/octet-stream'],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Scriptable engine: tests drive position, completion and errors by hand.
class FakeEngine implements AudioEngine {
  final positionCtl = StreamController<Duration>.broadcast();
  final bufferedCtl = StreamController<Duration>.broadcast();
  final playingCtl = StreamController<bool>.broadcast();
  final stateCtl = StreamController<EngineState>.broadcast();
  final advancedCtl = StreamController<int>.broadcast();
  final completedCtl = StreamController<void>.broadcast();
  final errorCtl = StreamController<String>.broadcast();

  final List<({EngineSource source, Duration position})> loads = [];
  EngineSource? current;
  EngineSource? next;
  Duration pos = Duration.zero;
  Duration? dur;
  bool isPlaying = false;
  double volume = 1;
  bool loopOne = false;

  /// Simulates playback progress (emits a position tick).
  void tick(Duration p) {
    pos = p;
    positionCtl.add(p);
  }

  @override
  Stream<Duration> get positionStream => positionCtl.stream;
  @override
  Duration get position => pos;
  @override
  Duration? get duration => dur;
  @override
  Stream<Duration> get bufferedStream => bufferedCtl.stream;
  @override
  Stream<bool> get playingStream => playingCtl.stream;
  @override
  bool get playing => isPlaying;
  @override
  Stream<EngineState> get stateStream => stateCtl.stream;
  @override
  Stream<int> get advancedStream => advancedCtl.stream;
  @override
  Stream<void> get completedStream => completedCtl.stream;
  @override
  Stream<String> get errorStream => errorCtl.stream;

  @override
  Future<void> load(EngineSource current, {Duration position = Duration.zero, EngineSource? next}) async {
    loads.add((source: current, position: position));
    this.current = current;
    this.next = next;
    pos = position;
  }

  @override
  Future<void> setNext(EngineSource? next) async => this.next = next;

  /// Skips taken straight into the preloaded source (keys).
  final List<int> skips = [];

  @override
  Future<bool> skipToNext(int key) async {
    final n = next;
    if (current == null || n == null || n.key != key) return false;
    skips.add(key);
    current = n;
    next = null;
    pos = Duration.zero;
    advancedCtl.add(key);
    return true;
  }

  /// Sources swapped in seamlessly; [swapCurrent] answers [canSwap] (off: the reload path).
  final List<EngineSource> swaps = [];
  bool canSwap = false;

  @override
  Future<bool> swapCurrent(EngineSource source, {Duration fade = const Duration(milliseconds: 250)}) async {
    if (!canSwap || current == null) return false;
    swaps.add(source);
    current = source;
    return true;
  }

  /// Whether [isReady]; tests flip it to hold a deck "buffering".
  bool ready = true;
  @override
  bool get isReady => ready;

  @override
  Future<void> play() async => isPlaying = true;
  @override
  Future<void> pause() async => isPlaying = false;
  @override
  Future<void> seek(Duration position) async => pos = position;
  @override
  Future<void> setVolume(double volume) async => this.volume = volume;
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> setLoopOne(bool on) async => loopOne = on;
  @override
  Future<void> stop() async {
    isPlaying = false;
    current = null;
  }

  @override
  Future<void> dispose() async {}
}

/// A valid "MSPC" v1 spectrum body (see core/visualizer/spectrum.dart): [frames] frames at
/// 25 fps. By default every band ramps with the frame index and every 12th frame is an onset.
Uint8List spectrumBytes({int frames = 250, int bands = 32, int rate = 44100, int Function(int frame, int ch)? value}) {
  final hop = rate ~/ 25;
  final b = BytesBuilder();
  final h = ByteData(24);
  for (var i = 0; i < 4; i++) {
    h.setUint8(i, 'MSPC'.codeUnitAt(i));
  }
  h.setUint8(4, 1);
  h.setUint8(5, bands);
  h.setUint8(6, 2);
  h.setUint8(7, 0);
  h.setUint32(8, rate, Endian.little);
  h.setUint32(12, hop, Endian.little);
  h.setUint32(16, frames, Endian.little);
  h.setFloat32(20, -20, Endian.little);
  b.add(h.buffer.asUint8List());
  final body = Uint8List(frames * (bands + 2));
  for (var f = 0; f < frames; f++) {
    for (var c = 0; c < bands + 2; c++) {
      final v = value != null
          ? value(f, c)
          : c < bands
          ? (f * 7 + c * 3) % 256
          : c == bands
          ? 180
          : (f % 12 == 0 ? 255 : 10);
      body[f * (bands + 2) + c] = v.clamp(0, 255);
    }
  }
  b.add(body);
  return b.toBytes();
}
