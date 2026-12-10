// Mesic themes: dark-first (optionally true black) and light, Figtree throughout.
// Read colours with `context.colors` and text styles with `context.text`.
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart';
import 'package:material_color_utilities/material_color_utilities.dart' show Hct;
import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

const String kFontFamily = 'Figtree';

/// Semantic colours. Everything in the UI should come from here (or a dynamic palette).
@immutable
class MesicColors extends ThemeExtension<MesicColors> {
  const MesicColors({
    required this.brightness,
    required this.background,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceHigh,
    required this.overlay,
    required this.outline,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.accent,
    required this.accentStrong,
    required this.onAccent,
    required this.accentSoft,
    required this.success,
    required this.warning,
    required this.danger,
    required this.shimmerBase,
    required this.shimmerHighlight,
  });

  final Brightness brightness;

  /// Page background.
  final Color background;

  /// Cards, tiles at rest.
  final Color surface;

  /// Sheets, menus, player bar.
  final Color surfaceRaised;

  /// Hover/pressed fills, input fields.
  final Color surfaceHigh;

  /// Scrims behind sheets and dialogs.
  final Color overlay;

  /// Hairlines and dividers.
  final Color outline;

  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;

  /// Brand pink; [accentStrong] for pressed/emphasis, [accentSoft] for tinted fills.
  final Color accent;
  final Color accentStrong;
  final Color onAccent;
  final Color accentSoft;

  final Color success;
  final Color warning;
  final Color danger;
  final Color shimmerBase;
  final Color shimmerHighlight;

  bool get isDark => brightness == Brightness.dark;

  static MesicColors dark({bool trueBlack = false}) => MesicColors(
    brightness: Brightness.dark,
    background: trueBlack ? const Color(0xFF000000) : const Color(0xFF09090B),
    surface: trueBlack ? const Color(0xFF0E0E10) : const Color(0xFF131316),
    surfaceRaised: trueBlack ? const Color(0xFF151518) : const Color(0xFF1A1A1E),
    surfaceHigh: const Color(0xFF26262B),
    overlay: const Color(0xB3000000),
    outline: const Color(0x1AFFFFFF),
    textPrimary: const Color(0xFFF7F6F8),
    textSecondary: const Color(0xFFA9A6AE),
    textTertiary: const Color(0xFF6E6B74),
    accent: Brand.pink,
    accentStrong: Brand.pinkHot,
    onAccent: Colors.white,
    accentSoft: const Color(0x33D42A6C),
    success: Brand.success,
    warning: Brand.warning,
    danger: Brand.danger,
    shimmerBase: const Color(0xFF17171A),
    shimmerHighlight: const Color(0xFF26262B),
  );

  static const MesicColors light = MesicColors(
    brightness: Brightness.light,
    background: Color(0xFFFBFAFB),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFFFFFFF),
    surfaceHigh: Color(0xFFF1EEF1),
    overlay: Color(0x66140A10),
    outline: Color(0x14140A10),
    textPrimary: Color(0xFF1A1016),
    textSecondary: Color(0xFF6A5D65),
    textTertiary: Color(0xFFA0949B),
    accent: Brand.pink,
    accentStrong: Brand.pinkDeep,
    onAccent: Colors.white,
    accentSoft: Color(0x1FD42A6C),
    success: Color(0xFF1F7A44),
    warning: Color(0xFF8A6400),
    danger: Color(0xFFB3261E),
    shimmerBase: Color(0xFFEFEBEE),
    shimmerHighlight: Color(0xFFFAF8FA),
  );

  @override
  MesicColors copyWith({Color? accent, Color? accentStrong, Color? accentSoft}) => MesicColors(
    brightness: brightness,
    background: background,
    surface: surface,
    surfaceRaised: surfaceRaised,
    surfaceHigh: surfaceHigh,
    overlay: overlay,
    outline: outline,
    textPrimary: textPrimary,
    textSecondary: textSecondary,
    textTertiary: textTertiary,
    accent: accent ?? this.accent,
    accentStrong: accentStrong ?? this.accentStrong,
    onAccent: onAccent,
    accentSoft: accentSoft ?? this.accentSoft,
    success: success,
    warning: warning,
    danger: danger,
    shimmerBase: shimmerBase,
    shimmerHighlight: shimmerHighlight,
  );

  @override
  MesicColors lerp(ThemeExtension<MesicColors>? other, double t) {
    if (other is! MesicColors) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return MesicColors(
      brightness: t < 0.5 ? brightness : other.brightness,
      background: l(background, other.background),
      surface: l(surface, other.surface),
      surfaceRaised: l(surfaceRaised, other.surfaceRaised),
      surfaceHigh: l(surfaceHigh, other.surfaceHigh),
      overlay: l(overlay, other.overlay),
      outline: l(outline, other.outline),
      textPrimary: l(textPrimary, other.textPrimary),
      textSecondary: l(textSecondary, other.textSecondary),
      textTertiary: l(textTertiary, other.textTertiary),
      accent: l(accent, other.accent),
      accentStrong: l(accentStrong, other.accentStrong),
      onAccent: l(onAccent, other.onAccent),
      accentSoft: l(accentSoft, other.accentSoft),
      success: l(success, other.success),
      warning: l(warning, other.warning),
      danger: l(danger, other.danger),
      shimmerBase: l(shimmerBase, other.shimmerBase),
      shimmerHighlight: l(shimmerHighlight, other.shimmerHighlight),
    );
  }
}

