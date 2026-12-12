// The stage's controls: the top bar ("Playing from", style, exit), the dock (progress and
// transport, one row on desktop, stacked on phones), and the thin progress line that stays when
// the controls fade.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/visualizer/signal.dart';
import '../../core/widgets/widgets.dart';
import '../now_playing/np_common.dart';
import '../now_playing/quality_chip.dart';
import '../social/connect/device_picker.dart';
import 'fullscreen_controller.dart';
import 'idle_chrome.dart';
import 'stage_geometry.dart';
import 'style_picker.dart';

/// Shows [AmbientPill] while the engine plays the ambient look because there is no analysis.
class AmbientBadge extends StatelessWidget {
  const AmbientBadge({super.key, required this.engine});
  final VisualizerEngine engine;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: engine.missingListenable,
    builder: (context, missing, _) =>
        AnimatedSwitcher(duration: Motion.medium, child: missing ? const AmbientPill() : const SizedBox.shrink()),
  );
}

class StageTopBar extends ConsumerWidget {
  const StageTopBar({
    super.key,
    required this.engine,
    required this.onStyle,
    required this.showVisualOptions,
    this.touch = false,
  });
  final VisualizerEngine engine;
  final VoidCallback onStyle;
  final bool showVisualOptions;

  /// Phones: 48 dp touch targets.
  final bool touch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final queue = ref.watch(playerProvider.select((s) => s.queue));
    final source = queueSource(queue);
    return Row(
      children: [
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(source.overline, style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.62))),
              const SizedBox(height: 2),
              Text(source.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.label),
            ],
          ),
        ),
        if (showVisualOptions) ...[
          AmbientBadge(engine: engine),
          const SizedBox(width: Space.sm),
          _StageButton(icon: Icons.auto_awesome_rounded, tooltip: 'Visualizer style (V)', onPressed: onStyle),
          const SizedBox(width: Space.xs),
        ],
        ExitFullscreenButton(touch: touch),
      ],
    );
  }
}

class ExitFullscreenButton extends ConsumerWidget {
  const ExitFullscreenButton({super.key, this.size = 44, this.touch = false});
  final double size;

  /// Pad the touch target to 48 dp.
  final bool touch;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _StageButton(
    icon: Icons.fullscreen_exit_rounded,
    tooltip: 'Exit full screen (Esc)',
    size: size,
    touch: touch,
    onPressed: () => ref.read(fullscreenProvider.notifier).exit(),
  );
}

/// Pads a small round button's touch target to 48 dp; taps around the circle count too.
class TouchTarget extends StatelessWidget {
  const TouchTarget({super.key, required this.onTap, required this.child});
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: kMinInteractiveDimension,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: onTap,
      child: Center(child: child),
    ),
  );
}

class _StageButton extends StatelessWidget {
  const _StageButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.size = 44,
    this.active = false,
    this.touch = false,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;
  final bool active;

  /// Phones: a 48 dp touch target around the smaller circle.
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final b = CircleIconButton(
      icon: icon,
      tooltip: tooltip,
      size: size,
      iconSize: size * 0.5,
      filled: true,
      active: active,
      color: Colors.white.withValues(alpha: active ? 0.16 : 0.08),
      iconColor: active ? context.colors.accentStrong : context.colors.textPrimary,
      onPressed: onPressed,
    );
    return touch && size < kMinInteractiveDimension ? TouchTarget(onTap: onPressed, child: b) : b;
  }
}

/// Progress and transport.
class StageDock extends ConsumerWidget {
  const StageDock({
    super.key,
    required this.geometry,
    required this.engine,
    required this.onStyle,
    required this.hasLyrics,
  });

