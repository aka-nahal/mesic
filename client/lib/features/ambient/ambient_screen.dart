// The ambient display (Android): for when the phone lies on the table while it plays. True
// black, so an OLED screen lights only the words and the cover. It comes in several designs
// ([AmbientDesign]): big synced lyrics with the floating cover, a large clock, the cover in its
// own glow, the cover as a turning record, or just the line being sung; swipe sideways (or use
// the arrows a tap shows) to change it. It keeps the screen on, stays up over the lock screen (press power, wake the phone and
// it is still there), turns the screen down after a while without a touch, and drifts a few
// pixels now and then so nothing burns in. A tap wakes it and shows the way out.
//
// Android does not let apps draw on the real always-on display (that belongs to the system),
// so this is the closest thing: the app's own screen, as dark and quiet as one.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/platform/window_mode.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import '../now_playing/lyrics_view.dart';
import 'ambient_picker.dart';
import 'ambient_prefs.dart';

/// How long without a touch before the screen turns down.
const ambientDimAfter = Duration(seconds: 20);

/// The window brightness while dimmed (0..1).
const ambientDimLevel = 0.04;

class AmbientScreen extends ConsumerStatefulWidget {
  const AmbientScreen({super.key});

  @override
  ConsumerState<AmbientScreen> createState() => _AmbientScreenState();
}

class _AmbientScreenState extends ConsumerState<AmbientScreen> with SingleTickerProviderStateMixin {
  /// One slow cycle that every idle motion (float, breath, drift, the record's turn) is a
  /// harmonic of.
  late final AnimationController _cycle = AnimationController(vsync: this, duration: const Duration(minutes: 4));
  Timer? _dimTimer;
  Timer? _chromeTimer;
  bool _dimmed = false;
  bool _chrome = true;
  late final AmbientPrefs _prefs = ref.read(ambientPrefsProvider);

  @override
  void initState() {
    super.initState();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    unawaited(WindowMode.setKeepScreenOn(true));
    if (_prefs.overLockScreen) unawaited(WindowMode.setShowWhenLocked(true));
    _wake();
    if (ref.read(playerProvider).playing) _cycle.repeat();
  }

  @override
  void dispose() {
    _dimTimer?.cancel();
    _chromeTimer?.cancel();
    _cycle.dispose();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    unawaited(WindowMode.setKeepScreenOn(false));
    unawaited(WindowMode.setShowWhenLocked(false));
    unawaited(WindowMode.setScreenBrightness(null));
    super.dispose();
  }

