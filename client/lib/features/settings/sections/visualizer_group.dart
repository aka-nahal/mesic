// Settings > Appearance > Full screen & visualizer.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/tokens.dart';
import '../../../core/visualizer/visualizer_settings.dart';
import '../../fullscreen/style_picker.dart';
import '../settings_widgets.dart';

class VisualizerSettingsGroup extends ConsumerWidget {
  const VisualizerSettingsGroup({super.key});

  static bool get _desktop =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(visualizerSettingsProvider);
    final n = ref.read(visualizerSettingsProvider.notifier);
    final osCalm = MediaQuery.disableAnimationsOf(context);
    return SettingsGroup(
      title: 'Full screen & visualizer',
      footer:
          "Visuals come from your server's analysis of each song. Songs it hasn't analysed yet get a gentle "
          'ambient look.',
      children: [
        SettingsSwitch(
          icon: Icons.graphic_eq_rounded,
          title: 'Visualizer',
          subtitle: 'Visuals that move with the music in full screen.',
          value: s.on,
          onChanged: n.setOn,
        ),
        Opacity(
          opacity: s.on ? 1 : 0.5,
          child: IgnorePointer(
            ignoring: !s.on,
            child: SettingsBlock(
              icon: Icons.auto_awesome_rounded,
              title: 'Style',
              child: Wrap(
                spacing: Space.sm,
                runSpacing: Space.sm,
                children: [
                  for (final style in s.styles)
                    StyleTile(style: style, selected: s.on && s.style == style, onTap: () => n.setStyle(style)),
                ],
              ),
            ),
          ),
        ),
        SettingsSwitch(
          icon: Icons.computer_rounded,
          title: 'Classic visualizers',
          subtitle: 'Retro looks in the spirit of the old desktop media players: Scope, Kaleido and Tunnel.',
          value: s.classic,
          onChanged: s.on ? n.setClassic : null,
        ),
        SettingsSwitch(
          icon: Icons.blur_circular_rounded,
          title: 'Around the cover in Now playing',
          subtitle: 'A soft halo that follows the music.',
          value: s.accent,
          onChanged: s.on ? n.setAccent : null,
        ),
        SettingsSwitch(
          icon: Icons.slow_motion_video_rounded,
          title: 'Reduce motion',
          subtitle: osCalm ? 'Your system asks for less motion.' : 'Calmer, slower visuals with no pulses.',
          value: s.calm || osCalm,
          onChanged: osCalm ? null : n.setCalm,
        ),
        if (_desktop)
          SettingsSwitch(
            icon: Icons.fullscreen_rounded,
            title: 'Use the whole screen',
            subtitle: 'Off keeps full screen inside the window.',
            value: s.osFullscreen,
            onChanged: n.setOsFullscreen,
          ),
      ],
    );
  }
}
