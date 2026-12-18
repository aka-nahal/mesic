// The ambient display's designs ([AmbientDesign]), each drawn on true black so an OLED screen
// lights only what is drawn. They share one slow loop ([AmbientScene.cycle], which runs while
// the song plays) for every idle motion, and a smooth song position for the word-by-word fill,
// so the whole display runs on a single ticker. [AmbientDesignView] draws one; the display
// itself and the side-by-side previews (ambient_picker.dart) both use it.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/lyrics/sweep_text.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/visualizer/visualizer_settings.dart';
import '../../core/visualizer/visualizer_view.dart';
import '../../core/widgets/widgets.dart';
import '../now_playing/lyrics_view.dart';
import 'ambient_prefs.dart';

/// What every design moves with: [cycle], one slow loop (4 minutes) every idle motion is a
/// harmonic of, and [position], the song position in ms, smooth from frame to frame.
class AmbientScene extends InheritedWidget {
  const AmbientScene({super.key, required this.cycle, required this.position, required super.child});
  final Animation<double> cycle;
  final ValueListenable<double> position;

  static AmbientScene of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AmbientScene>()!;

  @override
  bool updateShouldNotify(AmbientScene old) => old.cycle != cycle || old.position != position;
}

/// The cover's palette (the brand's while it loads).
ArtworkPalette _palette(WidgetRef ref, Track track) =>
    ref.watch(artworkPaletteProvider(track.coverId)).value ?? ArtworkPalette.brand;

/// A bright colour of the cover, readable on black.
Color _accent(WidgetRef ref, Track track) => _palette(ref, track).accent(Brightness.dark);

/// Lines a little early read as on time.
const _lead = Duration(milliseconds: 180);

/// The synced lines of [track], or null.
List<LyricLine>? _syncedLines(WidgetRef ref, Track track) {
  final l = ref.watch(lyricsProvider(track.id)).value;
  if (l == null || !isSynced(l)) return null;
  return displayLines(l.lines);
}

/// One design for [track] (null: nothing playing). [clock]: the small clock on top.
class AmbientDesignView extends StatelessWidget {
  const AmbientDesignView({super.key, required this.design, required this.track, this.clock = true});
  final AmbientDesign design;
  final Track? track;
  final bool clock;

  @override
  Widget build(BuildContext context) {
    final track = this.track;
    if (track == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Expanded(
            child: Center(child: AmbientClock(style: AmbientClockStyle.giant)),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: Space.x4),
            child: Text(
              'Nothing is playing',
              textAlign: TextAlign.center,
              style: context.text.body.copyWith(color: Colors.white.withValues(alpha: 0.4)),
            ),
          ),
        ],
      );
    }
    return switch (design) {
      AmbientDesign.lyrics => _LyricsDesign(track: track, clock: clock),
      AmbientDesign.aura => _AuraDesign(track: track, clock: clock),
      AmbientDesign.visualizer => _VisualizerDesign(track: track, clock: clock),
      AmbientDesign.clock => _ClockDesign(track: track),
      AmbientDesign.cover => _CoverDesign(track: track, clock: clock),
      AmbientDesign.disc => _TurntableDesign(track: track, clock: clock),
      AmbientDesign.minimal => _MinimalDesign(track: track, clock: clock),
    };
  }
}

// ---------- shared pieces ----------

enum AmbientClockStyle {
  /// One small line: "9:41 · Friday, 18 Dec".
  line,

  /// The Clock design's: giant hours over giant minutes (side by side when wide).
  giant,
}

/// The time and date, changing on the minute. [minutes]: the minutes' colour (giant).
class AmbientClock extends StatefulWidget {
  const AmbientClock({super.key, this.style = AmbientClockStyle.line, this.minutes});
  final AmbientClockStyle style;
  final Color? minutes;

  @override
  State<AmbientClock> createState() => _AmbientClockState();
}