  /// A touch: full brightness, the buttons for a few seconds, and the dim timer again.
  void _wake() {
    if (_dimmed) unawaited(WindowMode.setScreenBrightness(null));
    setState(() {
      _dimmed = false;
      _chrome = true;
    });
    _chromeTimer?.cancel();
    _chromeTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _chrome = false);
    });
    _dimTimer?.cancel();
    if (_prefs.dim) {
      _dimTimer = Timer(ambientDimAfter, () {
        if (!mounted) return;
        setState(() => _dimmed = true);
        unawaited(WindowMode.setScreenBrightness(ambientDimLevel));
      });
    }
  }

  /// Moves [step] designs along and keeps the choice.
  void _shift(int step) {
    final n = ref.read(ambientPrefsProvider.notifier);
    final p = ref.read(ambientPrefsProvider);
    n.set(p.copyWith(design: p.design.shift(step)));
    unawaited(HapticFeedback.selectionClick());
    _wake();
  }

  void _leave() => context.canPop() ? context.pop() : context.go(AppRoutes.home);

  Widget _design(AmbientDesign d, Track? track, bool synced, bool clock) {
    if (track == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (d == AmbientDesign.clock) const Expanded(child: Center(child: _Clock(big: true))),
          if (d != AmbientDesign.clock) ...[if (clock) const _Clock(), const Expanded(child: _Idle())],
        ],
      );
    }
    return switch (d) {
      AmbientDesign.lyrics => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (clock) const _Clock(),
          Expanded(
            child: synced ? _WithLyrics(track: track, cycle: _cycle) : _CoverOnly(track: track, cycle: _cycle),
          ),
          const _Progress(),
        ],
      ),
      AmbientDesign.clock => _ClockDesign(track: track, cycle: _cycle),
      AmbientDesign.cover => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (clock) const _Clock(),
          Expanded(
            child: _CoverDesign(track: track, cycle: _cycle),
          ),
          const _Progress(),
        ],
      ),
      AmbientDesign.disc => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (clock) const _Clock(),
          Expanded(
            child: _DiscDesign(track: track, cycle: _cycle),
          ),
          const _Progress(),
        ],
      ),
      AmbientDesign.minimal => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (clock) const _Clock(compact: true),
          Expanded(child: _MinimalDesign(track: track)),
          const _Progress(thin: true),
        ],
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(playerProvider.select((s) => s.playing), (_, playing) {
      if (playing && !_cycle.isAnimating) _cycle.repeat();
      if (!playing) _cycle.stop();
    });
    final design = ref.watch(ambientPrefsProvider.select((p) => p.design));
    final clock = ref.watch(ambientPrefsProvider.select((p) => p.clock));
    final track = ref.watch(currentTrackProvider);
    final lyrics = track == null ? null : ref.watch(lyricsProvider(track.id)).value;
    final synced = lyrics != null && isSynced(lyrics);
    // Always the dark theme on true black, whatever the app's theme is.
    return Theme(
      data: MesicTheme.dark(trueBlack: true),
      child: Builder(
        builder: (context) => Scaffold(
          backgroundColor: Colors.black,
          body: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _wake(),
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              // A sideways swipe changes the design.
              onHorizontalDragEnd: (d) {
                final v = d.primaryVelocity ?? 0;
                if (v.abs() > 250) _shift(v < 0 ? 1 : -1);
              },
              child: AnimatedOpacity(
                // Dimmed: the window's brightness drops, and the picture a little too.
                opacity: _dimmed ? 0.72 : 1,
                duration: const Duration(seconds: 2),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _Drift(
                      cycle: _cycle,
                      child: SafeArea(
                        child: AnimatedSwitcher(
                          duration: Motion.slow,
                          switchInCurve: Motion.soft,
                          transitionBuilder: (child, anim) => FadeTransition(
                            opacity: anim,
                            child: ScaleTransition(scale: Tween(begin: 0.97, end: 1.0).animate(anim), child: child),
                          ),
                          child: KeyedSubtree(key: ValueKey(design), child: _design(design, track, synced, clock)),
                        ),
                      ),
                    ),
                    SafeArea(
                      child: AnimatedOpacity(
                        opacity: _chrome ? 1 : 0,
                        duration: Motion.medium,
                        child: IgnorePointer(
                          ignoring: !_chrome,
                          child: Stack(
                            children: [
                              Align(
                                alignment: Alignment.topRight,
                                child: Padding(
                                  padding: const EdgeInsets.all(Space.md),
                                  child: CircleIconButton(
                                    icon: Icons.close_rounded,
                                    tooltip: 'Leave',
                                    onPressed: _leave,
                                  ),
                                ),
                              ),
                              Align(
                                alignment: Alignment.bottomCenter,
                                child: Padding(
                                  padding: const EdgeInsets.only(bottom: Space.x4),
                                  child: AmbientDesignSwitcher(
                                    design: design,
                                    onPrevious: () => _shift(-1),
                                    onNext: () => _shift(1),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Moves everything a few pixels along a slow loop, so no pixel stays lit in one place.
class _Drift extends StatelessWidget {
  const _Drift({required this.cycle, required this.child});
  final Animation<double> cycle;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: cycle,
    child: child,
    builder: (context, child) {
      final a = cycle.value * 2 * math.pi;
      return Transform.translate(offset: Offset(math.sin(a) * 8, math.sin(a * 2 + 1) * 6), child: child);
    },
  );
}

/// The time and date. [big]: the Clock design's centrepiece; [compact]: one small line.
class _Clock extends StatefulWidget {
  const _Clock({this.big = false, this.compact = false});
  final bool big;
  final bool compact;

  @override
  State<_Clock> createState() => _ClockState();
}

class _ClockState extends State<_Clock> {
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
    final time = '${use24 ? h.toString().padLeft(2, '0') : h}:${_now.minute.toString().padLeft(2, '0')}';
    final date = '${_days[_now.weekday - 1]}, ${_now.day} ${_months[_now.month - 1]}';
    final t = context.text;
    if (widget.big) {
      final wide = MediaQuery.sizeOf(context).width > 700;
      return Semantics(
        label: '$time, $date',
        child: ExcludeSemantics(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                time,
                style: t.display.copyWith(
                  fontSize: wide ? 150 : 104,
                  fontWeight: FontWeight.w200,
                  letterSpacing: -4,
                  height: 1,
                  color: Colors.white.withValues(alpha: 0.72),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: Space.md),
              Text(
                date.toUpperCase(),
                style: t.overline.copyWith(letterSpacing: 3, color: Colors.white.withValues(alpha: 0.42)),
              ),
            ],
          ),
        ),
      );
    }
    if (widget.compact) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(Space.x3, Space.xl, Space.x3, 0),
        child: Text(
          '$time  ·  $date',
          textAlign: TextAlign.center,
          style: t.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.38)),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.x3, Space.xl, Space.x3, Space.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            time,
            style: t.display.copyWith(
              fontSize: 44,
              fontWeight: FontWeight.w300,
              color: Colors.white.withValues(alpha: 0.55),
              height: 1,
            ),
          ),
          const SizedBox(height: Space.xs),
          Text(date, style: t.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.4))),
        ],
      ),
    );
  }
}

/// The cover floating on its glow: it rises and falls, sways, and breathes slowly.
class _FloatingCover extends ConsumerWidget {
  const _FloatingCover({required this.track, required this.size, required this.cycle});
  final Track track;
  final double size;
  final Animation<double> cycle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = ref.watch(artworkPaletteProvider(track.coverId)).value ?? ArtworkPalette.brand;
    final glow = palette.glow(Brightness.dark);
    final radius = size * 0.1;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 900),
      switchInCurve: Motion.soft,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(scale: Tween(begin: 0.92, end: 1.0).animate(anim), child: child),
      ),
      child: AnimatedBuilder(
        key: ValueKey(track.coverId ?? track.id),
        animation: cycle,
        child: Artwork(coverId: track.coverId, size: size, radius: radius, seed: track.album),
        builder: (context, child) {
          final a = cycle.value * 2 * math.pi;
          final breath = 0.5 + 0.5 * math.sin(a * 30); // about 8 s
          return Transform.translate(
            offset: Offset(math.sin(a * 4) * size * 0.025, math.sin(a * 6) * size * 0.035),
            child: Transform.rotate(
              angle: math.sin(a * 3) * 0.012,
              child: Transform.scale(
                scale: 1 + 0.018 * breath,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(radius),
                    boxShadow: [
                      BoxShadow(
                        color: glow.withValues(alpha: 0.22 + 0.18 * breath),
                        blurRadius: size * (0.28 + 0.08 * breath),
                        spreadRadius: size * 0.02,
                      ),
                    ],
                  ),
                  child: child,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _TitleBlock extends StatelessWidget {
  const _TitleBlock({required this.track, this.center = false, this.large = false});
  final Track track;
  final bool center;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: [
        Text(
          track.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: center ? TextAlign.center : TextAlign.start,
          style: (large ? t.titleLarge : t.bodyStrong).copyWith(color: Colors.white.withValues(alpha: 0.88)),
        ),
        const SizedBox(height: 2),
        Text(
          track.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: center ? TextAlign.center : TextAlign.start,
          style: t.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.5)),
        ),
      ],
    );
  }
}

