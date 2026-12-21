// OpenRGB (openrgb.org): one program on the computer that controls the RGB of keyboards, mice,
// RAM, GPUs, fans, LED strips and DIY Arduino/ESP lights. Its SDK server (OpenRGB > SDK Server
// > Start server, port 6742) takes colours over TCP, from this computer or from a phone on the
// same network. Spoken here directly (little-endian, "ORGB" packets): this client asks for
// protocol 3 at most, the layout from OpenRGB 0.7 on, and reads only what it needs.
//
// While the music plays, every device goes to its direct mode and shows the music; when it
// stops, each device gets back the mode it had.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'light_render.dart';
import 'light_signal.dart';

/// One OpenRGB device as far as the lights need it.
class OpenRgbDevice {
  OpenRgbDevice({
    required this.index,
    required this.name,
    required this.type,
    required this.zones,
    required this.ledCount,
    required this.activeMode,
    required this.activeModeData,
    required this.colors,
  });

  final int index;
  final String name;
  final int type;
  final List<LightZone> zones;
  final int ledCount;

  /// The mode the device was in, and its description as the server sent it (sent back as is to
  /// restore it).
  final int activeMode;
  final Uint8List? activeModeData;

  /// What the LEDs show now, 3 bytes per LED.
  final Uint8List colors;

  @override
  String toString() => '$name ($ledCount LEDs)';
}

/// Packet ids.
abstract final class OrgbPacket {
  static const controllerCount = 0;
  static const controllerData = 1;
  static const protocolVersion = 40;
  static const clientName = 50;
  static const deviceListUpdated = 100;
  static const updateLeds = 1050;
  static const setCustomMode = 1100;
  static const updateMode = 1101;
}

/// Little-endian reader over a controller description.
class _Reader {
  _Reader(this.b) : d = ByteData.sublistView(b);
  final Uint8List b;
  final ByteData d;
  int o = 0;

  int u16() => d.getUint16((o += 2) - 2, Endian.little);
  int u32() => d.getUint32((o += 4) - 4, Endian.little);
  int i32() => d.getInt32((o += 4) - 4, Endian.little);

  /// A string: u16 length (with its NUL), then the bytes.
  String str() {
    final n = u16();
    final s = b.sublist(o, o + n);
    o += n;
    final end = s.indexOf(0);
    return utf8.decode(end < 0 ? s : s.sublist(0, end), allowMalformed: true);
  }

  void skip(int n) => o += n;
}

/// Reads the device description at protocol [version] (0-3).
@visibleForTesting
OpenRgbDevice parseOpenRgbDevice(int index, Uint8List body, int version) {
  final r = _Reader(body);
  r.u32(); // data_size
  final type = r.i32();
  final name = r.str();
  if (version >= 1) r.str(); // vendor
  r
    ..str() // description
    ..str() // version
    ..str() // serial
    ..str(); // location
  final numModes = r.u16();
  final active = r.i32();
  Uint8List? activeData;
  for (var m = 0; m < numModes; m++) {
    final start = r.o;
    r
      ..str() // name
      ..skip(4 * 4); // value, flags, speed_min, speed_max
    if (version >= 3) r.skip(8); // brightness_min/max
    r.skip(4 * 3); // colors_min, colors_max, speed
    if (version >= 3) r.skip(4); // brightness
    r.skip(4 * 2); // direction, color_mode
    r.skip(4 * r.u16()); // colors
    if (m == active) activeData = body.sublist(start, r.o);
  }
  final zones = <LightZone>[];
  var start = 0;
  final numZones = r.u16();
  for (var z = 0; z < numZones; z++) {
    r.str(); // name
    final zt = r.i32();
    r
      ..u32() // leds_min
      ..u32(); // leds_max
    final count = r.u32();
    final matrixLen = r.u16();
    var w = 0, h = 0;
    Int32List? map;
    if (matrixLen > 0) {
      h = r.u32();
      w = r.u32();
      map = Int32List(w * h);
      for (var i = 0; i < w * h; i++) {
        map[i] = r.i32(); // 0xFFFFFFFF (no key) reads as -1
      }
    }
    zones.add(
      LightZone(
        kind: switch (zt) {
          0 => LightZoneKind.single,
          2 => LightZoneKind.matrix,
          _ => LightZoneKind.linear,
        },
        start: start,
        count: count,
        width: w,
        height: h,
        map: map,
      ),
    );
    start += count;
  }
  final leds = r.u16();
  for (var i = 0; i < leds; i++) {
    r
      ..str() // name
      ..u32(); // value
  }
  final numColors = r.u16();
  final colors = Uint8List(numColors * 3);
  for (var i = 0; i < numColors; i++) {
    colors
      ..[i * 3] = body[r.o]
      ..[i * 3 + 1] = body[r.o + 1]
      ..[i * 3 + 2] = body[r.o + 2];
    r.skip(4);
  }
  return OpenRgbDevice(
    index: index,
    name: name,
    type: type,
    zones: zones,
    ledCount: leds,
    activeMode: active,
    activeModeData: activeData,
    colors: colors,
  );
}

