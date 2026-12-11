// Download settings: quality (the download tier from the quality preferences), Wi-Fi only,
// auto-download Liked Songs, keep recently played (and its space), storage limit, parallel downloads, remove everything.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/offline/offline_providers.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'offline_format.dart';

Future<void> showDownloadSettings(BuildContext context) =>
    showMesicSheet<void>(context, title: 'Download settings', builder: (_) => const DownloadSettingsPanel());

/// Space for recently played songs, in MiB.
const recentSpacePresets = [512, 1024, 2048, 5120, 10240];

/// Storage limit presets in MiB (0 = no limit).
const storageLimitPresets = [0, 1024, 2048, 5120, 10240, 20480, 51200];

class DownloadSettingsPanel extends ConsumerWidget {
  const DownloadSettingsPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final snap = ref.watch(downloadsProvider);
    final s = snap.settings;
    final actions = ref.read(downloadActionsProvider);
    final choice = ref.watch(qualityPrefsProvider.select((p) => p.download));
    // One source of truth with Settings and the player: what the server allows.
    final originalAllowed = ref.watch(originalDownloadsAllowedProvider);
    final effective = resolveDownloadTier(QualityPrefs(download: choice), originalAllowed: originalAllowed);
    void update(DownloadSettings next) => actions.setSettings(next);

