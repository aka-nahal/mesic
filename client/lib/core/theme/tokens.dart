// Design tokens: spacing, radii, elevation, motion, breakpoints and the brand palette.
// Use these instead of literals so every screen shares one rhythm.
import 'package:material_ui/material_ui.dart';

/// 4-pt spacing scale.
abstract final class Space {
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double x3 = 32;
  static const double x4 = 40;
  static const double x5 = 56;
  static const double x6 = 72;

  /// Horizontal page gutter: phone / desktop.
  static double gutter(BuildContext context) => Breakpoints.isDesktop(context) ? 32 : 16;
}

abstract final class Radii {
  static const double xs = 6;
  static const double sm = 10;
  static const double md = 14;
  static const double lg = 20;
  static const double xl = 28;
  static const double pill = 999;

  /// Artwork corners: list thumbnails, cards, hero art.
  static const double artSmall = 6;
  static const double artCard = 12;
  static const double artHero = 18;

  static BorderRadius circular(double r) => BorderRadius.all(Radius.circular(r));
}

/// Shadows tuned for dark-first surfaces (soft, wide, low alpha).
abstract final class Elevation {
  static List<BoxShadow> card(Color tint) => [
    BoxShadow(color: tint.withValues(alpha: 0.18), blurRadius: 24, offset: const Offset(0, 12), spreadRadius: -8),
  ];
  static List<BoxShadow> art(Color tint) => [
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.45),
      blurRadius: 40,
      offset: const Offset(0, 24),
      spreadRadius: -12,
    ),
    BoxShadow(color: tint.withValues(alpha: 0.25), blurRadius: 60, offset: const Offset(0, 30), spreadRadius: -20),
  ];
  static const List<BoxShadow> bar = [
    BoxShadow(color: Color(0x66000000), blurRadius: 30, offset: Offset(0, -6), spreadRadius: -10),
  ];
  static const List<BoxShadow> floating = [
    BoxShadow(color: Color(0x80000000), blurRadius: 32, offset: Offset(0, 16), spreadRadius: -8),
  ];
}

abstract final class Motion {
  static const Duration instant = Duration(milliseconds: 90);
  static const Duration fast = Duration(milliseconds: 160);
  static const Duration medium = Duration(milliseconds: 280);
  static const Duration slow = Duration(milliseconds: 450);

  /// Palette cross-fades and backdrop colour changes.
  static const Duration colour = Duration(milliseconds: 900);

  /// Decelerating, confident: most enter/expand motion.
  static const Curve emphasized = Cubic(0.2, 0.0, 0.0, 1.0);

  /// Soft ease-out (same curve as the web player's `--ease-out-soft`).
  static const Curve soft = Cubic(0.22, 1.0, 0.36, 1.0);
  static const Curve standard = Curves.easeInOutCubic;

  /// Press feedback scale for tappable cards/buttons.
  static const double pressScale = 0.96;
}

abstract final class Breakpoints {
  /// At and above this width the shell switches to sidebar + bottom player bar.
  static const double desktop = 900;

  /// Wide desktop: room for a right-hand panel.
  static const double wide = 1280;

  static bool isDesktop(BuildContext context) => MediaQuery.sizeOf(context).width >= desktop;
  static bool isWide(BuildContext context) => MediaQuery.sizeOf(context).width >= wide;
}

/// Brand colours (shared by both themes).
abstract final class Brand {
  static const Color pink = Color(0xFFD42A6C);
  static const Color pinkHot = Color(0xFFE0558A);
  static const Color pinkDeep = Color(0xFFB01E58);
  static const Color pinkSoft = Color(0xFFF28DB5);
  static const Color peach = Color(0xFFFFB199);
  static const Color violet = Color(0xFF7B5CFF);
  static const Color lime = Color(0xFFA6E33F);

  static const Color success = Color(0xFF2FBF6A);
  static const Color warning = Color(0xFFF0B400);
  static const Color danger = Color(0xFFF0475B);

  /// Signature gradient (onboarding, empty states, mix covers).
  static const LinearGradient signature = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFFF6A8E), pink, Color(0xFF6B2BD9)],
    stops: [0.0, 0.5, 1.0],
  );
}
