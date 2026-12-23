// Building blocks for settings pages: grouped cards, rows, switches, segmented choices.
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';

/// A titled card of rows with hairline separators ("PLAYBACK" / rows).
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, this.title, this.footer, required this.children});
  final String? title;

  /// Small print under the card.
  final String? footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) rows.add(Divider(indent: Space.lg, endIndent: Space.lg, color: c.outline));
      rows.add(children[i]);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.xxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(left: Space.xs, bottom: Space.sm),
              child: Text(title!.toUpperCase(), style: t.overline.copyWith(color: c.textSecondary)),
            ),
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: Radii.circular(Radii.lg),
              border: Border.all(color: c.outline),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
            ),
          ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.xs, Space.sm, Space.xs, 0),
              child: Text(footer!, style: t.caption.copyWith(color: c.textTertiary)),
            ),
        ],
      ),
    );
  }
}

/// Leading icon in a soft tinted square.
class SettingsIcon extends StatelessWidget {
  const SettingsIcon(this.icon, {super.key, this.color, this.size = 36});
  final IconData icon;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = color ?? c.accent;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: tint.withValues(alpha: 0.16), borderRadius: Radii.circular(Radii.sm)),
      child: Icon(icon, size: size * 0.55, color: color ?? c.accentStrong),
    );
  }
}

/// A settings row: icon, title, optional subtitle, trailing widget, tap.
class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconColor,
    this.trailing,
    this.onTap,
    this.destructive = false,
    this.chevron = false,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool destructive;

  /// Show a ">" (opens another page).
  final bool chevron;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final fg = destructive ? c.danger : c.textPrimary;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 60),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
          child: Row(
            children: [
              if (icon != null) ...[
                SettingsIcon(icon!, color: destructive ? c.danger : iconColor),
                const SizedBox(width: Space.lg),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, style: t.bodyStrong.copyWith(color: fg)),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(subtitle!, style: t.bodySmall.copyWith(color: c.textSecondary)),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: Space.md), trailing!],
              if (chevron) ...[
                const SizedBox(width: Space.sm),
                Icon(Icons.chevron_right_rounded, color: c.textTertiary),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A row with a switch; the whole row toggles, and screen readers get it as one switch.
class SettingsSwitch extends StatelessWidget {
  const SettingsSwitch({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.icon,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool value;

  /// Null disables the row.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: onChanged == null ? 0.5 : 1,
    child: MergeSemantics(
      child: SettingsTile(
        title: title,
        subtitle: subtitle,
        icon: icon,
        onTap: onChanged == null ? null : () => onChanged!(!value),
        trailing: Switch(value: value, onChanged: onChanged),
      ),
    ),
  );
}

/// A row with a caption on top and arbitrary content below (sliders, segmented controls).
class SettingsBlock extends StatelessWidget {
  const SettingsBlock({super.key, required this.title, this.subtitle, this.icon, this.trailing, required this.child});
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (icon != null) ...[SettingsIcon(icon!), const SizedBox(width: Space.lg)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: t.bodyStrong),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(subtitle!, style: t.bodySmall.copyWith(color: c.textSecondary)),
                    ],
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: Space.md),
          child,
        ],
      ),
    );
  }
}

/// One option of a [Segmented] control.
class SegmentOption<T> {
  const SegmentOption(this.value, this.label, {this.icon, this.hint});
  final T value;
  final String label;
  final IconData? icon;

  /// Second line under the label ("256 kbps").
  final String? hint;
}

/// A pill-shaped segmented control with a sliding pink selection.
class Segmented<T> extends StatelessWidget {
  const Segmented({super.key, required this.options, required this.value, required this.onChanged});
  final List<SegmentOption<T>> options;
  final T value;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final index = options.indexWhere((o) => o.value == value);
    final twoLine = options.any((o) => o.hint != null);
    final height = twoLine ? 52.0 : 40.0;
    return LayoutBuilder(
      builder: (context, box) {
        final w = (box.maxWidth - Space.xxs * 2) / options.length;
        return Container(
          height: height,
          padding: const EdgeInsets.all(Space.xxs),
          decoration: BoxDecoration(
            color: c.textPrimary.withValues(alpha: 0.07),
            borderRadius: Radii.circular(Radii.md),
          ),
          child: Stack(
            children: [
              if (index >= 0)
                AnimatedPositioned(
                  duration: Motion.medium,
                  curve: Motion.emphasized,
                  left: w * index,
                  top: 0,
                  bottom: 0,
                  width: w,
                  child: Container(
                    decoration: BoxDecoration(
                      color: c.accent,
                      borderRadius: Radii.circular(Radii.sm),
                      boxShadow: [BoxShadow(color: c.accent.withValues(alpha: 0.35), blurRadius: 12)],
                    ),
                  ),
                ),
              Row(
                children: [
                  for (final o in options)
                    Expanded(
                      child: Semantics(
                        button: true,
                        selected: o.value == value,
                        label: o.label,
                        child: Pressable(
                          onTap: onChanged == null ? null : () => onChanged!(o.value),
                          borderRadius: Radii.circular(Radii.sm),
                          child: Center(
                            child: AnimatedDefaultTextStyle(
                              duration: Motion.fast,
                              style: t.label.copyWith(color: o.value == value ? c.onAccent : c.textPrimary),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (o.icon != null) ...[
                                        Icon(o.icon, size: 16, color: o.value == value ? c.onAccent : c.textSecondary),
                                        const SizedBox(width: Space.xs),
                                      ],
                                      Flexible(child: Text(o.label, maxLines: 1, overflow: TextOverflow.fade)),
                                    ],
                                  ),
                                  if (o.hint != null)
                                    Text(
                                      o.hint!,
                                      maxLines: 1,
                                      style: t.caption.copyWith(
                                        fontSize: 10.5,
                                        color: o.value == value ? c.onAccent.withValues(alpha: 0.8) : c.textTertiary,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// "LINKED" / "NOT LINKED" style status tag.
class StatusTag extends StatelessWidget {
  const StatusTag(this.label, {super.key, this.on = false});
  final String label;
  final bool on;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 3),
      decoration: BoxDecoration(
        color: (on ? c.success : c.textPrimary).withValues(alpha: on ? 0.16 : 0.08),
        borderRadius: Radii.circular(Radii.pill),
      ),
      child: Text(
        label.toUpperCase(),
        style: context.text.overline.copyWith(color: on ? c.success : c.textSecondary, fontSize: 10),
      ),
    );
  }
}