  final StageGeometry geometry;
  final VisualizerEngine engine;
  final VoidCallback onStyle;
  final bool hasLyrics;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final g = geometry;
    if (g.mode == StageMode.phoneLandscape) return _landscape(context, ref);
    if (g.phoneDock) return _phone(context, ref);
    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        const SizedBox(height: 28, child: SeekBar(timesInline: true, height: 28)),
        const SizedBox(height: Space.sm),
        SizedBox(height: 72, child: LayoutBuilder(builder: (context, box) => _row(context, ref, box.maxWidth))),
      ],
    );
  }

  /// One row: like and quality on the left, transport in the middle, the stage's buttons on the
  /// right. Where the row is short of room, buttons go in order of least use (volume slider,
  /// mute, shuffle and repeat, devices) before the quality chip would have to shorten its label.
  Widget _row(BuildContext context, WidgetRef ref, double width) {
    final q = ref.watch(currentQualityProvider);
    final switching = ref.watch(playerProvider.select((s) => s.switching));
    final chip = qualityChipWidth(context, qualityChipLabel(q, switching: switching));
    final left = 44 + Space.md + chip;
    var plan = _DockPlan.all;
    for (final p in _DockPlan.fallbacks) {
      plan = p;
      final side = (width - p.transportWidth) / 2;
      if (side >= left && side >= p.rightWidth) break;
    }
    final side = (width - plan.transportWidth) / 2;
    return Row(
      children: [
        Expanded(child: _Left(engine: engine)),
        _Transport(play: 64, extras: plan.extras),
        Expanded(
          child: _Right(
            plan: plan,
            badge: side - plan.rightWidth >= 110,
            onStyle: onStyle,
            hasLyrics: hasLyrics,
            engine: engine,
          ),
        ),
      ],
    );
  }

  Widget _phone(BuildContext context, WidgetRef ref) {
    final s = ref.watch(fullscreenProvider);
    final fs = ref.read(fullscreenProvider.notifier);
    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        const SeekBar(),
        const SizedBox(height: Space.xs),
        const _Transport(play: 72, spread: true),
        const SizedBox(height: Space.xs),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            _StageButton(
              icon: Icons.lyrics_outlined,
              tooltip: hasLyrics ? 'Lyrics' : 'No lyrics for this song',
              size: 40,
              touch: true,
              active: s.lyrics && hasLyrics,
              onPressed: hasLyrics ? fs.toggleLyrics : null,
            ),
            _StageButton(
              icon: Icons.queue_music_rounded,
              tooltip: 'Up next',
              size: 40,
              touch: true,
              active: s.upNext,
              onPressed: fs.toggleUpNext,
            ),
            _StageButton(
              icon: Icons.auto_awesome_rounded,
              tooltip: 'Visualizer style',
              size: 40,
              touch: true,
              onPressed: onStyle,
            ),
            if (!ref.watch(sessionProvider.select((s) => s.isDeviceOnly)))
              TouchTarget(onTap: () => showDevicePicker(context), child: const DevicesButton(size: 40, iconSize: 20)),
          ],
        ),
      ],
    );
  }

  Widget _landscape(BuildContext context, WidgetRef ref) {
    final s = ref.watch(fullscreenProvider);
    final fs = ref.read(fullscreenProvider.notifier);
    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        const SeekBar(),
        Row(
          children: [
            _StageButton(
              icon: Icons.lyrics_outlined,
              tooltip: hasLyrics ? 'Lyrics' : 'No lyrics for this song',
              size: 36,
              touch: true,
              active: s.lyrics && hasLyrics,
              onPressed: hasLyrics ? fs.toggleLyrics : null,
            ),
            // Small phones (360 dp tall) leave too little room for shuffle and repeat.
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) =>
                    _Transport(play: 56, spread: true, compact: true, extras: box.maxWidth >= _Transport.compactWidth),
              ),
            ),
            _StageButton(
              icon: Icons.auto_awesome_rounded,
              tooltip: 'Visualizer style',
              size: 36,
              touch: true,
              onPressed: onStyle,
            ),
          ],
        ),
      ],
    );
  }
}

