// Playback: volume, autoplay, crossfade, loudness, speed, sleep timer (the controls from
// now_playing/audio_panels.dart), and Listen together sync (latency + calibration).
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/platform/desktop_window.dart';
import '../../../core/platform/discord_presence.dart';
import '../../../core/platform/global_hotkeys.dart';
import '../../../core/platform/lyrics_overlay.dart';
import '../../../core/player/player_providers.dart';
import '../../../core/realtime/sync_settings.dart';
import '../../../core/router/routes.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import '../../now_playing/audio_panels.dart';
import '../settings_state.dart';
import '../settings_widgets.dart';
import 'desktop_lyrics_group.dart';

class PlaybackSection extends ConsumerWidget {
  const PlaybackSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final autoplay = ref.watch(autoplaySettingProvider);
    final audio = ref.watch(audioSettingsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SettingsGroup(title: 'Output', children: [_VolumeBlock()]),
        SettingsGroup(
          title: 'Queue',
          footer: 'Until you change it, your server decides whether autoplay starts on.',
          children: [
            SettingsSwitch(
              icon: Icons.all_inclusive_rounded,
              title: 'Autoplay',
              subtitle: 'Keep playing similar songs when the queue runs out',
              value: autoplay,
              onChanged: ref.read(autoplaySettingProvider.notifier).set,
            ),
          ],
        ),
        SettingsGroup(
          title: 'Sound',
          children: [
            const _CrossfadeBlock(),
            SettingsSwitch(
              icon: Icons.equalizer_rounded,
              title: 'Even out loudness',
              subtitle: 'Uses ReplayGain (or the server loudness scan) so every song plays at a similar level',
              value: audio.normalize,
              onChanged: ref.read(audioSettingsProvider.notifier).setNormalize,
            ),
            const SettingsBlock(icon: Icons.speed_rounded, title: 'Playback speed', child: SpeedPanel()),
          ],
        ),
        const SettingsGroup(
          title: 'Sleep timer',
          children: [SettingsBlock(icon: Icons.bedtime_rounded, title: 'Fade out and pause', child: SleepTimerPanel())],
        ),
        if (isDesktopWindow) const _WindowGroup(),
        if (lyricsOverlaySupported) const DesktopLyricsGroup(),
        if (discordPresenceSupported) const _DiscordGroup(),
        const SettingsGroup(
          title: 'Listen together',
          footer: 'Starts playback this much earlier so a group session stays in sync on this device.',
          children: [_LatencyBlock()],
        ),
      ],
    );
  }
}

class _VolumeBlock extends ConsumerWidget {
  const _VolumeBlock();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final volume = ref.watch(playerProvider.select((s) => s.volume));
    final player = ref.read(playerProvider.notifier);
    return SettingsBlock(
      icon: volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
      title: 'Volume',
      subtitle: 'Mesic only; your system volume is separate',
      trailing: Text('${(volume * 100).round()}%', style: context.text.numeric.copyWith(color: c.textSecondary)),
      child: SliderTheme(
        data: SliderTheme.of(context)
            .copyWith(activeTrackColor: c.accent, thumbColor: c.accent, overlayColor: c.accent.withValues(alpha: 0.14)),
        child: Slider(value: volume.clamp(0, 1), onChanged: (v) => unawaited(player.setVolume(v))),
      ),
    );
  }
}

class _CrossfadeBlock extends ConsumerWidget {
  const _CrossfadeBlock();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final a = ref.watch(audioSettingsProvider);
    final secs = a.crossfadeSeconds;
    return SettingsBlock(
      icon: Icons.compare_arrows_rounded,
      title: 'Crossfade',
      subtitle: secs == 0
          ? 'Off: songs follow each other without a gap'
          : 'The end of each song blends into the next over $secs seconds',
      trailing: Text(
        secs == 0 ? 'Off' : '$secs s',
        style: context.text.numeric.copyWith(color: secs == 0 ? c.textSecondary : c.accentStrong),
      ),
      child: SliderTheme(
        data: SliderTheme.of(context)
            .copyWith(activeTrackColor: c.accent, thumbColor: c.accent, overlayColor: c.accent.withValues(alpha: 0.14)),
        child: Slider(
          value: secs.toDouble(),
          max: AudioSettings.maxCrossfade.toDouble(),
          divisions: AudioSettings.maxCrossfade,
          label: secs == 0 ? 'Off' : '$secs s',
          onChanged: (v) => ref.read(audioSettingsProvider.notifier).setCrossfade(v.round()),
        ),
      ),
    );
  }
}

class _LatencyBlock extends ConsumerWidget {
  const _LatencyBlock();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final ms = ref.watch(syncLatencyProvider);
    return SettingsBlock(
      icon: Icons.av_timer_rounded,
      title: 'Output latency',
      subtitle: 'Bluetooth speakers and headphones usually need 150–300 ms',
      trailing: Text('$ms ms', style: context.text.numeric.copyWith(color: c.textSecondary)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: c.accent,
              thumbColor: c.accent,
              overlayColor: c.accent.withValues(alpha: 0.14),
              // 100 steps: tick marks would draw a dotted track.
              activeTickMarkColor: Colors.transparent,
              inactiveTickMarkColor: Colors.transparent,
            ),
            child: Slider(
              value: ms.toDouble().clamp(0, syncLatencyMax.toDouble()),
              max: syncLatencyMax.toDouble(),
              divisions: syncLatencyMax ~/ syncLatencyStep,
              label: '$ms ms',
              onChanged: (v) => ref.read(syncLatencyProvider.notifier).set(v.round()),
            ),
          ),
          const SizedBox(height: Space.xs),
          Align(
            alignment: Alignment.centerLeft,
            child: MesicButton.tonal(
              label: 'Calibrate: tap on the beat',
              icon: Icons.touch_app_rounded,
              size: ButtonSize.small,
              onPressed: () => context.open(AppRoutes.calibrate),
            ),
          ),
        ],
      ),
    );
  }
}

