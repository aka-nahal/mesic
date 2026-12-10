// Bottom sheets (phone) that become centred dialogs on desktop.
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/tokens.dart';

/// Shows [builder] in a [MesicSheet]: a bottom sheet on phones, a dialog on desktop.
Future<T?> showMesicSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  String? title,
  Widget? header,
  bool scrollable = true,
}) {
  final desktop = Breakpoints.isDesktop(context);
  Widget sheet(BuildContext ctx) =>
      MesicSheet(title: title, header: header, scrollable: scrollable, child: builder(ctx));
  if (desktop) {
    return showDialog<T>(
      context: context,
      barrierColor: context.colors.overlay,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(Space.x4),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 480, maxHeight: 640), child: sheet(ctx)),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    useRootNavigator: true,
    clipBehavior: Clip.antiAlias,
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
    builder: sheet,
  );
}

/// Sheet scaffold: grab handle, optional header/title, scrollable body, safe-area padding.
class MesicSheet extends StatelessWidget {
  const MesicSheet({super.key, this.title, this.header, required this.child, this.scrollable = true});
  final String? title;
  final Widget? header;
  final Widget child;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final desktop = Breakpoints.isDesktop(context);
    return Material(
      color: c.surfaceRaised,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!desktop)
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 10, bottom: 4),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: c.textPrimary.withValues(alpha: 0.22),
                  borderRadius: Radii.circular(2),
                ),
              ),
            ),
          ?header,
          if (title != null)
            Padding(
              padding: EdgeInsets.fromLTRB(Space.xxl, desktop ? Space.xxl : Space.md, Space.xxl, Space.sm),
              child: Text(title!, style: context.text.titleLarge),
            ),
          Flexible(
            child: scrollable
                ? SingleChildScrollView(
                    padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom + Space.md),
                    child: child,
                  )
                : Padding(
                    padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
                    child: child,
                  ),
          ),
        ],
      ),
    );
  }
}

/// A row in a sheet/menu: icon, label, optional trailing.
class SheetTile extends StatelessWidget {
  const SheetTile({
    super.key,
    required this.icon,
    required this.label,
    this.onTap,
    this.subtitle,
    this.trailing,
    this.destructive = false,
    this.selected = false,
  });
  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool destructive;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = destructive ? c.danger : (selected ? c.accentStrong : c.textPrimary);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.xxl, vertical: 13),
        child: Row(
          children: [
            Icon(icon, size: 22, color: onTap == null ? fg.withValues(alpha: 0.4) : fg),
            const SizedBox(width: Space.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: context.text.bodyStrong.copyWith(color: onTap == null ? fg.withValues(alpha: 0.4) : fg),
                  ),
                  if (subtitle != null) Text(subtitle!, style: context.text.caption),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}
