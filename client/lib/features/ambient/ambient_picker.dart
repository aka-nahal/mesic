// Choosing the ambient display's design: phone-shaped tiles with a sketch of each (Settings >
// Appearance), and the small switcher a tap shows on the ambient display itself.
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'ambient_prefs.dart';

/// Every design as a tile; tapping one keeps it.
class AmbientDesignPicker extends ConsumerWidget {
  const AmbientDesignPicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(ambientPrefsProvider);
    final cover = ref.watch(currentTrackProvider.select((t) => t?.coverId));
    final palette = ref.watch(artworkPaletteProvider(cover)).value ?? ArtworkPalette.brand;
    return Wrap(
      spacing: Space.sm,
      runSpacing: Space.md,
      children: [
        for (final d in AmbientDesign.values)
          AmbientDesignTile(
            design: d,
            selected: d == p.design,
            accent: palette.glow(Brightness.dark),
            onTap: () => ref.read(ambientPrefsProvider.notifier).set(p.copyWith(design: d)),
          ),
      ],
    );
  }
}

/// One design: a small black phone with a sketch of it, and its name.
class AmbientDesignTile extends StatelessWidget {
  const AmbientDesignTile({super.key, required this.design, required this.selected, required this.accent, this.onTap});
  final AmbientDesign design;
  final bool selected;
  final Color accent;
  final VoidCallback? onTap;