class _Left extends ConsumerWidget {
  const _Left({required this.engine});
  final VisualizerEngine engine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final track = ref.watch(currentTrackProvider);
    final reason = ref.watch(currentQualityProvider.select((q) => q?.reason));
    final liked = track != null && watchLiked(ref, track);
    return Row(
      children: [
        if (track != null)
          _StageButton(
            icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            tooltip: liked ? 'Remove from Liked Songs (Ctrl+L)' : 'Add to Liked Songs (Ctrl+L)',
            active: liked,
            onPressed: () => toggleLike(context, ref, track),
          ),
        const SizedBox(width: Space.md),
        const Flexible(child: LiveQualityChip()),
        if (reason != null) ...[
          const SizedBox(width: Space.sm),
          Flexible(
            child: Text(
              reason,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.caption.copyWith(color: c.warning),
            ),
          ),
        ],
      ],
    );
  }
}

class _Transport extends ConsumerWidget {
  const _Transport({required this.play, this.spread = false, this.compact = false, this.extras = true});
  final double play;
  final bool spread;

  /// Phone landscape: smaller buttons, shuffle and repeat with 48 dp touch targets.
  final bool compact;

  /// Shuffle and repeat.
  final bool extras;

  /// What the compact row needs with shuffle and repeat (48 + 44 + 56 + 44 + 48).
  static const compactWidth = 240.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(playerProvider);
    final p = ref.read(playerProvider.notifier);
    final c = context.colors;
    final remote = ref.watch(remoteNowPlayingProvider);
    final has = remote != null ? remote.track != null : s.hasTrack;
    final playing = remote?.playing ?? s.playing;
    final small = compact ? 40.0 : 48.0;
    final skip = compact ? 44.0 : 56.0;
    final gap = spread ? null : const SizedBox(width: Space.md);
    Widget touch(VoidCallback? onTap, Widget b) => compact ? TouchTarget(onTap: onTap, child: b) : b;
    return Row(
      mainAxisSize: spread ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: spread ? MainAxisAlignment.spaceBetween : MainAxisAlignment.center,
      children: [
        if (extras) ...[
          touch(
            has ? p.toggleShuffle : null,
            CircleIconButton(
              icon: Icons.shuffle_rounded,
              active: s.shuffle,
              size: small,
              iconColor: s.shuffle ? null : c.textPrimary.withValues(alpha: 0.75),
              tooltip: s.shuffle ? 'Shuffle: on' : 'Shuffle: off',
              onPressed: has ? p.toggleShuffle : null,
            ),
          ),
          ?gap,
        ],
        CircleIconButton(
          icon: Icons.skip_previous_rounded,
          size: skip,
          iconSize: skip * 0.62,
          tooltip: 'Previous',
          onPressed: has ? p.previous : null,
        ),
        ?gap,
        PlayButton(
          playing: playing,
          buffering: remote == null && s.buffering,
          size: play,
          onPressed: has ? p.toggle : null,
          tooltip: playing ? 'Pause (Space)' : 'Play (Space)',
        ),
        ?gap,
        CircleIconButton(
          icon: Icons.skip_next_rounded,
          size: skip,
          iconSize: skip * 0.62,
          tooltip: 'Next',
          onPressed: has ? p.next : null,
        ),
        if (extras) ...[
          ?gap,
          touch(
            has ? p.cycleRepeat : null,
            CircleIconButton(
              icon: s.repeat == QueueRepeat.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
              active: s.repeat != QueueRepeat.off,
              size: small,
              iconColor: s.repeat != QueueRepeat.off ? null : c.textPrimary.withValues(alpha: 0.75),
              tooltip: switch (s.repeat) {
                QueueRepeat.off => 'Repeat: off',
                QueueRepeat.all => 'Repeat: all',
                QueueRepeat.one => 'Repeat: this song',
              },
              onPressed: has ? p.cycleRepeat : null,
            ),
          ),
        ],
      ],
    );
  }
}

/// Which optional controls the one-row dock shows, most first; [fallbacks] in the order the
/// dock tries them.
class _DockPlan {
  const _DockPlan({required this.slider, required this.volume, required this.extras, required this.devices});
  final bool slider;
  final bool volume;
  final bool extras;
  final bool devices;