/// Desktop: the tray and the mini player.
class _WindowGroup extends ConsumerWidget {
  const _WindowGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(desktopWindowPrefsProvider);
    final tray = ref.watch(trayAvailableProvider);
    final set = ref.read(desktopWindowPrefsProvider.notifier).set;
    return SettingsGroup(
      title: 'Window',
      footer: tray ? null : 'This desktop has no tray area, so closing the window quits Mesic.',
      children: [
        SettingsSwitch(
          icon: Icons.keyboard_hide_rounded,
          title: 'Close to tray',
          subtitle: 'Closing the window keeps the music playing; Mesic stays in the tray',
          value: prefs.closeToTray && tray,
          onChanged: tray ? (v) => set(prefs.copyWith(closeToTray: v)) : null,
        ),
        SettingsSwitch(
          icon: Icons.push_pin_rounded,
          title: 'Mini player stays on top',
          subtitle: 'The mini player floats above other windows',
          value: prefs.miniOnTop,
          onChanged: (v) => set(prefs.copyWith(miniOnTop: v)),
        ),
        if (globalHotkeysSupported) ...[
          SettingsSwitch(
            icon: Icons.keyboard_rounded,
            title: 'Global shortcuts',
            subtitle: 'Control Mesic from any app with the shortcuts below',
            value: prefs.globalHotkeys,
            onChanged: (v) => set(prefs.copyWith(globalHotkeys: v)),
          ),
          if (prefs.globalHotkeys) const _HotkeyList(),
        ],
      ],
    );
  }
}

class _HotkeyList extends ConsumerWidget {
  const _HotkeyList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final held = ref.watch(globalHotkeysProvider);
    final mac = Theme.of(context).platform == TargetPlatform.macOS;
    return Padding(
      padding: const EdgeInsets.fromLTRB(56, 0, 16, 12),
      child: Column(
        children: [
          for (final h in globalHotkeys)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(
                    child: Text(h.label, style: context.text.bodySmall.copyWith(color: c.textSecondary)),
                  ),
                  Text(
                    held.contains(h.action) ? h.display(mac: mac) : '${h.display(mac: mac)} · taken by another app',
                    style: context.text.bodySmall.copyWith(
                      color: held.contains(h.action) ? c.textPrimary : c.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _DiscordGroup extends ConsumerWidget {
  const _DiscordGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(discordPrefsProvider);
    final set = ref.read(discordPrefsProvider.notifier).set;
    final hasId = prefs.effectiveAppId.isNotEmpty;
    return SettingsGroup(
      title: 'Discord',
      footer: 'Needs the Discord desktop app running on this computer. Nothing is sent while this is off.',
      children: [
        SettingsSwitch(
          icon: Icons.headset_rounded,
          title: 'Show what I\'m listening to',
          subtitle: hasId
              ? 'Your Discord status shows the song and artist while Mesic plays'
              : 'Paste a Discord Application ID below first',
          value: prefs.enabled && hasId,
          onChanged: hasId ? (v) => set(prefs.copyWith(enabled: v)) : null,
        ),
        if (discordBuiltInAppId.isEmpty) _DiscordAppId(prefs: prefs),
        if (prefs.enabled && hasId)
          SettingsSwitch(
            icon: Icons.image_rounded,
            title: 'Show cover art',
            subtitle: 'Sends the cover\'s link to Discord. Only for servers on a public HTTPS address',
            value: prefs.covers,
            onChanged: (v) => set(prefs.copyWith(covers: v)),
          ),
      ],
    );
  }
}

class _DiscordAppId extends ConsumerStatefulWidget {
  const _DiscordAppId({required this.prefs});
  final DiscordPrefs prefs;

  @override
  ConsumerState<_DiscordAppId> createState() => _DiscordAppIdState();
}

class _DiscordAppIdState extends ConsumerState<_DiscordAppId> {
  late final _id = TextEditingController(text: widget.prefs.appId);

  @override
  void dispose() {
    _id.dispose();
    super.dispose();
  }

  void _save(String v) {
    final p = ref.read(discordPrefsProvider);
    ref.read(discordPrefsProvider.notifier).set(p.copyWith(appId: v.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return SettingsBlock(
      icon: Icons.key_rounded,
      title: 'Discord Application ID',
      subtitle: 'Make an application named "Mesic" at discord.com/developers and paste its ID',
      child: TextField(
        controller: _id,
        keyboardType: TextInputType.number,
        autocorrect: false,
        enableSuggestions: false,
        style: context.text.body,
        onChanged: _save,
        decoration: const InputDecoration(isDense: true, hintText: 'Application ID'),
      ),
    );
  }
}
