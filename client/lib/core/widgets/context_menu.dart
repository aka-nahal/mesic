// Context menus: long-press on touch opens an action sheet, right-click on desktop opens a
// popup at the pointer. Build the action list once; both presentations use it.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import 'sheet.dart';

class MenuAction {
  const MenuAction({
    required this.label,
    required this.icon,
    required this.onSelected,
    this.destructive = false,
    this.enabled = true,
  });
  final String label;
  final IconData icon;
  final VoidCallback onSelected;
  final bool destructive;
  final bool enabled;
}

/// Shows [actions] as a popup at [position] (desktop) or an action sheet (touch).
Future<void> showContextMenu(
  BuildContext context, {
  required List<MenuAction> actions,
  Offset? position,
  Widget? header,
}) async {
  if (actions.isEmpty) return;
  final c = context.colors;
  if (position != null) {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final local = overlay.globalToLocal(position);
    final chosen = await showMenu<MenuAction>(
      context: context,
      position: RelativeRect.fromLTRB(
        local.dx,
        local.dy,
        overlay.size.width - local.dx,
        overlay.size.height - local.dy,
      ),
      constraints: const BoxConstraints(minWidth: 220, maxWidth: 300),
      items: [
        for (final a in actions)
          PopupMenuItem<MenuAction>(
            value: a,
            enabled: a.enabled,
            height: 42,
            child: Row(
              children: [
                Icon(a.icon, size: 19, color: a.destructive ? c.danger : c.textSecondary),
                const SizedBox(width: Space.md),
                Text(a.label, style: context.text.body.copyWith(color: a.destructive ? c.danger : c.textPrimary)),
              ],
            ),
          ),
      ],
    );
    chosen?.onSelected();
    return;
  }
  unawaited(HapticFeedback.selectionClick());
  final chosen = await showMesicSheet<MenuAction>(
    context,
    header: header,
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final a in actions)
          SheetTile(
            icon: a.icon,
            label: a.label,
            destructive: a.destructive,
            onTap: a.enabled ? () => Navigator.of(ctx).pop(a) : null,
          ),
      ],
    ),
  );
  chosen?.onSelected();
}

/// Wraps [child] so long-press (touch) and right-click (mouse) open [actions].
class ContextMenuRegion extends StatelessWidget {
  const ContextMenuRegion({super.key, required this.actions, required this.child, this.header});

  /// Built lazily when the menu opens.
  final List<MenuAction> Function() actions;
  final Widget? header;
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.translucent,
    onLongPress: () => showContextMenu(context, actions: actions(), header: header),
    onSecondaryTapUp: (d) => showContextMenu(context, actions: actions(), position: d.globalPosition),
    child: child,
  );
}