  static const width = 76.0;
  static const height = 132.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Semantics(
      button: true,
      selected: selected,
      label: '${design.label} design: ${design.description}',
      child: ExcludeSemantics(
        child: Pressable(
          onTap: onTap,
          borderRadius: Radii.circular(Radii.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: Motion.fast,
                width: width,
                height: height,
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  borderRadius: Radii.circular(Radii.md),
                  border: Border.all(color: selected ? c.accent : c.outline, width: selected ? 2 : 1),
                  boxShadow: selected ? [BoxShadow(color: c.accent.withValues(alpha: 0.35), blurRadius: 14)] : null,
                ),
                child: ClipRRect(
                  borderRadius: Radii.circular(Radii.md - 2),
                  child: ColoredBox(
                    color: Colors.black,
                    child: CustomPaint(painter: AmbientSketchPainter(design, accent)),
                  ),
                ),
              ),
              const SizedBox(height: Space.xs),
              Text(
                design.label,
                style: t.label.copyWith(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? c.textPrimary : c.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A sketch of a design in a few strokes: white bars for text, [accent] for the cover.
class AmbientSketchPainter extends CustomPainter {
  AmbientSketchPainter(this.design, this.accent);
  final AmbientDesign design;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    Paint fill(double a) => Paint()..color = Colors.white.withValues(alpha: a);
    void bar(double x, double y, double width, double height, double a) => canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(x, y, width, height), Radius.circular(height / 2)),
      fill(a),
    );
    void centred(double y, double width, double height, double a) => bar((w - width) / 2, y, width, height, a);
    void cover(Rect r, {double radius = 4}) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(r.inflate(r.width * 0.12), Radius.circular(radius * 3)),
        Paint()
          ..color = accent.withValues(alpha: 0.35)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, r.width * 0.18),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, Radius.circular(radius)),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [accent, Color.lerp(accent, Colors.black, 0.45)!],
          ).createShader(r),
      );
    }

    void progress(double a) {
      bar(w * 0.12, h - 8, w * 0.76, 1.5, 0.12);
      bar(w * 0.12, h - 8, w * 0.36, 1.5, a);
    }

    void smallClock() {
      bar(w * 0.12, 10, w * 0.32, 6, 0.5);
      bar(w * 0.12, 19, w * 0.24, 2.5, 0.3);
    }

    switch (design) {
      case AmbientDesign.lyrics:
        smallClock();
        bar(w * 0.12, h * 0.3, w * 0.62, 5, 0.3);
        bar(w * 0.12, h * 0.38, w * 0.74, 6, 0.95);
        bar(w * 0.12, h * 0.47, w * 0.5, 5, 0.35);
        bar(w * 0.12, h * 0.55, w * 0.66, 5, 0.25);
        cover(Rect.fromLTWH(w * 0.12, h * 0.74, 14, 14), radius: 2.5);
        bar(w * 0.12 + 19, h * 0.74 + 2, w * 0.36, 3.5, 0.6);
        bar(w * 0.12 + 19, h * 0.74 + 8, w * 0.24, 2.5, 0.3);
        progress(0.5);
      case AmbientDesign.clock:
        final p = TextPainter(
          text: TextSpan(
            text: '9:41',
            style: TextStyle(color: Colors.white.withValues(alpha: 0.72), fontSize: 24, fontWeight: FontWeight.w200),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        p.paint(canvas, Offset((w - p.width) / 2, h * 0.3));
        centred(h * 0.3 + p.height + 4, w * 0.4, 2.5, 0.35);
        centred(h * 0.72, w * 0.5, 3, 0.5);
        cover(Rect.fromLTWH(w * 0.12, h * 0.8, 10, 10), radius: 2);
        bar(w * 0.12 + 14, h * 0.8 + 1.5, w * 0.34, 3, 0.55);
        bar(w * 0.12 + 14, h * 0.8 + 6.5, w * 0.22, 2, 0.3);
        progress(0.5);
      case AmbientDesign.cover:
        canvas.drawRect(
          Offset.zero & size,
          Paint()
            ..shader = RadialGradient(
              center: const Alignment(0, -0.2),
              radius: 0.75,
              colors: [accent.withValues(alpha: 0.28), Colors.black],
            ).createShader(Offset.zero & size),
        );
        final s = w * 0.58;
        cover(Rect.fromLTWH((w - s) / 2, h * 0.2, s, s), radius: 5);
        centred(h * 0.2 + s + 10, w * 0.46, 4, 0.8);
        centred(h * 0.2 + s + 17, w * 0.3, 2.5, 0.4);
        centred(h * 0.2 + s + 27, w * 0.6, 4, 0.9);
        progress(0.5);
      case AmbientDesign.disc:
        final r = w * 0.32;
        final c = Offset(w / 2, h * 0.36);
        canvas.drawCircle(
          c,
          r + 4,
          Paint()
            ..color = accent.withValues(alpha: 0.18)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
        canvas.drawCircle(c, r, Paint()..color = const Color(0xFF16161A));
        final groove = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5
          ..color = Colors.white.withValues(alpha: 0.1);
        for (var g = r * 0.62; g < r; g += 2.2) {
          canvas.drawCircle(c, g, groove);
        }
        canvas.drawCircle(
          c,
          r * 0.56,
          Paint()
            ..shader = SweepGradient(colors: [accent, Color.lerp(accent, Colors.black, 0.4)!, accent])
                .createShader(Rect.fromCircle(center: c, radius: r * 0.56)),
        );
        canvas.drawCircle(c, 1.6, Paint()..color = Colors.black);
        canvas.drawArc(
          Rect.fromCircle(center: c, radius: r * 0.85),
          -math.pi * 0.8,
          math.pi * 0.3,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = Colors.white.withValues(alpha: 0.12),
        );
        centred(h * 0.66, w * 0.66, 5, 0.9);
        centred(h * 0.73, w * 0.48, 4, 0.3);
        centred(h * 0.82, w * 0.42, 2.5, 0.35);
        progress(0.5);
      case AmbientDesign.minimal:
        centred(10, w * 0.5, 2.5, 0.3);
        centred(h * 0.42, w * 0.72, 6, 0.92);
        centred(h * 0.42 + 9, w * 0.5, 6, 0.92);
        centred(h * 0.42 + 22, w * 0.56, 4, 0.28);
        progress(0.3);
    }
  }

  @override
  bool shouldRepaint(AmbientSketchPainter old) => old.design != design || old.accent != accent;
}

/// On the ambient display: the design's name between two arrows, and a dot per design.
class AmbientDesignSwitcher extends StatelessWidget {
  const AmbientDesignSwitcher({super.key, required this.design, required this.onPrevious, required this.onNext});
  final AmbientDesign design;
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Space.xs, vertical: Space.xs),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: Radii.circular(Radii.pill),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleIconButton(
            icon: Icons.chevron_left_rounded,
            tooltip: 'Previous design',
            size: 36,
            onPressed: onPrevious,
          ),
          SizedBox(
            width: 120,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedSwitcher(
                  duration: Motion.fast,
                  child: Text(
                    design.label,
                    key: ValueKey(design),
                    style: t.label.copyWith(color: Colors.white.withValues(alpha: 0.85), fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final d in AmbientDesign.values)
                      AnimatedContainer(
                        duration: Motion.fast,
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        width: d == design ? 10 : 4,
                        height: 4,
                        decoration: BoxDecoration(
                          borderRadius: Radii.circular(Radii.pill),
                          color: Colors.white.withValues(alpha: d == design ? 0.8 : 0.25),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          CircleIconButton(icon: Icons.chevron_right_rounded, tooltip: 'Next design', size: 36, onPressed: onNext),
        ],
      ),
    );
  }
}
