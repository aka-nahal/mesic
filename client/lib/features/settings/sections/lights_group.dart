// Settings > Appearance > Lights: the camera flash (Android), OpenRGB and WLED following the
// music (core/lights/lights.dart).
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/lights/lights.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/visualizer/visualizer_settings.dart';
import '../../collections/widgets/collection_common.dart' show confirmAction, promptText;
import '../settings_widgets.dart';

class LightsSettingsGroup extends ConsumerWidget {
  const LightsSettingsGroup({super.key});

  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(lightsSettingsProvider);
    final n = ref.read(lightsSettingsProvider.notifier);
    final hasFlash = (ref.watch(torchLevelsProvider).value ?? 0) > 0;
    final rgb = ref.watch(openRgbStatusProvider);
    final wled = ref.watch(wledStatusProvider);
    return SettingsGroup(
      title: 'Lights',
      footer:
          "Lights follow your server's analysis of each song, so they need no microphone. Songs it hasn't "
          'analysed yet get a gentle glow and no beats.',
      children: [
        if (hasFlash) const _FlashSwitch(),
        SettingsSwitch(
          icon: Icons.keyboard_alt_outlined,
          title: 'OpenRGB',
          subtitle: !s.openRgb
              ? 'Keyboards, mice, fans, RAM, LED strips and DIY lights, through OpenRGB. Start its SDK server first.'
              : _openRgbLine(rgb),
          value: s.openRgb,
          onChanged: n.setOpenRgb,
        ),
        if (s.openRgb)
          SettingsTile(
            icon: Icons.dns_outlined,
            title: 'OpenRGB server',
            subtitle:
                '${s.openRgbHost}:${s.openRgbPort}'
                '${_android ? ' · the address of the computer running OpenRGB' : ''}',
            chevron: true,
            onTap: () async {
              final v = await promptText(
                context,
                title: 'OpenRGB server',
                initial: '${s.openRgbHost}:${s.openRgbPort}',
                hint: '127.0.0.1:6742',
                message: 'In OpenRGB: SDK Server > Start Server. From a phone, use the address of that computer.',
              );
              if (v == null) return;
              final (host, port) = _hostPort(v);
              n.setOpenRgbServer(host, port);
            },
          ),
        SettingsSwitch(
          icon: Icons.light_outlined,
          title: 'WLED',
          subtitle: 'LED strips running WLED, straight over Wi-Fi.',
          value: s.wled,
          onChanged: n.setWled,
        ),
        if (s.wled) ...[
          for (final a in s.wledAddresses)
            SettingsTile(
              icon: Icons.linear_scale_rounded,
              iconColor: wled[a]?.error != null ? context.colors.danger : null,
              title: wled[a]?.name ?? a,
              subtitle: switch (wled[a]) {
                null => 'Connecting…',
                final st when st.error != null => st.error,
                final st => '$a · ${st.leds} LEDs',
              },
              trailing: IconButton(
                tooltip: 'Remove',
                icon: const Icon(Icons.close_rounded),
                onPressed: () => n.removeWled(a),
              ),
            ),
          SettingsTile(
            icon: Icons.add_rounded,
            title: 'Add a strip',
            onTap: () async {
              final v = await promptText(
                context,
                title: 'Add a WLED strip',
                hint: '192.168.1.40',
                confirmLabel: 'Add',
                message: "The strip's address, as shown in the WLED app (Info, or your router).",
              );
              if (v != null) n.addWled(v);
            },
          ),
        ],
      ],
    );
  }

  static String _openRgbLine(OpenRgbStatus? st) {
    if (st == null) return 'Connecting…';
    if (!st.connected) return st.error ?? 'Not connected.';
    if (st.devices.isEmpty) return 'Connected, but OpenRGB has no devices.';
    final shown = st.devices.take(4).join(', ');
    final more = st.devices.length > 4 ? ' and ${st.devices.length - 4} more' : '';
    return 'Connected: $shown$more.';
  }

  static (String, int) _hostPort(String v) {
    final t = v.trim();
    final i = t.lastIndexOf(':');
    if (i > 0) {
      final p = int.tryParse(t.substring(i + 1));
      if (p != null && p > 0 && p < 65536) return (t.substring(0, i), p);
    }
    return (t, openRgbDefaultPort);
  }
}

/// Android: the camera flash on the beat. Turning it on warns about flashing light first.
class _FlashSwitch extends ConsumerWidget {
  const _FlashSwitch();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(lightsSettingsProvider.select((s) => s.flash));
    final calm = ref.watch(visualizerSettingsProvider.select((s) => s.calm)) || MediaQuery.disableAnimationsOf(context);
    return SettingsSwitch(
      icon: Icons.flashlight_on_rounded,
      title: 'Flash on the beat',
      subtitle: calm
          ? 'Stays dark while Reduce motion is on.'
          : 'The camera flash pulses with the beat, at most three times a second. Works with the screen off.',
      value: on && !calm,
      onChanged: calm
          ? null
          : (v) async {
              if (v) {
                final ok = await confirmAction(
                  context,
                  title: 'Flash on the beat?',
                  message:
                      'The flash blinks with the music. Flashing light can trigger seizures in people with '
                      'photosensitive epilepsy, so leave this off if that could affect you or anyone nearby. '
                      "Don't point it at anyone's eyes.",
                  confirmLabel: 'Turn on',
                );
                if (!ok) return;
              }
              ref.read(lightsSettingsProvider.notifier).setFlash(v);
            },
    );
  }
}
