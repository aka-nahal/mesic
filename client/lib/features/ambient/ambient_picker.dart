// Choosing the ambient display's design: every design playing live side by side (the first
// time the display opens, or from its switcher), phone-shaped tiles with a sketch of each
// (Settings > Appearance), and the small switcher a tap shows on the display itself.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'ambient_designs.dart';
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

  static const width = 72.0;
  static const height = 128.0;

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

/// A sketch of a design in a few strokes: white bars for text, [accent] for the cover's colour.
class AmbientSketchPainter extends CustomPainter {
  AmbientSketchPainter(this.design, this.accent);
  final AmbientDesign design;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    Paint fill(Color c) => Paint()..color = c;
    final white = Colors.white;
    void bar(double x, double y, double width, double height, Color c) => canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(x, y, width, height), Radius.circular(height / 2)),
      fill(c),
    );
    void centred(double y, double width, double height, Color c) => bar((w - width) / 2, y, width, height, c);
    void glowBar(double x, double y, double width, double height) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, width, height).inflate(2), Radius.circular(height)),
        Paint()
          ..color = accent.withValues(alpha: 0.5)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
      bar(x, y, width, height, accent);
    }

    void cover(Rect r, {double radius = 4}) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(r.inflate(r.width * 0.1), Radius.circular(radius * 3)),
        Paint()
          ..color = accent.withValues(alpha: 0.4)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, r.width * 0.18),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, Radius.circular(radius)),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [accent, Color.lerp(accent, Colors.black, 0.5)!],
          ).createShader(r),
      );
    }

    void progress(Color c) {
      bar(w * 0.12, h - 8, w * 0.76, 1.5, white.withValues(alpha: 0.12));
      bar(w * 0.12, h - 8, w * 0.4, 1.5, c);
    }

    void text(String s, Offset at, double size, Color c, {FontWeight weight = FontWeight.w300}) {
      final p = TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(color: c, fontSize: size, fontWeight: weight, height: 1),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      p.paint(canvas, Offset(at.dx < 0 ? (w - p.width) / 2 : at.dx, at.dy));
    }

    switch (design) {
      case AmbientDesign.lyrics:
        bar(w * 0.12, h * 0.26, w * 0.4, 3, white.withValues(alpha: 0.2));
        glowBar(w * 0.12, h * 0.36, w * 0.76, 9);
        glowBar(w * 0.12, h * 0.36 + 13, w * 0.5, 9);
        bar(w * 0.12, h * 0.6, w * 0.52, 4, white.withValues(alpha: 0.25));
        cover(Rect.fromLTWH(w * 0.12, h * 0.8, 10, 10), radius: 2);
        bar(w * 0.12 + 14, h * 0.8 + 3, w * 0.34, 3, white.withValues(alpha: 0.5));
        progress(accent);
      case AmbientDesign.aura:
        final r = Offset.zero & size;
        for (final (dx, dy, rr, a) in const [
          (0.3, 0.35, 0.55, 0.55),
          (0.75, 0.55, 0.5, 0.45),
          (0.45, 0.75, 0.45, 0.35),
        ]) {
          final c = Offset(w * dx, h * dy);
          canvas.drawCircle(
            c,
            w * rr,
            Paint()
              ..shader = RadialGradient(
                colors: [
                  accent.withValues(alpha: a),
                  accent.withValues(alpha: 0),
                ],
              ).createShader(Rect.fromCircle(center: c, radius: w * rr)),
          );
        }
        canvas.drawRect(
          r,
          Paint()
            ..shader = const RadialGradient(
              radius: 0.8,
              colors: [Colors.transparent, Colors.black],
              stops: [0.5, 1],
            ).createShader(r),
        );
        centred(h * 0.44, w * 0.7, 7, white);
        centred(h * 0.44 + 11, w * 0.46, 7, white);
        centred(h * 0.86, w * 0.4, 2.5, white.withValues(alpha: 0.5));
      case AmbientDesign.visualizer:
        final c = Offset(w / 2, h * 0.42);
        final r = w * 0.2;
        final ray = Paint()
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round;
        for (var i = 0; i < 40; i++) {
          final a = i / 40 * 2 * math.pi;
          final len = r * (0.25 + 0.6 * (0.5 + 0.5 * math.sin(i * 1.7) * math.cos(i * 0.6)));
          final d = Offset(math.cos(a), math.sin(a));
          ray.color = Color.lerp(accent, white, (i % 5) / 8)!.withValues(alpha: 0.8);
          canvas.drawLine(c + d * (r + 3), c + d * (r + 3 + len), ray);
        }
        canvas.drawCircle(
          c,
          r,
          Paint()
            ..shader = SweepGradient(colors: [accent, Color.lerp(accent, Colors.black, 0.5)!, accent])
                .createShader(Rect.fromCircle(center: c, radius: r)),
        );
        centred(h * 0.74, w * 0.56, 5, accent);
        centred(h * 0.84, w * 0.4, 2.5, white.withValues(alpha: 0.45));
      case AmbientDesign.clock:
        text('09', Offset(-1, h * 0.16), 40, white.withValues(alpha: 0.88));
        text('41', Offset(-1, h * 0.16 + 38), 40, accent, weight: FontWeight.w600);
        centred(h * 0.16 + 82, w * 0.42, 2, white.withValues(alpha: 0.35));
        cover(Rect.fromLTWH(w * 0.12, h * 0.82, 8, 8), radius: 1.5);
        bar(w * 0.12 + 12, h * 0.82 + 2.5, w * 0.34, 2.5, white.withValues(alpha: 0.45));
        progress(accent);
      case AmbientDesign.cover:
        final s = w * 0.76;
        final top = h * 0.14;
        cover(Rect.fromLTWH((w - s) / 2, top, s, s), radius: 3);
        final refl = Rect.fromLTWH((w - s) / 2, top + s + 1, s, s * 0.22);
        canvas.drawRect(
          refl,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [accent.withValues(alpha: 0.35), Colors.transparent],
            ).createShader(refl),
        );
        centred(top + s + 10, w * 0.56, 6, white.withValues(alpha: 0.9));
        centred(top + s + 19, w * 0.32, 3, white.withValues(alpha: 0.45));
        centred(top + s + 28, w * 0.6, 4, accent);
        progress(accent);
      case AmbientDesign.disc:
        final r = w * 0.36;
        final c = Offset(w * 0.44, h * 0.34);
        canvas.drawCircle(
          c,
          r + 4,
          Paint()
            ..color = accent.withValues(alpha: 0.22)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
        canvas.drawCircle(c, r, Paint()..color = const Color(0xFF111114));
        final groove = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5
          ..color = white.withValues(alpha: 0.1);
        for (var g = r * 0.45; g < r; g += 2) {
          canvas.drawCircle(c, g, groove);
        }
        canvas.drawCircle(c, r * 0.4, Paint()..color = accent);
        canvas.drawCircle(c, 1.4, Paint()..color = Colors.black);
        final pivot = Offset(w * 0.88, h * 0.12);
        final arm = Paint()
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round
          ..color = const Color(0xFF8A8A90);
        final elbow = Offset(w * 0.74, h * 0.42);
        canvas.drawLine(pivot, elbow, arm);
        canvas.drawLine(elbow, elbow + const Offset(-6, 5), arm..strokeWidth = 3);
        canvas.drawCircle(pivot, 4, Paint()..color = const Color(0xFF2A2A2E));
        centred(h * 0.68, w * 0.7, 6, accent);
        centred(h * 0.76, w * 0.46, 4, white.withValues(alpha: 0.3));
        centred(h * 0.88, w * 0.4, 2.5, white.withValues(alpha: 0.4));
      case AmbientDesign.minimal:
        for (final (i, width) in const [(0, 0.78), (1, 0.6), (2, 0.72)].indexed) {
          bar(w * 0.1, h * 0.34 + i * 13, w * width.$2, 10, white);
        }
        bar(w * 0.1, h * 0.34 + 44, w * 0.4, 6, white.withValues(alpha: 0.25));
        progress(accent);
    }
  }

  @override
  bool shouldRepaint(AmbientSketchPainter old) => old.design != design || old.accent != accent;
}

