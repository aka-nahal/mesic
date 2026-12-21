import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/lights/flash_pulse.dart';
import 'package:mesic/core/lights/light_signal.dart';
import 'package:mesic/core/lights/lights.dart' show FlashSink;
import 'package:mesic/core/player/player_controller.dart' show PositionState;
import 'package:mesic/core/visualizer/spectrum.dart';

import '../../helpers.dart';

void main() {
  const dt = 0.03;

  group('FlashPulse', () {
    test('a beat lights it, then it fades out within a few hundred ms', () {
      final p = FlashPulse()..tick(dt, beat: true);
      expect(p.output(100), 100);
      var t = 0.0;
      while (p.output(100) > 0) {
        p.tick(dt, beat: false);
        t += dt;
      }
      expect(t, inInclusiveRange(0.2, 0.45));
    });

    test('never more than three pulses in a second, however many beats', () {
      final p = FlashPulse();
      var pulses = 0;
      var wasOn = false;
      for (var i = 0; i < (1 / dt).round(); i++) {
        p.tick(dt, beat: true); // a beat every step
        final on = p.output(1) > 0;
        if (on && !wasOn) pulses++;
        wasOn = on;
      }
      expect(pulses, lessThanOrEqualTo(3));
    });

    test('on/off flashes give a short blink', () {
      final p = FlashPulse()..tick(dt, beat: true);
      expect(p.output(1), 1);
      p
        ..tick(dt, beat: false)
        ..tick(dt, beat: false)
        ..tick(dt, beat: false);
      expect(p.output(1), 0);
    });

    test('quiet beats are dimmer than loud ones', () {
      final quiet = FlashPulse()..tick(dt, beat: true, strength: 0.3);
      final loud = FlashPulse()..tick(dt, beat: true, strength: 1);
      expect(quiet.output(10), lessThan(loud.output(10)));
    });
  });

  group('FlashSink on the light signal', () {
    /// Loud kicks twice a second (every 12.5 frames), quiet in between.
    SpectrumData kicks() => SpectrumData.parse(
      spectrumBytes(
        frames: 250,
        value: (f, c) {
          final kick = f % 12 == 0;
          if (c < 33) return kick ? 230 : 90;
          return kick ? 255 : 10;
        },
      ),
    );

    var now = 0.0;

    (LightSignal, List<int>) driver({bool calm = false}) {
      final sent = <int>[];
      now = 0;
      final d = LightSignal(
        wallSeconds: () => now,
        sinks: [FlashSink(levels: 10, send: (l) async => sent.add(l))],
        osCalm: () => calm,
        tickEvery: const Duration(days: 1), // ticked by hand
      );
      return (d, sent);
    }

    int pulses(List<int> sent) {
      var n = 0;
      for (var i = 0; i < sent.length; i++) {
        if (sent[i] > 0 && (i == 0 || sent[i - 1] == 0)) n++;
      }
      return n;
    }

    test('pulses with the kicks and goes dark on pause', () {
      final (d, sent) = driver();
      d
        ..setTrack(1)
        ..setData(1, kicks())
        ..setPlaying(true, const PositionState(Duration.zero, Duration.zero, Duration(seconds: 10)));
      for (var i = 0; i < 4 / dt; i++) {
        now += dt;
        d.tick(dt);
      }
      expect(pulses(sent), inInclusiveRange(4, 9));
      d.setPlaying(false, const PositionState(Duration(seconds: 4), Duration.zero, Duration(seconds: 10)));
      // The engine fades out after a pause, then the lights rest.
      for (var i = 0; i < 1 / dt; i++) {
        now += dt;
        d.tick(dt);
      }
      expect(sent.last, 0);
      d.dispose();
    });

    test('reduce motion keeps it dark', () {
      final (d, sent) = driver(calm: true);
      d
        ..setTrack(1)
        ..setData(1, kicks())
        ..setPlaying(true, const PositionState(Duration.zero, Duration.zero, Duration(seconds: 10)));
      for (var i = 0; i < 2 / dt; i++) {
        now += dt;
        d.tick(dt);
      }
      expect(sent.where((l) => l > 0), isEmpty);
      d.dispose();
    });

    test('no analysis, no flashes', () {
      final (d, sent) = driver();
      d
        ..setTrack(1)
        ..setPlaying(true, const PositionState(Duration.zero, Duration.zero, Duration(seconds: 10)));
      for (var i = 0; i < 2 / dt; i++) {
        now += dt;
        d.tick(dt);
      }
      expect(sent.where((l) => l > 0), isEmpty);
      d.dispose();
    });
  });
}
