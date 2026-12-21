// What LEDs show, by the shape of what holds them:
// - strips, fans and other rows of LEDs: the spectrum, bass in the middle and highs out to both
//   ends, in the song's colours;
// - grids (keyboards with a layout): bars, lows on the left, rising from the bottom row;
// - single lights (a logo, a mouse wheel): the song's colour breathing with its loudness, with
//   a small kick on the beat.
// Every LED keeps a faint glow of the song's colour so nothing goes fully dark mid-song.
//
// Photosensitivity: a strip can light a whole room, so how bright the lights are overall follows
// the engine's glow (slow, slope-limited, like every large area on screen); the bands only move
// the pattern within that. Calm mode slows everything down through the engine.
// Pure functions over plain buffers, so they are tested without devices.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import '../theme/palette.dart';
import '../visualizer/signal.dart';
import 'light_signal.dart';

enum LightZoneKind { single, linear, matrix }

/// LEDs of one zone, in the device's order starting at [start].
class LightZone {
  const LightZone({
    required this.kind,
    required this.start,
    required this.count,
    this.width = 0,
    this.height = 0,
    this.map,
  });

  final LightZoneKind kind;
  final int start;
  final int count;

  /// Grids: the layout, [height] rows of [width]; [map] holds the zone's LED index for each
  /// cell (row by row from the top), or a negative number where there's no key.
  final int width;
  final int height;
  final Int32List? map;

  /// A grid without a usable layout is drawn as a row.
  LightZoneKind get drawn =>
      kind == LightZoneKind.matrix && (map == null || width <= 0 || height <= 0 || map!.length < width * height)
      ? LightZoneKind.linear
      : kind;
}

/// Lowest share of brightness any LED keeps while the music plays.
const _floor = 0.06;

int _ch(double v) => (v.clamp(0.0, 1.0) * 255).round();

/// Writes [color] at [brightness] into [rgb] at LED [i] (3 bytes per LED).
void _put(Uint8List rgb, int i, Color color, double brightness) {
  final o = i * 3;
  if (o < 0 || o + 2 >= rgb.length) return;
  final b = brightness.clamp(0.0, 1.0);
  rgb[o] = _ch(color.r * b);
  rgb[o + 1] = _ch(color.g * b);
  rgb[o + 2] = _ch(color.b * b);
}

/// The band (0..1) at [x] (0..1) of the spectrum, between bands.
double _band(VisualizerEngine e, double x) => catmullRom(e.bands, x.clamp(0.0, 1.0) * (kVisualizerBands - 1));

/// The song's colours from lows ([t] 0) to highs ([t] 1).
Color _ramp(VisualColors c, double t) =>
    t < 0.5 ? Color.lerp(c.primary, c.secondary, t * 2)! : Color.lerp(c.secondary, c.spark, (t - 0.5) * 2)!;

/// Overall brightness of strips and grids: follows the slow glow, never fully dark.
double _overall(VisualizerEngine e) => 0.35 + 0.65 * e.glow.clamp(0.0, 1.0);

/// Shapes a band value so quiet parts stay low and peaks stand out.
double _shape(double v) => math.pow(v.clamp(0.0, 1.0), 1.4).toDouble();

/// Draws [f] into [rgb] (3 bytes per LED) for each of [zones].
void renderLights(LightFrame f, List<LightZone> zones, Uint8List rgb) {
  for (final z in zones) {
    switch (z.drawn) {
      case LightZoneKind.single:
        _single(f, z, rgb);
      case LightZoneKind.linear:
        _linear(f, z, rgb);
      case LightZoneKind.matrix:
        _matrix(f, z, rgb);
    }
  }
}

void _single(LightFrame f, LightZone z, Uint8List rgb) {
  final e = f.engine;
  final c = Color.lerp(f.colors.primary, f.colors.spark, e.beat * 0.5)!;
  final b = _floor + (1 - _floor) * (0.25 + 0.55 * e.glow + 0.2 * e.beat);
  for (var i = 0; i < z.count; i++) {
    _put(rgb, z.start + i, c, b);
  }
}

void _linear(LightFrame f, LightZone z, Uint8List rgb) {
  final e = f.engine;
  final n = z.count;
  final m = _overall(e);
  for (var i = 0; i < n; i++) {
    // Mirrored: the middle is the bass, both ends the highs.
    final x = n == 1 ? 0.0 : (2 * i / (n - 1) - 1).abs();
    final v = _shape(_band(e, x));
    _put(rgb, z.start + i, _ramp(f.colors, x), _floor + (m - _floor) * v);
  }
}

void _matrix(LightFrame f, LightZone z, Uint8List rgb) {
  final e = f.engine;
  final w = z.width;
  final h = z.height;
  final map = z.map!;
  final m = _overall(e);
  for (var col = 0; col < w; col++) {
    final x = w == 1 ? 0.0 : col / (w - 1);
    // How many rows this column lights, from the bottom (fractional: the top one partly).
    final lit = _shape(_band(e, x)) * h;
    for (var row = 0; row < h; row++) {
      final led = map[row * w + col];
      if (led < 0 || led >= z.count) continue;
      final fromBottom = h - 1 - row;
      final on = (lit - fromBottom).clamp(0.0, 1.0);
      final color = _ramp(f.colors, h == 1 ? 0 : fromBottom / (h - 1));
      _put(rgb, z.start + led, color, _floor + (m - _floor) * on);
    }
  }
}
