// Connect: pick which of your devices plays, and control it remotely (play/pause, skip, seek,
// volume). Opened from the player bar's devices button.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/player/player_providers.dart';
import '../../../core/realtime/connect.dart';
import '../../../core/realtime/realtime_providers.dart';
import '../../../core/router/routes.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/util/format.dart';
import '../../../core/widgets/widgets.dart';
import '../group/group_controller.dart';

Future<void> showDevicePicker(BuildContext context) =>
    showMesicSheet<void>(context, title: 'Listen on', builder: (context) => const DevicePicker());

/// "Playing on Laptop" / "Group session K7M2PQ" in the player bar and mini player while a
/// remote drives playback; tapping opens the group page or the device picker.
class RemoteBadge extends ConsumerWidget {
  const RemoteBadge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remote = ref.watch(playbackRemoteProvider);
    // The label reads these: rebuild when they change.
    ref.watch(connectProvider.select((s) => s.activeDevice?.name));
    ref.watch(groupProvider.select((s) => s.code));
    if (remote == null) return const SizedBox.shrink();
    final c = context.colors;
    final t = context.text;
    final route = remote.route;
    return Pressable(
      onTap: () => route != null ? context.goTo(route) : showDevicePicker(context),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(route != null ? Icons.groups_rounded : Icons.speaker_group_rounded, size: 14, color: c.accent),
          const SizedBox(width: Space.xs),
          Flexible(
            child: Text(
              remote.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.label.copyWith(color: c.accent),
            ),
          ),
        ],
      ),
    );
  }
}

/// Player-bar button: accent while another device is playing.
class DevicesButton extends ConsumerWidget {
  const DevicesButton({super.key, this.size = 34, this.iconSize = 19});
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remote = ref.watch(connectProvider.select((s) => s.isRemote));
    final others = ref.watch(connectProvider.select((s) => s.others.length));
    return CircleIconButton(
      icon: remote ? Icons.speaker_group_rounded : Icons.devices_rounded,
      size: size,
      iconSize: iconSize,
      active: remote,
      iconColor: remote ? null : context.colors.textSecondary,
      tooltip: remote
          ? (ref.read(connectProvider.notifier).current.activeDevice?.name ?? 'Devices')
          : (others == 0 ? 'Devices' : 'Devices (${plural(others, 'other device')} online)'),
      onPressed: () => showDevicePicker(context),
    );
  }
}

IconData platformIcon(String platform) => switch (platform.toLowerCase()) {
  'android' || 'ios' => Icons.smartphone_rounded,
  'web' => Icons.language_rounded,
  'macos' || 'windows' || 'linux' || 'desktop' => Icons.laptop_rounded,
  _ => Icons.devices_other_rounded,
};

class DevicePicker extends ConsumerWidget {
  const DevicePicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final s = ref.watch(connectProvider);
    final rt = ref.watch(realtimeStateProvider);
    final ctl = ref.read(connectProvider.notifier);
    final me = s.devices.where((d) => d.id == s.myDeviceId).firstOrNull;
    final localActive = !s.isRemote;

    void pick(String id) {
      if (s.suspended) return;
      if (!ctl.transferTo(id)) showToast(context, "You're offline. Reconnecting…", error: true);
    }