/// Type scale: big, confident headings; tight tracking on large sizes.
@immutable
class MesicText extends ThemeExtension<MesicText> {
  const MesicText({
    required this.display,
    required this.headlineLarge,
    required this.headline,
    required this.titleLarge,
    required this.title,
    required this.body,
    required this.bodyStrong,
    required this.bodySmall,
    required this.label,
    required this.caption,
    required this.overline,
    required this.numeric,
  });

  /// 56 / Black: album and artist hero titles on desktop.
  final TextStyle display;

  /// 40 / ExtraBold: hero titles on phone, page titles on desktop.
  final TextStyle headlineLarge;

  /// 28 / ExtraBold: page titles ("Good evening", "Library").
  final TextStyle headline;

  /// 22 / Bold: section headers.
  final TextStyle titleLarge;

  /// 16 / Bold: card titles, track titles in the player.
  final TextStyle title;

  /// 15 / Medium.
  final TextStyle body;

  /// 15 / SemiBold: list item titles.
  final TextStyle bodyStrong;

  /// 13 / Medium: secondary lines.
  final TextStyle bodySmall;

  /// 13 / SemiBold: buttons, chips.
  final TextStyle label;

  /// 12 / Medium: meta lines, timestamps.
  final TextStyle caption;

  /// 11 / Bold uppercase, wide tracking: "ALBUM", "PLAYING FROM".
  final TextStyle overline;

  /// Tabular figures for times and counters.
  final TextStyle numeric;

  static MesicText of(MesicColors c) {
    TextStyle s(double size, FontWeight w, {double ls = 0, double h = 1.25, Color? color}) => TextStyle(
      fontFamily: kFontFamily,
      fontSize: size,
      fontWeight: w,
      letterSpacing: ls,
      height: h,
      color: color ?? c.textPrimary,
      leadingDistribution: TextLeadingDistribution.even,
    );
    return MesicText(
      display: s(56, FontWeight.w900, ls: -2.0, h: 1.0),
      headlineLarge: s(40, FontWeight.w800, ls: -1.2, h: 1.05),
      headline: s(28, FontWeight.w800, ls: -0.7, h: 1.15),
      titleLarge: s(22, FontWeight.w700, ls: -0.4, h: 1.2),
      title: s(16, FontWeight.w700, ls: -0.1),
      body: s(15, FontWeight.w500, h: 1.4),
      bodyStrong: s(15, FontWeight.w600, ls: -0.1),
      bodySmall: s(13, FontWeight.w500, color: c.textSecondary, h: 1.3),
      label: s(13, FontWeight.w600, ls: 0.1),
      caption: s(12, FontWeight.w500, color: c.textSecondary),
      overline: s(11, FontWeight.w700, ls: 1.4, color: c.textSecondary),
      numeric: s(
        12,
        FontWeight.w600,
        color: c.textSecondary,
      ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
    );
  }

  @override
  MesicText copyWith() => this;

  @override
  MesicText lerp(ThemeExtension<MesicText>? other, double t) {
    if (other is! MesicText) return this;
    TextStyle l(TextStyle a, TextStyle b) => TextStyle.lerp(a, b, t)!;
    return MesicText(
      display: l(display, other.display),
      headlineLarge: l(headlineLarge, other.headlineLarge),
      headline: l(headline, other.headline),
      titleLarge: l(titleLarge, other.titleLarge),
      title: l(title, other.title),
      body: l(body, other.body),
      bodyStrong: l(bodyStrong, other.bodyStrong),
      bodySmall: l(bodySmall, other.bodySmall),
      label: l(label, other.label),
      caption: l(caption, other.caption),
      overline: l(overline, other.overline),
      numeric: l(numeric, other.numeric),
    );
  }
}

extension MesicThemeContext on BuildContext {
  MesicColors get colors => Theme.of(this).extension<MesicColors>()!;
  MesicText get text => Theme.of(this).extension<MesicText>()!;
}

abstract final class MesicTheme {
  /// [accent]: optional system accent (Settings > Appearance > Dynamic colour) replacing brand pink.
  static ThemeData dark({bool trueBlack = false, Color? accent}) =>
      _build(_seeded(MesicColors.dark(trueBlack: trueBlack), accent));
  static ThemeData light({Color? accent}) => _build(_seeded(MesicColors.light, accent));

