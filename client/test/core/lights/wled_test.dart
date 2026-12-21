import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/lights/light_signal.dart';
import 'package:mesic/core/lights/wled.dart';
import 'package:mesic/core/visualizer/signal.dart';

void main() {
  test('short strips: one DRGB packet', () {
    final p = wledPackets(Uint8List.fromList([1, 2, 3, 4, 5, 6]));
    expect(p, hasLength(1));
    expect(p.single, [2, 2, 1, 2, 3, 4, 5, 6]);
  });

  test('long strips: DNRGB pieces with their start', () {
    final rgb = Uint8List(1000 * 3);
    final p = wledPackets(rgb);
    expect(p, hasLength(3));
    expect(p[0].sublist(0, 4), [4, 2, 0, 0]);
    expect(p[1].sublist(0, 4), [4, 2, 489 >> 8, 489 & 0xff]);
    expect(p[2].length, 4 + (1000 - 978) * 3);
  });

  test('reads the strip length and streams to it', () async {
    final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final got = <Uint8List>[];
    udp.listen((e) {
      if (e == RawSocketEvent.read) {
        final d = udp.receive();
        if (d != null) got.add(d.data);
      }
    });
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    http.listen((r) {
      expect(r.uri.path, '/json/info');
      r.response
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({
            'name': 'Desk',
            'leds': {'count': 30},
            'udpport': udp.port,
          }),
        )
        ..close();
    });
    final statuses = <WledStatus>[];
    final sink = WledSink('127.0.0.1:${http.port}', onStatus: statuses.add);
    await _until(() => statuses.isNotEmpty);
    expect(statuses.last.ok, isTrue);
    expect(statuses.last.name, 'Desk');
    expect(statuses.last.leds, 30);

    sink.frame(LightFrame(VisualizerEngine())..dt = 0.03);
    await _until(() => got.isNotEmpty);
    expect(got.first.length, 2 + 30 * 3);
    expect(got.first[0], 2);

    sink.dispose();
    udp.close();
    await http.close(force: true);
  });

  test('reports a strip that is not there', () async {
    final statuses = <WledStatus>[];
    final sink = WledSink('127.0.0.1:1', onStatus: statuses.add);
    await _until(() => statuses.isNotEmpty);
    expect(statuses.last.ok, isFalse);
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