/// On the ambient display: the design's name between two arrows, a dot per design, and a way
/// to see every design side by side ([onAll]).
class AmbientDesignSwitcher extends StatelessWidget {
  const AmbientDesignSwitcher({
    super.key,
    required this.design,
    required this.onPrevious,
    required this.onNext,
    this.onAll,
  });
  final AmbientDesign design;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback? onAll;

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
                _Dots(design: design),
              ],
            ),
          ),
          CircleIconButton(icon: Icons.chevron_right_rounded, tooltip: 'Next design', size: 36, onPressed: onNext),
          if (onAll != null)
            CircleIconButton(icon: Icons.grid_view_rounded, tooltip: 'All designs', size: 36, onPressed: onAll),
        ],
      ),
    );
  }
}

class _Dots extends StatelessWidget {
  const _Dots({required this.design, this.size = 4});
  final AmbientDesign design;
  final double size;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final d in AmbientDesign.values)
        AnimatedContainer(
          duration: Motion.fast,
          margin: EdgeInsets.symmetric(horizontal: size / 2),
          width: d == design ? size * 2.5 : size,
          height: size,
          decoration: BoxDecoration(
            borderRadius: Radii.circular(Radii.pill),
            color: Colors.white.withValues(alpha: d == design ? 0.85 : 0.25),
          ),
        ),
    ],
  );
}

/// Every design playing live, each in a phone-sized frame, side by side: swipe through them
/// and keep one ([onDone]; null: "Not now", the current design stays). Shown the first time the
/// ambient display opens, and from its switcher. Needs an [AmbientScene] above it.
class AmbientGallery extends ConsumerStatefulWidget {
  const AmbientGallery({
    super.key,
    required this.initial,
    required this.track,
    required this.onDone,
    this.clock = true,
  });
  final AmbientDesign initial;
  final Track? track;
  final bool clock;
  final ValueChanged<AmbientDesign?> onDone;