    Widget label(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.xxl, Space.xl, Space.xxl, Space.sm),
      child: Text(text.toUpperCase(), style: t.overline.copyWith(color: c.textTertiary)),
    );

    Widget toggle(IconData icon, String title, String subtitle, bool value, ValueChanged<bool> onChanged) => SheetTile(
      icon: icon,
      label: title,
      subtitle: subtitle,
      onTap: () => onChanged(!value),
      trailing: Switch(value: value, onChanged: onChanged),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        label('Quality'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.xxl),
          child: Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final tier in const [Tier.low, Tier.normal, Tier.high, Tier.original])
                if (tier != Tier.original || originalAllowed)
                  Pill(
                    label: tier == Tier.original ? 'Lossless / original' : '${tier.label} · ${tier.kbps} kbps',
                    selected: effective == tier,
                    onTap: () => ref.read(qualityPrefsProvider.notifier).setDownload(TierChoice.fromTier(tier)),
                  ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.xxl, Space.sm, Space.xxl, 0),
          child: Text(
            choice == TierChoice.original && !originalAllowed
                ? "Your server doesn't allow Original quality, so downloads use High. Applies to new downloads."
                : 'Applies to new downloads. Higher quality takes more space.',
            style: t.caption,
          ),
        ),
        label('Network'),
        toggle(
          Icons.wifi_rounded,
          'Download on Wi-Fi only',
          s.wifiOnly ? 'Downloads wait while you\'re on mobile data' : 'Mobile data may be used',
          s.wifiOnly,
          (v) => update(s.copyWith(wifiOnly: v)),
        ),
        toggle(
          Icons.favorite_rounded,
          'Download Liked Songs',
          'Keep every song you like on this device',
          s.autoLiked,
          (v) => update(s.copyWith(autoLiked: v)),
        ),
        toggle(
          Icons.history_rounded,
          'Keep recently played',
          s.autoRecent
              ? 'Songs you play stay on this device, up to ${formatBytes(s.recentMb * 1024 * 1024)}; '
                    'the least recently played make room'
              : 'Songs you play stay on this device, so they still play offline',
          s.autoRecent,
          (v) => update(s.copyWith(autoRecent: v)),
        ),
        if (s.autoRecent)
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.sm),
            child: Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                for (final mb in recentSpacePresets)
                  Pill(
                    label: formatBytes(mb * 1024 * 1024),
                    selected: s.recentMb == mb,
                    onTap: () => update(s.copyWith(recentMb: mb)),
                  ),
              ],
            ),
          ),
        SheetTile(
          icon: Icons.layers_rounded,
          label: 'Parallel downloads',
          subtitle: 'How many songs download at once',
          trailing: SegmentedButton<int>(
            showSelectedIcon: false,
            segments: [for (var n = 1; n <= 4; n++) ButtonSegment(value: n, label: Text('$n'))],
            selected: {s.concurrency},
            onSelectionChanged: (v) => update(s.copyWith(concurrency: v.first)),
          ),
        ),
        label('Storage'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.xxl),
          child: Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final mb in storageLimitPresets)
                Pill(
                  label: mb == 0 ? 'No limit' : formatBytes(mb * 1024 * 1024),
                  selected: s.limitMb == mb,
                  onTap: () => update(s.copyWith(limitMb: mb)),
                ),
              Pill(
                label: storageLimitPresets.contains(s.limitMb) ? 'Custom…' : formatBytes(s.limitMb * 1024 * 1024),
                icon: Icons.edit_rounded,
                selected: !storageLimitPresets.contains(s.limitMb),
                onTap: () async {
                  final mb = await _askLimit(context, s.limitMb);
                  if (mb != null) update(s.copyWith(limitMb: mb));
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.xxl, Space.sm, Space.xxl, 0),
          child: Text(
            '${formatBytes(snap.usedBytes)} used. Over the limit, the oldest downloads are removed to make room.',
            style: t.caption,
          ),
        ),
        const SizedBox(height: Space.lg),
        SheetTile(
          icon: Icons.delete_sweep_rounded,
          label: 'Remove all downloads',
          destructive: true,
          onTap: snap.items.isEmpty
              ? null
              : () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Remove all downloads?'),
                      content: Text(
                        '${formatBytes(snap.usedBytes)} of music will be deleted from this device. '
                        'You can download it again any time.',
                      ),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          style: TextButton.styleFrom(foregroundColor: c.danger),
                          child: const Text('Remove all'),
                        ),
                      ],
                    ),
                  );
                  if (ok != true) return;
                  final s = ref.read(downloadsProvider);
                  for (final col in s.collections) {
                    await actions.remove(col.kind, col.id);
                  }
                  await actions.removeTracks(ref.read(downloadsProvider).items.map((i) => i.id));
                  if (context.mounted) showToast(context, 'All downloads removed');
                },
        ),
      ],
    );
  }

  /// Parses the custom limit: null when it isn't a size (the dialog then shows why), 0 for
  /// "no limit" only when the field says 0 or is empty.
  static int? parseLimitMb(String text, {required bool gb}) {
    final s = text.trim();
    if (s.isEmpty) return 0;
    final v = double.tryParse(s);
    if (v == null || v < 0 || v.isNaN || v.isInfinite) return null;
    if (v == 0) return 0;
    final mb = (gb ? v * 1024 : v).round();
    return mb < 1 ? null : mb.clamp(1, 1 << 30);
  }

  static Future<int?> _askLimit(BuildContext context, int current) {
    final ctl = TextEditingController(text: current == 0 ? '' : '${current ~/ 1024 > 0 ? current / 1024 : current}');
    var gb = current == 0 || current >= 1024;
    String? error;
    return showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('Storage limit'),
          content: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: ctl,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
                  decoration: InputDecoration(hintText: '0 = no limit', errorText: error),
                  onChanged: (_) {
                    if (error != null) setState(() => error = null);
                  },
                ),
              ),
              const SizedBox(width: Space.md),
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: false, label: Text('MB')),
                  ButtonSegment(value: true, label: Text('GB')),
                ],
                selected: {gb},
                onSelectionChanged: (v) => setState(() => gb = v.first),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            TextButton(
              onPressed: () {
                final mb = parseLimitMb(ctl.text, gb: gb);
                if (mb == null) {
                  setState(() => error = 'Enter a size of at least 1 MB, or 0 for no limit');
                  return;
                }
                Navigator.pop(ctx, mb);
              },
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );
  }
}
