import 'package:material_ui/material_ui.dart';

import '../player/quality.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import 'pressable.dart';

/// Selectable pill (filters, sort options, tabs).
class Pill extends StatelessWidget {
  const Pill({super.key, required this.label, this.selected = false, this.onTap, this.icon});
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = selected ? c.onAccent : c.textPrimary;
    return Pressable(
      onTap: onTap,
      borderRadius: Radii.circular(Radii.pill),
      builder: (context, hovered, child) => AnimatedContainer(
        duration: Motion.fast,
        curve: Motion.soft,
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: selected
              ? c.accent
              : hovered
              ? c.textPrimary.withValues(alpha: 0.14)
              : c.textPrimary.withValues(alpha: 0.08),
          borderRadius: Radii.circular(Radii.pill),
        ),
        child: child,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 16, color: fg), const SizedBox(width: 6)],
          Text(label, style: context.text.label.copyWith(color: fg)),
        ],
      ),
    );
  }
}

/// Small rounded tag ("E", "LOSSLESS", "NEW").
class Tag extends StatelessWidget {
  const Tag(this.label, {super.key, this.color, this.filled = false});
  final String label;
  final Color? color;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final col = color ?? c.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: filled ? col : col.withValues(alpha: 0.12), borderRadius: Radii.circular(4)),
      child: Text(
        label,
        style: context.text.overline.copyWith(fontSize: 9.5, letterSpacing: 0.8, color: filled ? c.background : col),
      ),
    );
  }
}

/// The quality chip: what is streaming ("AUTO · HIGH", "LOSSLESS"). Tap opens the selector.
class QualityChip extends StatelessWidget {
  const QualityChip({super.key, required this.quality, this.onTap, this.dense = false, this.foreground});
  final StreamQuality? quality;
  final VoidCallback? onTap;
  final bool dense;

  /// Colour on artwork backdrops.
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final q = quality;
    final fg = foreground ?? (q?.isLossless == true ? c.accentStrong : c.textSecondary);
    final label = q == null ? 'QUALITY' : q.badge;
    return Tooltip(
      message: q == null
          ? 'Streaming quality'
          : '${q.summary}${q.fellBack ? ' (original not allowed by the server)' : ''}',
      child: Pressable(
        onTap: onTap,
        borderRadius: Radii.circular(Radii.pill),
        builder: (context, hovered, child) => AnimatedContainer(
          duration: Motion.fast,
          padding: EdgeInsets.symmetric(horizontal: dense ? 8 : 10, vertical: dense ? 3 : 5),
          decoration: BoxDecoration(
            borderRadius: Radii.circular(Radii.pill),
            border: Border.all(color: fg.withValues(alpha: hovered ? 0.8 : 0.4), width: 1),
            color: hovered ? fg.withValues(alpha: 0.08) : Colors.transparent,
          ),
          child: child,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              q?.isLossless == true ? Icons.graphic_eq_rounded : Icons.high_quality_rounded,
              size: dense ? 13 : 15,
              color: fg,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: context.text.overline.copyWith(color: fg, fontSize: dense ? 9.5 : 10.5, letterSpacing: 0.9),
            ),
          ],
        ),
      ),
    );
  }
}
