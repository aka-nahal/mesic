// A slim strip above the page content while offline ("playing your downloads") or while
// downloads are locked waiting for a licence check-in. Wraps the shell's content.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../offline/offline_providers.dart';
import '../router/routes.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';

class OfflineBanner extends ConsumerWidget {
  const OfflineBanner({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offline = ref.watch(offlineModeProvider);
    final snap = ref.watch(downloadsProvider);
    final lockedWithDownloads =
        snap.ready && snap.lock != null && snap.lock != LockReason.revoked && snap.doneCount > 0;
    final show = snap.ready && (offline || lockedWithDownloads);
    final pending = snap.pendingSync;
    final message = offline
        ? pending > 0
              ? "You're offline · playing downloads · $pending ${pending == 1 ? 'change' : 'changes'} will sync later"
              : "You're offline · playing your downloads · likes and plays sync later"
        : 'Downloads are locked until this device checks in with your server';

    final banner = show
        ? _Strip(
            key: ValueKey(offline),
            icon: offline ? Icons.cloud_off_rounded : Icons.lock_clock_rounded,
            message: message,
            action: offline ? 'Downloads' : (snap.checkingIn ? 'Connecting…' : 'Connect now'),
            onAction: offline
                ? () => context.goTo(AppRoutes.downloads)
                : snap.checkingIn
                ? null
                : () => ref.read(downloadActionsProvider).checkin(),
          )
        : const SizedBox(key: ValueKey('none'), width: double.infinity);

    return Column(
      children: [
        AnimatedSize(
          duration: Motion.medium,
          curve: Motion.emphasized,
          alignment: Alignment.topCenter,
          child: AnimatedSwitcher(duration: Motion.medium, child: banner),
        ),
        Expanded(
          child: show ? MediaQuery.removePadding(context: context, removeTop: true, child: child) : child,
        ),
      ],
    );
  }
}

class _Strip extends StatelessWidget {
  const _Strip({super.key, required this.icon, required this.message, required this.action, this.onAction});
  final IconData icon;
  final String message;
  final String action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final top = MediaQuery.paddingOf(context).top;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(Space.lg, top + Space.sm, Space.sm, Space.sm),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [c.accent.withValues(alpha: 0.22), Brand.violet.withValues(alpha: 0.14), c.surfaceRaised],
          stops: const [0, 0.45, 1],
        ),
        border: Border(bottom: BorderSide(color: c.outline)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: c.textPrimary),
          const SizedBox(width: Space.md),
          Expanded(
            child: Text(
              message,
              style: t.bodySmall.copyWith(color: c.textPrimary),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: Space.sm),
          TextButton(
            onPressed: onAction,
            style: TextButton.styleFrom(
              foregroundColor: c.accentStrong,
              textStyle: t.label,
              padding: const EdgeInsets.symmetric(horizontal: Space.md),
              shape: RoundedRectangleBorder(borderRadius: Radii.circular(Radii.pill)),
            ),
            child: Text(action),
          ),
        ],
      ),
    );
  }
}