/// Synced lyrics: big lines filling as they are sung, the floating cover and song under them.
class _WithLyrics extends StatelessWidget {
  const _WithLyrics({required this.track, required this.cycle});
  final Track track;
  final Animation<double> cycle;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 700;
    final lyrics = LyricsView(
      key: ValueKey('ambient-lyrics${track.id}'),
      track: track,
      fontSize: wide ? 40 : 30,
      stage: true,
      showSource: false,
      padding: const EdgeInsets.symmetric(horizontal: Space.x3, vertical: Space.x4),
    );
    final cover = Row(
      children: [
        _FloatingCover(track: track, size: 72, cycle: cycle),
        const SizedBox(width: Space.lg),
        Expanded(child: _TitleBlock(track: track)),
      ],
    );
    return Column(
      children: [
        Expanded(child: lyrics),
        Padding(padding: const EdgeInsets.fromLTRB(Space.x3, Space.sm, Space.x3, Space.lg), child: cover),
      ],
    );
  }
}

/// No synced lyrics: the cover takes the middle of the screen.
class _CoverOnly extends StatelessWidget {
  const _CoverOnly({required this.track, required this.cycle});
  final Track track;
  final Animation<double> cycle;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final size = math.min(box.maxWidth * 0.62, box.maxHeight * 0.5);
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _FloatingCover(track: track, size: size, cycle: cycle),
            SizedBox(height: size * 0.18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.x3),
              child: _TitleBlock(track: track, center: true, large: true),
            ),
          ],
        ),
      );
    },
  );
}

class _Idle extends StatelessWidget {
  const _Idle();

  @override
  Widget build(BuildContext context) => Center(
    child: Text('Nothing is playing', style: context.text.body.copyWith(color: Colors.white.withValues(alpha: 0.4))),
  );
}

