// Compact quality settings for the Settings screen: what is streaming now, one row of choices
// each for Wi-Fi, mobile data and downloads (the network in use is marked), and the data
// saver. Self-contained: embed `const QualitySettingsPanel()` anywhere.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'quality_sheet.dart';

class QualitySettingsPanel extends ConsumerStatefulWidget {
  const QualitySettingsPanel({super.key});

  @override
  ConsumerState<QualitySettingsPanel> createState() => _QualitySettingsPanelState();
}

class _QualitySettingsPanelState extends ConsumerState<QualitySettingsPanel> {
  @override
  void initState() {
    super.initState();
    refreshOriginalAllowed(ref);
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(qualityPrefsProvider);
    final network = ref.watch(networkKindProvider);
    final quality = ref.watch(currentQualityProvider);
    final originalAllowed = ref.watch(playerProvider.select((s) => s.originalAllowed));
    final live = network == NetworkKind.offline ? null : QualityTarget.of(network);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (quality != null) ...[
          NowStreamingCard(quality: quality, network: network, compact: true),
          const SizedBox(height: Space.lg),
        ],
        for (final target in QualityTarget.values) ...[
          _TargetRow(
            target: target,
            live: target == live,
            value: target.choiceIn(prefs),
            resolved: target.resolve(target.choiceIn(prefs), prefs, originalAllowed: originalAllowed),
            capped: target == QualityTarget.mobile && prefs.dataSaver,
            originalAllowed: originalAllowed,
            onChanged: (c) => setQualityChoice(ref, target, c),
          ),
          const SizedBox(height: Space.lg),
        ],
        DataSaverTile(
          on: prefs.dataSaver,
          onChanged: ref.read(qualityPrefsProvider.notifier).setDataSaver,
          dense: true,
        ),
        const SizedBox(height: Space.xs),
        Align(
          alignment: Alignment.centerLeft,
          child: MesicButton.ghost(
            label: 'What do these mean?',
            icon: Icons.tune_rounded,
            onPressed: () => showQualitySheet(context),
          ),
        ),
      ],
    );
  }
}

class _TargetRow extends StatelessWidget {
  const _TargetRow({
    required this.target,
    required this.live,
    required this.value,
    required this.resolved,
    required this.capped,
    required this.originalAllowed,
    required this.onChanged,
  });
  final QualityTarget target;
  final bool live;
  final TierChoice value;
  final Tier resolved;
  final bool capped;
  final bool originalAllowed;
  final ValueChanged<TierChoice> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final note = capped
        ? 'Data saver: Low'
        : value == TierChoice.auto
        ? 'Auto · ${resolved.label} · ${dataPerHourLabel(resolved)}'
        : dataPerHourLabel(resolved);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(target.icon, size: 18, color: live ? c.accentStrong : c.textSecondary),
            const SizedBox(width: Space.sm),
            Text(target.label, style: t.bodyStrong),
            if (live) ...[const SizedBox(width: Space.sm), Tag('IN USE', color: c.accentStrong)],
            const SizedBox(width: Space.md),
            Expanded(
              child: Text(
                note,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: t.caption,
              ),
            ),
          ],
        ),
        const SizedBox(height: Space.sm),
        Opacity(
          opacity: capped ? 0.5 : 1,
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final ch in TierChoice.values)
                _ChoiceChip(
                  label: ch.label,
                  selected: ch == value,
                  enabled: ch != TierChoice.original || originalAllowed,
                  tooltip: ch == TierChoice.original && !originalAllowed
                      ? 'Not on this server'
                      : '${choiceBitrateLabel(ch)} · ${choiceDescription(ch)}',
                  onTap: () => onChanged(ch),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ChoiceChip extends StatelessWidget {
  const _ChoiceChip({
    required this.label,
    required this.selected,
    required this.enabled,
    required this.tooltip,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final bool enabled;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = !enabled ? c.textTertiary : (selected ? c.onAccent : c.textPrimary);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        selected: selected,
        enabled: enabled,
        button: true,
        child: Pressable(
          onTap: enabled ? onTap : null,
          borderRadius: Radii.circular(Radii.pill),
          builder: (context, hovered, child) => AnimatedContainer(
            duration: Motion.fast,
            // No alignment: the chip hugs its label (an alignment would stretch it full width).
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: selected ? c.accent : c.textPrimary.withValues(alpha: !enabled ? 0.03 : (hovered ? 0.14 : 0.08)),
              borderRadius: Radii.circular(Radii.pill),
            ),
            child: child,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!enabled) ...[Icon(Icons.lock_rounded, size: 12, color: fg), const SizedBox(width: 4)],
              Text(label, style: context.text.label.copyWith(color: fg)),
            ],
          ),
        ),
      ),
    );
  }
}
