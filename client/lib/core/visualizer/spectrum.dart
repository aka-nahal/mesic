// A song's spectrum timeline as the server analyses it ("MSPC" v1, little-endian):
//
//   0  "MSPC" · 4 version (1) · 5 bands (32) · 6 extra (2: level, onset) · 7 reserved
//   8  rate u32 · 12 hop u32 (samples per frame, rate/25) · 16 frames u32 · 20 ref_db f32
//   24 frames × (bands + extra) bytes
//
// The visualizer indexes it by the player's position, so every device (and every member of a
// group session) shows the same moment of the same song.
import 'dart:typed_data';

class SpectrumData {
  SpectrumData._(this.bytes, {required this.rate, required this.hop, required this.frameCount, required this.refDb})
    : _frames = Uint8List.sublistView(bytes, headerBytes);

  static const headerBytes = 24;
  static const version = 1;
  static const bandCount = 32;
  static const extraCount = 2;
  static const frameBytes = bandCount + extraCount;

  /// The body as received (kept for the disk cache).
  final Uint8List bytes;
  final int rate;
  final int hop;
  final int frameCount;
  final double refDb;
  final Uint8List _frames;

  int get bands => bandCount;

  /// Frames per second (25 for the server's hop).
  double get fps => rate / hop;

  Duration get duration => Duration(microseconds: (frameCount * 1e6 / fps).round());

  /// Validates and wraps [bytes]; throws [FormatException] for anything else.
  factory SpectrumData.parse(Uint8List bytes) {
    if (bytes.length < headerBytes) throw const FormatException('Spectrum: too short');
    if (bytes[0] != 0x4D || bytes[1] != 0x53 || bytes[2] != 0x50 || bytes[3] != 0x43) {
      throw const FormatException('Spectrum: bad magic');
    }
    if (bytes[4] != version) throw FormatException('Spectrum: version ${bytes[4]}');
    if (bytes[5] != bandCount || bytes[6] != extraCount) throw const FormatException('Spectrum: unexpected layout');
    final h = ByteData.sublistView(bytes, 0, headerBytes);
    final rate = h.getUint32(8, Endian.little);
    final hop = h.getUint32(12, Endian.little);
    final frames = h.getUint32(16, Endian.little);
    final refDb = h.getFloat32(20, Endian.little);
    if (rate == 0 || hop == 0) throw const FormatException('Spectrum: bad rate');
    if (bytes.length < headerBytes + frames * frameBytes) throw const FormatException('Spectrum: truncated');
    return SpectrumData._(bytes, rate: rate, hop: hop, frameCount: frames, refDb: refDb.isFinite ? refDb : 0);
  }

  /// Like [sample], but the bands follow a monotone cubic through the neighbouring frames, so
  /// at 60-120 fps they glide instead of turning a corner every 40 ms (the server's 25 fps).
  /// The extras (level, onset) stay linear: onsets must stay sharp.
  void sampleSmooth(double seconds, Float32List bandsOut, Float32List extraOut) {
    if (frameCount < 3) return sample(seconds, bandsOut, extraOut);
    var f = seconds.isFinite ? seconds * fps : 0.0;
    if (f < 0) f = 0;
    final last = frameCount - 1;
    if (f > last) f = last.toDouble();
    final i1 = f.floor();
    final i0 = i1 > 0 ? i1 - 1 : 0;
    final i2 = i1 < last ? i1 + 1 : last;
    final i3 = i2 < last ? i2 + 1 : last;
    final t = f - i1;
    final t2 = t * t;
    final t3 = t2 * t;
    final a = i0 * frameBytes, b = i1 * frameBytes, c = i2 * frameBytes, d = i3 * frameBytes;
    const k = 1 / 255;
    final nb = bandsOut.length < bandCount ? bandsOut.length : bandCount;
    for (var i = 0; i < nb; i++) {
      final p0 = _frames[a + i].toDouble();
      final p1 = _frames[b + i].toDouble();
      final p2 = _frames[c + i].toDouble();
      final p3 = _frames[d + i].toDouble();
      var v =
          0.5 * (2 * p1 + (-p0 + p2) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 + (-p0 + 3 * p1 - 3 * p2 + p3) * t3);
      // No overshoot past the two frames it lies between.
      final lo = p1 < p2 ? p1 : p2;
      final hi = p1 < p2 ? p2 : p1;
      if (v < lo) v = lo;
      if (v > hi) v = hi;
      bandsOut[i] = v * k;
    }
    final ne = extraOut.length < extraCount ? extraOut.length : extraCount;
    for (var i = 0; i < ne; i++) {
      final x = _frames[b + bandCount + i];
      extraOut[i] = (x + (_frames[c + bandCount + i] - x) * t) * k;
    }
  }

  /// Fills [bandsOut] (32) and [extraOut] (level, onset) with values in 0..1 at [seconds],
  /// interpolating between frames and holding the first/last frame outside the song.
  void sample(double seconds, Float32List bandsOut, Float32List extraOut) {
    if (frameCount == 0) {
      bandsOut.fillRange(0, bandsOut.length, 0);
      extraOut.fillRange(0, extraOut.length, 0);
      return;
    }
    var f = seconds.isFinite ? seconds * fps : 0.0;
    if (f < 0) f = 0;
    final last = frameCount - 1;
    if (f > last) f = last.toDouble();
    final i0 = f.floor();
    final i1 = i0 < last ? i0 + 1 : last;
    final t = f - i0;
    final a = i0 * frameBytes;
    final b = i1 * frameBytes;
    const k = 1 / 255;
    final nb = bandsOut.length < bandCount ? bandsOut.length : bandCount;
    for (var i = 0; i < nb; i++) {
      final x = _frames[a + i];
      bandsOut[i] = (x + (_frames[b + i] - x) * t) * k;
    }
    final ne = extraOut.length < extraCount ? extraOut.length : extraCount;
    for (var i = 0; i < ne; i++) {
      final x = _frames[a + bandCount + i];
      extraOut[i] = (x + (_frames[b + bandCount + i] - x) * t) * k;
    }
  }
}