/// A hairline of how far the song has got. [thin]: fainter still (Minimal).
class _Progress extends ConsumerWidget {
  const _Progress({this.thin = false});
  final bool thin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(playerPositionProvider);
    final total = p.duration.inMilliseconds;
    final f = total <= 0 ? 0.0 : (p.position.inMilliseconds / total).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.x3, 0, Space.x3, Space.lg),
      child: ClipRRect(
        borderRadius: Radii.circular(Radii.pill),
        child: SizedBox(
          height: thin ? 1.5 : 2,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: Colors.white.withValues(alpha: thin ? 0.08 : 0.12)),
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: f,
                child: ColoredBox(color: Colors.white.withValues(alpha: thin ? 0.35 : 0.5)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The line being sung (and the next, dimmer, when [next]), changing with a soft rise. Shows
/// [fallback] when the song has no synced lyrics.
class _CurrentLine extends ConsumerWidget {
  const _CurrentLine({
    required this.track,
    required this.fontSize,
    this.next = false,
    this.maxLines = 3,
    this.fallback = const SizedBox.shrink(),
  });
  final Track track;
  final double fontSize;
  final bool next;
  final int maxLines;
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = ref.watch(lyricsProvider(track.id)).value;
    if (l == null || !isSynced(l)) return fallback;
    final lines = displayLines(l.lines);
    final pos = ref.watch(playerPositionProvider.select((p) => p.position));
    final i = activeLineIndex(lines, pos, lead: const Duration(milliseconds: 180));
    String text(int at) => at < 0 || at >= lines.length ? '' : lines[at].text.trim();
    final now = text(i);
    final style = context.text.headline.copyWith(
      fontSize: fontSize,
      fontWeight: FontWeight.w800,
      height: 1.25,
      color: Colors.white.withValues(alpha: 0.9),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedSwitcher(
          duration: Motion.slow,
          switchInCurve: Motion.soft,
          transitionBuilder: (child, anim) => FadeTransition(
            opacity: anim,
            child: SlideTransition(
              position: Tween(begin: const Offset(0, 0.25), end: Offset.zero).animate(anim),
              child: child,
            ),
          ),
          child: Text(
            now.isEmpty ? '♪' : now,
            key: ValueKey(i),
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: style,
          ),
        ),
        if (next && text(i + 1).isNotEmpty) ...[
          const SizedBox(height: Space.md),
          AnimatedSwitcher(
            duration: Motion.slow,
            child: Text(
              text(i + 1),
              key: ValueKey(i + 1),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: style.copyWith(fontSize: fontSize * 0.72, color: Colors.white.withValues(alpha: 0.32)),
            ),
          ),
        ],
      ],
    );
  }
}

/// Clock: a large thin clock in the middle; the song, with the line being sung, at the foot.
class _ClockDesign extends StatelessWidget {
  const _ClockDesign({required this.track, required this.cycle});
  final Track track;
  final Animation<double> cycle;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Expanded(child: Center(child: _Clock(big: true))),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.x3),
        child: _CurrentLine(track: track, fontSize: 18, maxLines: 2),
      ),
      const SizedBox(height: Space.xl),
      Padding(
        padding: const EdgeInsets.fromLTRB(Space.x3, 0, Space.x3, Space.lg),
        child: Row(
          children: [
            _FloatingCover(track: track, size: 44, cycle: cycle),
            const SizedBox(width: Space.md),
            Expanded(child: _TitleBlock(track: track)),
          ],
        ),
      ),
      const _Progress(),
    ],
  );
}

/// A slow pool of the cover's colour behind it, fading to black well before the edges.
class _Glow extends ConsumerWidget {
  const _Glow({required this.track, required this.cycle, required this.child});
  final Track track;
  final Animation<double> cycle;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = ref.watch(artworkPaletteProvider(track.coverId)).value ?? ArtworkPalette.brand;
    final glow = palette.glow(Brightness.dark);
    return AnimatedBuilder(
      animation: cycle,
      child: child,
      builder: (context, child) {
        final breath = 0.5 + 0.5 * math.sin(cycle.value * 2 * math.pi * 24);
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(0, -0.2),
              radius: 0.75 + 0.05 * breath,
              colors: [
                glow.withValues(alpha: 0.16 + 0.06 * breath),
                Colors.black,
              ],
            ),
          ),
          child: child,
        );
      },
    );
  }
}

/// Cover: the cover large in a pool of its own colour, the song and the line being sung under it.
class _CoverDesign extends StatelessWidget {
  const _CoverDesign({required this.track, required this.cycle});
  final Track track;
  final Animation<double> cycle;