  /// Re-tones [seed] to sit where brand pink does (vivid mid tone), so white text stays legible.
  static MesicColors _seeded(MesicColors c, Color? seed) {
    if (seed == null) return c;
    final hct = Hct.fromInt(seed.toARGB32());
    final chroma = hct.chroma < 36 ? 36.0 : hct.chroma;
    final accent = Color(Hct.from(hct.hue, chroma, 48).toInt());
    final strong = Color(Hct.from(hct.hue, chroma, c.isDark ? 62 : 38).toInt());
    return c.copyWith(
      accent: accent,
      accentStrong: strong,
      accentSoft: accent.withValues(alpha: c.isDark ? 0.2 : 0.12),
    );
  }

  static ThemeData _build(MesicColors c) {
    final t = MesicText.of(c);
    final scheme = ColorScheme(
      brightness: c.brightness,
      primary: c.accent,
      onPrimary: c.onAccent,
      secondary: c.accentStrong,
      onSecondary: c.onAccent,
      error: c.danger,
      onError: Colors.white,
      surface: c.background,
      onSurface: c.textPrimary,
      onSurfaceVariant: c.textSecondary,
      surfaceContainerLowest: c.background,
      surfaceContainerLow: c.surface,
      surfaceContainer: c.surface,
      surfaceContainerHigh: c.surfaceRaised,
      surfaceContainerHighest: c.surfaceHigh,
      outline: c.outline,
      outlineVariant: c.outline,
      shadow: Colors.black,
      scrim: c.overlay,
      inverseSurface: c.textPrimary,
      onInverseSurface: c.background,
      primaryContainer: c.accentSoft,
      onPrimaryContainer: c.textPrimary,
    );
    final textTheme = TextTheme(
      displayLarge: t.display,
      displayMedium: t.headlineLarge,
      displaySmall: t.headline,
      headlineLarge: t.headlineLarge,
      headlineMedium: t.headline,
      headlineSmall: t.titleLarge,
      titleLarge: t.titleLarge,
      titleMedium: t.title,
      titleSmall: t.bodyStrong,
      bodyLarge: t.body,
      bodyMedium: t.body,
      bodySmall: t.bodySmall,
      labelLarge: t.label,
      labelMedium: t.caption,
      labelSmall: t.overline,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: c.brightness,
      colorScheme: scheme,
      fontFamily: kFontFamily,
      textTheme: textTheme,
      scaffoldBackgroundColor: c.background,
      canvasColor: c.background,
      splashFactory: InkSparkle.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: c.textPrimary.withValues(alpha: 0.05),
      focusColor: c.accent.withValues(alpha: 0.18),
      dividerTheme: DividerThemeData(color: c.outline, thickness: 1, space: 1),
      iconTheme: IconThemeData(color: c.textPrimary, size: 24),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: t.title,
        foregroundColor: c.textPrimary,
        systemOverlayStyle: c.isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surfaceRaised,
        surfaceTintColor: Colors.transparent,
        modalBarrierColor: c.overlay,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl))),
        showDragHandle: false,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surfaceRaised,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: Radii.circular(Radii.xl)),
        titleTextStyle: t.titleLarge,
        contentTextStyle: t.body.copyWith(color: c.textSecondary),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: c.surfaceRaised,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: Radii.circular(Radii.md),
          side: BorderSide(color: c.outline),
        ),
        textStyle: t.body,
        elevation: 12,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: c.surfaceHigh, borderRadius: Radii.circular(Radii.xs)),
        textStyle: t.caption.copyWith(color: c.textPrimary),
        waitDuration: const Duration(milliseconds: 500),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 4,
        activeTrackColor: c.textPrimary,
        inactiveTrackColor: c.textPrimary.withValues(alpha: 0.18),
        thumbColor: c.textPrimary,
        overlayColor: c.textPrimary.withValues(alpha: 0.12),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surfaceHigh,
        hintStyle: t.body.copyWith(color: c.textTertiary),
        labelStyle: t.body.copyWith(color: c.textSecondary),
        contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        border: OutlineInputBorder(borderRadius: Radii.circular(Radii.md), borderSide: BorderSide.none),
        enabledBorder: OutlineInputBorder(borderRadius: Radii.circular(Radii.md), borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(
          borderRadius: Radii.circular(Radii.md),
          borderSide: BorderSide(color: c.accent, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: Radii.circular(Radii.md),
          borderSide: BorderSide(color: c.danger, width: 1.2),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: Radii.circular(Radii.md),
          borderSide: BorderSide(color: c.danger, width: 1.6),
        ),
        errorStyle: t.caption.copyWith(color: c.danger),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: c.accent,
        selectionColor: c.accent.withValues(alpha: 0.35),
        selectionHandleColor: c.accent,
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStatePropertyAll(c.textPrimary.withValues(alpha: 0.22)),
        radius: const Radius.circular(Radii.pill),
        thickness: const WidgetStatePropertyAll(6),
        crossAxisMargin: 3,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: c.accent, linearTrackColor: c.surfaceHigh),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
        },
      ),
      extensions: [c, t],
    );
  }
}

/// Linear interpolation helper for scroll-driven effects.
double lerpClamp(double a, double b, double t) => lerpDouble(a, b, t.clamp(0.0, 1.0))!;
