import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/lights/light_render.dart';
import 'package:mesic/core/lights/light_signal.dart';
import 'package:mesic/core/lights/openrgb.dart';
import 'package:mesic/core/visualizer/signal.dart';

/// Builds a controller description the way an OpenRGB server sends it at protocol [v].
class _Desc {
  final _b = BytesBuilder();
  void u16(int x) => _b.add((ByteData(2)..setUint16(0, x, Endian.little)).buffer.asUint8List());
  void u32(int x) => _b.add((ByteData(4)..setUint32(0, x, Endian.little)).buffer.asUint8List());
  void i32(int x) => _b.add((ByteData(4)..setInt32(0, x, Endian.little)).buffer.asUint8List());
  void str(String s) {
    final bytes = [...utf8.encode(s), 0];
    u16(bytes.length);
    _b.add(bytes);
  }

  Uint8List mode(String name, int v) {
    final m = _Desc()
      ..str(name)
      ..i32(0) // value
      ..u32(0) // flags
      ..u32(0)
      ..u32(0); // speed min/max
    if (v >= 3) {
      m
        ..u32(0)
        ..u32(100);
    }
    m
      ..u32(0)
      ..u32(0)
      ..u32(0); // colors min/max, speed
    if (v >= 3) m.u32(100);
    m
      ..u32(0)
      ..u32(0) // direction, color mode
      ..u16(1)
      ..u32(0x00ff00ff); // one colour
    return m._b.takeBytes();
  }

  /// A keyboard: a 2x3 grid zone (one gap) and a 1-LED logo.
  static Uint8List keyboard(int v) {
    final d = _Desc()
      ..i32(5)
      ..str('RK R75 Pro');
    if (v >= 1) d.str('Royal Kludge');
    d
      ..str('desc')
      ..str('1.0')
      ..str('')
      ..str('HID: /dev/hidraw3')
      ..u16(2)
      ..i32(1); // active: the second mode
    final direct = d.mode('Direct', v);
    final wave = d.mode('Wave', v);
    d._b
      ..add(direct)
      ..add(wave);
    d
      ..u16(2)
      // Zone 0: matrix of 5 keys, 2 rows x 3 columns.
      ..str('Keys')
      ..i32(2)
      ..u32(0)
      ..u32(5)
      ..u32(5)
      ..u16(8 + 6 * 4)
      ..u32(2)
      ..u32(3);
    for (final k in [0, 1, 2, 3, 0xffffffff, 4]) {
      d.u32(k);
    }
    d
      // Zone 1: a logo.
      ..str('Logo')
      ..i32(0)
      ..u32(1)
      ..u32(1)
      ..u32(1)
      ..u16(0)
      ..u16(6);
    for (var i = 0; i < 6; i++) {
      d
        ..str('Key $i')
        ..u32(i);
    }
    d.u16(6);
    for (var i = 0; i < 6; i++) {
      d.u32(0);
    }
    final body = d._b.takeBytes();
    final out = _Desc()..u32(body.length + 4);
    out._b.add(body);
    return out._b.takeBytes();
  }
}

/// A tiny OpenRGB server: one keyboard, records what clients send.
class _FakeServer {
  late ServerSocket server;
  final packets = <(int dev, int id, Uint8List body)>[];
  int version = 5;

  Future<void> start() async {
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((s) {
      var buf = Uint8List(0);
      s.listen((data) {
        buf = Uint8List.fromList([...buf, ...data]);
        while (buf.length >= 16) {
          final h = ByteData.sublistView(buf);
          final dev = h.getUint32(4, Endian.little);
          final id = h.getUint32(8, Endian.little);
          final size = h.getUint32(12, Endian.little);
          if (buf.length < 16 + size) break;
          final body = buf.sublist(16, 16 + size);
          buf = buf.sublist(16 + size);
          packets.add((dev, id, body));
          void reply(List<int> b) => s.add(orgbPacket(dev, id, b));
          switch (id) {
            case OrgbPacket.protocolVersion:
              reply((ByteData(4)..setUint32(0, version, Endian.little)).buffer.asUint8List());
            case OrgbPacket.controllerCount:
              reply((ByteData(4)..setUint32(0, 1, Endian.little)).buffer.asUint8List());
            case OrgbPacket.controllerData:
              final v = ByteData.sublistView(body).getUint32(0, Endian.little);
              reply(_Desc.keyboard(v));
          }
        }
      });
    });
  }