class _AmbientClockState extends State<AmbientClock> {
  Timer? _timer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  void _schedule() {
    final now = DateTime.now();
    _timer = Timer(Duration(seconds: 60 - now.second), () {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
      _schedule();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  @override
  Widget build(BuildContext context) {
    final use24 = MediaQuery.alwaysUse24HourFormatOf(context);
    final h = use24 ? _now.hour : (_now.hour % 12 == 0 ? 12 : _now.hour % 12);
    final hours = use24 ? h.toString().padLeft(2, '0') : '$h';
    final minutes = _now.minute.toString().padLeft(2, '0');
    final date = '${_days[_now.weekday - 1]}, ${_now.day} ${_months[_now.month - 1]}';
    final t = context.text;
    if (widget.style == AmbientClockStyle.line) {
      return Text(
        '$hours:$minutes  ·  $date',
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: t.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.42), letterSpacing: 0.4),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth > box.maxHeight * 1.1;
        // Stacked: each half as wide as the screen allows; side by side: as tall as it allows.
        final size = wide
            ? math.min(box.maxHeight * 0.62, box.maxWidth * 0.2)
            : math.min(box.maxWidth * 0.46, box.maxHeight * 0.3);
        final digits = t.display.copyWith(
          fontSize: size,
          height: 0.92,
          fontWeight: FontWeight.w300,
          letterSpacing: -size * 0.04,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
        final hoursText = Text(hours, style: digits.copyWith(color: Colors.white.withValues(alpha: 0.88)));
        final minutesText = Text(
          minutes,
          style: digits.copyWith(
            color: widget.minutes ?? Brand.pink,
            fontWeight: FontWeight.w600,
            shadows: [Shadow(color: (widget.minutes ?? Brand.pink).withValues(alpha: 0.45), blurRadius: size * 0.25)],
          ),
        );
        return Semantics(
          label: '$hours:$minutes, $date',
          child: ExcludeSemantics(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (wide)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        hoursText,
                        SizedBox(width: size * 0.12),
                        minutesText,
                      ],
                    )
                  else ...[
                    hoursText,
                    minutesText,
                  ],
                  SizedBox(height: size * 0.12),
                  Text(
                    date.toUpperCase(),
                    style: t.overline.copyWith(
                      fontSize: math.max(12, size * 0.075),
                      letterSpacing: 4,
                      color: Colors.white.withValues(alpha: 0.45),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The small clock line on top, when it is on.
Widget _topClock(bool on) => on
    ? const Padding(padding: EdgeInsets.fromLTRB(Space.x3, Space.lg, Space.x3, 0), child: AmbientClock())
    : const SizedBox(height: Space.lg);

/// How far the song has got: a hairline in [color].
class _Progress extends ConsumerWidget {
  const _Progress({required this.color, this.height = 2, this.padding});
  final Color color;
  final double height;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(playerPositionProvider);
    final total = p.duration.inMilliseconds;
    final f = total <= 0 ? 0.0 : (p.position.inMilliseconds / total).clamp(0.0, 1.0);
    return Padding(
      padding: padding ?? const EdgeInsets.fromLTRB(Space.x3, 0, Space.x3, Space.lg),
      child: ClipRRect(
        borderRadius: Radii.circular(Radii.pill),
        child: SizedBox(
          height: height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: Colors.white.withValues(alpha: 0.1)),
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: f,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: color,
                    boxShadow: [BoxShadow(color: color.withValues(alpha: 0.6), blurRadius: 6)],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small cover with the title and artist beside it.
class _SongRow extends StatelessWidget {
  const _SongRow({required this.track, this.cover = 44});
  final Track track;
  final double cover;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    return Row(
      children: [
        Artwork(coverId: track.coverId, size: cover, radius: cover * 0.18, seed: track.album),
        const SizedBox(width: Space.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.bodyStrong.copyWith(color: Colors.white.withValues(alpha: 0.88)),
              ),
              Text(
                track.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.5)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Title (large) over artist, centred.
class _TitleBlock extends StatelessWidget {
  const _TitleBlock({required this.track, this.size = 26});
  final Track track;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          track.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: t.headline.copyWith(
            fontSize: size,
            fontWeight: FontWeight.w800,
            height: 1.15,
            color: Colors.white.withValues(alpha: 0.92),
          ),
        ),
        const SizedBox(height: Space.xs),
        Text(
          track.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: t.body.copyWith(fontSize: size * 0.6, color: Colors.white.withValues(alpha: 0.55)),
        ),
      ],
    );
  }
}

/// The line being sung, big: it fills word by word in [color] with a glow, the line before
/// slides up and fades above it, the next waits faintly below. [fallback] without synced lyrics.
class _KineticLine extends ConsumerWidget {
  const _KineticLine({
    required this.track,
    required this.fontSize,
    required this.color,
    this.align = TextAlign.center,
    this.previous = true,
    this.next = true,
    this.maxLines = 4,
    this.weight = FontWeight.w900,
    this.fallback = const SizedBox.shrink(),
  });
  final Track track;
  final double fontSize;
  final Color color;
  final TextAlign align;
  final bool previous;
  final bool next;
  final int maxLines;
  final FontWeight weight;
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lines = _syncedLines(ref, track);
    if (lines == null) return fallback;
    final i = ref.watch(playerPositionProvider.select((p) => activeLineIndex(lines, p.position, lead: _lead)));
    final scene = AmbientScene.of(context);
    String text(int at) => at < 0 || at >= lines.length ? '' : lines[at].text.trim();
    final cross = switch (align) {
      TextAlign.left || TextAlign.start => CrossAxisAlignment.start,
      TextAlign.right || TextAlign.end => CrossAxisAlignment.end,
      _ => CrossAxisAlignment.center,
    };
    final base = context.text.headline.copyWith(
      fontSize: fontSize,
      fontWeight: weight,
      height: 1.12,
      letterSpacing: -fontSize * 0.02,
    );
    final now = text(i);
    final Widget active;
    if (now.isEmpty) {
      active = Text(
        '• • •',
        textAlign: align,
        style: base.copyWith(color: color.withValues(alpha: 0.7)),
      );
    } else {
      // The glow is SweepText's own, so it follows the fill (a text shadow would be cut to it).
      active = Align(
        alignment: switch (cross) {
          CrossAxisAlignment.start => AlignmentDirectional.centerStart,
          CrossAxisAlignment.end => AlignmentDirectional.centerEnd,
          _ => AlignmentDirectional.center,
        },
        child: DefaultTextStyle(
          style: base.copyWith(color: color),
          child: SweepText(
            text: now,
            spans: sweepSpans(lines[i], lineEndMs(lines, i)),
            position: scene.position,
            dim: Colors.white.withValues(alpha: 0.22),
            align: align,
            leadMs: _lead.inMilliseconds,
            glow: color.withValues(alpha: 0.42),
            maxLines: maxLines,
          ),
        ),
      );
    }
    Widget faint(String s, double scale, double alpha, int key, Offset from) => AnimatedSwitcher(
      duration: const Duration(milliseconds: 600),
      switchInCurve: Motion.soft,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: Tween(begin: from, end: Offset.zero).animate(anim),
          child: child,
        ),
      ),
      layoutBuilder: (cur, prev) => Stack(alignment: Alignment.center, children: [...prev, ?cur]),
      child: SizedBox(
        key: ValueKey(key),
        width: double.infinity,
        child: Text(
          s,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: align,
          style: base.copyWith(
            fontSize: fontSize * scale,
            fontWeight: FontWeight.w700,
            color: Colors.white.withValues(alpha: alpha),
          ),
        ),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: cross,
      children: [
        if (previous) ...[faint(text(i - 1), 0.42, 0.2, i - 1, const Offset(0, 0.6)), SizedBox(height: fontSize * 0.4)],
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 650),
          switchInCurve: Motion.soft,
          switchOutCurve: Curves.easeIn,
          transitionBuilder: (child, anim) {
            // Coming in: rises from below and grows; going out: lifts away and fades.
            final incoming = anim.status != AnimationStatus.reverse;
            final slide = incoming
                ? Tween(begin: const Offset(0, 0.45), end: Offset.zero)
                : Tween(begin: const Offset(0, -0.35), end: Offset.zero);
            return FadeTransition(
              opacity: anim,
              child: SlideTransition(
                position: slide.animate(anim),
                child: ScaleTransition(scale: Tween(begin: 0.9, end: 1.0).animate(anim), child: child),
              ),
            );
          },
          layoutBuilder: (cur, prev) => Stack(alignment: Alignment.center, children: [...prev, ?cur]),
          child: SizedBox(key: ValueKey(i), width: double.infinity, child: active),
        ),
        if (next) ...[SizedBox(height: fontSize * 0.4), faint(text(i + 1), 0.5, 0.26, i + 1, const Offset(0, 0.4))],
      ],
    );
  }
}

/// [size] relative to the screen's shorter side, within [min]..[max].
double _fit(BuildContext context, double share, double min, double max) =>
    (MediaQuery.sizeOf(context).shortestSide * share).clamp(min, max);

// ---------- Lyrics ----------

/// Lyrics: the line being sung huge and in the cover's colour, the song small at the foot.
class _LyricsDesign extends ConsumerWidget {
  const _LyricsDesign({required this.track, required this.clock});
  final Track track;
  final bool clock;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = _accent(ref, track);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _topClock(clock),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.x3),
            child: Center(
              child: SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                child: _KineticLine(
                  track: track,
                  fontSize: _fit(context, 0.115, 34, 72),
                  color: accent,
                  align: TextAlign.left,
                  fallback: _BigCover(track: track, color: accent),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.x3, 0, Space.x3, Space.lg),
          child: _SongRow(track: track),
        ),
        _Progress(color: accent),
      ],
    );
  }
}

/// No synced lyrics: the cover large, glowing, with the song under it.
class _BigCover extends StatelessWidget {
  const _BigCover({required this.track, required this.color});
  final Track track;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final size = _fit(context, 0.62, 160, 420);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(size * 0.08),
            boxShadow: [BoxShadow(color: color.withValues(alpha: 0.35), blurRadius: size * 0.35)],
          ),
          child: Artwork(coverId: track.coverId, size: size, radius: size * 0.08, seed: track.album),
        ),
        SizedBox(height: size * 0.14),
        _TitleBlock(track: track),
      ],
    );
  }
}

