// Picking the look: a popover on the stage (not a route, so the stage's keys keep working) with
// a live-painted thumbnail per style, and the same tiles in Settings.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/visualizer/signal.dart';
import '../../core/visualizer/styles/aurora_painter.dart';
import '../../core/visualizer/styles/styles.dart';
import '../../core/visualizer/visualizer_settings.dart';
import '../../core/widgets/widgets.dart';

/// One look: a still thumbnail painted by the real painter from a fixed signal, and its name.
/// [style] null is "Off".
class StyleTile extends ConsumerStatefulWidget {
  const StyleTile({super.key, required this.style, required this.selected, this.onTap, this.focused = false});
  final VisualizerStyle? style;
  final bool selected;
  final bool focused;
  final VoidCallback? onTap;

  static const width = 120.0;
  static const height = 72.0;

  @override
  ConsumerState<StyleTile> createState() => _StyleTileState();
}

class _StyleTileState extends ConsumerState<StyleTile> {
  static final _engine = VisualizerEngine.preview();
  late final _colors = ValueNotifier<VisualColors>(VisualColors.brand);
  VisualizerPainter? _painter;
  Object? _key;

  @override
  void dispose() {
    _painter?.dispose();
    _colors.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final cover = ref.watch(currentTrackProvider.select((t) => t?.coverId));
    final palette = ref.watch(artworkPaletteProvider(cover)).value ?? ArtworkPalette.brand;
    _colors.value = palette.visualColors();
    final style = widget.style;
    final aurora = style == VisualizerStyle.aurora ? ref.watch(auroraProgramProvider).value : null;
    final key = (style, aurora);
    if (style != null && (_painter == null || _key != key)) {
      _key = key;
      _painter?.dispose();
      _painter = createVisualizerPainter(
        style,
        engine: _engine,
        colors: _colors,
        aurora: aurora,
        focus: Rect.fromCenter(
          center: const Offset(StyleTile.width / 2, StyleTile.height * 0.46),
          width: 26,
          height: 26,
        ),
      );
    }
    final label = style?.label ?? 'Off';
    final ring = widget.selected ? c.accent : (widget.focused ? c.textPrimary.withValues(alpha: 0.6) : c.outline);
    return Semantics(
      button: true,
      selected: widget.selected,
      label: style == null ? 'Visualizer off' : '${style.label} visualizer',
      child: Pressable(
        onTap: widget.onTap,
        borderRadius: Radii.circular(Radii.md),
        child: AnimatedContainer(
          duration: Motion.fast,
          width: StyleTile.width,
          height: StyleTile.height,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: Radii.circular(Radii.md),
            border: Border.all(color: ring, width: widget.selected || widget.focused ? 2 : 1),
            boxShadow: widget.selected ? [BoxShadow(color: c.accent.withValues(alpha: 0.35), blurRadius: 14)] : null,
          ),
          child: ClipRRect(
            borderRadius: Radii.circular(Radii.md - 2),
            child: Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [palette.backdrop(Brightness.dark), const Color(0xFF0B0B10)],
                    ),
                  ),
                ),
                if (style == null)
                  Center(child: Icon(Icons.visibility_off_rounded, color: c.textTertiary, size: 22))
                else
                  OverflowBox(
                    alignment: Alignment.topLeft,
                    maxWidth: StyleTile.width,
                    maxHeight: StyleTile.height,
                    child: CustomPaint(painter: _painter, size: const Size(StyleTile.width, StyleTile.height)),
                  ),
                if (style == VisualizerStyle.halo)
                  Align(
                    alignment: const Alignment(0, -0.08),
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        borderRadius: Radii.circular(4),
                        gradient: LinearGradient(colors: [_colors.value.secondary, _colors.value.primary]),
                      ),
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(Space.sm, Space.md, Space.sm, 5),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0xB3000000)],
                      ),
                    ),
                    child: Text(
                      label,
                      style: t.label.copyWith(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The choices in order: the looks offered (with or without the classic ones), then Off.
List<VisualizerStyle?> styleChoices(VisualizerSettings s) => [...s.styles, null];

/// The popover. Arrow keys move, Enter picks, Esc closes (see [StylePicker.handleKey]).
class StylePicker extends ConsumerStatefulWidget {
  const StylePicker({super.key, required this.onClose, this.ambient = false, this.columns = 3});
  final VoidCallback onClose;
  final int columns;

  /// The song plays the ambient look (no analysis yet).
  final bool ambient;

  /// The open picker's key handling, called by the shell's shortcuts first.
  static bool Function(KeyEvent e)? handleKey;

  @override
  ConsumerState<StylePicker> createState() => _StylePickerState();
}

class _StylePickerState extends ConsumerState<StylePicker> {
  int? _focus;

  @override
  void initState() {
    super.initState();
    StylePicker.handleKey = _key;
  }

  @override
  void dispose() {
    if (StylePicker.handleKey == _key) StylePicker.handleKey = null;
    super.dispose();
  }

  List<VisualizerStyle?> get _choices => styleChoices(ref.read(visualizerSettingsProvider));

  int get _selected {
    final s = ref.read(visualizerSettingsProvider);
    final i = _choices.indexOf(s.style);
    return s.on && i >= 0 ? i : _choices.length - 1;
  }

  void _choose(VisualizerStyle? style) {
    final n = ref.read(visualizerSettingsProvider.notifier);
    style == null ? n.setOn(false) : n.setStyle(style);
    setState(() => _focus = null);
  }

  bool _key(KeyEvent e) {
    final choices = _choices;
    if (e is KeyUpEvent) return false;
    final k = e.logicalKey;
    final cur = _focus ?? _selected;
    int? to;
    if (k == LogicalKeyboardKey.arrowRight) to = (cur + 1) % choices.length;
    if (k == LogicalKeyboardKey.arrowLeft) to = (cur - 1 + choices.length) % choices.length;
    final n = widget.columns;
    if (k == LogicalKeyboardKey.arrowDown) to = (cur + n) % choices.length;
    if (k == LogicalKeyboardKey.arrowUp) to = (cur - n + choices.length) % choices.length;
    if (to != null) {
      setState(() => _focus = to);
      return true;
    }
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter || k == LogicalKeyboardKey.space) {
      _choose(choices[cur]);
      return true;
    }
    if (k == LogicalKeyboardKey.escape) {
      widget.onClose();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final s = ref.watch(visualizerSettingsProvider);
    final choices = styleChoices(s);
    final picked = choices.indexOf(s.style);
    final selected = s.on && picked >= 0 ? picked : choices.length - 1;
    return TapRegion(
      onTapOutside: (_) => widget.onClose(),
      child: Material(
        type: MaterialType.transparency,
        child: Container(
          width: StyleTile.width * widget.columns + Space.sm * (widget.columns - 1) + Space.lg * 2 + 4,
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.lg),
          decoration: BoxDecoration(
            color: c.surfaceRaised.withValues(alpha: 0.94),
            borderRadius: Radii.circular(Radii.lg),
            border: Border.all(color: c.outline),
            boxShadow: Elevation.floating,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('VISUALIZER', style: t.overline.copyWith(color: c.textSecondary)),
                  const Spacer(),
                  if (widget.ambient) const AmbientPill(),
                ],
              ),
              const SizedBox(height: Space.md),
              Wrap(
                spacing: Space.sm,
                runSpacing: Space.sm,
                children: [
                  for (var i = 0; i < choices.length; i++)
                    StyleTile(
                      style: choices[i],
                      selected: i == selected,
                      focused: i == _focus,
                      onTap: () => _choose(choices[i]),
                    ),
                ],
              ),
              const SizedBox(height: Space.md),
              Text('V cycles · Shift+V goes back', style: t.caption.copyWith(color: c.textTertiary)),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Ambient": the song has no analysis yet, so the visuals are a gentle stand-in.
class AmbientPill extends StatelessWidget {
  const AmbientPill({super.key});

  @override
  Widget build(BuildContext context) => const Tooltip(
    message: 'Live visuals start once your server has analysed this song',
    child: Pill(label: 'Ambient', icon: Icons.blur_on_rounded),
  );
}
