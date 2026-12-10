// Audio quality: the now-playing feature's QualitySettingsPanel (streaming tier per network,
// download tier, data saver) inside a settings card.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/player/player_providers.dart';
import '../../../core/theme/tokens.dart';
import '../../now_playing/quality_settings_panel.dart';
import '../settings_widgets.dart';

class QualitySection extends ConsumerWidget {
  const QualitySection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final network = ref.watch(networkKindProvider);
    return SettingsGroup(
      title: 'Streaming and downloads',
      footer: 'Auto streams High on Wi-Fi and Normal on mobile data. You are on ${network.label}.',
      children: const [Padding(padding: EdgeInsets.all(Space.lg), child: QualitySettingsPanel())],
    );
  }
}