  static const all = _DockPlan(slider: true, volume: true, extras: true, devices: true);
  static const fallbacks = [
    all,
    _DockPlan(slider: false, volume: true, extras: true, devices: true),
    _DockPlan(slider: false, volume: false, extras: true, devices: true),
    _DockPlan(slider: false, volume: false, extras: false, devices: true),
    _DockPlan(slider: false, volume: false, extras: false, devices: false),
  ];

  /// Shuffle, previous, play (64), next, repeat with their gaps.
  double get transportWidth => extras ? 48 + 56 + 64 + 56 + 48 + 4 * Space.md : 56 + 64 + 56 + 2 * Space.md;

  /// Lyrics, up next, style, [mute, slider,] [devices,] exit with their gaps.
  double get rightWidth =>
      40 * 4 + Space.xs * 3 + Space.sm + (volume ? 36 : 0) + (slider ? 120 : 0) + (devices ? 40 + Space.xs : 0);
}

class _Right extends ConsumerWidget {
  const _Right({
    required this.plan,
    required this.badge,
    required this.onStyle,
    required this.hasLyrics,
    required this.engine,
  });
  final _DockPlan plan;
  final bool badge;
  final VoidCallback onStyle;
  final bool hasLyrics;
  final VisualizerEngine engine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(fullscreenProvider);
    final fs = ref.read(fullscreenProvider.notifier);
    final volume = ref.watch(playerProvider.select((s) => s.volume));
    final p = ref.read(playerProvider.notifier);
    // A last resort only (very large text): scale down a hair rather than overflow.
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerRight,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StageButton(
            icon: Icons.lyrics_outlined,
            tooltip: hasLyrics ? 'Lyrics (L)' : 'No lyrics for this song',
            active: s.lyrics && hasLyrics,
            size: 40,
            onPressed: hasLyrics ? fs.toggleLyrics : null,
          ),
          const SizedBox(width: Space.xs),
          _StageButton(
            icon: Icons.queue_music_rounded,
            tooltip: 'Up next (Q)',
            active: s.upNext,
            size: 40,
            onPressed: fs.toggleUpNext,
          ),
          const SizedBox(width: Space.xs),
          if (badge) ...[AmbientBadge(engine: engine), const SizedBox(width: Space.xs)],
          _StageButton(icon: Icons.auto_awesome_rounded, tooltip: 'Visualizer style (V)', size: 40, onPressed: onStyle),
          const SizedBox(width: Space.sm),
          if (plan.volume)
            CircleIconButton(
              icon: volume == 0
                  ? Icons.volume_off_rounded
                  : (volume < 0.5 ? Icons.volume_down_rounded : Icons.volume_up_rounded),
              size: 36,
              iconSize: 20,
              iconColor: context.colors.textPrimary.withValues(alpha: 0.8),
              tooltip: volume == 0 ? 'Unmute' : 'Mute',
              onPressed: p.toggleMute,
            ),
          if (plan.slider)
            SizedBox(
              width: 120,
              child: SliderTheme(
                data: SliderTheme.of(context)
                    .copyWith(trackHeight: 3, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6)),
                child: Slider(value: volume, onChanged: p.setVolume),
              ),
            ),
          if (plan.devices && !ref.watch(sessionProvider.select((s) => s.isDeviceOnly))) ...[
            const DevicesButton(size: 40, iconSize: 20),
            const SizedBox(width: Space.xs),
          ],
          const ExitFullscreenButton(size: 40),
        ],
      ),
    );
  }
}

/// A 2 px progress line on the bottom edge while the controls are hidden.
class AmbientProgress extends ConsumerWidget {
  const AmbientProgress({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final visible = !IdleChrome.visibleOf(context);
    final progress = ref.watch(playerPositionProvider.select((p) => p.progress));
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: Motion.slow,
        child: SizedBox(
          height: 2,
          child: Align(
            alignment: Alignment.centerLeft,
            child: AnimatedFractionallySizedBox(
              duration: const Duration(milliseconds: 220),
              widthFactor: progress.clamp(0.0, 1.0),
              heightFactor: 1,
              child: ColoredBox(color: context.colors.accent.withValues(alpha: 0.7)),
            ),
          ),
        ),
      ),
    );
  }
}
