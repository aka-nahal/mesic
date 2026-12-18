// The ambient display (Android): for when the phone lies on the table while it plays. True
// black, so an OLED screen lights only the words and the cover; the lyrics follow the song in
// big type, the cover floats and breathes in a glow of its own colour, and a dim clock sits on
// top. It keeps the screen on, stays up over the lock screen (press power, wake the phone and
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
  /// One slow cycle that every idle motion (float, breath, drift) is a harmonic of.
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

  /// A touch: full brightness, the close button for a few seconds, and the dim timer again.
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

  void _leave() => context.canPop() ? context.pop() : context.go(AppRoutes.home);

  @override
  Widget build(BuildContext context) {
    ref.listen(playerProvider.select((s) => s.playing), (_, playing) {
      if (playing && !_cycle.isAnimating) _cycle.repeat();
      if (!playing) _cycle.stop();
    });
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
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_prefs.clock) const _Clock(),
                          Expanded(
                            child: track == null
                                ? const _Idle()
                                : synced
                                ? _WithLyrics(track: track, cycle: _cycle)
                                : _CoverOnly(track: track, cycle: _cycle),
                          ),
                          if (track != null) const _Progress(),
                        ],
                      ),
                    ),
                  ),
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topRight,
                      child: AnimatedOpacity(
                        opacity: _chrome ? 1 : 0,
                        duration: Motion.medium,
                        child: IgnorePointer(
                          ignoring: !_chrome,
                          child: Padding(
                            padding: const EdgeInsets.all(Space.md),
                            child: CircleIconButton(icon: Icons.close_rounded, tooltip: 'Leave', onPressed: _leave),
                          ),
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

class _Clock extends StatefulWidget {
  const _Clock();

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
    final grey = Colors.white.withValues(alpha: 0.55);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.x3, Space.xl, Space.x3, Space.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            time,
            style: context.text.display.copyWith(fontSize: 44, fontWeight: FontWeight.w300, color: grey, height: 1),
          ),
          const SizedBox(height: Space.xs),
          Text(
            '${_days[_now.weekday - 1]}, ${_now.day} ${_months[_now.month - 1]}',
            style: context.text.bodySmall.copyWith(color: Colors.white.withValues(alpha: 0.4)),
          ),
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

/// A hairline of how far the song has got.
class _Progress extends ConsumerWidget {
  const _Progress();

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
          height: 2,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: Colors.white.withValues(alpha: 0.12)),
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: f,
                child: ColoredBox(color: Colors.white.withValues(alpha: 0.5)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