/// A packet: the 16-byte header and [body].
@visibleForTesting
Uint8List orgbPacket(int device, int id, [List<int> body = const []]) {
  final h = ByteData(16)
    ..setUint8(0, 0x4F) // O
    ..setUint8(1, 0x52) // R
    ..setUint8(2, 0x47) // G
    ..setUint8(3, 0x42) // B
    ..setUint32(4, device, Endian.little)
    ..setUint32(8, id, Endian.little)
    ..setUint32(12, body.length, Endian.little);
  return Uint8List(16 + body.length)
    ..setAll(0, h.buffer.asUint8List())
    ..setAll(16, body);
}

/// UPDATELEDS body: size, count, then R G B 0 per LED, from [rgb] (3 bytes per LED).
@visibleForTesting
Uint8List orgbLedsBody(Uint8List rgb, int leds) {
  final size = 4 + 2 + 4 * leds;
  final out = Uint8List(size);
  final d = ByteData.sublistView(out)
    ..setUint32(0, size, Endian.little)
    ..setUint16(4, leds, Endian.little);
  for (var i = 0; i < leds; i++) {
    final s = i * 3;
    final o = 6 + i * 4;
    if (s + 2 < rgb.length) {
      out[o] = rgb[s];
      out[o + 1] = rgb[s + 1];
      out[o + 2] = rgb[s + 2];
    }
  }
  assert(d.lengthInBytes == size);
  return out;
}

/// A connection to an OpenRGB SDK server.
class OpenRgbClient {
  OpenRgbClient._(this._socket) {
    _sub = _socket.listen(_onData, onError: (Object _) => _closed(), onDone: _closed, cancelOnError: true);
  }

  /// The highest protocol this client speaks.
  static const maxProtocol = 3;

  final Socket _socket;
  late final StreamSubscription<Uint8List> _sub;
  final _buf = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);
  final _waiting = <int, Completer<Uint8List>>{};
  final _listChanged = StreamController<void>.broadcast();
  final _done = Completer<void>();
  int protocol = 0;

  /// The server's device list changed (a device plugged in or out).
  Stream<void> get listChanged => _listChanged.stream;

  /// Completes when the connection ends.
  Future<void> get done => _done.future;

  static Future<OpenRgbClient> connect(String host, int port, {String name = 'Mesic'}) async {
    final s = await Socket.connect(host, port, timeout: const Duration(seconds: 3));
    s.setOption(SocketOption.tcpNoDelay, true);
    final c = OpenRgbClient._(s);
    try {
      final v = ByteData(4)..setUint32(0, maxProtocol, Endian.little);
      final reply = await c._request(0, OrgbPacket.protocolVersion, v.buffer.asUint8List(), const Duration(seconds: 1));
      final server = ByteData.sublistView(reply).getUint32(0, Endian.little);
      c.protocol = server < maxProtocol ? server : maxProtocol;
    } on TimeoutException {
      c.protocol = 0; // the oldest servers don't answer
    }
    c._send(0, OrgbPacket.clientName, [...utf8.encode(name), 0]);
    return c;
  }

  void _send(int device, int id, [List<int> body = const []]) {
    if (_done.isCompleted) return;
    _socket.add(orgbPacket(device, id, body));
  }

  Future<Uint8List> _request(int device, int id, List<int> body, [Duration timeout = const Duration(seconds: 5)]) {
    // One request of each kind at a time (callers await them in turn).
    final c = _waiting[id] = Completer<Uint8List>();
    _send(device, id, body);
    return c.future.timeout(
      timeout,
      onTimeout: () {
        _waiting.remove(id);
        throw TimeoutException('OpenRGB: no answer');
      },
    );
  }

  void _onData(Uint8List data) {
    _buf
      ..add(_pending)
      ..add(data);
    var b = _buf.takeBytes();
    while (b.length >= 16) {
      final d = ByteData.sublistView(b);
      final id = d.getUint32(8, Endian.little);
      final size = d.getUint32(12, Endian.little);
      if (b.length < 16 + size) break;
      final body = Uint8List.fromList(b.sublist(16, 16 + size));
      b = b.sublist(16 + size);
      if (id == OrgbPacket.deviceListUpdated) {
        _listChanged.add(null);
      } else {
        _waiting.remove(id)?.complete(body);
      }
    }
    _pending = b;
  }

  void _closed() {
    if (_done.isCompleted) return;
    _done.complete();
    for (final c in _waiting.values) {
      c.completeError(const SocketException('OpenRGB: connection closed'));
    }
    _waiting.clear();
  }

  Future<List<OpenRgbDevice>> devices() async {
    final count = ByteData.sublistView(await _request(0, OrgbPacket.controllerCount, const []))
        .getUint32(0, Endian.little);
    final out = <OpenRgbDevice>[];
    for (var i = 0; i < count; i++) {
      final v = ByteData(4)..setUint32(0, protocol, Endian.little);
      final body = await _request(i, OrgbPacket.controllerData, protocol > 0 ? v.buffer.asUint8List() : const []);
      try {
        out.add(parseOpenRgbDevice(i, body, protocol));
      } catch (e) {
        debugPrint('OpenRGB: device $i: $e');
      }
    }
    return out;
  }

  /// Direct control (the device's "Direct" or custom mode).
  void takeOver(OpenRgbDevice d) => _send(d.index, OrgbPacket.setCustomMode);

  void setLeds(OpenRgbDevice d, Uint8List rgb) => _send(d.index, OrgbPacket.updateLeds, orgbLedsBody(rgb, d.ledCount));

  /// Back to the mode [d] had when it was read.
  void restore(OpenRgbDevice d) {
    final mode = d.activeModeData;
    if (mode == null) return;
    final size = 4 + 4 + mode.length;
    final head = ByteData(8)
      ..setUint32(0, size, Endian.little)
      ..setInt32(4, d.activeMode, Endian.little);
    _send(d.index, OrgbPacket.updateMode, [...head.buffer.asUint8List(), ...mode]);
  }

  Future<void> close() async {
    try {
      await _socket.flush();
    } catch (_) {}
    await _sub.cancel();
    _socket.destroy();
    _closed();
    await _listChanged.close();
  }
}

