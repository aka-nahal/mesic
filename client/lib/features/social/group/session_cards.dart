// Session cards: the invite (big code, copy link, QR) and the host's controls (permissions
// preset, queue limits, guest control, lock, end for everyone), plus this device's sync delay.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/models/models.dart';
import '../../../core/realtime/sync_settings.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import 'group_api.dart';
import 'group_controller.dart';
import 'group_rules.dart';
import 'panels.dart';

/// The code people type in, spaced for reading aloud.
class SessionCode extends StatelessWidget {
  const SessionCode({super.key, required this.code, this.size = 40});
  final String code;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    return ShaderMask(
      shaderCallback: (r) => Brand.signature.createShader(r),
      child: Text(
        code,
        style: t.numeric.copyWith(
          fontSize: size,
          fontWeight: FontWeight.w900,
          letterSpacing: size * 0.18,
          color: Colors.white,
          height: 1.05,
        ),
      ),
    );
  }
}

Future<void> copyInvite(BuildContext context, String shareUrl, String code) async {
  await Clipboard.setData(ClipboardData(text: shareUrl.isEmpty ? code : shareUrl));
  if (context.mounted) showToast(context, 'Invite link copied', icon: Icons.link_rounded);
}

class InviteCard extends ConsumerStatefulWidget {
  const InviteCard({super.key});

  @override
  ConsumerState<InviteCard> createState() => _InviteCardState();
}

class _InviteCardState extends ConsumerState<InviteCard> {
  bool _qr = false;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(groupProvider);
    final c = context.colors;
    final t = context.text;
    final code = s.code ?? '';
    final st = s.st;
    final full = st != null && st.members.length >= defaultMaxMembers;
    return GroupCard(
      title: 'Invite friends',
      trailing: st == null
          ? null
          : Text('${st.members.length}/$defaultMaxMembers', style: t.label.copyWith(color: c.textSecondary)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            label: 'Session code ${code.split('').join(' ')}',
            child: SessionCode(code: code),
          ),
          const SizedBox(height: Space.xs),
          Text(
            st?.locked ?? false
                ? 'Locked: nobody new can join.'
                : full
                ? 'The session is full.'
                : 'Friends on this server join with the code or the link.',
            style: t.bodySmall.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              MesicButton.primary(
                label: 'Copy invite link',
                icon: Icons.link_rounded,
                size: ButtonSize.small,
                onPressed: () => copyInvite(context, s.shareUrl, code),
              ),
              MesicButton.tonal(
                label: _qr ? 'Hide QR code' : 'QR code',
                icon: Icons.qr_code_2_rounded,
                size: ButtonSize.small,
                onPressed: () => setState(() => _qr = !_qr),
              ),
            ],
          ),
          AnimatedSize(
            duration: Motion.medium,
            curve: Motion.emphasized,
            child: !_qr || s.shareUrl.isEmpty
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(top: Space.lg),
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.all(Space.md),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: Radii.circular(Radii.md)),
                        child: QrImageView(
                          data: s.shareUrl,
                          size: 180,
                          padding: EdgeInsets.zero,
                          eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.circle, color: Brand.pinkDeep),
                          dataModuleStyle: const QrDataModuleStyle(
                            dataModuleShape: QrDataModuleShape.circle,
                            color: Colors.black,
                          ),
                          semanticsLabel: 'QR code for the invite link',
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Host controls

class HostControls extends ConsumerWidget {
  const HostControls({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(groupProvider);
    final st = s.st;
    final g = ref.read(groupProvider.notifier);
    final t = context.text;
    final c = context.colors;
    if (st == null || !s.isHost) return const SizedBox.shrink();
    final perms = st.permissions;
    final preset = presetOf(perms);
    return GroupCard(
      title: 'Host controls',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Who decides', style: t.label),
          const SizedBox(height: Space.sm),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final p in PermissionPreset.values)
                Pill(label: p.label, selected: preset == p, onTap: () => g.setPermissions(presetPermissions(p))),
            ],
          ),
          const SizedBox(height: Space.xs),
          Text(preset?.description ?? 'Custom rules.', style: t.caption.copyWith(color: c.textSecondary)),
          const SizedBox(height: Space.md),
          _SettingRow(
            label: 'Songs per person in the queue',
            child: _Stepper(
              value: perms.maxQueuedPerMember,
              onChanged: (v) => g.setPermissions(perms.copyWith(maxQueuedPerMember: v)),
            ),
          ),
          _SwitchRow(
            label: 'Fair queue',
            subtitle: 'Take turns: one song from each person per round',
            value: perms.fairQueue,
            onChanged: (v) => g.setPermissions(perms.copyWith(fairQueue: v)),
          ),
          _SwitchRow(
            label: 'Guests can control playback',
            subtitle: 'Otherwise guests only add songs, vote, react and chat',
            value: perms.guestsCanControl,
            onChanged: (v) => g.setPermissions(perms.copyWith(guestsCanControl: v)),
          ),
          _SwitchRow(
            label: 'Lock session',
            subtitle: 'No new people can join',
            value: st.locked,
            onChanged: g.setLocked,
          ),
          const SizedBox(height: Space.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: MesicButton.ghost(
              label: 'End session for everyone',
              icon: Icons.stop_circle_outlined,
              size: ButtonSize.small,
              onPressed: () => confirmEnd(context, ref),
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> confirmEnd(BuildContext context, WidgetRef ref) async {
  final ok = await showMesicSheet<bool>(
    context,
    title: 'End the session?',
    builder: (ctx) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.xl, 0, Space.xl, Space.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('The music stops for everyone and you’ll get a recap of what was played.', style: ctx.text.body),
          const SizedBox(height: Space.xl),
          MesicButton.primary(label: 'End for everyone', onPressed: () => Navigator.of(ctx).pop(true), expand: true),
          const SizedBox(height: Space.sm),
          MesicButton.ghost(label: 'Keep listening', onPressed: () => Navigator.of(ctx).pop(false), expand: true),
        ],
      ),
    ),
  );
  if (ok ?? false) await ref.read(groupProvider.notifier).endForEveryone();
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({required this.label, required this.child});
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Space.xs),
    child: Row(
      children: [
        Expanded(child: Text(label, style: context.text.body.copyWith(fontSize: 14))),
        child,
      ],
    ),
  );
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({required this.label, required this.subtitle, required this.value, required this.onChanged});
  final String label;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.xs),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: t.body.copyWith(fontSize: 14)),
                  Text(subtitle, style: t.caption.copyWith(color: context.colors.textSecondary)),
                ],
              ),
            ),
            Switch(value: value, onChanged: onChanged),
          ],
        ),
      ),
    );
  }
}

