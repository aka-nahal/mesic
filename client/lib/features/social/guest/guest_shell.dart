// The frame around the join and group screens for anyone without an account (signed out, or a
// guest in a group session): no sidebar, library or player bar, which all need an account.
// Group notices still show as toasts.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/auth/session.dart';
import '../../../core/shell/shell_state.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../social_host.dart';
import '../widgets/member_avatar.dart';

class GuestShell extends ConsumerWidget {
  const GuestShell({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final pass = ref.watch(sessionProvider.select((s) => s.guest));
    return SocialHost(
      child: Material(
        color: c.background,
        child: ShellInsets(
          bottom: MediaQuery.paddingOf(context).bottom,
          isDesktop: Breakpoints.isDesktop(context),
          pageColor: c.background,
          child: Stack(
            children: [
              Positioned.fill(child: child),
              if (pass != null)
                Positioned(
                  // Top left: the session's own actions (Leave) sit top right.
                  top: MediaQuery.paddingOf(context).top + Space.sm,
                  left: Space.md,
                  child: _GuestBadge(name: pass.name),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Guest · Sam" in the corner, so it's clear there's no account behind this.
class _GuestBadge extends StatelessWidget {
  const _GuestBadge({required this.name});
  final String name;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.fromLTRB(Space.xs, Space.xs, Space.md, Space.xs),
        decoration: BoxDecoration(
          color: c.surfaceRaised.withValues(alpha: 0.92),
          borderRadius: Radii.circular(Radii.pill),
          border: Border.all(color: c.outline),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            MemberAvatar(name: name, size: 24, online: false),
            const SizedBox(width: Space.sm),
            Text('GUEST', style: t.overline.copyWith(color: c.accentStrong)),
            const SizedBox(width: Space.xs),
            Text(name, style: t.label),
          ],
        ),
      ),
    );
  }
}
