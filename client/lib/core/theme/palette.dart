// Album-art-driven colour: a small palette extracted from a cover (Material colour science:
// Celebi quantizer + Score, tones set in HCT so text on top always has contrast).
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/session.dart';
import '../models/models.dart';
import '../storage/cover_cache.dart';
import 'tokens.dart';

/// Colours derived from one artwork, ready for dark and light surfaces.
@immutable
class ArtworkPalette {
  const ArtworkPalette._({required this.seed, required this.secondary, required this.dominant, required this.fallback});

  /// The most "theme-worthy" colour (Score's first pick).
  final Hct seed;

  /// A second hue for two-tone gradients.
  final Hct secondary;

  /// The most common colour of the image, as is.
  final Color dominant;

  /// True when no cover/colour was available (brand-tinted defaults).
  final bool fallback;

  static final ArtworkPalette brand = ArtworkPalette._(
    seed: Hct.fromInt(Brand.pink.toARGB32()),
    secondary: Hct.fromInt(Brand.violet.toARGB32()),
    dominant: Brand.pink,
    fallback: true,
  );

  factory ArtworkPalette.fromColors(Map<int, int> colorToCount) {
    if (colorToCount.isEmpty) return brand;
    final dominantArgb = colorToCount.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
    final scored = Score.score(colorToCount, desired: 3, fallbackColorARGB: Brand.pink.toARGB32());
    final seed = Hct.fromInt(scored.first);
    final second = scored.length > 1 ? Hct.fromInt(scored[1]) : Hct.fromInt(dominantArgb);
    // Near-greyscale art: keep its mood, add only a hint of colour.
    final grey = Hct.fromInt(dominantArgb).chroma < 8 && seed.chroma < 12;
    return ArtworkPalette._(
      seed: grey ? Hct.from(seed.hue, 6, seed.tone) : seed,
      secondary: (second.hue - seed.hue).abs() < 12
          ? Hct.from((seed.hue + 40) % 360, second.chroma, second.tone)
          : second,
      dominant: Color(dominantArgb),
      fallback: false,
    );
  }

  Color _tone(Hct h, double chroma, double tone, {double? minChroma}) {
    var c = h.chroma.clamp(0.0, chroma);
    if (minChroma != null && h.chroma >= 8) c = c < minChroma ? minChroma : c;
    return Color(Hct.from(h.hue, c, tone).toInt());
  }

  /// Rich backdrop behind the player/album header.
  Color backdrop(Brightness b) => b == Brightness.dark ? _tone(seed, 48, 26) : _tone(seed, 36, 88);

  /// Second gradient stop (deeper, other hue).
  Color backdropDeep(Brightness b) => b == Brightness.dark ? _tone(secondary, 40, 12) : _tone(secondary, 30, 94);

  /// Soft glow blobs drifting over the backdrop.
  Color glow(Brightness b) => b == Brightness.dark ? _tone(seed, 70, 46, minChroma: 36) : _tone(seed, 60, 76);

  /// Buttons/progress drawn on the backdrop; readable against it.
  Color accent(Brightness b) =>
      b == Brightness.dark ? _tone(seed, 90, 78, minChroma: 40) : _tone(seed, 80, 38, minChroma: 40);

  Color onAccent(Brightness b) => b == Brightness.dark ? _tone(seed, 24, 10) : Colors.white;

  /// Colours for the visualizer on the always-dark full-screen stage (chroma capped at 70).
  VisualColors visualColors() => VisualColors(
    primary: _tone(seed, 70, 72, minChroma: 48),
    secondary: _tone(secondary, 70, 62, minChroma: 40),
    glow: _tone(seed, 70, 55, minChroma: 36).withValues(alpha: 0.6),
    spark: _tone(seed, 16, 90),
  );
}

/// The visualizer's palette: [primary] and [secondary] for the shapes, [glow] for soft halos
/// (translucent), [spark] for tiny highlights.
@immutable
class VisualColors {
  const VisualColors({required this.primary, required this.secondary, required this.glow, required this.spark});
  final Color primary;
  final Color secondary;
  final Color glow;
  final Color spark;

  static final VisualColors brand = ArtworkPalette.brand.visualColors();

  static VisualColors lerp(VisualColors a, VisualColors b, double t) => VisualColors(
    primary: Color.lerp(a.primary, b.primary, t)!,
    secondary: Color.lerp(a.secondary, b.secondary, t)!,
    glow: Color.lerp(a.glow, b.glow, t)!,
    spark: Color.lerp(a.spark, b.spark, t)!,
  );

  @override
  bool operator ==(Object other) =>
      other is VisualColors &&
      other.primary == primary &&
      other.secondary == secondary &&
      other.glow == glow &&
      other.spark == spark;

  @override
  int get hashCode => Object.hash(primary, secondary, glow, spark);
}

/// Extracts (and caches) palettes. Covers are immutable, so a palette never changes.
class PaletteExtractor {
  PaletteExtractor(this._coverUrl);
  final Uri Function(String coverId, int size) _coverUrl;
  static final _cache = <String, ArtworkPalette>{};
  static final _inflight = <String, Future<ArtworkPalette>>{};

  static ArtworkPalette? cached(String coverId) => _cache[coverId];

  Future<ArtworkPalette> extract(String coverId) {
    final hit = _cache[coverId];
    if (hit != null) return SynchronousFuture(hit);
    // The callback must not return the removed future: whenComplete would wait on itself.
    return _inflight[coverId] ??= _extract(coverId).whenComplete(() {
      _inflight.remove(coverId);
    });
  }

  Future<ArtworkPalette> _extract(String coverId) async {
    try {
      final bytes = await CoverImage.bytes(_coverUrl(coverId, 64), '${coverId}_64');
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 40, targetHeight: 40);
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      frame.image.dispose();
      if (data == null) return ArtworkPalette.brand;
      final pixels = <int>[];
      for (var i = 0; i + 3 < data.lengthInBytes; i += 4) {
        final a = data.getUint8(i + 3);
        if (a < 200) continue;
        pixels.add((0xFF << 24) | (data.getUint8(i) << 16) | (data.getUint8(i + 1) << 8) | data.getUint8(i + 2));
      }
      final result = await QuantizerCelebi().quantize(pixels, 24);
      final p = ArtworkPalette.fromColors(result.colorToCount);
      _cache[coverId] = p;
      if (_cache.length > 200) _cache.remove(_cache.keys.first);
      return p;
    } catch (e) {
      debugPrint('Palette for $coverId failed: $e');
      return ArtworkPalette.brand;
    }
  }
}

final paletteExtractorProvider = Provider<PaletteExtractor>((ref) {
  final api = ref.watch(apiProvider);
  return PaletteExtractor((id, size) {
    final local = localCoverPath(id);
    return local != null ? Uri.file(local) : api.coverUrl(id, size: size);
  });
});

/// Palette of a cover (brand palette for null). Cached across the app.
final artworkPaletteProvider = FutureProvider.family<ArtworkPalette, String?>((ref, coverId) async {
  if (coverId == null) return ArtworkPalette.brand;
  return ref.watch(paletteExtractorProvider).extract(coverId);
});
