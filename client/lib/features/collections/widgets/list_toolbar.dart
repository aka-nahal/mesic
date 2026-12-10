// Filter field and sort menu used above collection lists.
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';

/// Compact rounded search field for filtering a list in place.
class FilterField extends StatelessWidget {
  const FilterField({super.key, required this.controller, required this.hint, this.onChanged, this.width});
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String>? onChanged;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return SizedBox(
      width: width,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => TextField(
          controller: controller,
          onChanged: onChanged,
          style: t.body,
          textAlignVertical: TextAlignVertical.center,
          decoration: InputDecoration(
            hintText: hint,
            isDense: true,
            filled: true,
            fillColor: c.textPrimary.withValues(alpha: 0.07),
            contentPadding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm + Space.xxs),
            prefixIcon: Icon(Icons.search_rounded, size: 18, color: c.textSecondary),
            prefixIconConstraints: const BoxConstraints(minWidth: 38),
            suffixIcon: controller.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear',
                    icon: Icon(Icons.close_rounded, size: 18, color: c.textSecondary),
                    onPressed: () {
                      controller.clear();
                      onChanged?.call('');
                    },
                  ),
            border: OutlineInputBorder(borderRadius: Radii.circular(Radii.pill), borderSide: BorderSide.none),
            enabledBorder: OutlineInputBorder(borderRadius: Radii.circular(Radii.pill), borderSide: BorderSide.none),
            focusedBorder: OutlineInputBorder(
              borderRadius: Radii.circular(Radii.pill),
              borderSide: BorderSide(color: c.accent.withValues(alpha: 0.6)),
            ),
          ),
        ),
      ),
    );
  }
}

/// "Sort: Recently added" pill opening a menu of [options] with the current one checked.
class SortButton<T> extends StatelessWidget {
  const SortButton({
    super.key,
    required this.value,
    required this.options,
    required this.label,
    required this.onChanged,
  });
  final T value;
  final List<T> options;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Builder(
      builder: (ctx) => Pressable(
        onTap: () {
          final box = ctx.findRenderObject() as RenderBox?;
          final pos = Breakpoints.isDesktop(context) && box != null
              ? box.localToGlobal(box.size.bottomLeft(Offset.zero))
              : null;
          showContextMenu(
            context,
            position: pos,
            actions: [
              for (final o in options)
                MenuAction(
                  label: label(o),
                  icon: o == value ? Icons.check_rounded : Icons.sort_rounded,
                  onSelected: () => onChanged(o),
                ),
            ],
          );
        },
        borderRadius: Radii.circular(Radii.pill),
        hoverColor: c.textPrimary.withValues(alpha: 0.08),
        semanticLabel: 'Sort by ${label(value)}',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.swap_vert_rounded, size: 18, color: c.textSecondary),
              const SizedBox(width: 6),
              Text(label(value), style: context.text.label.copyWith(color: c.textSecondary)),
            ],
          ),
        ),
      ),
    );
  }
}