class _Stepper extends StatelessWidget {
  const _Stepper({required this.value, required this.onChanged});
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CircleIconButton(
          icon: Icons.remove_rounded,
          size: 32,
          iconSize: 18,
          tooltip: 'Fewer',
          onPressed: value > 0 ? () => onChanged(value == 1 ? 0 : value - 1) : null,
        ),
        SizedBox(
          width: 44,
          child: Text(value == 0 ? 'Any' : '$value', textAlign: TextAlign.center, style: t.bodyStrong),
        ),
        CircleIconButton(
          icon: Icons.add_rounded,
          size: 32,
          iconSize: 18,
          tooltip: 'More',
          onPressed: value < 100 ? () => onChanged(value + 1) : null,
        ),
      ],
    );
  }
}

/// This device's output delay (Bluetooth speakers lag): the engine starts that much early.
class SyncDelayCard extends ConsumerWidget {
  const SyncDelayCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ms = ref.watch(syncLatencyProvider);
    final s = ref.watch(groupProvider);
    final t = context.text;
    final c = context.colors;
    if (!(s.st?.mode == GroupMode.listenTogether || s.isHost)) return const SizedBox.shrink();
    return GroupCard(
      title: 'This device',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('Speaker delay', style: t.body.copyWith(fontSize: 14))),
              Text('$ms ms', style: t.numeric.copyWith(color: c.textSecondary)),
            ],
          ),
          Slider(
            value: ms.toDouble(),
            max: syncLatencyMax.toDouble(),
            divisions: syncLatencyMax ~/ syncLatencyStep,
            label: '$ms ms',
            onChanged: (v) => ref.read(syncLatencyProvider.notifier).set(v.round()),
          ),
          Text(
            'Raise it if this device sounds late next to the others (common with Bluetooth).',
            style: t.caption.copyWith(color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}