  Iterable<(int, int, Uint8List)> withId(int id) => packets.where((p) => p.$2 == id);
}

void main() {
  test('reads a device description (protocol 0 to 3)', () {
    for (final v in [0, 1, 3]) {
      final d = parseOpenRgbDevice(0, _Desc.keyboard(v), v);
      expect(d.name, 'RK R75 Pro');
      expect(d.ledCount, 6);
      expect(d.activeMode, 1);
      expect(d.zones, hasLength(2));
      expect(d.zones[0].drawn, LightZoneKind.matrix);
      expect(d.zones[0].map, [0, 1, 2, 3, -1, 4]);
      expect(d.zones[1].start, 5);
      expect(d.zones[1].kind, LightZoneKind.single);
      // The saved mode starts with its name.
      expect(utf8.decode(d.activeModeData!.sublist(2, 6)), 'Wave');
    }
  });

  test('LED colours go out as R G B 0 with their count', () {
    final body = orgbLedsBody(Uint8List.fromList([1, 2, 3, 4, 5, 6]), 2);
    expect(body, [14, 0, 0, 0, 2, 0, 1, 2, 3, 0, 4, 5, 6, 0]);
  });

  test('takes over the devices while the music plays and gives them back after', () async {
    final fake = _FakeServer();
    await fake.start();
    final statuses = <OpenRgbStatus>[];
    final sink = OpenRgbSink(host: '127.0.0.1', port: fake.server.port, onStatus: statuses.add);
    await _until(() => statuses.any((s) => s.devices.isNotEmpty));
    expect(statuses.last.devices, ['RK R75 Pro']);
    // Protocol 5 server, client speaks 3 at most.
    expect(ByteData.sublistView(fake.withId(OrgbPacket.controllerData).first.$3).getUint32(0, Endian.little), 3);

    final engine = VisualizerEngine();
    for (var b = 0; b < kVisualizerBands; b++) {
      engine.bands[b] = 1;
    }
    final f = LightFrame(engine)..dt = 0.03;
    sink.frame(f);
    sink.frame(f);
    await _until(() => fake.withId(OrgbPacket.updateLeds).length >= 2);
    expect(fake.withId(OrgbPacket.setCustomMode), hasLength(1));
    final leds = fake.withId(OrgbPacket.updateLeds).last.$3;
    expect(ByteData.sublistView(leds).getUint16(4, Endian.little), 6);

    sink.rest();
    await _until(() => fake.withId(OrgbPacket.updateMode).isNotEmpty);
    final restore = fake.withId(OrgbPacket.updateMode).first.$3;
    expect(ByteData.sublistView(restore).getInt32(4, Endian.little), 1);
    expect(utf8.decode(restore.sublist(10, 14)), 'Wave');

    sink.dispose();
    await fake.server.close();
  });

  test('reports a server that is not there', () async {
    final statuses = <OpenRgbStatus>[];
    final sink = OpenRgbSink(host: '127.0.0.1', port: 1, onStatus: statuses.add);
    await _until(() => statuses.isNotEmpty);
    expect(statuses.last.connected, isFalse);
    expect(statuses.last.error, contains('SDK server'));
    sink.dispose();
  });
}

Future<void> _until(bool Function() ok) async {
  final sw = Stopwatch()..start();
  while (!ok()) {
    if (sw.elapsed > const Duration(seconds: 5)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