// ---------- Aura ----------

/// Aura: slow clouds of the cover's colours drifting on black, the line being sung over them.
class _AuraDesign extends ConsumerWidget {
  const _AuraDesign({required this.track, required this.clock});
  final Track track;
  final bool clock;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = _palette(ref, track);
    final colors = palette.visualColors();
    final scene = AmbientScene.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            painter: _AuraPainter(
              cycle: scene.cycle,
              colors: [colors.primary, colors.secondary, palette.glow(Brightness.dark), colors.spark],
            ),
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _topClock(clock),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.x3),
                child: Center(
                  child: SingleChildScrollView(
                    physics: const NeverScrollableScrollPhysics(),
                    child: _KineticLine(
                      track: track,
                      fontSize: _fit(context, 0.1, 30, 64),
                      color: Colors.white,
                      fallback: _TitleBlock(track: track, size: _fit(context, 0.09, 26, 48)),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.x3, 0, Space.x3, Space.xl),
              child: Text(
                '${track.title}  ·  ${track.artist}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: context.text.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.6)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Four soft blobs wandering on slow, different loops, fading to black at the edges.
class _AuraPainter extends CustomPainter {
  _AuraPainter({required this.cycle, required this.colors}) : super(repaint: cycle);
  final Animation<double> cycle;
  final List<Color> colors;

  // Per blob: loop harmonics (x, y), phase, size, strength.
  static const _blobs = [
    (5.0, 7.0, 0.0, 0.62, 0.42),
    (8.0, 4.0, 1.9, 0.55, 0.34),
    (3.0, 9.0, 3.7, 0.7, 0.26),
    (11.0, 6.0, 5.1, 0.4, 0.3),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final a = cycle.value * 2 * math.pi;
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    for (var i = 0; i < _blobs.length; i++) {
      final (fx, fy, ph, r, k) = _blobs[i];
      final breath = 0.85 + 0.15 * math.sin(a * 13 + ph);
      final center =
          c + Offset(math.sin(a * fx + ph) * size.width * 0.28, math.cos(a * fy + ph * 1.3) * size.height * 0.22);
      final radius = s * r * breath;
      final color = colors[i % colors.length];
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..blendMode = BlendMode.plus
          ..shader = RadialGradient(
            colors: [
              color.withValues(alpha: k),
              color.withValues(alpha: k * 0.35),
              color.withValues(alpha: 0),
            ],
            stops: const [0, 0.5, 1],
          ).createShader(Rect.fromCircle(center: center, radius: radius)),
      );
    }
    // A vignette keeps the edges black.
    final r = Offset.zero & size;
    canvas.drawRect(
      r,
      Paint()
        ..shader = RadialGradient(
          radius: 0.8,
          colors: [Colors.transparent, Colors.black.withValues(alpha: 0.6), Colors.black],
          stops: const [0.45, 0.8, 1],
        ).createShader(r),
    );
  }

  @override
  bool shouldRepaint(_AuraPainter old) => !listEquals(old.colors, colors) || old.cycle != cycle;
}

// ---------- Visualizer ----------

/// Visualizer: the cover as a disc in the middle and the music as a ring of light around it.
class _VisualizerDesign extends ConsumerWidget {
  const _VisualizerDesign({required this.track, required this.clock});
  final Track track;
  final bool clock;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = _accent(ref, track);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _topClock(clock),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final art = math.min(box.maxWidth, box.maxHeight) * 0.42;
              final focus = Rect.fromCenter(center: box.biggest.center(Offset.zero), width: art, height: art);
              return Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(
                    child: IgnorePointer(
                      child: VisualizerView(style: VisualizerStyle.halo, focus: focus),
                    ),
                  ),
                  Positioned.fromRect(
                    rect: focus,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        boxShadow: [BoxShadow(color: accent.withValues(alpha: 0.4), blurRadius: art * 0.3)],
                      ),
                      child: ClipOval(
                        child: Artwork(coverId: track.coverId, size: art, radius: 0, seed: track.album),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.x3),
          child: _KineticLine(
            track: track,
            fontSize: _fit(context, 0.06, 20, 34),
            color: accent,
            previous: false,
            next: false,
            maxLines: 2,
            weight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: Space.md),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.x3, 0, Space.x3, Space.xl),
          child: Text(
            '${track.title}  ·  ${track.artist}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: context.text.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.5), letterSpacing: 0.4),
          ),
        ),
      ],
    );
  }
}

