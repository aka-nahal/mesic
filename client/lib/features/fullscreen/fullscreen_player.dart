// The full-screen player: a dark stage over the whole app with the song's artwork, its title,
// lyrics or what's next, and visuals that move with the music. Controls fade away while it
// plays. It lives at the top of the shell (not a route), so the router never changes.
//
//   backdrop (artwork colours, or the Aurora shader) · vignette · visualizer · artwork and text
//   · top bar · dock · a thin progress line while the controls are hidden
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/system_accent.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/theme_settings.dart';
import '../../core/theme/tokens.dart';
import '../../core/visualizer/signal.dart';
import '../../core/visualizer/styles/aurora_painter.dart';
import '../../core/visualizer/visualizer_providers.dart';
import '../../core/visualizer/visualizer_settings.dart';
import '../../core/visualizer/visualizer_view.dart';
import '../../core/widgets/widgets.dart';
import 'fullscreen_controller.dart';
import 'idle_chrome.dart';
import 'stage_content.dart';
import 'stage_dock.dart';
import 'stage_geometry.dart';
import 'style_picker.dart';

/// Above the whole shell. Fades the stage in and out, tells the shell when it is fully covered,
/// and enters on its own when an Android phone turns sideways in Now Playing.
class FullscreenHost extends ConsumerStatefulWidget {
  const FullscreenHost({super.key});

  @override
  ConsumerState<FullscreenHost> createState() => _FullscreenHostState();
}

class _FullscreenHostState extends ConsumerState<FullscreenHost> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(
    vsync: this,
    duration: Motion.slow,
    reverseDuration: Motion.medium,
  )..addStatusListener(_status);
  late final _curve = CurvedAnimation(parent: _a, curve: Motion.emphasized, reverseCurve: Curves.easeIn);
  Orientation? _orientation;

  @override
  void initState() {
    super.initState();
    ref.listenManual(fullscreenProvider.select((s) => s.on), (_, on) => _animate(on));
    if (ref.read(fullscreenProvider).on) _a.value = 1;
  }

  @override
  void dispose() {
    _curve.dispose();
    _a.dispose();
    super.dispose();
  }

  void _animate(bool on) {
    if (!mounted) return;
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    const quick = Duration(milliseconds: 160);
    _a.duration = reduce ? quick : Motion.slow;
    _a.reverseDuration = reduce ? quick : Motion.medium;
    if (on) {
      // A text field left focused under the stage would swallow the stage's keys (Esc too).
      FocusManager.instance.primaryFocus?.unfocus();
      _a.forward();
    } else {
      ref.read(fullscreenCoversShellProvider.notifier).set(false);
      _a.reverse();
    }
    setState(() {});
  }

  void _status(AnimationStatus s) {
    if (!mounted) return;
    if (s == AnimationStatus.completed) ref.read(fullscreenCoversShellProvider.notifier).set(true);
    if (s == AnimationStatus.dismissed) setState(() {});
  }

  /// Android: turning to landscape with Now Playing open enters; turning back leaves.
  void _autoRotate(Orientation o) {
    final was = _orientation;
    _orientation = o;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android || was == null || was == o) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final fs = ref.read(fullscreenProvider);
      final fsn = ref.read(fullscreenProvider.notifier);
      if (o == Orientation.landscape && !fs.on && ref.read(nowPlayingPanelProvider)) {
        if (ref.read(currentTrackProvider) != null) fsn.enter(auto: true);
      } else if (o == Orientation.portrait && fs.on && fs.auto) {
        fsn.exit();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    _autoRotate(MediaQuery.orientationOf(context));
    final on = ref.watch(fullscreenProvider.select((s) => s.on));
    if (!on && _a.isDismissed) return const SizedBox.shrink();
    final reduce = MediaQuery.disableAnimationsOf(context);
    return FadeTransition(
      opacity: _curve,
      child: _Stage(enter: reduce ? kAlwaysCompleteAnimation : _curve),
    );
  }
}

class _Stage extends ConsumerStatefulWidget {
  const _Stage({required this.enter});

  /// 0 → 1 while fading in: the content rises 2 % and the artwork grows from 96 %.
  final Animation<double> enter;

  @override
  ConsumerState<_Stage> createState() => _StageState();
}

