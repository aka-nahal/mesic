// The desktop lyrics overlay: its look (with the defaults most people keep), where it sits,
// and the messages between the app and the overlay window. The overlay is a second Flutter
// engine in its own transparent window (lib/features/lyrics_overlay/overlay_app.dart); the
// runners pass messages between the two over the "mesic/lyrics_overlay" channel.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';

/// The Dart entrypoint argument that starts the overlay instead of the app.
const lyricsOverlayArg = '--lyrics-overlay';

enum OverlayAlign { left, center, right }

/// What colour the lyrics are.
enum OverlayTint {
  /// From the song's cover (the default).
  album,
  white,

  /// [OverlayStyle.customColor].
  custom,
}

/// What sits behind the text so it reads on any wallpaper or window.
enum OverlayBackdrop {
  /// Nothing at all.
  none,

  /// A soft dark halo around the letters (the default: invisible on dark backgrounds, keeps
  /// the text readable on light ones).
  shadow,

  /// A translucent dark card.
  card,
}

/// When a song has no synced lyrics.
enum OverlayFallback { nothing, title }

T _enum<T extends Enum>(List<T> values, Object? name, T fallback) =>
    values.firstWhere((v) => v.name == name, orElse: () => fallback);

double? _num(Object? v) => v is num ? v.toDouble() : null;

@immutable
class OverlayStyle {
  const OverlayStyle({
    this.fontSize,
    this.lines = 2,
    this.align = OverlayAlign.center,
    this.tint = OverlayTint.album,
    this.customColor = 0xFFFFFFFF,
    this.backdrop = OverlayBackdrop.shadow,
    this.opacity = 1,
    this.fill = true,
    this.glow = true,
    this.bold = true,
    this.fallback = OverlayFallback.nothing,
    this.hideWhenPaused = true,
  });

  /// Text size of the line being sung; null fits it to the overlay's height.
  final double? fontSize;

  /// 1: just the line being sung; 2: the next one under it, smaller.
  final int lines;
  final OverlayAlign align;
  final OverlayTint tint;
  final int customColor;
  final OverlayBackdrop backdrop;

  /// The whole overlay's opacity (0.2..1).
  final double opacity;

  /// The line fills as it is sung.
  final bool fill;

  /// A soft glow behind the sung words.
  final bool glow;
  final bool bold;
  final OverlayFallback fallback;

  /// Fades out a few seconds after the music pauses.
  final bool hideWhenPaused;

  static const minFont = 14.0;
  static const maxFont = 96.0;

  OverlayStyle copyWith({
    ValueGetter<double?>? fontSize,
    int? lines,
    OverlayAlign? align,
    OverlayTint? tint,
    int? customColor,
    OverlayBackdrop? backdrop,
    double? opacity,
    bool? fill,
    bool? glow,
    bool? bold,
    OverlayFallback? fallback,
    bool? hideWhenPaused,
  }) => OverlayStyle(
    fontSize: fontSize != null ? fontSize() : this.fontSize,
    lines: lines ?? this.lines,
    align: align ?? this.align,
    tint: tint ?? this.tint,
    customColor: customColor ?? this.customColor,
    backdrop: backdrop ?? this.backdrop,
    opacity: opacity ?? this.opacity,
    fill: fill ?? this.fill,
    glow: glow ?? this.glow,
    bold: bold ?? this.bold,
    fallback: fallback ?? this.fallback,
    hideWhenPaused: hideWhenPaused ?? this.hideWhenPaused,
  );

  Map<String, Object?> toJson() => {
    'font_size': fontSize,
    'lines': lines,
    'align': align.name,
    'tint': tint.name,
    'custom_color': customColor,
    'backdrop': backdrop.name,
    'opacity': opacity,
    'fill': fill,
    'glow': glow,
    'bold': bold,
    'fallback': fallback.name,
    'hide_when_paused': hideWhenPaused,
  };

  factory OverlayStyle.fromJson(Map<Object?, Object?>? j) {
    if (j == null) return const OverlayStyle();
    bool flag(String k, bool d) => j[k] is bool ? j[k] as bool : d;
    final size = _num(j['font_size']);
    final lines = j['lines'] is int ? j['lines'] as int : 2;
    return OverlayStyle(
      fontSize: size?.clamp(minFont, maxFont),
      lines: lines.clamp(1, 2),
      align: _enum(OverlayAlign.values, j['align'], OverlayAlign.center),
      tint: _enum(OverlayTint.values, j['tint'], OverlayTint.album),
      customColor: j['custom_color'] is int ? j['custom_color'] as int : 0xFFFFFFFF,
      backdrop: _enum(OverlayBackdrop.values, j['backdrop'], OverlayBackdrop.shadow),
      opacity: (_num(j['opacity']) ?? 1).clamp(0.2, 1.0),
      fill: flag('fill', true),
      glow: flag('glow', true),
      bold: flag('bold', true),
      fallback: _enum(OverlayFallback.values, j['fallback'], OverlayFallback.nothing),
      hideWhenPaused: flag('hide_when_paused', true),
    );
  }

  @override
  bool operator ==(Object other) => other is OverlayStyle && mapEquals(other.toJson(), toJson());