// ---------- Clock ----------

/// Clock: giant hours over giant minutes, the minutes in the cover's colour; the song tiny.
class _ClockDesign extends ConsumerWidget {
  const _ClockDesign({required this.track});
  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = _accent(ref, track);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(Space.lg),
            child: AmbientClock(style: AmbientClockStyle.giant, minutes: accent),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.x3),
          child: _KineticLine(
            track: track,
            fontSize: _fit(context, 0.045, 16, 24),
            color: Colors.white.withValues(alpha: 0.85),
            previous: false,
            next: false,
            maxLines: 2,
            weight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: Space.lg),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.x3, 0, Space.x3, Space.lg),
          child: _SongRow(track: track, cover: 36),
        ),
        _Progress(color: accent, height: 1.5),
      ],
    );
  }
}

// ---------- Cover ----------

/// Cover: the cover as big as it goes, glowing, standing on its own reflection.
class _CoverDesign extends ConsumerWidget {
  const _CoverDesign({required this.track, required this.clock});
  final Track track;
  final bool clock;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = _palette(ref, track);
    final glow = palette.glow(Brightness.dark);
    final accent = palette.accent(Brightness.dark);
    final scene = AmbientScene.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _topClock(clock),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final size = math.min(box.maxWidth * 0.86, box.maxHeight * 0.56);
              final radius = size * 0.05;
              final art = Artwork(coverId: track.coverId, size: size, radius: radius, seed: track.album);
              return Center(
                child: SingleChildScrollView(
                  physics: const NeverScrollableScrollPhysics(),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedBuilder(
                        animation: scene.cycle,
                        child: art,
                        builder: (context, child) {
                          final breath = 0.5 + 0.5 * math.sin(scene.cycle.value * 2 * math.pi * 30);
                          return DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(radius),
                              boxShadow: [
                                BoxShadow(
                                  color: glow.withValues(alpha: 0.3 + 0.2 * breath),
                                  blurRadius: size * (0.3 + 0.1 * breath),
                                  spreadRadius: size * 0.02,
                                ),
                              ],
                            ),
                            child: child,
                          );
                        },
                      ),
                      // The reflection: the cover upside down, fading out fast.
                      SizedBox(
                        width: size,
                        height: size * 0.22,
                        child: ClipRect(
                          child: OverflowBox(
                            alignment: Alignment.topCenter,
                            maxHeight: size,
                            child: ShaderMask(
                              blendMode: BlendMode.dstIn,
                              shaderCallback: (r) => LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Colors.white.withValues(alpha: 0.28), Colors.transparent],
                                stops: const [0, 0.22],
                              ).createShader(r),
                              child: Transform.flip(flipY: true, child: art),
                            ),
                          ),
                        ),
                      ),
                      Transform.translate(
                        offset: Offset(0, -size * 0.1),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: Space.x3),
                          child: Column(
                            children: [
                              _TitleBlock(track: track, size: _fit(context, 0.075, 24, 40)),
                              const SizedBox(height: Space.lg),
                              _KineticLine(
                                track: track,
                                fontSize: _fit(context, 0.05, 18, 28),
                                color: accent,
                                previous: false,
                                next: false,
                                maxLines: 2,
                                weight: FontWeight.w700,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        _Progress(color: accent),
      ],
    );
  }
}

