// PLACEHOLDER: owned by features/settings. Replace this file with the real screen, keeping
// the class name and constructor (the router builds it). Until then it offers the account
// card and sign out, so the app is usable end to end.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/server_url.dart';
import '../../core/auth/session.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final session = ref.watch(sessionProvider);
    final user = session.user;
    final g = Space.gutter(context);
    return MesicPage(
      title: 'Settings',
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: g),
            child: Container(
              padding: const EdgeInsets.all(Space.xl),
              decoration: BoxDecoration(color: c.surface, borderRadius: Radii.circular(Radii.lg)),
              child: Row(
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: const BoxDecoration(shape: BoxShape.circle, gradient: Brand.signature),
                    alignment: Alignment.center,
                    child: Text(
                      (user?.username.isNotEmpty ?? false) ? user!.username[0].toUpperCase() : '?',
                      style: t.titleLarge.copyWith(color: Colors.white),
                    ),
                  ),
                  const SizedBox(width: Space.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(user?.username ?? '', style: t.title),
                        const SizedBox(height: 2),
                        Text(
                          dotJoinSafe([
                            if (user?.isAdmin ?? false) 'Admin',
                            if (session.server != null) displayServer(session.server!),
                          ]),
                          style: t.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  MesicButton.ghost(
                    label: 'Sign out',
                    icon: Icons.logout_rounded,
                    size: ButtonSize.small,
                    onPressed: () => ref.read(sessionProvider.notifier).logout(),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SliverToBoxAdapter(
          child: SizedBox(
            height: 360,
            child: PlaceholderScreenBody(
              owner: 'features/settings',
              text: 'Playback, quality, downloads, appearance and account settings are on their way.',
            ),
          ),
        ),
      ],
    );
  }
}

String dotJoinSafe(List<String> parts) => parts.where((p) => p.isNotEmpty).join(' · ');

class PlaceholderScreenBody extends StatelessWidget {
  const PlaceholderScreenBody({super.key, required this.owner, required this.text});
  final String owner;
  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          text,
          style: context.text.body.copyWith(color: context.colors.textSecondary),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: Space.md),
        Tag('PLACEHOLDER · $owner'),
      ],
    ),
  );
}
