// The ambient display (Android): for when the phone lies on the table while it plays. True
// black, so an OLED screen lights only what is drawn. It comes in several designs
// ([AmbientDesign], drawn in ambient_designs.dart): huge lyrics in the cover's colour, clouds
// of the cover's colours, a visualizer ring, a giant clock, the cover on its reflection, a
// turntable, or just the line being sung. The first time it opens, every design plays side by
// side to pick from (ambient_picker.dart); after that a sideways swipe, or the arrows a tap
// shows, changes it. It keeps the screen on, stays up over the lock screen (press power, wake
// the phone and it is still there), turns the screen down after a while without a touch, and
// drifts a few pixels now and then so nothing burns in. A tap wakes it and shows the way out.
//
// Android does not let apps draw on the real always-on display (that belongs to the system),
// so this is the closest thing: the app's own screen, as dark and quiet as one.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/window_mode.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/visualizer/playback_clock.dart';
import '../../core/widgets/widgets.dart';
import 'ambient_designs.dart';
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
  /// One slow cycle that every idle motion (float, clouds, drift, the record's turn) is a
  /// harmonic of. It runs while the song plays and is the display's only ticker.
  late final AnimationController _cycle = AnimationController(vsync: this, duration: const Duration(minutes: 4));

  /// The song position (ms), moved on every frame of [_cycle] for the word-by-word fill.
  final _position = ValueNotifier<double>(0);
  final _clock = PlaybackClock();
  Timer? _dimTimer;
  Timer? _chromeTimer;
  bool _dimmed = false;
  bool _chrome = true;
  late final AmbientPrefs _prefs = ref.read(ambientPrefsProvider);

  /// Every design side by side (the first time, or from the switcher).
  late bool _gallery = !_prefs.introduced;

  @override
  void initState() {
    super.initState();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    unawaited(WindowMode.setKeepScreenOn(true));
    if (_prefs.overLockScreen) unawaited(WindowMode.setShowWhenLocked(true));
    final p = ref.read(playerPositionProvider);
    final playing = ref.read(playerProvider).playing;
    _clock.update(p.position, playing: playing, duration: p.duration);
    _position.value = _clock.now() * 1000;
    _cycle.addListener(() => _position.value = _clock.now() * 1000);
    _wake();
    if (playing) _cycle.repeat();
  }

  @override
  void dispose() {
    _dimTimer?.cancel();
    _chromeTimer?.cancel();
    _cycle.dispose();
    _position.dispose();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    unawaited(WindowMode.setKeepScreenOn(false));
    unawaited(WindowMode.setShowWhenLocked(false));
    unawaited(WindowMode.setScreenBrightness(null));
    super.dispose();
  }

  /// A touch: full brightness, the buttons for a few seconds, and the dim timer again (not
  /// while the designs are side by side).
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
    if (_prefs.dim && !_gallery) {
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

  /// The gallery closed: keep [design] (null: the one there was) and never open it unasked.
  void _picked(AmbientDesign? design) {
    final p = ref.read(ambientPrefsProvider);
    ref.read(ambientPrefsProvider.notifier).set(p.copyWith(design: design, introduced: true));
    setState(() => _gallery = false);
    _wake();
  }

  void _leave() => context.canPop() ? context.pop() : context.go(AppRoutes.home);

  @override
  Widget build(BuildContext context) {
    ref.listen(playerProvider.select((s) => s.playing), (_, playing) {
      final p = ref.read(playerPositionProvider);
      _clock.update(p.position, playing: playing, duration: p.duration);
      _position.value = _clock.now() * 1000;
      if (playing && !_cycle.isAnimating) _cycle.repeat();
      if (!playing) _cycle.stop();
    });
    ref.listen(playerPositionProvider, (_, p) {
      _clock.update(p.position, playing: ref.read(playerProvider).playing, duration: p.duration);
      if (!_cycle.isAnimating) _position.value = _clock.now() * 1000;
    });
    ref.listen(currentTrackProvider.select((t) => t?.id), (_, _) => _clock.reset());
    final design = ref.watch(ambientPrefsProvider.select((p) => p.design));
    final clock = ref.watch(ambientPrefsProvider.select((p) => p.clock));
    final track = ref.watch(currentTrackProvider);
    // Always the dark theme on true black, whatever the app's theme is.
    return Theme(
      data: MesicTheme.dark(trueBlack: true),
      child: Builder(
        builder: (context) => AmbientScene(
          cycle: _cycle,
          position: _position,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: _gallery
                ? AmbientGallery(initial: design, track: track, clock: clock, onDone: _picked)
                : Listener(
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
                                  duration: const Duration(milliseconds: 700),
                                  switchInCurve: Motion.soft,
                                  transitionBuilder: (child, anim) => FadeTransition(
                                    opacity: anim,
                                    child: ScaleTransition(
                                      scale: Tween(begin: 0.94, end: 1.0).animate(anim),
                                      child: child,
                                    ),
                                  ),
                                  child: KeyedSubtree(
                                    key: ValueKey(design),
                                    child: AmbientDesignView(design: design, track: track, clock: clock),
                                  ),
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
                                            onAll: () {
                                              setState(() => _gallery = true);
                                              _dimTimer?.cancel();
                                            },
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