// ---------- Turntable ----------

/// Turntable: a big record that spins while the song plays, the arm swinging in to play it
/// and out when it stops; the line being sung under it.
class _TurntableDesign extends ConsumerWidget {
  const _TurntableDesign({required this.track, required this.clock});
  final Track track;
  final bool clock;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = _accent(ref, track);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _topClock(clock),
        Expanded(
          flex: 5,
          child: LayoutBuilder(
            builder: (context, box) {
              final size = math.min(box.maxWidth * 0.98, box.maxHeight * 0.96);
              return Center(
                child: _Turntable(track: track, size: size, accent: accent),
              );
            },
          ),
        ),
        Expanded(
          flex: 3,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.x3),
            child: Center(
              child: SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                child: _KineticLine(
                  track: track,
                  fontSize: _fit(context, 0.07, 22, 40),
                  color: accent,
                  previous: false,
                  maxLines: 2,
                  fallback: _TitleBlock(track: track),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.x3, 0, Space.x3, Space.lg),
          child: Text(
            '${track.title}  ·  ${track.artist}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: context.text.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.45)),
          ),
        ),
      ],
    );
  }
}

class _Turntable extends ConsumerWidget {
  const _Turntable({required this.track, required this.size, required this.accent});
  final Track track;
  final double size;
  final Color accent;

