// The visualizer's signal: the spectrum timeline (or a gentle ambient stand-in) sampled at the
// playback position, smoothed into what the painters draw. One engine per VisualizerView.
//
// Photosensitivity: every large-area brightness input goes through [VisualizerEngine.glow]
// (slow attack, slope limited to 2/s); [VisualizerEngine.beat] fires at most 3.5 times a second
// and only drives small areas. Calm mode drops beats entirely.
import 'dart:math' as math;

import 'package:flutter/animation.dart' show Curves;
import 'package:flutter/foundation.dart';

import 'spectrum.dart';

const int kVisualizerBands = SpectrumData.bandCount;

/// A slow, deterministic stand-in for songs without an analysis: each band drifts on two sines
/// (0.05-0.25 Hz) and the whole thing breathes at 0.2 Hz, at about a third of live strength.
/// It never fakes beats.
class AmbientSignal {
  AmbientSignal(int seed) {
    final r = math.Random(seed * 7919 + 104729);
    for (var b = 0; b < kVisualizerBands; b++) {
      _f1[b] = 0.05 + r.nextDouble() * 0.2;
      _f2[b] = 0.05 + r.nextDouble() * 0.2;
      _p1[b] = r.nextDouble() * math.pi * 2;
      _p2[b] = r.nextDouble() * math.pi * 2;
      // Fuller lows, softer highs, a little per-song character.
      _base[b] = 0.78 - 0.34 * (b / (kVisualizerBands - 1)) + 0.12 * (r.nextDouble() - 0.5);
    }
  }

  /// Strength relative to live data.
  static const amplitude = 0.35;

  final _f1 = Float32List(kVisualizerBands);
  final _f2 = Float32List(kVisualizerBands);
  final _p1 = Float32List(kVisualizerBands);
  final _p2 = Float32List(kVisualizerBands);
  final _base = Float32List(kVisualizerBands);

  void sample(double t, Float32List bands, Float32List extra) {
    const tau = math.pi * 2;
    final breath = 0.5 + 0.5 * math.sin(tau * 0.2 * t);
    for (var b = 0; b < kVisualizerBands; b++) {
      final wave = 0.6 + 0.24 * math.sin(tau * _f1[b] * t + _p1[b]) + 0.16 * math.sin(tau * _f2[b] * t + _p2[b]);
      bands[b] = (amplitude * _base[b] * wave * (0.78 + 0.22 * breath)).clamp(0.0, 1.0);
    }
    extra[0] = amplitude * (0.72 + 0.28 * breath);
    extra[1] = 0;
  }
}

class _Source {
  _Source(this.id) : ambient = AmbientSignal(id);
  final int id;
  final AmbientSignal ambient;
  SpectrumData? data;

  /// 0 = ambient, 1 = live data (cross-fades when data arrives mid-song).
  double mix = 0;
}

class VisualizerEngine extends ChangeNotifier {
  VisualizerEngine({this.calm = false});

  /// A fixed, pleasant frame for thumbnails (style picker, settings): no ticking.
  VisualizerEngine.preview({this.calm = false}) {
    for (var b = 0; b < kVisualizerBands; b++) {
      final x = b / (kVisualizerBands - 1);
      bands[b] = (0.82 - 0.45 * x + 0.16 * math.sin(x * 11.0) + 0.08 * math.cos(x * 23.0)).clamp(0.05, 1.0);
    }
    _means();
    level = 0.62;
    glow = 0.55;
    time = 2.4;
    live = true;
    idle = false;
    preview = true;
  }

  /// Reduce motion: slower response, half the amplitude, no beats, half-speed styles.
  bool calm;

  /// True for [VisualizerEngine.preview].
  bool preview = false;

  // ---- What painters read ----

  /// 32 smoothed bands, lows first, 0..1.
  final Float32List bands = Float32List(kVisualizerBands);
  double bass = 0;
  double mid = 0;
  double treble = 0;

  /// Smoothed loudness 0..1.
  double level = 0;

  /// 1 on a detected beat, decaying (τ 160 ms). Small areas only.
  double beat = 0;

  /// Slow, slope-limited loudness for anything that brightens a large area.
  double glow = 0;

  /// Animation time in seconds (slows to a stop on pause; half speed when calm).
  double time = 0;

  /// Real seconds ticked (never slows): for physics such as falling peak caps.
  double clock = 0;

  /// The current song's analysis is in use (false: ambient).
  bool live = false;

  /// The server has no analysis for the current song (it plays the ambient look).
  bool get missing => missingListenable.value;
  set missing(bool v) => missingListenable.value = v;

  /// [missing] on its own (it changes once per song; the engine notifies every frame).
  final missingListenable = ValueNotifier<bool>(false);

  @override
  void dispose() {
    missingListenable.dispose();
    super.dispose();
  }

  /// Nothing moves (paused and fully decayed): the view stops ticking.
  bool idle = true;

  int? get trackId => _cur?.id;

  // ---- Internals ----