/// Status for Settings.
class OpenRgbStatus {
  const OpenRgbStatus({this.connected = false, this.devices = const [], this.error});
  final bool connected;
  final List<String> devices;
  final String? error;
}

/// The music on every OpenRGB device. Connects in the background and tries again every
/// [retryEvery] while it can't reach the server.
class OpenRgbSink implements LightSink {
  OpenRgbSink({required this.host, required this.port, this.onStatus, this.retryEvery = const Duration(seconds: 10)}) {
    unawaited(_connect());
  }

  final String host;
  final int port;
  final void Function(OpenRgbStatus)? onStatus;
  final Duration retryEvery;

  OpenRgbClient? _client;
  List<OpenRgbDevice> _devices = const [];
  final _rgb = <int, Uint8List>{};
  bool _active = false;
  bool _disposed = false;
  Timer? _retry;

  Future<void> _connect() async {
    if (_disposed) return;
    try {
      final c = await OpenRgbClient.connect(host, port);
      if (_disposed) {
        await c.close();
        return;
      }
      _client = c;
      c.listChanged.listen((_) => unawaited(_load()));
      unawaited(
        c.done.then((_) {
          if (_client != c) return;
          _client = null;
          _devices = const [];
          _active = false;
          _status(error: 'Lost the connection to OpenRGB.');
          _later();
        }),
      );
      await _load();
    } catch (e) {
      _status(error: "Can't reach OpenRGB at $host:$port. Is its SDK server started?");
      _later();
    }
  }

  void _later() {
    if (_disposed) return;
    _retry?.cancel();
    _retry = Timer(retryEvery, () => unawaited(_connect()));
  }

  Future<void> _load() async {
    final c = _client;
    if (c == null) return;
    try {
      final list = await c.devices();
      if (_client != c) return;
      // Devices that left keep nothing; new ones join the music at the next frame.
      _devices = list.where((d) => d.ledCount > 0).toList();
      _rgb.clear();
      if (_active) {
        _devices.forEach(c.takeOver);
      }
      _status();
    } catch (e) {
      _status(error: 'OpenRGB: $e');
    }
  }

  void _status({String? error}) {
    if (_disposed) return;
    onStatus?.call(
      OpenRgbStatus(connected: _client != null, devices: [for (final d in _devices) d.name], error: error),
    );
  }

  @override
  void frame(LightFrame f) {
    final c = _client;
    if (c == null || _devices.isEmpty) return;
    if (!_active) {
      _active = true;
      _devices.forEach(c.takeOver);
    }
    for (final d in _devices) {
      final rgb = _rgb[d.index] ??= Uint8List(d.ledCount * 3);
      renderLights(f, d.zones, rgb);
      c.setLeds(d, rgb);
    }
  }

  @override
  void rest() {
    final c = _client;
    if (!_active || c == null) return;
    _active = false;
    _devices.forEach(c.restore);
  }

  @override
  void dispose() {
    rest();
    _disposed = true;
    _retry?.cancel();
    final c = _client;
    _client = null;
    if (c != null) unawaited(c.close());
  }
}
