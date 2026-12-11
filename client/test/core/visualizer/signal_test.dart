import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/visualizer/signal.dart';
import 'package:mesic/core/visualizer/spectrum.dart';

import '../../helpers.dart';

/// A timeline where every band and the level follow [band], and onset follows [onset].
SpectrumData timeline(int frames, {required int Function(int f) band, int Function(int f)? onset}) =>
    SpectrumData.parse(
      spectrumBytes(frames: frames, value: (f, c) => c < 32 ? band(f) : (c == 32 ? band(f) : (onset?.call(f) ?? 0))),
    );

void main() {
  const dt = 1 / 60;

  test('rises fast and falls slowly', () {
    // Full for 1 s, then silent.
    final e = VisualizerEngine()..setTrack(1, data: timeline(100, band: (f) => f < 25 ? 255 : 0));
    var t = 0.0;
    var rise = 0;
    while (e.bands[0] < 0.9) {
      e.tick(dt, position: t, playing: true);
      t += dt;
      rise++;
    }
    // Hold until 1 s, then measure the fall to 10 %.
    while (t < 1.0) {
      e.tick(dt, position: t, playing: true);
      t += dt;
    }
    var fall = 0;
    while (e.bands[0] > 0.1) {
      e.tick(dt, position: t, playing: true);
      t += dt;
      fall++;
    }
    expect(fall, greaterThan(rise * 2), reason: 'release τ 180 ms vs attack τ 35 ms');
  });

  test('a quietly mastered song is lifted towards full height; the level keeps the truth', () {
    // Every band at 30 % for 6 s.
    final e = VisualizerEngine()..setTrack(1, data: timeline(150, band: (_) => 77));
    var t = 0.0;
    while (t < 5.5) {
      e.tick(dt, position: t, playing: true);
      t += dt;
    }
    expect(e.gain, greaterThan(1.3));
    expect(e.bands[16], greaterThan(0.3 * 1.3));
    expect(e.bands[16], lessThanOrEqualTo(1));
    expect(e.level, closeTo(77 / 255, 0.03), reason: 'brightness inputs are not boosted');
  });

  test('ambient songs get no gain', () {
    final e = VisualizerEngine()..setTrack(9);
    for (var i = 0; i < 300; i++) {
      e.tick(dt, position: i * dt, playing: true);
    }
    expect(e.gain, 1);
  });

  test('beats are never closer than 280 ms on a 10 Hz onset train', () {
    // Onset spikes every 100 ms (every 2.5 frames, so every other or third frame).
    final e = VisualizerEngine()
      ..setTrack(
        1,
        data: timeline(250, band: (_) => 150, onset: (f) => (f * 4) % 10 < 4 ? 255 : 0),
      );
    final beats = <double>[];
    var t = 0.0;
    var last = 0.0;
    for (var i = 0; i < 600; i++) {
      e.tick(dt, position: t, playing: true);
      if (e.beat == 1 && last < 1) beats.add(t);
      last = e.beat;
      t += dt;
    }
    expect(beats.length, greaterThan(3));
    for (var i = 1; i < beats.length; i++) {
      expect(beats[i] - beats[i - 1], greaterThanOrEqualTo(0.28 - 1e-9));
    }
  });

  test('glow never changes faster than 2 per second, even on a square wave', () {
    final e = VisualizerEngine()..setTrack(1, data: timeline(250, band: (f) => (f ~/ 3).isEven ? 255 : 0));
    var t = 0.0;
    var prev = e.glow;
    for (var i = 0; i < 500; i++) {
      e.tick(dt, position: t, playing: true);
      expect((e.glow - prev).abs() / dt, lessThanOrEqualTo(2.0 + 1e-6));
      prev = e.glow;
      t += dt;
    }
  });

  test('calm mode has no beats', () {
    final e = VisualizerEngine(calm: true)
      ..setTrack(
        1,
        data: timeline(250, band: (_) => 150, onset: (f) => f % 12 == 0 ? 255 : 0),
      );
    var t = 0.0;
    for (var i = 0; i < 400; i++) {
      e.tick(dt, position: t, playing: true);
      expect(e.beat, 0);
      t += dt;
    }
  });

  test('ambient is deterministic per track and never beats', () {
    final a = Float32List(32), ax = Float32List(2), b = Float32List(32), bx = Float32List(2);
    AmbientSignal(42).sample(12.5, a, ax);
    AmbientSignal(42).sample(12.5, b, bx);
    expect(a, b);
    AmbientSignal(43).sample(12.5, b, bx);
    expect(a, isNot(b));
    final e = VisualizerEngine()..setTrack(42);
    var t = 0.0;
    for (var i = 0; i < 300; i++) {
      e.tick(dt, position: t, playing: true);
      expect(e.beat, 0);
      t += dt;
    }
    expect(e.live, isFalse);
    expect(e.level, greaterThan(0));
  });

  test('ambient cross-fades into live data monotonically', () {
    final e = VisualizerEngine()..setTrack(5);
    var t = 0.0;
    for (var i = 0; i < 120; i++) {
      e.tick(dt, position: t, playing: true);
      t += dt;
    }
    e.setData(5, timeline(500, band: (_) => 255));
    expect(e.live, isTrue);
    var prev = e.bands[10];
    for (var i = 0; i < 60; i++) {
      e.tick(dt, position: t, playing: true);
      expect(e.bands[10], greaterThanOrEqualTo(prev - 1e-6));
      prev = e.bands[10];
      t += dt;
    }
    expect(prev, greaterThan(0.9));
  });

  test('a pause decays to idle', () {
    final e = VisualizerEngine()..setTrack(1, data: timeline(250, band: (_) => 200));
    var t = 0.0;
    for (var i = 0; i < 60; i++) {
      e.tick(dt, position: t, playing: true);
      t += dt;
    }
    expect(e.idle, isFalse);
    for (var i = 0; i < 120 && !e.idle; i++) {
      e.tick(dt, position: t, playing: false);
    }
    expect(e.idle, isTrue);
    expect(e.bands.every((v) => v == 0), isTrue);
  });
}
