// Playback options: sleep timer, speed, crossfade and loudness normalisation. The sheet is
// opened from now playing; `PlaybackSettingsPanel` is the same controls for Settings.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'np_common.dart';

Future<void> showPlaybackSheet(BuildContext context) => showMesicSheet<void>(
  context,
  title: 'Playback',
  builder: (_) => const Padding(
    padding: EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.lg),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _Title('Sleep timer', Icons.bedtime_rounded),
        SleepTimerPanel(),
        SizedBox(height: Space.xxl),
        _Title('Speed', Icons.speed_rounded),
        SpeedPanel(),
        SizedBox(height: Space.xxl),
        AudioEffectsPanel(),
      ],
    ),
  ),
);

Future<void> showSleepTimerSheet(BuildContext context) => showMesicSheet<void>(
  context,
  title: 'Sleep timer',
  builder: (_) =>
      const Padding(padding: EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.lg), child: SleepTimerPanel()),
);

/// For the Settings screen: crossfade, normalisation and the sleep timer.
class PlaybackSettingsPanel extends StatelessWidget {
  const PlaybackSettingsPanel({super.key});

  @override
  Widget build(BuildContext context) => const Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      AudioEffectsPanel(),
      SizedBox(height: Space.xl),
      _Title('Sleep timer', Icons.bedtime_rounded),
      SleepTimerPanel(),
    ],
  );
}

class _Title extends StatelessWidget {
  const _Title(this.label, this.icon);
  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Space.sm),
    child: Row(
      children: [
        Icon(icon, size: 18, color: context.colors.accentStrong),
        const SizedBox(width: Space.sm),
        Text(label, style: context.text.bodyStrong),
      ],
    ),
  );
}

/// Off · 5 · 10 · 15 · 30 · 45 · 60 · 90 min · End of song, plus a live status line.
class SleepTimerPanel extends ConsumerStatefulWidget {
  const SleepTimerPanel({super.key});

  static const presets = [5, 10, 15, 30, 45, 60, 90];

  @override
  ConsumerState<SleepTimerPanel> createState() => _SleepTimerPanelState();
}

class _SleepTimerPanelState extends ConsumerState<SleepTimerPanel> {
  Timer? _tick;
  int? _picked;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 15), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(playerProvider);
    final p = ref.read(playerProvider.notifier);
    final status = sleepLabel(s, DateTime.now());
    final at = s.sleepAt;
    if (!s.sleepTimerOn) _picked = null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            Pill(label: 'Off', selected: !s.sleepTimerOn, onTap: () => p.setSleepTimer(null)),
            for (final m in SleepTimerPanel.presets)
              Pill(
                label: m < 60 ? '$m min' : (m == 60 ? '1 hr' : '${m ~/ 60} hr ${m % 60}'),
                selected: s.sleepAt != null && _picked == m,
                onTap: () {
                  setState(() => _picked = m);
                  p.setSleepTimer(Duration(minutes: m));
                },
              ),
            Pill(
              label: 'End of song',
              icon: Icons.music_off_rounded,
              selected: s.sleepAtEndOfTrack,
              onTap: () => p.setSleepAtEndOfTrack(!s.sleepAtEndOfTrack),
            ),
          ],
        ),
        const SizedBox(height: Space.sm),
        AnimatedSwitcher(
          duration: Motion.fast,
          child: Text(
            status == null
                ? 'Music fades out gently and pauses. The timer lasts until you close the app.'
                : at == null
                ? status
                : '$status · at ${TimeOfDay.fromDateTime(at).format(context)}',
            key: ValueKey(status),
            style: context.text.caption.copyWith(color: status == null ? null : context.colors.accentStrong),
          ),
        ),
      ],
    );
  }
}

class SpeedPanel extends ConsumerWidget {
  const SpeedPanel({super.key});

  static const speeds = [0.75, 0.9, 1.0, 1.1, 1.25, 1.5];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final speed = ref.watch(playerProvider.select((s) => s.speed));
    final p = ref.read(playerProvider.notifier);
    String label(double v) => v == 1 ? 'Normal' : '${v.toString().replaceFirst(RegExp(r'0+$'), '')}×';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final v in speeds)
              Pill(label: label(v), selected: (speed - v).abs() < 0.001, onTap: () => p.setSpeed(v)),
          ],
        ),
        const SizedBox(height: Space.sm),
        Text('For this listening session only.', style: context.text.caption),
      ],
    );
  }
}

/// Crossfade slider (Off = gapless) and the loudness normalisation switch.
class AudioEffectsPanel extends ConsumerWidget {
  const AudioEffectsPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final a = ref.watch(audioSettingsProvider);
    final n = ref.read(audioSettingsProvider.notifier);
    final c = context.colors;
    final t = context.text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(Icons.compare_arrows_rounded, size: 18, color: c.accentStrong),
            const SizedBox(width: Space.sm),
            Text('Crossfade', style: t.bodyStrong),
            const Spacer(),
            Text(
              a.crossfadeSeconds == 0 ? 'Off · gapless' : '${a.crossfadeSeconds} s',
              style: t.label.copyWith(color: a.crossfadeSeconds == 0 ? c.textSecondary : c.accentStrong),
            ),
          ],
        ),
        Slider(
          value: a.crossfadeSeconds.toDouble(),
          max: AudioSettings.maxCrossfade.toDouble(),
          divisions: AudioSettings.maxCrossfade,
          label: a.crossfadeSeconds == 0 ? 'Off' : '${a.crossfadeSeconds} s',
          onChanged: (v) => n.setCrossfade(v.round()),
        ),
        Text(
          a.crossfadeSeconds == 0
              ? 'Songs follow each other without a gap, so live albums and DJ mixes flow as recorded.'
              : 'The end of each song blends into the next over ${a.crossfadeSeconds} seconds.',
          style: t.caption,
        ),
        const SizedBox(height: Space.lg),
        InkWell(
          onTap: () => n.setNormalize(!a.normalize),
          child: Row(
            children: [
              Icon(Icons.equalizer_rounded, size: 18, color: c.accentStrong),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Even out loudness', style: t.bodyStrong),
                    Text(
                      'Uses ReplayGain (or the server’s loudness scan) so every song plays at a similar level.',
                      style: t.caption,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Space.md),
              Switch(value: a.normalize, onChanged: n.setNormalize),
            ],
          ),
        ),
      ],
    );
  }
}
