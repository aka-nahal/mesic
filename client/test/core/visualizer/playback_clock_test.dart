import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/visualizer/playback_clock.dart';

void main() {
  late double wall;
  late PlaybackClock clock;
  setUp(() {
    wall = 0;
    clock = PlaybackClock(wallSeconds: () => wall);
  });

  Duration s(double x) => Duration(microseconds: (x * 1e6).round());

  test('extrapolates at speed 1 and 1.5', () {
    clock.update(s(10), playing: true);
    wall = 0.5;
    expect(clock.now(), closeTo(10.5, 1e-9));
    clock.update(s(10.5), playing: true, speed: 1.5);
    wall = 1.5;
    expect(clock.now(), closeTo(12.0, 1e-9));
  });

  test('freezes while paused', () {
    clock.update(s(30), playing: false);
    wall = 5;
    expect(clock.now(), closeTo(30, 1e-9));
  });

  test('snaps on a jump of more than 300 ms', () {
    clock.update(s(10), playing: true);
    wall = 0.2;
    clock.update(s(60), playing: true); // a seek
    expect(clock.now(), closeTo(60, 1e-9));
  });

  test('slews small errors instead of jumping', () {
    clock.update(s(10), playing: true);
    wall = 0.2;
    // Predicted 10.2, reported 10.3: moves a fifth of the way.
    clock.update(s(10.3), playing: true);
    expect(clock.now(), closeTo(10.22, 1e-9));
  });

  test('clamps to the duration', () {
    clock.update(s(199), playing: true, duration: const Duration(seconds: 200));
    wall = 5;
    expect(clock.now(), 200);
  });

  test('a new track holds at 0 until its first report (the old position does not run on)', () {
    var wall = 0.0;
    final clock = PlaybackClock(wallSeconds: () => wall);
    clock.update(const Duration(seconds: 230), playing: true);
    wall = 1;
    expect(clock.now(), closeTo(231, 1e-6));
    clock.reset();
    wall = 1.2;
    expect(clock.now(), 0);
    clock.update(const Duration(milliseconds: 150), playing: true);
    wall = 1.7;
    expect(clock.now(), closeTo(0.65, 1e-6));
  });
}