  @override
  Widget build(BuildContext context) => _Glow(
    track: track,
    cycle: cycle,
    child: LayoutBuilder(
      builder: (context, box) {
        final size = math.min(box.maxWidth * 0.74, box.maxHeight * 0.48);
        return Center(
          child: SingleChildScrollView(
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: Space.x3),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _FloatingCover(track: track, size: size, cycle: cycle),
                SizedBox(height: size * 0.16),
                _TitleBlock(track: track, center: true, large: true),
                const SizedBox(height: Space.xl),
                _CurrentLine(track: track, fontSize: 22, maxLines: 2),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Disc: the cover as the label of a record, turning while the song plays (it stops with it).
class _DiscDesign extends StatelessWidget {
  const _DiscDesign({required this.track, required this.cycle});
  final Track track;
  final Animation<double> cycle;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final size = math.min(box.maxWidth * 0.78, box.maxHeight * 0.5);
      return Center(
        child: SingleChildScrollView(
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: Space.x3),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _Disc(track: track, size: size, cycle: cycle),
              SizedBox(height: size * 0.12),
              _CurrentLine(
                track: track,
                fontSize: 24,
                next: true,
                maxLines: 2,
                fallback: _TitleBlock(track: track, center: true, large: true),
              ),
              const SizedBox(height: Space.lg),
              _SmallTitle(track: track),
            ],
          ),
        ),
      );
    },
  );
}

/// "Title · Artist" in one dim line (under the lyrics, when they take the big type).
class _SmallTitle extends ConsumerWidget {
  const _SmallTitle({required this.track});
  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = ref.watch(lyricsProvider(track.id)).value;
    if (l == null || !isSynced(l)) return const SizedBox.shrink();
    return Text(
      '${track.title}  ·  ${track.artist}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: context.text.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.45)),
    );
  }
}

class _Disc extends ConsumerWidget {
  const _Disc({required this.track, required this.size, required this.cycle});
  final Track track;
  final double size;
  final Animation<double> cycle;

  /// Turns per [cycle] (4 minutes): about 11 a minute, an unhurried spin.
  static const _turns = 45;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = ref.watch(artworkPaletteProvider(track.coverId)).value ?? ArtworkPalette.brand;
    final glow = palette.glow(Brightness.dark);
    final label = size * 0.58;
    final record = Stack(
      alignment: Alignment.center,
      children: [
        CustomPaint(size: Size.square(size), painter: _GroovesPainter()),
        ClipOval(
          child: Artwork(coverId: track.coverId, size: label, radius: 0, seed: track.album),
        ),
        // The spindle hole.
        Container(
          width: size * 0.045,
          height: size * 0.045,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.black,
            border: Border.all(color: Colors.white.withValues(alpha: 0.18), width: 1),
          ),
        ),
      ],
    );
    return Semantics(
      image: true,
      label: '${track.album} cover',
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: glow.withValues(alpha: 0.22), blurRadius: size * 0.22)],
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedBuilder(
              animation: cycle,
              child: record,
              builder: (context, child) => Transform.rotate(angle: cycle.value * 2 * math.pi * _turns, child: child),
            ),
            // A still sheen across the turning grooves, so the turn reads.
            IgnorePointer(
              child: Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: SweepGradient(
                    colors: [
                      Colors.transparent,
                      Colors.white.withValues(alpha: 0.07),
                      Colors.transparent,
                      Colors.transparent,
                      Colors.white.withValues(alpha: 0.05),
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
    );
  }
}

/// A near-black record with fine grooves (a slight ring of light at the rim).
class _GroovesPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    canvas.drawCircle(c, r, Paint()..color = const Color(0xFF0C0C0E));
    final groove = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;
    for (var g = r * 0.32; g < r * 0.97; g += r * 0.028) {
      groove.color = Colors.white.withValues(alpha: 0.035 + 0.02 * ((g / r * 37).floor() % 3 == 0 ? 1 : 0));
      canvas.drawCircle(c, g, groove);
    }
    canvas.drawCircle(
      c,
      r - 0.75,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Colors.white.withValues(alpha: 0.1),
    );
  }

  @override
  bool shouldRepaint(_GroovesPainter old) => false;
}

/// Minimal: only the line being sung, the next one faint under it (or the song, without lyrics).
class _MinimalDesign extends StatelessWidget {
  const _MinimalDesign({required this.track});
  final Track track;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 700;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.x3),
        child: _CurrentLine(
          track: track,
          fontSize: wide ? 46 : 34,
          next: true,
          maxLines: 4,
          fallback: _TitleBlock(track: track, center: true, large: true),
        ),
      ),
    );
  }
}
