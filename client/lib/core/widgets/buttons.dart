import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import 'pressable.dart';

enum ButtonVariant { primary, tonal, ghost, inverse }

enum ButtonSize { small, medium, large }

/// Pill button. `primary` = brand pink, `tonal` = subtle fill, `ghost` = outline,
/// `inverse` = white on dark (used on artwork backdrops).
class MesicButton extends StatelessWidget {
  const MesicButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.variant = ButtonVariant.primary,
    this.size = ButtonSize.medium,
    this.loading = false,
    this.expand = false,
    this.color,
  });

  const MesicButton.primary({
    Key? key,
    required String label,
    VoidCallback? onPressed,
    IconData? icon,
    ButtonSize size = ButtonSize.medium,
    bool loading = false,
    bool expand = false,
  }) : this(key: key, label: label, onPressed: onPressed, icon: icon, size: size, loading: loading, expand: expand);

  const MesicButton.tonal({
    Key? key,
    required String label,
    VoidCallback? onPressed,
    IconData? icon,
    ButtonSize size = ButtonSize.medium,
    bool expand = false,
  }) : this(
         key: key,
         label: label,
         onPressed: onPressed,
         icon: icon,
         size: size,
         variant: ButtonVariant.tonal,
         expand: expand,
       );

  const MesicButton.ghost({
    Key? key,
    required String label,
    VoidCallback? onPressed,
    IconData? icon,
    ButtonSize size = ButtonSize.medium,
    bool expand = false,
  }) : this(
         key: key,
         label: label,
         onPressed: onPressed,
         icon: icon,
         size: size,
         variant: ButtonVariant.ghost,
         expand: expand,
       );

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final ButtonVariant variant;
  final ButtonSize size;
  final bool loading;
  final bool expand;

  /// Overrides the primary fill (e.g. a palette accent).
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final enabled = onPressed != null && !loading;
    final (height, pad, fontSize, iconSize) = switch (size) {
      ButtonSize.small => (34.0, 14.0, 13.0, 16.0),
      ButtonSize.medium => (44.0, 20.0, 14.5, 19.0),
      ButtonSize.large => (54.0, 28.0, 16.0, 22.0),
    };
    final (bg, fg, border) = switch (variant) {
      ButtonVariant.primary => (color ?? c.accent, c.onAccent, null),
      ButtonVariant.tonal => (c.textPrimary.withValues(alpha: 0.09), c.textPrimary, null),
      ButtonVariant.ghost => (Colors.transparent, c.textPrimary, c.textPrimary.withValues(alpha: 0.28)),
      ButtonVariant.inverse => (c.textPrimary, c.background, null),
    };
    final style = t.label.copyWith(color: fg, fontSize: fontSize, fontWeight: FontWeight.w700);
    final content = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (loading)
          SizedBox.square(
            dimension: iconSize - 2,
            child: CircularProgressIndicator(strokeWidth: 2.2, color: fg),
          )
        else if (icon != null)
          Icon(icon, size: iconSize, color: fg),
        if (loading || icon != null) SizedBox(width: size == ButtonSize.small ? 6 : 8),
        Flexible(
          child: Text(label, style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ],
    );
    return Opacity(
      opacity: enabled || loading ? 1 : 0.45,
      child: Pressable(
        onTap: enabled ? onPressed : null,
        borderRadius: Radii.circular(Radii.pill),
        builder: (context, hovered, child) => AnimatedContainer(
          duration: Motion.fast,
          height: height,
          padding: EdgeInsets.symmetric(horizontal: pad),
          decoration: BoxDecoration(
            color: hovered && enabled
                ? Color.lerp(bg, variant == ButtonVariant.primary ? Colors.white : c.textPrimary, 0.08)
                : bg,
            borderRadius: Radii.circular(Radii.pill),
            border: border == null ? null : Border.all(color: hovered ? c.textPrimary : border, width: 1.2),
          ),
          child: child,
        ),
        child: content,
      ),
    );
  }
}

/// Round icon button with hover fill. [filled] draws a solid disc ([color] or surfaceHigh).
class CircleIconButton extends StatelessWidget {
  const CircleIconButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.tooltip,
    this.size = 40,
    this.iconSize,
    this.filled = false,
    this.color,
    this.iconColor,
    this.active = false,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final double size;
  final double? iconSize;
  final bool filled;
  final Color? color;
  final Color? iconColor;

  /// Toggle on (shuffle/repeat): accent-coloured with a dot.
  final bool active;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = iconColor ?? (active ? c.accentStrong : c.textPrimary);
    Widget b = Pressable(
      onTap: onPressed,
      scale: 0.9,
      borderRadius: Radii.circular(size),
      builder: (context, hovered, child) => AnimatedContainer(
        duration: Motion.fast,
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: filled
              ? (color ?? c.surfaceHigh)
              : hovered && onPressed != null
              ? c.textPrimary.withValues(alpha: 0.08)
              : Colors.transparent,
        ),
        child: child,
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(icon, size: iconSize ?? size * 0.55, color: onPressed == null ? fg.withValues(alpha: 0.35) : fg),
          if (active)
            Positioned(
              bottom: size * 0.08,
              child: Container(
                width: 4,
                height: 4,
                decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
              ),
            ),
        ],
      ),
    );
    if (tooltip != null) b = Tooltip(message: tooltip!, child: b);
    return b;
  }
}

/// The big round play/pause button. Morphs between icons; shows a ring while buffering.
class PlayButton extends StatelessWidget {
  const PlayButton({
    super.key,
    required this.playing,
    required this.onPressed,
    this.size = 56,
    this.color,
    this.iconColor,
    this.buffering = false,
    this.tooltip,
  });

  final bool playing;
  final VoidCallback? onPressed;
  final double size;
  final Color? color;
  final Color? iconColor;
  final bool buffering;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final bg = color ?? c.accent;
    final fg = iconColor ?? (color == null ? c.onAccent : (bg.computeLuminance() > 0.5 ? Colors.black : Colors.white));
    // Disabled (nothing to play) must look it.
    final enabled = onPressed != null;
    return Tooltip(
      message: enabled ? tooltip ?? (playing ? 'Pause' : 'Play') : 'Nothing to play',
      child: Opacity(
        opacity: enabled ? 1 : 0.38,
        child: Pressable(
          onTap: onPressed,
          scale: 0.92,
          borderRadius: Radii.circular(size),
          builder: (context, hovered, child) =>
              AnimatedScale(scale: hovered ? 1.05 : 1, duration: Motion.fast, curve: Motion.soft, child: child),
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: bg,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: bg.withValues(alpha: 0.35),
                  blurRadius: size * 0.4,
                  offset: Offset(0, size * 0.12),
                  spreadRadius: -size * 0.12,
                ),
              ],
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                AnimatedSwitcher(
                  duration: Motion.fast,
                  transitionBuilder: (child, a) => ScaleTransition(
                    scale: a,
                    child: FadeTransition(opacity: a, child: child),
                  ),
                  child: Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    key: ValueKey(playing),
                    size: size * 0.56,
                    color: fg,
                  ),
                ),
                if (buffering)
                  SizedBox.square(
                    dimension: size - 6,
                    child: CircularProgressIndicator(strokeWidth: 2, color: fg.withValues(alpha: 0.7)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
