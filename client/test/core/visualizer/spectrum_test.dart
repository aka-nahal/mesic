import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/visualizer/spectrum.dart';

import '../../helpers.dart';

void main() {
  test('parses a valid body', () {
    final d = SpectrumData.parse(spectrumBytes(frames: 100));
    expect(d.bands, 32);
    expect(d.frameCount, 100);
    expect(d.rate, 44100);
    expect(d.hop, 1764);
    expect(d.fps, closeTo(25, 1e-9));
    expect(d.duration, const Duration(seconds: 4));
    expect(d.refDb, closeTo(-20, 1e-6));
  });

  test('rejects a bad magic, a bad version and a truncated body', () {
    final good = spectrumBytes(frames: 10);
    final magic = Uint8List.fromList(good)..[0] = 0x58;
    final version = Uint8List.fromList(good)..[4] = 2;
    final truncated = Uint8List.sublistView(good, 0, good.length - 1);
    expect(() => SpectrumData.parse(magic), throwsFormatException);
    expect(() => SpectrumData.parse(version), throwsFormatException);
    expect(() => SpectrumData.parse(truncated), throwsFormatException);
    expect(() => SpectrumData.parse(Uint8List(10)), throwsFormatException);
  });

  test('sample interpolates between frames and clamps at the ends', () {
    // Band 0 is the frame index * 10; level 200; onset 0.
    final d = SpectrumData.parse(spectrumBytes(frames: 10, value: (f, c) => c == 0 ? f * 10 : (c == 32 ? 200 : 0)));
    final bands = Float32List(32);
    final extra = Float32List(2);
    // Frame 2 is at 0.08 s, frame 3 at 0.12 s: halfway is 25 / 255.
    d.sample(0.10, bands, extra);
    expect(bands[0], closeTo(25 / 255, 1e-6));
    expect(extra[0], closeTo(200 / 255, 1e-6));
    d.sample(-3, bands, extra);
    expect(bands[0], 0);
    d.sample(999, bands, extra);
    expect(bands[0], closeTo(90 / 255, 1e-6));
  });
}
