// Downloads & storage: the offline screen owns the settings; this points there.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/player/player_providers.dart';
import '../../../core/router/routes.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import '../settings_widgets.dart';

class DownloadsSection extends ConsumerWidget {
  const DownloadsSection({super.key, this.onQuality});

  /// Jumps to Audio quality (download tier lives there).
  final VoidCallback? onQuality;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final tier = ref.watch(qualityPrefsProvider.select((p) => p.download));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Pressable(
          onTap: () => context.open(AppRoutes.downloads),
          borderRadius: Radii.circular(Radii.lg),
          scale: 0.98,
          child: Container(
            padding: const EdgeInsets.all(Space.xl),
            decoration: BoxDecoration(
              borderRadius: Radii.circular(Radii.lg),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Brand.violet.withValues(alpha: 0.28), c.accent.withValues(alpha: 0.14), c.surface],
                stops: const [0, 0.5, 1],
              ),
              border: Border.all(color: c.outline),
            ),
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(gradient: Brand.signature, borderRadius: Radii.circular(Radii.md)),
                  child: const Icon(Icons.download_for_offline_rounded, color: Colors.white, size: 28),
                ),
                const SizedBox(width: Space.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Downloads', style: t.title),
                      const SizedBox(height: 2),
                      Text(
                        'Music saved on this device, storage limit, Wi-Fi only and auto-download of liked songs',
                        style: t.bodySmall.copyWith(color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: Space.sm),
                Icon(Icons.chevron_right_rounded, color: c.textTertiary),
              ],
            ),
          ),
        ),
        const SizedBox(height: Space.xxl),
        SettingsGroup(
          children: [
            SettingsTile(
              icon: Icons.high_quality_rounded,
              title: 'Download quality',
              subtitle: tier.label,
              chevron: onQuality != null,
              onTap: onQuality,
            ),
          ],
        ),
      ],
    );
  }
}
