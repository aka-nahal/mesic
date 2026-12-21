// Appearance: theme (dark / light / system) with live previews, true black, dynamic colour, and
// the full-screen player's visualizer.
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/lyrics/lyrics_prefs.dart';
import '../../../core/platform/system_accent.dart';
import '../../../core/router/routes.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/theme_settings.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import '../../ambient/ambient_picker.dart';
import '../../ambient/ambient_prefs.dart';
import '../settings_widgets.dart';
import 'lights_group.dart';
import 'visualizer_group.dart';

class AppearanceSection extends ConsumerWidget {
  const AppearanceSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(themeSettingsProvider);
    final ctl = ref.read(themeSettingsProvider.notifier);
    final accent = ref.watch(systemAccentProvider);
    final hasAccent = accent.value != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          title: 'Theme',
          children: [
            Padding(
              padding: const EdgeInsets.all(Space.lg),
              child: Row(
                children: [
                  for (final (mode, label) in const [
                    (ThemeMode.dark, 'Dark'),
                    (ThemeMode.light, 'Light'),
                    (ThemeMode.system, 'System'),
                  ]) ...[
                    if (mode != ThemeMode.dark) const SizedBox(width: Space.md),
                    Expanded(
                      child: _ThemeCard(
                        mode: mode,
                        label: label,
                        selected: theme.mode == mode,
                        trueBlack: theme.trueBlack,
                        onTap: () => ctl.setMode(mode),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            SettingsSwitch(
              icon: Icons.contrast_rounded,
              title: 'True black',
              subtitle: 'Pure black backgrounds in dark mode. Easy on OLED screens',
              value: theme.trueBlack,
              onChanged: theme.mode == ThemeMode.light ? null : ctl.setTrueBlack,
            ),
          ],
        ),
        SettingsGroup(
          title: 'Colour',
          footer: hasAccent || accent.isLoading
              ? null
              : "This device doesn't share a system colour, so Mesic pink stays.",
          children: [
            SettingsSwitch(
              icon: Icons.palette_rounded,
              title: 'Dynamic colour',
              subtitle: hasAccent
                  ? 'Use your system accent instead of Mesic pink'
                  : 'Use your system accent (Android 12+, Windows, macOS, GNOME)',
              value: theme.dynamicColor && hasAccent,
              onChanged: hasAccent ? ctl.setDynamicColor : null,
            ),
            if (hasAccent)
              Padding(
                padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.lg),
                child: Row(
                  children: [
                    _Swatch(color: Brand.pink, label: 'Mesic pink', selected: !theme.dynamicColor),
                    const SizedBox(width: Space.lg),
                    _Swatch(color: accent.value!, label: 'System', selected: theme.dynamicColor),
                  ],
                ),
              ),
          ],
        ),
        SettingsGroup(
          title: 'Lyrics',
          children: [
            SettingsSwitch(
              icon: Icons.waves_rounded,
              title: 'Dynamic lyrics',
              subtitle:
                  'Lines glide into place one after another, and the ones around the line being sung '
                  'soften so it stands out',
              value: ref.watch(lyricsPrefsProvider).motion,
              onChanged: (v) => ref.read(lyricsPrefsProvider.notifier).set(LyricsPrefs(motion: v)),
            ),
          ],
        ),
        if (ambientSupported) const _AmbientGroup(),
        const VisualizerSettingsGroup(),
        if (!kIsWeb) const LightsSettingsGroup(),
      ],
    );
  }
}

class _ThemeCard extends StatelessWidget {
  const _ThemeCard({
    required this.mode,
    required this.label,
    required this.selected,
    required this.trueBlack,
    required this.onTap,
  });
  final ThemeMode mode;
  final String label;
  final bool selected;
  final bool trueBlack;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dark = MesicColors.dark(trueBlack: trueBlack);
    const light = MesicColors.light;
    final preview = switch (mode) {
      ThemeMode.dark => _Preview(colors: dark, accent: c.accent),
      ThemeMode.light => _Preview(colors: light, accent: c.accent),
      ThemeMode.system => Row(
        children: [
          Expanded(
            child: _Preview(colors: light, accent: c.accent, half: true),
          ),
          Expanded(
            child: _Preview(colors: dark, accent: c.accent, half: true),
          ),
        ],
      ),
    };
    return Semantics(
      button: true,
      selected: selected,
      label: '$label theme',
      child: Pressable(
        onTap: onTap,
        borderRadius: Radii.circular(Radii.md),
        child: Column(
          children: [
            AnimatedContainer(
              duration: Motion.medium,
              curve: Motion.emphasized,
              height: 92,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                borderRadius: Radii.circular(Radii.md),
                border: Border.all(color: selected ? c.accent : c.outline, width: selected ? 2 : 1),
                boxShadow: selected ? [BoxShadow(color: c.accent.withValues(alpha: 0.3), blurRadius: 16)] : null,
              ),
              child: ClipRRect(borderRadius: Radii.circular(Radii.sm), child: preview),
            ),
            const SizedBox(height: Space.sm),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedSwitcher(
                  duration: Motion.fast,
                  child: selected
                      ? Padding(
                          key: const ValueKey(true),
                          padding: const EdgeInsets.only(right: Space.xs),
                          child: Icon(Icons.check_circle_rounded, size: 16, color: c.accent),
                        )
                      : const SizedBox.shrink(key: ValueKey(false)),
                ),
                Text(label, style: context.text.label.copyWith(color: selected ? c.textPrimary : c.textSecondary)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A tiny mock of the app (sidebar strip, cards, a play button) in [colors].
class _Preview extends StatelessWidget {
  const _Preview({required this.colors, required this.accent, this.half = false});
  final MesicColors colors;
  final Color accent;
  final bool half;

  @override
  Widget build(BuildContext context) {
    final line = colors.textPrimary.withValues(alpha: 0.22);
    return Container(
      color: colors.background,
      padding: const EdgeInsets.all(Space.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: half ? 22 : 40,
            height: 6,
            decoration: BoxDecoration(color: colors.textPrimary, borderRadius: Radii.circular(3)),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: Row(
              children: [
                for (var i = 0; i < (half ? 1 : 3); i++) ...[
                  if (i > 0) const SizedBox(width: 4),
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(color: colors.surfaceHigh, borderRadius: Radii.circular(4)),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Container(
                  height: 4,
                  decoration: BoxDecoration(color: line, borderRadius: Radii.circular(2)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.color, required this.label, required this.selected});
  final Color color;
  final String label;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      children: [
        AnimatedContainer(
          duration: Motion.medium,
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(color: selected ? c.textPrimary : Colors.transparent, width: 2),
          ),
        ),
        const SizedBox(width: Space.sm),
        Text(label, style: context.text.bodySmall.copyWith(color: selected ? c.textPrimary : c.textSecondary)),
      ],
    );
  }
}

/// Android: the ambient display (lyrics and cover on true black for a phone on the table).
class _AmbientGroup extends ConsumerWidget {
  const _AmbientGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(ambientPrefsProvider);
    final set = ref.read(ambientPrefsProvider.notifier).set;
    return SettingsGroup(
      title: 'Ambient display',
      footer:
          'Open it from the player\'s menu or the lyrics screen. Android keeps the real always-on display '
          'for itself, so this is Mesic\'s own screen, kept as dark as one: on an OLED screen only the words '
          'and the cover light up.',
      children: [
        SettingsBlock(
          icon: Icons.style_rounded,
          title: 'Design',
          subtitle: '${p.design.label}: ${p.design.description}. Swipe sideways on the display to change it.',
          child: const AmbientDesignPicker(),
        ),
        SettingsTile(
          icon: Icons.view_carousel_rounded,
          title: 'See every design live',
          subtitle: 'Opens the display with all of them playing side by side',
          chevron: true,
          onTap: () {
            set(p.copyWith(introduced: false));
            context.open(AppRoutes.ambient);
          },
        ),
        SettingsSwitch(
          icon: Icons.lock_rounded,
          title: 'Show over the lock screen',
          subtitle: 'Wake the phone and the lyrics are still there, without unlocking',
          value: p.overLockScreen,
          onChanged: (v) => set(p.copyWith(overLockScreen: v)),
        ),
        SettingsSwitch(
          icon: Icons.brightness_low_rounded,
          title: 'Dim after a while',
          subtitle: 'Turns the screen down after 20 seconds without a touch; a tap brings it back',
          value: p.dim,
          onChanged: (v) => set(p.copyWith(dim: v)),
        ),
        SettingsSwitch(
          icon: Icons.schedule_rounded,
          title: 'Clock',
          subtitle: 'The time and date on top (the Clock design always shows them)',
          value: p.clock,
          onChanged: (v) => set(p.copyWith(clock: v)),
        ),
        SettingsTile(
          icon: Icons.dark_mode_rounded,
          title: 'Open the ambient display',
          chevron: true,
          onTap: () => context.open(AppRoutes.ambient),
        ),
      ],
    );
  }
}
