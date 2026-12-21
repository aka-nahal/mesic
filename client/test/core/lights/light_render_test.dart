import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/lights/light_render.dart';
import 'package:mesic/core/lights/light_signal.dart';
import 'package:mesic/core/visualizer/signal.dart';

LightFrame frame(double Function(int band) band, {double glow = 0}) {
  final e = VisualizerEngine();
  for (var b = 0; b < kVisualizerBands; b++) {
    e.bands[b] = band(b);
  }
  e.glow = glow;
  return LightFrame(e);
}

int brightness(Uint8List rgb, int led) => rgb[led * 3] + rgb[led * 3 + 1] + rgb[led * 3 + 2];

void main() {
  test('strips: bass in the middle, highs at the ends', () {
    final rgb = Uint8List(9 * 3);
    // Loud lows, silent highs.
    renderLights(frame((b) => b < 8 ? 1 : 0), [const LightZone(kind: LightZoneKind.linear, start: 0, count: 9)], rgb);
    expect(brightness(rgb, 4), greaterThan(brightness(rgb, 0) * 4));
    expect(brightness(rgb, 0), brightness(rgb, 8), reason: 'mirrored');
    expect(brightness(rgb, 0), greaterThan(0), reason: 'a faint glow stays');
  });

  test('grids: bars rise from the bottom row, lows on the left; gaps are skipped', () {
    // 2 rows x 2 columns; the top right has no key.
    final zone = LightZone(
      kind: LightZoneKind.matrix,
      start: 0,
      count: 3,
      width: 2,
      height: 2,
      map: Int32List.fromList([0, -1, 1, 2]),
    );
    final rgb = Uint8List(3 * 3);
    renderLights(frame((b) => b < 16 ? 1 : 0.3, glow: 1), [zone], rgb);
    // Left column full: top and bottom lit. Right column partly: bottom brighter than nothing.
    expect(brightness(rgb, 0), greaterThan(300));
    expect(brightness(rgb, 1), greaterThan(300));
    expect(brightness(rgb, 2), lessThan(brightness(rgb, 1)));
  });

  test('strips: overall brightness follows the slow glow, not the bands', () {
    const zone = [LightZone(kind: LightZoneKind.linear, start: 0, count: 9)];
    final dim = Uint8List(27), bright = Uint8List(27);
    renderLights(frame((_) => 1, glow: 0), zone, dim);
    renderLights(frame((_) => 1, glow: 1), zone, bright);
    expect(brightness(dim, 4), lessThan(brightness(bright, 4) * 0.5));
  });

  test('a grid without a layout is drawn as a row', () {
    const zone = LightZone(kind: LightZoneKind.matrix, start: 0, count: 4);
    expect(zone.drawn, LightZoneKind.linear);
  });

  test('single lights breathe with the loudness', () {
    const zone = [LightZone(kind: LightZoneKind.single, start: 0, count: 1)];
    final quiet = Uint8List(3), loud = Uint8List(3);
    renderLights(frame((_) => 0, glow: 0.1), zone, quiet);
    renderLights(frame((_) => 0, glow: 0.9), zone, loud);
    expect(brightness(loud, 0), greaterThan(brightness(quiet, 0)));
  });
}