  @override
  int get hashCode => Object.hashAll(toJson().values);
}

/// A place on the desktop in logical pixels, top-left origin (the runners convert).
@immutable
class OverlayBounds {
  const OverlayBounds(this.x, this.y, this.width, this.height);
  final double x;
  final double y;
  final double width;
  final double height;

  static const minWidth = 220.0;
  static const minHeight = 56.0;

  /// The default place on a screen whose usable area is [work]: a wide strip centred near
  /// the bottom, above the taskbar or dock, sized for two lines of comfortable text.
  factory OverlayBounds.defaultFor(OverlayBounds work) {
    final w = (work.width * 0.55).clamp(minWidth, 1100.0);
    const h = 124.0;
    return OverlayBounds(
      work.x + (work.width - w) / 2,
      work.y + work.height - h - (work.height * 0.06).clamp(24.0, 72.0),
      w,
      h,
    );
  }

  List<double> toList() => [x, y, width, height];

  Map<String, double> toMap() => {'x': x, 'y': y, 'w': width, 'h': height};

  static OverlayBounds? fromAny(Object? v) {
    if (v is List && v.length == 4 && v.every((e) => e is num)) {
      final n = [for (final e in v) (e as num).toDouble()];
      return OverlayBounds(n[0], n[1], n[2], n[3]);
    }
    if (v is Map) {
      final x = _num(v['x']), y = _num(v['y']), w = _num(v['w']), h = _num(v['h']);
      if (x != null && y != null && w != null && h != null) return OverlayBounds(x, y, w, h);
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is OverlayBounds && other.x == x && other.y == y && other.width == width && other.height == height;

  @override
  int get hashCode => Object.hash(x, y, width, height);

  @override
  String toString() => 'OverlayBounds($x, $y, ${width}x$height)';
}

/// The overlay setting on this computer.
@immutable
class LyricsOverlayPrefs {
  const LyricsOverlayPrefs({
    this.enabled = false,
    this.snapped = false,
    this.bounds,
    this.style = const OverlayStyle(),
  });

  /// The overlay window is up (placing it, or snapped).
  final bool enabled;

  /// Placed: the frame is gone and clicks go through to whatever is underneath.
  final bool snapped;

  /// Where it sits; null until first placed (the default place is used).
  final OverlayBounds? bounds;
  final OverlayStyle style;

  LyricsOverlayPrefs copyWith({
    bool? enabled,
    bool? snapped,
    ValueGetter<OverlayBounds?>? bounds,
    OverlayStyle? style,
  }) => LyricsOverlayPrefs(
    enabled: enabled ?? this.enabled,
    snapped: snapped ?? this.snapped,
    bounds: bounds != null ? bounds() : this.bounds,
    style: style ?? this.style,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'snapped': snapped,
    'bounds': bounds?.toList(),
    'style': style.toJson(),
  };

  factory LyricsOverlayPrefs.fromJson(Map<String, dynamic>? j) => LyricsOverlayPrefs(
    enabled: j?['enabled'] == true,
    snapped: j?['snapped'] == true,
    bounds: OverlayBounds.fromAny(j?['bounds']),
    style: OverlayStyle.fromJson(j?['style'] is Map ? j!['style'] as Map : null),
  );

  @override
  bool operator ==(Object other) =>
      other is LyricsOverlayPrefs &&
      other.enabled == enabled &&
      other.snapped == snapped &&
      other.bounds == bounds &&
      other.style == style;

  @override
  int get hashCode => Object.hash(enabled, snapped, bounds, style);
}

// ---------------------------------------------------------------------------------------------
// Messages. Plain maps and lists (the standard method codec carries them between engines).

/// Lines as they travel to the overlay: `[time ms or null, text, [[word ms, word], ...]]`.
List<Object?> encodeLyricLines(List<LyricLine> lines) => [
  for (final l in lines)
    [
      l.timeMs,
      l.text,
      [
        for (final w in l.words) [w.timeMs, w.text],
      ],
    ],
];

List<LyricLine> decodeLyricLines(Object? v) {
  if (v is! List) return const [];
  final out = <LyricLine>[];
  for (final e in v) {
    if (e is! List || e.length < 2 || e[1] is! String) continue;
    final words = <LyricWord>[];
    if (e.length > 2 && e[2] is List) {
      for (final w in e[2] as List) {
        if (w is List && w.length == 2 && w[0] is int && w[1] is String) {
          words.add(LyricWord(timeMs: w[0] as int, text: w[1] as String));
        }
      }
    }
    out.add(LyricLine(timeMs: e[0] is int ? e[0] as int : null, text: e[1] as String, words: words));
  }
  return out;
}

/// The "mesic/lyrics_overlay" channel, from either engine. Every call is safe where the
/// runner has no overlay (tests, the web, Android): it does nothing.
abstract final class OverlayChannel {
  static const channel = MethodChannel('mesic/lyrics_overlay');

  /// Every call made, in order (tests).
  @visibleForTesting
  static final List<String> debugCalls = [];

  static Future<T?> call<T>(String method, [Object? args]) async {
    debugCalls.add(args is bool ? '$method($args)' : method);
    try {
      return await channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('Lyrics overlay $method: ${e.message}');
      return null;
    }
  }
}
