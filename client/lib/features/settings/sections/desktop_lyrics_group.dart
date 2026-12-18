// Settings > Playback on the desktop: desktop lyrics. On/off, placing the strip again, and
// (under Advanced) everything about how the lyrics look.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/platform/lyrics_overlay.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import '../settings_widgets.dart';

/// Colours offered for custom lyrics (the first is plain white).
const overlaySwatches = [
  0xFFFFFFFF,
  0xFFFFE08A,
  0xFFFFB3C7,
  0xFFB8F2E6,
  0xFFA7D8FF,
  0xFFD3B8FF,
  0xFFFFC59E,
  0xFF000000,
];

class DesktopLyricsGroup extends ConsumerStatefulWidget {
  const DesktopLyricsGroup({super.key});

  @override
  ConsumerState<DesktopLyricsGroup> createState() => _DesktopLyricsGroupState();
}

class _DesktopLyricsGroupState extends ConsumerState<DesktopLyricsGroup> {
  bool _advanced = false;

  @override
  Widget build(BuildContext context) {
    final p = ref.watch(lyricsOverlayProvider);
    final ctl = ref.read(lyricsOverlayProvider.notifier);
    final c = context.colors;
    return SettingsGroup(
      title: 'Desktop lyrics',
      footer: p.enabled && p.snapped
          ? 'Snapped: it has no frame and clicks go straight through it. Turn it off here, or press '
                'Move or resize to see the frame again.'
          : 'Lyrics show up only while a song with synced lyrics plays; the rest of the time the '
                'strip is invisible.',
      children: [
        SettingsSwitch(
          icon: Icons.subtitles_rounded,
          title: 'Lyrics on the desktop',
          subtitle: p.enabled
              ? (p.snapped
                    ? 'Snapped in place'
                    : 'Drag the strip over an empty part of your screen, then press Snap here')
              : 'Float the words being sung over an empty corner of your screen while you work',
          value: p.enabled,
          onChanged: ctl.setEnabled,
        ),
        if (p.enabled)
          Padding(
            padding: const EdgeInsets.fromLTRB(68, 0, Space.lg, Space.md),
            child: Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                MesicButton.tonal(label: 'Move or resize', icon: Icons.open_with_rounded, onPressed: ctl.reposition),
                MesicButton.ghost(label: 'Put it back', icon: Icons.restart_alt_rounded, onPressed: ctl.resetPlace),
              ],
            ),
          ),
        SettingsTile(
          icon: Icons.tune_rounded,
          title: 'Advanced',
          subtitle: 'Size, lines, colour, background, effects',
          onTap: () => setState(() => _advanced = !_advanced),
          trailing: AnimatedRotation(
            turns: _advanced ? 0.5 : 0,
            duration: Motion.medium,
            child: Icon(Icons.expand_more_rounded, color: c.textTertiary),
          ),
        ),
        AnimatedSize(
          duration: Motion.medium,
          curve: Motion.emphasized,
          alignment: Alignment.topCenter,
          child: _advanced
              ? OverlayStyleEditor(style: p.style, onChanged: ctl.setStyle)
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// Every look setting of the overlay.
class OverlayStyleEditor extends StatelessWidget {
  const OverlayStyleEditor({super.key, required this.style, required this.onChanged});
  final OverlayStyle style;
  final ValueChanged<OverlayStyle> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = style;
    final slider = SliderTheme.of(context)
        .copyWith(activeTrackColor: c.accent, thumbColor: c.accent, overlayColor: c.accent.withValues(alpha: 0.14));
    final size = s.fontSize;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsBlock(
          icon: Icons.format_size_rounded,
          title: 'Text size',
          subtitle: size == null ? 'Fits the height of the strip' : 'Long lines shrink to fit',
          trailing: Text(
            size == null ? 'Auto' : '${size.round()} pt',
            style: context.text.numeric.copyWith(color: size == null ? c.textSecondary : c.accentStrong),
          ),
          child: Row(
            children: [
              FilterChip(
                label: const Text('Auto'),
                selected: size == null,
                onSelected: (on) => onChanged(s.copyWith(fontSize: () => on ? null : 32)),
              ),
              Expanded(
                child: SliderTheme(
                  data: slider,
                  child: Slider(
                    value: (size ?? 32).clamp(OverlayStyle.minFont, OverlayStyle.maxFont),
                    min: OverlayStyle.minFont,
                    max: OverlayStyle.maxFont,
                    divisions: (OverlayStyle.maxFont - OverlayStyle.minFont).round() ~/ 2,
                    label: '${(size ?? 32).round()} pt',
                    onChanged: (v) => onChanged(s.copyWith(fontSize: () => v.roundToDouble())),
                  ),
                ),
              ),
            ],
          ),
        ),
        SettingsBlock(
          icon: Icons.notes_rounded,
          title: 'Lines',
          child: Segmented<int>(
            options: const [SegmentOption(1, 'Line being sung'), SegmentOption(2, 'With the next one')],
            value: s.lines,
            onChanged: (v) => onChanged(s.copyWith(lines: v)),
          ),
        ),
        SettingsBlock(
          icon: Icons.format_align_center_rounded,
          title: 'Alignment',
          child: Segmented<OverlayAlign>(
            options: const [
              SegmentOption(OverlayAlign.left, 'Left', icon: Icons.format_align_left_rounded),
              SegmentOption(OverlayAlign.center, 'Centre', icon: Icons.format_align_center_rounded),
              SegmentOption(OverlayAlign.right, 'Right', icon: Icons.format_align_right_rounded),
            ],
            value: s.align,
            onChanged: (v) => onChanged(s.copyWith(align: v)),
          ),
        ),
        SettingsBlock(
          icon: Icons.palette_rounded,
          title: 'Colour',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Segmented<OverlayTint>(
                options: const [
                  SegmentOption(OverlayTint.album, 'From the cover'),
                  SegmentOption(OverlayTint.white, 'White'),
                  SegmentOption(OverlayTint.custom, 'Pick'),
                ],
                value: s.tint,
                onChanged: (v) => onChanged(s.copyWith(tint: v)),
              ),
              if (s.tint == OverlayTint.custom) ...[
                const SizedBox(height: Space.md),
                Wrap(
                  spacing: Space.sm,
                  runSpacing: Space.sm,
                  children: [
                    for (final argb in overlaySwatches)
                      _Swatch(
                        color: Color(argb),
                        selected: s.customColor == argb,
                        onTap: () => onChanged(s.copyWith(customColor: argb)),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        SettingsBlock(
          icon: Icons.layers_rounded,
          title: 'Background',
          subtitle: switch (s.backdrop) {
            OverlayBackdrop.none => 'Just the words',
            OverlayBackdrop.shadow => 'A soft shadow keeps the words readable on light windows',
            OverlayBackdrop.card => 'A dark translucent card behind the words',
          },
          child: Segmented<OverlayBackdrop>(
            options: const [
              SegmentOption(OverlayBackdrop.none, 'None'),
              SegmentOption(OverlayBackdrop.shadow, 'Shadow'),
              SegmentOption(OverlayBackdrop.card, 'Card'),
            ],
            value: s.backdrop,
            onChanged: (v) => onChanged(s.copyWith(backdrop: v)),
          ),
        ),
        SettingsBlock(
          icon: Icons.opacity_rounded,
          title: 'Opacity',
          trailing: Text(
            '${(s.opacity * 100).round()} %',
            style: context.text.numeric.copyWith(color: c.textSecondary),
          ),
          child: SliderTheme(
            data: slider,
            child: Slider(
              value: s.opacity,
              min: 0.2,
              divisions: 16,
              label: '${(s.opacity * 100).round()} %',
              onChanged: (v) => onChanged(s.copyWith(opacity: v)),
            ),
          ),
        ),
        SettingsSwitch(
          icon: Icons.gradient_rounded,
          title: 'Fill as it is sung',
          subtitle: 'The line lights up word by word',
          value: s.fill,
          onChanged: (v) => onChanged(s.copyWith(fill: v)),
        ),
        SettingsSwitch(
          icon: Icons.blur_on_rounded,
          title: 'Glow',
          subtitle: 'A soft glow in the cover\'s colour behind the words being sung',
          value: s.glow,
          onChanged: s.fill ? (v) => onChanged(s.copyWith(glow: v)) : null,
        ),
        SettingsSwitch(
          icon: Icons.format_bold_rounded,
          title: 'Bold text',
          value: s.bold,
          onChanged: (v) => onChanged(s.copyWith(bold: v)),
        ),
        SettingsSwitch(
          icon: Icons.pause_circle_outline_rounded,
          title: 'Hide when paused',
          subtitle: 'Fades out a few seconds after the music stops',
          value: s.hideWhenPaused,
          onChanged: (v) => onChanged(s.copyWith(hideWhenPaused: v)),
        ),
        SettingsSwitch(
          icon: Icons.music_note_rounded,
          title: 'Song title when there are no lyrics',
          subtitle: 'Otherwise the strip stays empty for those songs',
          value: s.fallback == OverlayFallback.title,
          onChanged: (v) => onChanged(s.copyWith(fallback: v ? OverlayFallback.title : OverlayFallback.nothing)),
        ),
        if (s != const OverlayStyle())
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.md),
            child: Align(
              alignment: Alignment.centerLeft,
              child: MesicButton.ghost(
                label: 'Back to the default look',
                icon: Icons.restart_alt_rounded,
                onPressed: () => onChanged(const OverlayStyle()),
              ),
            ),
          ),
      ],
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.color, required this.selected, required this.onTap});
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Colour #${color.toARGB32().toRadixString(16).substring(2).toUpperCase()}',
      child: Pressable(
        onTap: onTap,
        borderRadius: Radii.circular(Radii.pill),
        child: AnimatedContainer(
          duration: Motion.fast,
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? c.accent : c.textPrimary.withValues(alpha: 0.2),
              width: selected ? 3 : 1,
            ),
          ),
        ),
      ),
    );
  }
}
