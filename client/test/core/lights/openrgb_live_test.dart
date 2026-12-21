// Against a real OpenRGB SDK server: MESIC_OPENRGB=127.0.0.1:6742 flutter test this file.
// Skipped otherwise. With OpenRGB's debug devices (settings "DebugDevices") no hardware is needed.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/lights/light_render.dart';
import 'package:mesic/core/lights/light_signal.dart';
import 'package:mesic/core/lights/openrgb.dart';
import 'package:mesic/core/visualizer/signal.dart';

void main() {
  final target = Platform.environment['MESIC_OPENRGB'];
  final skip = target == null ? 'set MESIC_OPENRGB=host:port' : null;

  test('lists, drives and restores real devices', () async {
    final i = target!.lastIndexOf(':');
    final c = await OpenRgbClient.connect(target.substring(0, i), int.parse(target.substring(i + 1)));
    // ignore: avoid_print
    print('protocol ${c.protocol}');
    final before = await c.devices();
    expect(before, isNotEmpty);
    for (final d in before) {
      // ignore: avoid_print
      print(
        '$d: ${[for (final z in d.zones) '${z.kind.name} ${z.count}${z.map != null ? ' ${z.width}x${z.height}' : ''}']}',
      );
      expect(d.colors.length, d.ledCount * 3);
      expect(d.zones.fold<int>(0, (n, z) => n + z.count), d.ledCount);
    }

    // All red through the renderer's buffers, then read back.
    for (final d in before) {
      c.takeOver(d);
      final rgb = Uint8List(d.ledCount * 3);
      for (var k = 0; k < d.ledCount; k++) {
        rgb[k * 3] = 200;
        rgb[k * 3 + 1] = 10;
        rgb[k * 3 + 2] = 30;
      }
      c.setLeds(d, rgb);
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final during = await c.devices();
    for (final d in during) {
      expect(d.colors.sublist(0, 3), [200, 10, 30], reason: d.name);
      expect(d.colors.sublist(d.colors.length - 3), [200, 10, 30], reason: d.name);
    }

    // A real frame through the renderer.
    final e = VisualizerEngine();
    for (var b = 0; b < kVisualizerBands; b++) {
      e.bands[b] = b / kVisualizerBands;
    }
    for (final d in during) {
      final rgb = Uint8List(d.ledCount * 3);
      renderLights(LightFrame(e), d.zones, rgb);
      c.setLeds(d, rgb);
    }

    // Back to the modes they had.
    before.forEach(c.restore);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final after = await c.devices();
    for (var k = 0; k < before.length; k++) {
      expect(after[k].activeMode, before[k].activeMode, reason: before[k].name);
    }
    await c.close();
  }, skip: skip);
}