  _Source? _cur;
  _Source? _prev;
  double _prevPos = 0;
  double _blend = 1;
  double _blendDur = 0.35;
  double _gate = 0;
  double _lastPos = 0;
  double _sinceTrack = 0;
  double _onMean = 0;
  double _onVar = 0;
  double _sinceBeat = 10;

  /// Running peak of the live bands (fast up, slow down): quiet songs get more gain.
  double _ceiling = _ceilingStart;
  static const _ceilingStart = 0.7;

  /// Gain applied to the live bands' shape (1 = as analysed; at most [maxGain]).
  double gain = 1;
  static const maxGain = 1.7;

  final _target = Float32List(kVisualizerBands);
  final _smooth = Float32List(kVisualizerBands);
  final _targetX = Float32List(2);
  final _amb = Float32List(kVisualizerBands);
  final _ambX = Float32List(2);
  final _old = Float32List(kVisualizerBands);
  final _oldX = Float32List(2);

  /// A new current song. [blend] is how long the old song's look fades out.
  void setTrack(int? id, {SpectrumData? data, Duration blend = const Duration(milliseconds: 350)}) {
    if (id == _cur?.id) {
      if (data != null) setData(id!, data);
      return;
    }
    if (_cur != null && _gate > 0) {
      _prev = _cur;
      _prevPos = _lastPos;
      _blend = 0;
      _blendDur = math.max(0.05, blend.inMicroseconds / 1e6);
    } else {
      _prev = null;
      _blend = 1;
    }
    _cur = id == null ? null : (_Source(id)..data = data);
    _cur?.mix = data == null ? 0 : 1;
    live = data != null;
    missing = false;
    _sinceTrack = 0;
    _ceiling = _ceilingStart;
    gain = 1;
    _onMean = 0;
    _onVar = 0;
    if (id != null) idle = false;
  }

  /// The current song's analysis arrived ([data]) or turned out not to exist (null).
  void setData(int id, SpectrumData? data) {
    final cur = _cur;
    if (cur == null || cur.id != id) return;
    if (data == null) {
      missing = cur.data == null;
      return;
    }
    if (identical(cur.data, data)) return;
    cur.data = data;
    // Right at the start there's nothing to fade from.
    if (_sinceTrack < 0.25) cur.mix = 1;
    live = true;
    missing = false;
    idle = false;
  }

  /// Advances by [dt] seconds with the player at [position] (seconds).
  void tick(double dt, {required double position, required bool playing}) {
    if (preview) return;
    if (!dt.isFinite || dt < 0) dt = 0;
    if (dt > 0.1) dt = 0.1;
    _sinceTrack += dt;
    clock += dt;
    _lastPos = position;
    _gate = playing && _cur != null ? math.min(1.0, _gate + dt / 0.15) : math.max(0.0, _gate - dt / 0.6);
    time += dt * (calm ? 0.5 : 1.0) * (0.15 + 0.85 * _gate);

    final onset = _sampleTarget(position, dt);
    _shape(dt);

    final amp = _gate * (calm ? 0.5 : 1.0);
    final attack = calm ? 0.25 : 0.035;
    // Paused: everything settles within about 600 ms (then the view stops ticking).
    final release = !playing ? 0.12 : (calm ? 0.6 : 0.18);
    final ka = 1 - math.exp(-dt / attack);
    final kr = 1 - math.exp(-dt / release);
    var peak = 0.0;
    for (var b = 0; b < kVisualizerBands; b++) {
      final t = _target[b] * amp;
      final v = bands[b];
      final nv = v + (t - v) * (t > v ? ka : kr);
      bands[b] = nv;
      if (nv > peak) peak = nv;
    }
    _means();
    final lt = _targetX[0] * amp;
    level += (lt - level) * (lt > level ? ka : kr);

    // Glow: slow attack and release, then a hard slope limit (photosensitivity).
    final gk = lt > glow ? 1 - math.exp(-dt / 0.15) : 1 - math.exp(-dt / (playing ? 0.5 : 0.2));
    final step = ((lt - glow) * gk).clamp(-2.0 * dt, 2.0 * dt);
    glow = (glow + step).clamp(0.0, 1.0);

    _detectBeat(onset * _gate, dt);

    final settled = !playing && _gate == 0 && peak < 0.003 && level < 0.003 && glow < 0.003 && beat < 0.003;
    if (settled) {
      bands.fillRange(0, kVisualizerBands, 0);
      bass = mid = treble = level = glow = beat = 0;
    }
    idle = settled;
    notifyListeners();
  }

  /// Jumps straight to the look at [position] (static frames under reduced motion).
  void snapTo(double position, {required bool playing}) {
    _lastPos = position;
    _gate = playing && _cur != null ? 1 : 0;
    _sampleTarget(position, 1);
    final amp = _gate * (calm ? 0.5 : 1.0);
    for (var b = 0; b < kVisualizerBands; b++) {
      bands[b] = _target[b] * amp;
    }
    _means();
    level = glow = _targetX[0] * amp;
    beat = 0;
    _prev = null;
    idle = true;
    notifyListeners();
  }

