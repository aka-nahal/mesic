// First version of the quality selector (features/now_playing owns the overhaul).
// Built on qualityPrefsProvider / currentQualityProvider / networkKindProvider.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';

Future<void> showQualitySheet(BuildContext context) =>
    showMesicSheet<void>(context, title: 'Streaming quality', builder: (_) => const QualitySheet());

class QualitySheet extends ConsumerWidget {
  const QualitySheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final prefs = ref.watch(qualityPrefsProvider);
    final network = ref.watch(networkKindProvider);
    final quality = ref.watch(currentQualityProvider);
    final originalAllowed = ref.watch(playerProvider.select((s) => s.originalAllowed));
    final notifier = ref.read(qualityPrefsProvider.notifier);
    final current = prefs.forNetwork(network);

    Widget option(TierChoice choice) {
      final selected = choice == current;
      final disabled = choice == TierChoice.original && !originalAllowed;
      final desc = choice == TierChoice.auto
          ? '${autoTier(network).label} on ${network.label.toLowerCase()}'
          : choice.tier!.description;
      return SheetTile(
        icon: selected ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
        label: choice.label,
        subtitle: disabled ? 'Not allowed by this server' : desc,
        selected: selected,
        onTap: disabled ? null : () => ref.read(playerProvider.notifier).setTier(choice),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (quality != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.md),
            child: Row(
              children: [
                QualityChip(quality: quality),
                const SizedBox(width: Space.md),
                Expanded(child: Text('Now: ${quality.summary}', style: t.bodySmall)),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.xxl, Space.sm, Space.xxl, Space.xs),
          child: Text('ON ${network.label.toUpperCase()}', style: t.overline.copyWith(color: c.accentStrong)),
        ),
        for (final choice in TierChoice.values) option(choice),
        const Divider(height: Space.xxl),
        _Row(label: 'Wi-Fi', value: prefs.wifi, onChanged: notifier.setWifi, originalAllowed: originalAllowed),
        _Row(
          label: 'Mobile data',
          value: prefs.mobile,
          onChanged: notifier.setMobile,
          originalAllowed: originalAllowed,
        ),
        _Row(
          label: 'Downloads',
          value: prefs.download,
          onChanged: notifier.setDownload,
          originalAllowed: originalAllowed,
        ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.label, required this.value, required this.onChanged, required this.originalAllowed});
  final String label;
  final TierChoice value;
  final ValueChanged<TierChoice> onChanged;
  final bool originalAllowed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: Space.xxl, vertical: Space.sm),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.text.bodyStrong),
        const SizedBox(height: Space.sm),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final c in TierChoice.values)
              if (c != TierChoice.original || originalAllowed || value == TierChoice.original)
                Pill(label: c.label, selected: c == value, onTap: () => onChanged(c)),
          ],
        ),
      ],
    ),
  );
}