  @override
  ConsumerState<AmbientGallery> createState() => _AmbientGalleryState();
}

class _AmbientGalleryState extends ConsumerState<AmbientGallery> {
  late AmbientDesign _design = widget.initial;
  PageController? _pages;
  double? _fraction;

  @override
  void dispose() {
    _pages?.dispose();
    super.dispose();
  }

  PageController _controller(double fraction) {
    if (_pages == null || _fraction != fraction) {
      final page = _pages != null && _pages!.hasClients ? _pages!.page?.round() ?? _design.index : _design.index;
      _pages?.dispose();
      _pages = PageController(viewportFraction: fraction, initialPage: page);
      _fraction = fraction;
    }
    return _pages!;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final screen = MediaQuery.sizeOf(context);
    final landscape = screen.width > screen.height;
    final cover = widget.track?.coverId;
    final accent = (ref.watch(artworkPaletteProvider(cover)).value ?? ArtworkPalette.brand).accent(Brightness.dark);
    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.xxl, Space.md, Space.sm, 0),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Pick a look', style: t.headline.copyWith(fontWeight: FontWeight.w800)),
                      if (!landscape)
                        Text(
                          'Every design is playing live. Swipe through them.',
                          style: t.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.55)),
                        ),
                    ],
                  ),
                ),
                TextButton(onPressed: () => widget.onDone(null), child: const Text('Not now')),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                // As wide a frame as fits the height, with a peek of the neighbours.
                final frameW = math.min(box.maxHeight * 0.94 * screen.width / screen.height, box.maxWidth * 0.66);
                final controller = _controller((frameW / box.maxWidth + 0.05).clamp(0.25, 0.85));
                return PageView.builder(
                  controller: controller,
                  itemCount: AmbientDesign.values.length,
                  onPageChanged: (i) {
                    setState(() => _design = AmbientDesign.values[i]);
                    unawaited(HapticFeedback.selectionClick());
                  },
                  itemBuilder: (context, i) {
                    final d = AmbientDesign.values[i];
                    return AnimatedBuilder(
                      animation: controller,
                      builder: (context, child) {
                        final page = controller.hasClients && controller.position.haveDimensions
                            ? controller.page ?? i.toDouble()
                            : _design.index.toDouble();
                        final off = (page - i).abs().clamp(0.0, 1.0);
                        return Opacity(
                          opacity: 1 - 0.55 * off,
                          child: Transform.scale(scale: 1 - 0.12 * off, child: child),
                        );
                      },
                      child: GestureDetector(
                        onTap: () => d == _design
                            ? widget.onDone(d)
                            : controller.animateToPage(i, duration: Motion.medium, curve: Motion.emphasized),
                        child: Center(
                          child: _LiveFrame(
                            design: d,
                            track: widget.track,
                            clock: widget.clock,
                            screen: screen,
                            selected: d == _design,
                            accent: accent,
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(Space.xxl, Space.md, Space.xxl, landscape ? Space.sm : Space.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedSwitcher(
                  duration: Motion.fast,
                  child: Column(
                    key: ValueKey(_design),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_design.label, style: t.titleLarge.copyWith(fontWeight: FontWeight.w800)),
                      if (!landscape)
                        Text(
                          _design.description,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          style: t.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.6)),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: Space.sm),
                _Dots(design: _design, size: 6),
                SizedBox(height: landscape ? Space.sm : Space.lg),
                MesicButton.primary(
                  label: 'Use ${_design.label}',
                  icon: Icons.check_rounded,
                  onPressed: () => widget.onDone(_design),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// [design] drawn at the size of the [screen], scaled down into a phone-shaped frame.
class _LiveFrame extends StatelessWidget {
  const _LiveFrame({
    required this.design,
    required this.track,
    required this.clock,
    required this.screen,
    required this.selected,
    required this.accent,
  });
  final AmbientDesign design;
  final Track? track;
  final bool clock;
  final Size screen;
  final bool selected;
  final Color accent;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: '${design.label} design: ${design.description}',
    child: AspectRatio(
      aspectRatio: screen.width / screen.height,
      child: AnimatedContainer(
        duration: Motion.medium,
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: Radii.circular(Radii.xl),
          border: Border.all(
            color: selected ? accent.withValues(alpha: 0.8) : Colors.white.withValues(alpha: 0.14),
            width: selected ? 2 : 1,
          ),
          boxShadow: selected ? [BoxShadow(color: accent.withValues(alpha: 0.3), blurRadius: 30)] : null,
        ),
        child: ClipRRect(
          borderRadius: Radii.circular(Radii.xl - 2),
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: FittedBox(
                child: SizedBox.fromSize(
                  size: screen,
                  child: RepaintBoundary(
                    child: Padding(
                      padding: const EdgeInsets.only(top: Space.lg),
                      child: AmbientDesignView(design: design, track: track, clock: clock),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