  /// Turns per [AmbientScene.cycle] (4 minutes): 33⅓ a minute, like the real thing.
  static const _turns = 133;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scene = AmbientScene.of(context);
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    final record = size * 0.86;
    final label = record * 0.4;
    final disc = Stack(
      alignment: Alignment.center,
      children: [
        CustomPaint(size: Size.square(record), painter: _GroovesPainter(accent)),
        ClipOval(
          child: Artwork(coverId: track.coverId, size: label, radius: 0, seed: track.album),
        ),
        Container(
          width: record * 0.03,
          height: record * 0.03,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFF2A2A2E),
            border: Border.all(color: Colors.white.withValues(alpha: 0.3), width: 1),
          ),
        ),
      ],
    );
    return Semantics(
      image: true,
      label: '${track.album} on a turntable',
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          children: [
            // The record, a little to the left, so the arm has room.
            Positioned(
              left: 0,
              top: (size - record) / 2,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [BoxShadow(color: accent.withValues(alpha: 0.25), blurRadius: record * 0.2)],
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    AnimatedBuilder(
                      animation: scene.cycle,
                      child: disc,
                      builder: (context, child) =>
                          Transform.rotate(angle: scene.cycle.value * 2 * math.pi * _turns, child: child),
                    ),
                    // Light from above, still while the grooves turn under it, so the spin reads.
                    IgnorePointer(
                      child: Container(
                        width: record,
                        height: record,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: SweepGradient(
                            colors: [
                              Colors.transparent,
                              Colors.white.withValues(alpha: 0.1),
                              Colors.transparent,
                              Colors.transparent,
                              Colors.white.withValues(alpha: 0.07),
                              Colors.transparent,
                            ],
                            stops: const [0.05, 0.12, 0.2, 0.55, 0.62, 0.7],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // The arm: swings onto the record when the song plays, back to its rest when not.
            Positioned.fill(
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: playing ? 1 : 0),
                duration: const Duration(milliseconds: 1400),
                curve: Curves.easeInOutCubic,
                builder: (context, t, _) => CustomPaint(painter: _ArmPainter(t, accent)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A black record: fine grooves, a few wider bands between tracks, a rim of light.
class _GroovesPainter extends CustomPainter {
  _GroovesPainter(this.accent);
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    canvas.drawCircle(c, r, Paint()..color = const Color(0xFF0B0B0D));
    final groove = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;
    var n = 0;
    for (var g = r * 0.23; g < r * 0.97; g += r * 0.014, n++) {
      final band = n % 17 == 0;
      groove
        ..strokeWidth = band ? 1.6 : 0.6
        ..color = Colors.white.withValues(alpha: band ? 0.02 : 0.045 + 0.02 * (n % 3 == 0 ? 1 : 0));
      canvas.drawCircle(c, g, groove);
    }
    // A coloured shimmer in one quarter, like light catching vinyl.
    canvas.drawCircle(
      c,
      r * 0.97,
      Paint()
        ..shader = SweepGradient(
          colors: [Colors.transparent, accent.withValues(alpha: 0.12), Colors.transparent],
          stops: const [0.3, 0.38, 0.46],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
    canvas.drawCircle(
      c,
      r - 0.75,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Colors.white.withValues(alpha: 0.14),
    );
  }

  @override
  bool shouldRepaint(_GroovesPainter old) => old.accent != accent;
}

/// The tone arm, pivoting at the top right: [t] 0 = at rest beside the record, 1 = playing.
class _ArmPainter extends CustomPainter {
  _ArmPainter(this.t, this.accent);
  final double t;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final pivot = Offset(s * 0.9, s * 0.12);
    // Rest: hanging down beside the record; playing: swung in over its grooves.
    final angle = math.pi / 2 - 0.1 + t * 0.55;
    final len = s * 0.62;
    final elbow = pivot + Offset(math.cos(angle), math.sin(angle)) * len;
    final headAngle = angle + 0.45;
    final head = elbow + Offset(math.cos(headAngle), math.sin(headAngle)) * s * 0.09;
    final arm = Paint()
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    // Shadow, then the arm itself.
    canvas.drawPath(
      Path()
        ..moveTo(pivot.dx + 4, pivot.dy + 6)
        ..lineTo(elbow.dx + 4, elbow.dy + 6)
        ..lineTo(head.dx + 4, head.dy + 6),
      arm
        ..strokeWidth = s * 0.022
        ..color = Colors.black.withValues(alpha: 0.6)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    arm
      ..maskFilter = null
      ..strokeWidth = s * 0.016
      ..shader = const LinearGradient(colors: [Color(0xFF8A8A90), Color(0xFF3A3A40)])
          .createShader(Rect.fromPoints(pivot, head));
    canvas.drawPath(
      Path()
        ..moveTo(pivot.dx, pivot.dy)
        ..lineTo(elbow.dx, elbow.dy)
        ..lineTo(head.dx, head.dy),
      arm,
    );
    // The headshell, its tip lit in the cover's colour while it plays.
    canvas.save();
    canvas.translate(head.dx, head.dy);
    canvas.rotate(headAngle);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(-s * 0.01, -s * 0.022, s * 0.06, s * 0.044), Radius.circular(s * 0.008)),
      Paint()..color = const Color(0xFF55555B),
    );
    canvas.drawCircle(
      Offset(s * 0.055, 0),
      s * 0.008,
      Paint()
        ..color = accent.withValues(alpha: 0.3 + 0.7 * t)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 3 * t + 0.5),
    );
    canvas.restore();
    // The pivot.
    canvas.drawCircle(pivot, s * 0.05, Paint()..color = const Color(0xFF1C1C20));
    canvas.drawCircle(
      pivot,
      s * 0.05,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.withValues(alpha: 0.18),
    );
    canvas.drawCircle(pivot, s * 0.018, Paint()..color = const Color(0xFF6A6A70));
  }

  @override
  bool shouldRepaint(_ArmPainter old) => old.t != t || old.accent != accent;
}

// ---------- Minimal ----------

/// Minimal: only the line being sung, as big as the screen allows, left-aligned; a hairline.
class _MinimalDesign extends ConsumerWidget {
  const _MinimalDesign({required this.track, required this.clock});
  final Track track;
  final bool clock;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = _accent(ref, track);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _topClock(clock),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.xxl),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                child: _KineticLine(
                  track: track,
                  fontSize: _fit(context, 0.145, 40, 92),
                  color: Colors.white,
                  align: TextAlign.left,
                  previous: false,
                  maxLines: 5,
                  fallback: Text(
                    track.title,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.display.copyWith(
                      fontSize: _fit(context, 0.13, 36, 84),
                      fontWeight: FontWeight.w900,
                      height: 1.05,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        _Progress(color: accent, height: 1.5, padding: const EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.lg)),
      ],
    );
  }
}