  /// Fills [_target] / [_targetX] for [position]; returns the current song's onset.
  double _sampleTarget(double position, double dt) {
    final cur = _cur;
    var onset = 0.0;
    if (cur == null) {
      _target.fillRange(0, kVisualizerBands, 0);
      _targetX[0] = 0;
    } else {
      cur.ambient.sample(position, _amb, _ambX);
      final data = cur.data;
      if (data == null) {
        _target.setAll(0, _amb);
        _targetX[0] = _ambX[0];
      } else {
        cur.mix = math.min(1.0, cur.mix + dt / 0.6);
        final m = cur.mix;
        data.sampleSmooth(position, _target, _targetX);
        for (var b = 0; b < kVisualizerBands; b++) {
          _target[b] = _amb[b] + (_target[b] - _amb[b]) * m;
        }
        _targetX[0] = _ambX[0] + (_targetX[0] - _ambX[0]) * m;
        onset = _targetX[1] * m;
      }
    }
    final prev = _prev;
    if (prev != null) {
      _prevPos += dt;
      _blend += dt / _blendDur;
      if (_blend >= 1) {
        _prev = null;
      } else {
        final pd = prev.data;
        if (pd != null && prev.mix >= 1) {
          pd.sample(_prevPos, _old, _oldX);
        } else {
          prev.ambient.sample(_prevPos, _old, _oldX);
        }
        final k = Curves.easeInOut.transform(_blend);
        for (var b = 0; b < kVisualizerBands; b++) {
          _target[b] = _old[b] + (_target[b] - _old[b]) * k;
        }
        _targetX[0] = _oldX[0] + (_targetX[0] - _oldX[0]) * k;
      }
    }
    return onset;
  }

  /// Evens out the analysed bands: a light blur across neighbours (no lone spikes) and an
  /// adaptive gain so a quietly mastered song moves as much as a loud one. Only the shape
  /// changes: [level] and [glow] (the photosensitivity guard) keep the true loudness.
  void _shape(double dt) {
    final live = _cur?.data != null ? (_cur!.mix) : 0.0;
    const n = kVisualizerBands;
    var peak = 0.0;
    for (var b = 0; b < n; b++) {
      final l = _target[b > 0 ? b - 1 : 0];
      final r = _target[b < n - 1 ? b + 1 : n - 1];
      final v = _target[b] * 0.64 + (l + r) * 0.18;
      _smooth[b] = v;
      if (v > peak) peak = v;
    }
    if (live > 0 && dt > 0) {
      final k = peak > _ceiling ? 1 - math.exp(-dt / 0.06) : 1 - math.exp(-dt / 4.0);
      _ceiling = math.max(0.32, _ceiling + (peak - _ceiling) * k);
    }
    final want = (0.92 / _ceiling).clamp(1.0, maxGain);
    gain = 1 + (want - 1) * live * (calm ? 0.5 : 1.0);
    for (var b = 0; b < n; b++) {
      final v = _smooth[b] * gain;
      // Soft knee near the top instead of flattening against 1.
      _target[b] = v <= 0.9 ? v : 0.9 + 0.1 * _tanh((v - 0.9) / 0.1);
    }
  }

  void _detectBeat(double onset, double dt) {
    _sinceBeat += dt;
    final std = math.sqrt(_onVar);
    if (!calm && onset > _onMean + 1.4 * std && onset > 0.25 && _sinceBeat >= 0.28) {
      beat = 1;
      _sinceBeat = 0;
    } else {
      beat *= math.exp(-dt / 0.16);
      if (calm) beat = 0;
    }
    // Exponentially weighted mean and variance over about 1.5 s.
    final a = 1 - math.exp(-dt / 1.5);
    final d = onset - _onMean;
    _onMean += a * d;
    _onVar = (1 - a) * (_onVar + a * d * d);
  }

  void _means() {
    double sum(int from, int to) {
      var s = 0.0;
      for (var i = from; i <= to; i++) {
        s += bands[i];
      }
      return s / (to - from + 1);
    }

    bass = sum(0, 5);
    mid = sum(6, 19);
    treble = sum(20, 31);
  }
}

double _tanh(double x) {
  if (x > 10) return 1;
  final e = math.exp(2 * x);
  return (e - 1) / (e + 1);
}

/// Catmull-Rom interpolation of [values] at fractional index [x] (clamped to the ends).
double catmullRom(Float32List values, double x) {
  final n = values.length;
  if (n == 0) return 0;
  if (x <= 0) return values[0];
  if (x >= n - 1) return values[n - 1];
  final i = x.floor();
  final t = x - i;
  final p0 = values[i > 0 ? i - 1 : 0];
  final p1 = values[i];
  final p2 = values[i + 1];
  final p3 = values[i + 2 < n ? i + 2 : n - 1];
  final t2 = t * t;
  final t3 = t2 * t;
  final v = 0.5 * (2 * p1 + (-p0 + p2) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 + (-p0 + 3 * p1 - 3 * p2 + p3) * t3);
  return v < 0 ? 0 : (v > 1 ? 1 : v);
}
