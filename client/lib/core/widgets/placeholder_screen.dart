// Temporary screen for routes a feature hasn't built yet. Each placeholder names the feature
// directory that owns it; replace the whole screen file when building the real one.
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import 'chips.dart';
import 'page.dart';

class PlaceholderScreen extends StatelessWidget {
  const PlaceholderScreen({
    super.key,
    required this.title,
    required this.owner,
    required this.icon,
    this.description,
    this.detail,
  });

  final String title;

  /// Feature directory that owns this route, e.g. `features/collections`.
  final String owner;
  final IconData icon;
  final String? description;

  /// Route parameter shown for context (e.g. "Artist #12").
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return MesicPage(
      title: title,
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(Space.x4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 96,
                    height: 96,
                    decoration: const BoxDecoration(shape: BoxShape.circle, gradient: Brand.signature),
                    child: Icon(icon, size: 44, color: Colors.white),
                  ),
                  const SizedBox(height: Space.xl),
                  Text('$title is on its way', style: t.titleLarge, textAlign: TextAlign.center),
                  const SizedBox(height: Space.sm),
                  Text(
                    description ?? 'This screen is being rebuilt for the new app.',
                    style: t.body.copyWith(color: c.textSecondary),
                    textAlign: TextAlign.center,
                  ),
                  if (detail != null) ...[const SizedBox(height: Space.md), Tag(detail!)],
                  const SizedBox(height: Space.lg),
                  Tag('PLACEHOLDER · $owner'),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
