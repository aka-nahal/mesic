// Clock sync and drift correction: a 1:1 port of `mesic_core::sync` (crates/core/src/lib.rs)
// and the old client's drift loop (app/src/lib/drift.ts). Pure functions; the tests check them
// against vectors produced by the Rust implementation.
import 'package:flutter/foundation.dart';

import '../models/models.dart';

/// Probes kept for an offset estimate (the lowest-RTT ones).
const int probesUsed = 5;

/// Drift below this is ignored.
const int deadbandMs = 40;

/// Drift above this is corrected with a seek instead of a rate nudge.
const int seekThresholdMs = 500;
const double rateMin = 0.97;
const double rateMax = 1.03;

/// How often clients run [correction].
const int correctionIntervalMs = 2000;

/// How often clients re-run clock sync.
const int resyncIntervalMs = 30000;

/// How far in the future the server schedules starts.
const int scheduleLeadMs = 500;

/// Rust `i64 / 2` (truncates toward zero, like Dart's `~/`).
int _half(int n) => n ~/ 2;

/// One NTP-style probe: [t0] client send, [t1] server time, [t2] client receive.
@immutable
class ClockSample {
  const ClockSample(this.t0, this.t1, this.t2);
  final int t0;
  final int t1;
  final int t2;

  int get rtt => t2 - t0;

  /// server − local, assuming symmetric latency.
  int get offset => t1 - t0 - _half(rtt);

  @override
  bool operator ==(Object other) => other is ClockSample && other.t0 == t0 && other.t1 == t1 && other.t2 == t2;
  @override
  int get hashCode => Object.hash(t0, t1, t2);
}

/// Clock offset (server − local, ms): median offset of the [probesUsed] lowest-RTT samples;
/// null without samples. Server time ≈ local time + offset.
int? offsetFromSamples(Iterable<ClockSample> samples) {
  // Stable sort by RTT (Rust's sort_by_key is stable; Dart's List.sort is not guaranteed to be).
  final indexed = [
    for (final (i, s) in samples.indexed)
      if (s.rtt >= 0) (i, s),
  ];
  if (indexed.isEmpty) return null;
  indexed.sort((a, b) {
    final d = a.$2.rtt.compareTo(b.$2.rtt);
    return d != 0 ? d : a.$1.compareTo(b.$1);
  });
  final offs = [for (final (_, s) in indexed.take(probesUsed)) s.offset]..sort();
  final n = offs.length;
  return n.isOdd ? offs[n ~/ 2] : _half(offs[n ~/ 2 - 1] + offs[n ~/ 2]);
}

/// What a client should do about its playback drift.
sealed class SyncAction {
  const SyncAction();
}

/// Within the deadband: play at normal speed.
class SyncNone extends SyncAction {
  const SyncNone();
  @override
  bool operator ==(Object other) => other is SyncNone;
  @override
  int get hashCode => 0;
  @override
  String toString() => 'SyncNone';
}

/// Play at [rate] (0.97–1.03) until the next correction.
class SyncRate extends SyncAction {
  const SyncRate(this.rate);
  final double rate;
  @override
  bool operator ==(Object other) => other is SyncRate && other.rate == rate;
  @override
  int get hashCode => rate.hashCode;
  @override
  String toString() => 'SyncRate($rate)';
}

/// Jump to [positionMs].
class SyncSeek extends SyncAction {
  const SyncSeek(this.positionMs);
  final int positionMs;
  @override
  bool operator ==(Object other) => other is SyncSeek && other.positionMs == positionMs;
  @override
  int get hashCode => positionMs.hashCode;
  @override
  String toString() => 'SyncSeek($positionMs)';
}

/// Drift correction policy: <40 ms nothing, 40–500 ms rate nudge (sized to cancel the drift
/// within one [correctionIntervalMs], clamped to 0.97–1.03), >500 ms seek.
SyncAction correction(int localPosMs, int expectedPosMs) {
  final drift = localPosMs - expectedPosMs;
  if (drift.abs() < deadbandMs) return const SyncNone();
  if (drift.abs() <= seekThresholdMs) {
    final rate = 1.0 - drift / correctionIntervalMs;
    return SyncRate(rate.clamp(rateMin, rateMax));
  }
  return SyncSeek(expectedPosMs);
}

