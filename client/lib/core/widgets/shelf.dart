// Section headers and horizontal shelves (with desktop scroll arrows on hover).
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import 'buttons.dart';
import 'pressable.dart';

class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
    this.padding,
    this.trailing,
  });
  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;
  final EdgeInsetsGeometry? padding;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    final g = Space.gutter(context);
    return Padding(
      padding: padding ?? EdgeInsets.fromLTRB(g, Space.x3, g, Space.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (subtitle != null) Text(subtitle!.toUpperCase(), style: t.overline),
                if (subtitle != null) const SizedBox(height: 4),
                Text(title, style: t.titleLarge, maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          ?trailing,
          if (actionLabel != null)
            Pressable(
              onTap: onAction,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Text(actionLabel!, style: t.label.copyWith(color: c.textSecondary)),
              ),
            ),
        ],
      ),
    );
  }
}

/// A titled, horizontally scrolling row of fixed-width items.
class Shelf extends StatefulWidget {
  const Shelf({
    super.key,
    required this.title,
    required this.itemCount,
    required this.itemBuilder,
    this.itemWidth = 168,
    this.height,
    this.subtitle,
    this.actionLabel,
    this.onAction,
    this.spacing = Space.lg,
  });

  final String title;
  final String? subtitle;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double itemWidth;

  /// Row height; default fits a square card plus two text lines.
  final double? height;
  final String? actionLabel;
  final VoidCallback? onAction;
  final double spacing;

  @override
  State<Shelf> createState() => _ShelfState();
}

class _ShelfState extends State<Shelf> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _page(int dir) {
    final p = _scroll.position;
    final to = (p.pixels + dir * p.viewportDimension * 0.8).clamp(p.minScrollExtent, p.maxScrollExtent);
    _scroll.animateTo(to, duration: Motion.slow, curve: Motion.emphasized);
  }

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final list = SizedBox(
      height: widget.height ?? widget.itemWidth + 62,
      child: ListView.separated(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: g),
        itemCount: widget.itemCount,
        separatorBuilder: (_, _) => SizedBox(width: widget.spacing),
        itemBuilder: (context, i) => SizedBox(width: widget.itemWidth, child: widget.itemBuilder(context, i)),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: widget.title,
          subtitle: widget.subtitle,
          actionLabel: widget.actionLabel,
          onAction: widget.onAction,
          trailing: desktop
              ? ListenableBuilder(
                  listenable: _scroll,
                  builder: (context, _) {
                    final has = _scroll.hasClients && _scroll.position.hasContentDimensions;
                    final canBack = has && _scroll.position.pixels > 1;
                    final canFwd = has && _scroll.position.pixels < _scroll.position.maxScrollExtent - 1;
                    if (!canBack && !canFwd) return const SizedBox.shrink();
                    return Row(
                      children: [
                        CircleIconButton(
                          icon: Icons.chevron_left_rounded,
                          size: 32,
                          filled: true,
                          onPressed: canBack ? () => _page(-1) : null,
                        ),
                        const SizedBox(width: 6),
                        CircleIconButton(
                          icon: Icons.chevron_right_rounded,
                          size: 32,
                          filled: true,
                          onPressed: canFwd ? () => _page(1) : null,
                        ),
                        const SizedBox(width: Space.md),
                      ],
                    );
                  },
                )
              : null,
        ),
        list,
      ],
    );
  }
}
