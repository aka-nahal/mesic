// Sync maths: parity with crates/core (vectors generated from the Rust code, shared with the
// old client's sync.test.ts) and the drift loop.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/realtime/clock_sync.dart';
import 'package:mesic/core/realtime/realtime_client.dart';

Map<String, Object?> _action(SyncAction a) => switch (a) {
  SyncNone() => {'kind': 'none'},
  SyncRate(:final rate) => {'kind': 'rate', 'rate': rate},
  SyncSeek(:final positionMs) => {'kind': 'seek', 'position_ms': positionMs},
};

void main() {
  final vectors = jsonDecode(File('test/features/social/sync_vectors.json').readAsStringSync()) as Map<String, dynamic>;

  group('parity with crates/core sync', () {
    test('constants', () {
      expect(vectors['constants'], {
        'PROBES_USED': probesUsed,
        'DEADBAND_MS': deadbandMs,
        'SEEK_THRESHOLD_MS': seekThresholdMs,
        'RATE_MIN': rateMin,
        'RATE_MAX': rateMax,
        'CORRECTION_INTERVAL_MS': correctionIntervalMs,
        'RESYNC_INTERVAL_MS': resyncIntervalMs,
        'SCHEDULE_LEAD_MS': scheduleLeadMs,
      });
    });

    test('offset_from_samples', () {
      final cases = vectors['offset_from_samples'] as List;
      expect(cases, isNotEmpty);
      for (final c in cases.cast<Map<String, dynamic>>()) {
        final samples = [
          for (final s in (c['samples'] as List).cast<List<Object?>>())
            ClockSample((s[0] as num).toInt(), (s[1] as num).toInt(), (s[2] as num).toInt()),
        ];
        expect(offsetFromSamples(samples), c['offset'], reason: jsonEncode(c['samples']));
      }
    });

    test('correction', () {
      final cases = vectors['correction'] as List;
      expect(cases, isNotEmpty);
      for (final c in cases.cast<Map<String, dynamic>>()) {
        final want = (c['action'] as Map).cast<String, Object?>();
        final got = _action(correction((c['local'] as num).toInt(), (c['expected'] as num).toInt()));
        expect(got['kind'], want['kind'], reason: '${c['local']} vs ${c['expected']}');
        if (want['rate'] != null) expect(got['rate'] as double, closeTo((want['rate'] as num).toDouble(), 1e-12));
        if (want['position_ms'] != null) expect(got['position_ms'], want['position_ms']);
      }
    });

    test('expected_position', () {
      final cases = vectors['expected_position'] as List;
      expect(cases, isNotEmpty);
      for (final c in cases.cast<Map<String, dynamic>>()) {
        expect(
          expectedPosition(
            PlayState.parse(c['state']),
            (c['position'] as num).toInt(),
            (c['anchor'] as num).toInt(),
            (c['now'] as num).toInt(),
          ),
          c['expected'],
          reason: jsonEncode(c),
        );
      }
    });
  });

  group('drift correction loop', () {
    test('nudges, settles back to 1.0, and seeks on big jumps', () {
      final s = DriftState();
      // [now, engine position, expected position]
      const seq = [
        [0, 10000, 10010], // 10 ms: nothing
        [2000, 12100, 12000], // 100 ms ahead: slow down (clamped to 0.97)
        [4000, 14030, 14000], // back inside the deadband: normal rate
        [6000, 16020, 16000], // still fine: no call at all
        [8000, 17700, 18000], // 300 ms behind: speed up (clamped to 1.03)
        [10000, 19900, 20000], // 100 ms behind: same clamped rate, no call
        [12000, 21960, 22000], // 40 ms behind: gentle nudge 1.02
        [14000, 25000, 24000], // 1 s off: seek, rate reset
        [15000, 25900, 25000], // settling after the seek: ignored
        [16000, 26010, 26000], // fine again
      ];
      final out = [
        for (final [now, local, expected] in seq)
          () {
            final st = driftStep(s, local, expected, now);
            return [st.setRate ?? '-', st.seek ?? '-'];
          }(),
      ];
      expect(out, [
        ['-', '-'],
        [0.97, '-'],
        [1.0, '-'],
        ['-', '-'],
        [1.03, '-'],
        ['-', '-'],
        [1.02, '-'],
        [1.0, 24000],
        ['-', '-'],
        ['-', '-'],
      ]);
      expect(s.rate, 1);
    });

    test('coarse engines only seek, with a wider threshold', () {
      final s = DriftState();
      var st = driftStep(s, 1200, 1000, 0, coarsePosition: true);
      expect((st.drift, st.seek, st.setRate), (200, null, null));
      st = driftStep(s, 1000 + coarseSeekThresholdMs + 1, 1000, 2000, coarsePosition: true);
      expect((st.drift, st.seek), (coarseSeekThresholdMs + 1, 1000));
      st = driftStep(s, 0, 9000, 2000 + settleMs - 1, coarsePosition: true);
      expect((st.drift, st.seek), (-9000, null));
      expect(driftStep(s, 0, 9000, 2000 + settleMs, coarsePosition: true).seek, 9000);
      expect(s.rate, 1);
    });
  });

  group('ClockEstimator', () {
    test('uses the fastest round trips and maps clocks both ways', () {
      final c = ClockEstimator();
      expect(c.known, isFalse);
      expect(c.serverAt(1000), 1000);
      // Server is 5000 ms ahead; one slow probe with a skewed reading is ignored.
      expect(c.add(const ClockSample(0, 5010, 20)), isTrue);
      expect(c.offsetMs, 5000);
      expect(c.rttMs, 20);
      expect(c.known, isTrue);
      c.add(const ClockSample(100, 5400, 900)); // rtt 800: noisy
      for (var i = 0; i < 4; i++) {
        c.add(ClockSample(1000 + i * 1000, 6005 + i * 1000, 1010 + i * 1000));
      }
      expect(c.offsetMs, 5000);
      expect(c.rttMs, 10);
      expect(c.serverAt(10000), 15000);
      expect(c.localAt(15000), 10000);
      // Re-adding an identical estimate reports no change.
      expect(c.add(const ClockSample(9000, 14005, 9010)), isFalse);
      c.reset();
      expect(c.known, isFalse);
      expect(c.offsetMs, 0);
    });

    test('a new connection drops the old probes but keeps the offset until new ones come', () {
      final c = ClockEstimator();
      // Old link: fast probes, server 5000 ms ahead.
      for (var i = 0; i < 5; i++) {
        c.add(ClockSample(i * 100, 5005 + i * 100, 10 + i * 100));
      }
      expect(c.offsetMs, 5000);
      c.startOver();
      expect(c.samples, isEmpty);
      expect(c.known, isTrue);
      expect(c.offsetMs, 5000, reason: 'no jump while reconnecting');
      // New link is slower and the offset moved: the old fast samples must not win.
      c.add(const ClockSample(10000, 15300, 10200));
      expect(c.offsetMs, 5200);
    });

    test('the socket clock is monotonic', () async {
      final now = RealtimeClient.monotonicNow();
      final a = now();
      expect((a - DateTime.now().millisecondsSinceEpoch).abs(), lessThan(50));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(now() - a, greaterThanOrEqualTo(19));
    });

    test('keeps a bounded window', () {
      final c = ClockEstimator(kept: 3);
      for (var i = 0; i < 10; i++) {
        c.add(ClockSample(i, i + 100, i + 2));
      }
      expect(c.samples, hasLength(3));
    });
  });
}