/// Position at [nowMs] of playback anchored at ([positionMs], [anchorMs]); before a scheduled
/// start (anchor in the future) it stays at [positionMs].
int expectedPosition(PlayState state, int positionMs, int anchorMs, int nowMs) =>
    state == PlayState.playing ? positionMs + (nowMs - anchorMs < 0 ? 0 : nowMs - anchorMs) : positionMs;

// ---------------------------------------------------------------------------------------------
// Clock estimator

/// Keeps the last [kept] probes and the resulting offset/RTT (what ws.rs did in Rust).
class ClockEstimator {
  ClockEstimator({this.kept = 15});

  /// Samples kept across bursts.
  final int kept;
  final List<ClockSample> _samples = [];
  int _offset = 0;
  int _rtt = 0;
  bool _known = false;

  /// server − local in ms (0 until the first probe came back).
  int get offsetMs => _offset;

  /// Lowest round trip seen among the kept samples.
  int get rttMs => _rtt;
  bool get known => _known;
  List<ClockSample> get samples => List.unmodifiable(_samples);

  /// Adds a probe; returns true when the estimate changed.
  bool add(ClockSample s) {
    _samples.add(s);
    while (_samples.length > kept) {
      _samples.removeAt(0);
    }
    final off = offsetFromSamples(_samples);
    if (off == null) return false;
    final rtts = _samples.map((x) => x.rtt).where((r) => r >= 0);
    final rtt = rtts.isEmpty ? 0 : rtts.reduce((a, b) => a < b ? a : b);
    final changed = !_known || off != _offset || rtt != _rtt;
    _offset = off;
    _rtt = rtt;
    _known = true;
    return changed;
  }

  /// A new connection (maybe over another network path): drops the old probes, which no
  /// longer describe this link, but keeps the last offset until new probes replace it.
  void startOver() => _samples.clear();

  void reset() {
    _samples.clear();
    _offset = 0;
    _rtt = 0;
    _known = false;
  }

  /// Server clock for a local time.
  int serverAt(int localMs) => localMs + _offset;

  /// Local clock for a server time.
  int localAt(int serverMs) => serverMs - _offset;
}

// ---------------------------------------------------------------------------------------------
// Drift loop (app/src/lib/drift.ts)

/// Seek-only threshold for coarse engines (their position is only good to ~1/4 s).
const int coarseSeekThresholdMs = 250;

/// After a seek the engine needs a moment before its position means anything.
const int settleMs = 1500;

/// Rate currently applied for sync and the settle deadline after a seek.
class DriftState {
  double rate = 1;

  /// Skip corrections until this local time (ms).
  int settleUntil = 0;
}

@immutable
class DriftStep {
  const DriftStep({required this.drift, this.setRate, this.seek});
  final int drift;
  final double? setRate;
  final int? seek;

  @override
  String toString() => 'DriftStep(drift: $drift, setRate: $setRate, seek: $seek)';
}

/// One correction tick. [local] = engine position, [expected] = where the group is (already
/// including this device's latency offset), [now] = local clock. Mutates [s].
DriftStep driftStep(DriftState s, int local, int expected, int now, {bool coarsePosition = false}) {
  final drift = local - expected;
  if (now < s.settleUntil) return DriftStep(drift: drift);
  if (coarsePosition) {
    if (drift.abs() > coarseSeekThresholdMs) {
      s.settleUntil = now + settleMs;
      return DriftStep(drift: drift, seek: expected);
    }
    return DriftStep(drift: drift);
  }
  final a = correction(local, expected);
  if (a is SyncSeek) {
    s.settleUntil = now + settleMs;
    double? setRate;
    if (s.rate != 1) setRate = s.rate = 1;
    return DriftStep(drift: drift, seek: a.positionMs, setRate: setRate);
  }
  final rate = a is SyncRate ? a.rate : 1.0;
  if (rate == s.rate) return DriftStep(drift: drift);
  s.rate = rate;
  return DriftStep(drift: drift, setRate: rate);
}