class _StageState extends ConsumerState<_Stage> {
  final _engine = VisualizerEngine();
  bool _picker = false;
  bool _pickerTop = false;

  @override
  void dispose() {
    _engine.dispose();
    super.dispose();
  }

  void _openPicker({bool top = false}) => setState(() {
    _pickerTop = top;
    _picker = !_picker || top != _pickerTop;
  });

  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(themeSettingsProvider);
    final accent = theme.dynamicColor ? ref.watch(systemAccentProvider).value : null;
    final dark = MesicTheme.dark(trueBlack: theme.trueBlack, accent: accent);
    final stageColor = theme.trueBlack ? Colors.black : const Color(0xFF0B0B10);
    return Theme(
      data: dark,
      child: ShellInsets(
        bottom: 0,
        isDesktop: Breakpoints.isDesktop(context),
        pageColor: stageColor,
        child: Builder(builder: (context) => _body(context, stageColor)),
      ),
    );
  }

  Widget _body(BuildContext context, Color stageColor) {
    final fs = ref.watch(fullscreenProvider);
    final settings = ref.watch(visualizerSettingsProvider);
    final track = ref.watch(currentTrackProvider);
    final playing = ref.watch(visualPlayingProvider);
    final powerSave = ref.watch(powerSaveProvider);
    final program = ref.watch(auroraProgramProvider).value;
    final calm = calmOf(context, settings);
    final hasLyrics = stageHasLyrics(ref, track);
    final desktop =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.linux ||
            defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.macOS);
    final style = settings.style;
    final auroraLive = settings.on && style == VisualizerStyle.aurora && program != null && !powerSave;

    return LayoutBuilder(
      builder: (context, box) {
        final size = box.biggest;
        final mode = StageGeometry.modeFor(size);
        final phone = mode == StageMode.phonePortrait || mode == StageMode.phoneLandscape;
        final focus = fs.lyrics && hasLyrics || phone && fs.upNext;
        final panel = fs.lyrics && hasLyrics
            ? StagePanel.lyrics
            : fs.upNext
            ? StagePanel.upNext
            : hasLyrics
            ? StagePanel.lyrics
            : StagePanel.none;
        final g = StageGeometry.compute(
          size,
          MediaQuery.paddingOf(context),
          lyricsFocus: focus,
          hasSide: !phone && panel != StagePanel.none,
          twoPanels: hasLyrics && !fs.upNext,
          textScale: MediaQuery.textScalerOf(context).scale(1),
          visuals: settings.on,
        );
        final dockPhone = g.phoneDock;

        Widget pickerLayer() {
          if (!_picker) return const SizedBox.shrink();
          final picker = StylePicker(
            onClose: () => setState(() => _picker = false),
            ambient: _engine.missing,
            columns: size.width < 480 ? 2 : 3,
          );
          final right = size.width - g.dock.right;
          if (_pickerTop && g.topBar != null) {
            return Positioned(right: right, top: g.topBar!.bottom + Space.sm, child: picker);
          }
          if (g.mode == StageMode.phoneLandscape) {
            // The dock sits low here: hang the picker from the top, scrolling if it's still too tall.
            final top = MediaQuery.paddingOf(context).top + Space.sm;
            return Positioned(
              right: right,
              top: top,
              bottom: Space.sm,
              child: Align(
                alignment: Alignment.topRight,
                child: SingleChildScrollView(child: picker),
              ),
            );
          }
          return Positioned(
            right: dockPhone ? null : right,
            left: dockPhone ? 0 : null,
            bottom: size.height - g.dock.top + Space.md,
            child: dockPhone
                ? SizedBox(
                    width: size.width,
                    child: Center(child: picker),
                  )
                : picker,
          );
        }

        final content = StageContent(
          geometry: g,
          track: track,
          engine: _engine,
          pulse: settings.on && style == VisualizerStyle.halo && !calm,
          panel: panel,
        );

        return IdleChrome(
          active: playing && track != null,
          hold: _picker,
          touch: !desktop,
          hideAfter: Duration(seconds: desktop ? 3 : 4),
          child: Material(
            color: stageColor,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 0 Backdrop.
                // It only drifts while music plays: a paused stage draws no frames.
                if (!auroraLive)
                  RepaintBoundary(
                    child: ArtworkBackdrop(coverId: track?.coverId, intensity: 0.92, animate: playing && !powerSave),
                  ),
                // Background gestures: double-click leaves (desktop); a tap shows/hides the controls (phone).
                Builder(
                  builder: (context) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onDoubleTap: desktop ? () => ref.read(fullscreenProvider.notifier).exit() : null,
                    onTap: desktop ? null : () => IdleChrome.toggle(context),
                  ),
                ),
                // 1 Vignette (+ the Aurora shader below it).
                if (auroraLive)
                  IgnorePointer(
                    child: VisualizerView(style: style, focus: g.art, engine: _engine),
                  ),
                const IgnorePointer(child: _Vignette()),
                // 2 Visualizer.
                if (settings.on && !auroraLive)
                  IgnorePointer(
                    child: VisualizerView(
                      style: style,
                      focus: g.art,
                      avoid: g.meta,
                      bounds: Rect.fromLTRB(0, g.topBar?.bottom ?? 0, size.width, g.dock.top),
                      text: [
                        g.meta,
                        if (g.side != null && track != null && panel != StagePanel.none) g.side!,
                        if (g.side2 != null && track != null) g.side2!,
                      ],
                      engine: _engine,
                      intensity: g.focus ? 0.55 : 1,
                    ),
                  ),
                // A soft shade behind a title that sits over the visuals.
                if (settings.on && g.centered && !auroraLive)
                  Positioned.fromRect(
                    rect: Rect.fromCenter(
                      center: g.meta.center,
                      width: math.min(g.meta.width, g.titleSize * 16),
                      height: g.meta.height * 0.8,
                    ),
                    child: const IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.all(Radius.circular(80)),
                          boxShadow: [BoxShadow(color: Color(0x73000000), blurRadius: 56, spreadRadius: 8)],
                        ),
                      ),
                    ),
                  ),
                // 3 Artwork, title, lyrics / up next.
                RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: widget.enter,
                    builder: (context, child) => Transform.translate(
                      offset: Offset(0, size.height * 0.02 * (1 - widget.enter.value)),
                      child: Transform.scale(scale: 0.96 + 0.04 * widget.enter.value, child: child),
                    ),
                    child: content,
                  ),
                ),
                // 4 Top bar.
                if (g.topBar != null)
                  Positioned.fromRect(
                    rect: g.topBar!,
                    child: ChromeFade(
                      child: StageTopBar(
                        engine: _engine,
                        onStyle: () => _openPicker(top: true),
                        showVisualOptions: !dockPhone,
                        touch: g.phone,
                      ),
                    ),
                  )
                else
                  Positioned(
                    top: g.meta.top - 4,
                    right: size.width - g.dock.right,
                    child: const ChromeFade(child: ExitFullscreenButton(size: 40, touch: true)),
                  ),
                // 5 Dock.
                Positioned.fromRect(
                  rect: g.dock,
                  child: ChromeFade(
                    child: StageDock(geometry: g, engine: _engine, onStyle: _openPicker, hasLyrics: hasLyrics),
                  ),
                ),
                // 6 Progress while the controls are hidden.
                const Positioned(left: 0, right: 0, bottom: 0, child: AmbientProgress()),
                pickerLayer(),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Darker corners, and a darker floor under the dock while it shows.
class _Vignette extends StatelessWidget {
  const _Vignette();

  @override
  Widget build(BuildContext context) {
    final chrome = IdleChrome.visibleOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              radius: 1.05,
              colors: [Color(0x00000000), Color(0x00000000), Color(0x73000000)],
              stops: [0, 0.55, 1],
            ),
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: FractionallySizedBox(
            heightFactor: 0.34,
            widthFactor: 1,
            child: AnimatedContainer(
              duration: chrome ? Motion.fast : Motion.slow,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [const Color(0x00000000), Color.fromRGBO(0, 0, 0, chrome ? 0.55 : 0.25)],
                ),
              ),
            ),
          ),
        ),
        Align(
          alignment: Alignment.topCenter,
          child: FractionallySizedBox(
            heightFactor: 0.16,
            widthFactor: 1,
            child: AnimatedOpacity(
              opacity: chrome ? 1 : 0,
              duration: chrome ? Motion.fast : Motion.slow,
              child: const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x59000000), Color(0x00000000)],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