    final notice = s.suspended
        ? 'You’re in a group session, so playback stays on this device until you leave it.'
        : (!rt.connected ? 'Connecting to your other devices…' : null);

    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (notice != null)
            Padding(
              padding: const EdgeInsets.only(bottom: Space.md),
              child: Text(notice, style: t.bodySmall.copyWith(color: c.textSecondary)),
            ),
          if (s.isRemote) ...[const _RemoteControls(), const SizedBox(height: Space.lg)],
          _DeviceRow(
            icon: platformIcon(me?.platform ?? realtimePlatform()),
            name: me?.name ?? 'This device',
            subtitle: 'This device',
            active: localActive,
            playing: ref.watch(playerProvider.select((p) => p.playing)),
            onTap: s.isRemote && s.myDeviceId != null && !s.suspended ? () => pick(s.myDeviceId!) : null,
          ),
          for (final d in s.others)
            _DeviceRow(
              icon: platformIcon(d.platform),
              name: d.name,
              subtitle: d.id == s.activeId ? 'Playing' : 'Online',
              active: d.id == s.activeId && s.isRemote,
              playing: s.playback?.playing ?? false,
              onTap: s.suspended || (d.id == s.activeId && s.isRemote) ? null : () => pick(d.id),
            ),
          if (s.others.isEmpty && rt.connected)
            const Padding(
              padding: EdgeInsets.only(top: Space.sm),
              child: EmptyState(
                compact: true,
                icon: Icons.devices_other_rounded,
                title: 'No other devices online',
                message: 'Open Mesic on your phone, computer or the web with this account and it shows up here.',
              ),
            ),
        ],
      ),
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    required this.icon,
    required this.name,
    required this.subtitle,
    required this.active,
    required this.playing,
    this.onTap,
  });
  final IconData icon;
  final String name;
  final String subtitle;
  final bool active;
  final bool playing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Pressable(
      onTap: onTap,
      borderRadius: Radii.circular(Radii.md),
      builder: (context, hovered, child) => AnimatedContainer(
        duration: Motion.fast,
        margin: const EdgeInsets.only(bottom: Space.xs),
        padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.md),
        decoration: BoxDecoration(
          color: active ? c.accentSoft : (hovered && onTap != null ? c.surfaceHigh : Colors.transparent),
          borderRadius: Radii.circular(Radii.md),
        ),
        child: child,
      ),
      child: Row(
        children: [
          Icon(icon, color: active ? c.accent : c.textSecondary),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodyStrong.copyWith(color: active ? c.accent : c.textPrimary),
                ),
                Text(subtitle, style: t.caption.copyWith(color: c.textSecondary)),
              ],
            ),
          ),
          if (active) EqualizerBars(playing: playing, size: 16, color: c.accent),
        ],
      ),
    );
  }
}

/// Mini remote for the device that is playing.
class _RemoteControls extends ConsumerStatefulWidget {
  const _RemoteControls();

  @override
  ConsumerState<_RemoteControls> createState() => _RemoteControlsState();
}

class _RemoteControlsState extends ConsumerState<_RemoteControls> {
  Timer? _tick;
  double? _drag;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted && _drag == null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final s = ref.watch(connectProvider);
    final ctl = ref.read(connectProvider.notifier);
    final pb = s.playback;
    final track = s.remoteTrack;
    final playing = pb?.playing ?? false;
    final dur = track?.durationMs ?? 0;
    final pos = _drag ?? ctl.remotePositionMs().toDouble();
    final volume = pb?.volume ?? 1;
    return Container(
      padding: const EdgeInsets.all(Space.lg),
      decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: Radii.circular(Radii.lg)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Artwork(coverId: track?.coverId, size: 52, radius: Radii.artSmall, seed: track?.album),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track?.title ?? 'Nothing playing',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodyStrong,
                    ),
                    Text(
                      dotJoin([track?.artist, 'on ${s.activeDevice?.name ?? 'another device'}']),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.caption.copyWith(color: c.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (dur > 0) ...[
            const SizedBox(height: Space.sm),
            Slider(
              value: pos.clamp(0, dur.toDouble()),
              max: dur.toDouble(),
              onChanged: (v) => setState(() => _drag = v),
              onChangeEnd: (v) {
                ctl.seekRemote(v.round());
                setState(() => _drag = null);
              },
            ),
            Row(
              children: [
                Text(formatMs(pos.round()), style: t.numeric.copyWith(color: c.textTertiary)),
                const Spacer(),
                Text(formatMs(dur), style: t.numeric.copyWith(color: c.textTertiary)),
              ],
            ),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircleIconButton(
                icon: Icons.skip_previous_rounded,
                tooltip: 'Previous',
                onPressed: () => ctl.command(const RemotePrevious()),
              ),
              const SizedBox(width: Space.md),
              PlayButton(playing: playing, size: 48, onPressed: ctl.toggleRemote),
              const SizedBox(width: Space.md),
              CircleIconButton(
                icon: Icons.skip_next_rounded,
                tooltip: 'Next',
                onPressed: () => ctl.command(const RemoteNext()),
              ),
            ],
          ),
          Row(
            children: [
              Icon(Icons.volume_down_rounded, size: 18, color: c.textSecondary),
              Expanded(
                child: Slider(value: volume.clamp(0.0, 1.0), onChanged: ctl.setRemoteVolume),
              ),
              Icon(Icons.volume_up_rounded, size: 18, color: c.textSecondary),
            ],
          ),
        ],
      ),
    );
  }
}
