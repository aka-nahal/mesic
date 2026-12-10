// "Tap on the beat" latency calibration, the pure part (same maths as the old app's
// app/src/lib/tap.ts): the click track, and the offset from the taps.
import 'dart:math' as math;
import 'dart:typed_data';

const calibrationBpm = 120;
const beatMs = 60000 ~/ calibrationBpm;

/// Clicks before tapping starts, then clicks to tap along with.
const countIn = 4;
const tapBeats = 16;

/// Silence before the first click (lets the output start up).
const leadInMs = 400;

/// Where click [i] (0-based, count-in included) sits in the track, in ms.
int beatAt(int i) => leadInMs + i * beatMs;

/// The beats to tap along with (after the count-in), in track ms.
List<int> get tapBeatTimes => [for (var i = countIn; i < countIn + tapBeats; i++) beatAt(i)];

double? median(List<num> xs) {
  if (xs.isEmpty) return null;
  final s = [...xs]..sort();
  final n = s.length;
  return n.isOdd ? s[n ~/ 2].toDouble() : (s[n ~/ 2 - 1] + s[n ~/ 2]) / 2;
}

/// Latency from [taps] against [beats] (both ms on the same clock): each tap's error to the
/// nearest beat (positive = heard late), median over taps. Taps further than a third of a beat
/// from any beat are misses. Null with fewer than [minTaps] usable taps.
int? tapOffset(List<num> beats, List<num> taps, {int minTaps = 4}) {
  if (beats.isEmpty) return null;
  final errs = <double>[];
  for (final t in taps) {
    var best = double.infinity;
    for (final b in beats) {
      final e = (t - b).toDouble();
      if (e.abs() < best.abs()) best = e;
    }
    if (best.abs() <= beatMs / 3) errs.add(best);
  }
  if (errs.length < minTaps) return null;
  return median(errs)!.round();
}

/// A mono 16-bit WAV with the count-in (accented) and the tap clicks, 1 s of tail.
Uint8List clickTrackWav({int sampleRate = 44100}) {
  final totalMs = beatAt(countIn + tapBeats) + 1000;
  final samples = sampleRate * totalMs ~/ 1000;
  final pcm = Int16List(samples);
  final clickLen = sampleRate * 60 ~/ 1000;
  for (var i = 0; i < countIn + tapBeats; i++) {
    final accent = i < countIn || (i - countIn) % 4 == 0;
    final freq = accent ? 1500.0 : 1000.0;
    final start = sampleRate * beatAt(i) ~/ 1000;
    for (var k = 0; k < clickLen && start + k < samples; k++) {
      final t = k / sampleRate;
      // 2 ms attack, then a fast exponential decay.
      final env = (t < 0.002 ? t / 0.002 : math.exp(-(t - 0.002) * 70)) * 0.8;
      pcm[start + k] = (math.sin(2 * math.pi * freq * t) * env * 32767).round();
    }
  }
  final data = pcm.buffer.asUint8List();
  final b = BytesBuilder();
  void str(String s) => b.add(s.codeUnits);
  void u32(int v) => b.add(Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little));
  void u16(int v) => b.add(Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little));
  str('RIFF');
  u32(36 + data.length);
  str('WAVE');
  str('fmt ');
  u32(16);
  u16(1); // PCM
  u16(1); // mono
  u32(sampleRate);
  u32(sampleRate * 2);
  u16(2);
  u16(16);
  str('data');
  u32(data.length);
  b.add(data);
  return b.toBytes();
}
