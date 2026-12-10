// A slim strip above the page content while offline or while downloads are locked waiting for
// a licence check-in. Wraps the shell's content. It also tells the user when a downloaded file
// turns out damaged or a song can't play offline, and refreshes server lists that failed while
// the server was unreachable once it answers again.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/browse/home_feed.dart' show homeFeedProvider;
import '../../features/collections/liked/liked_state.dart' show likedTracksProvider;
import '../../features/social/group/group_controller.dart' show groupProvider;
import '../offline/offline_providers.dart';
import '../player/player_providers.dart' show playerProvider;
import '../router/routes.dart';
import '../shell/sidebar.dart' show sidebarPlaylistsProvider;
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import 'toast.dart';

class OfflineBanner extends ConsumerWidget {
  const OfflineBanner({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offline = ref.watch(offlineModeProvider);
    final snap = ref.watch(downloadsProvider);
    final inGroup = ref.watch(groupProvider.select((g) => g.active));

    // Back online: lists that failed meanwhile load again without the user navigating.
    ref.listen(offlineModeProvider, (was, now) {
      if (was == true && !now) {
        ref
          ..invalidate(sidebarPlaylistsProvider)
          ..invalidate(homeFeedProvider)
          ..invalidate(likedTracksProvider);
      }
    });
    ref.listen(damagedDownloadProvider, (_, next) {
      final t = next.value;
      if (t == null || !context.mounted) return;
      showToast(
        context,
        '"${t.title}" was damaged on this device and was removed. You can download it again.',
        icon: Icons.broken_image_rounded,
        error: true,
        actionLabel: 'Downloads',
        onAction: () => context.goTo(AppRoutes.downloads),
      );
    });
    ref.listen(playerProvider.select((s) => s.error), (was, now) {
      // Offline, a song that can't play says why (not downloaded, locked) instead of just
      // stopping.
      if (now == null || now == was || !context.mounted) return;
      if (ref.read(offlineModeProvider) || now.startsWith("You're offline")) {
        showToast(context, now, icon: Icons.cloud_off_rounded, error: true);
      }
    });

    final lock = snap.ready ? snap.lock : null;
    final hasDownloads = snap.doneCount > 0;
    final lockedWithDownloads = lock != null && lock != LockReason.revoked && hasDownloads;
    final show = snap.ready && (offline || lockedWithDownloads);
    final pending = snap.pendingSync;
    final sync = pending > 0
        ? '$pending ${pending == 1 ? 'change' : 'changes'} will sync later'
        : 'likes and plays sync later';
    final String message;
    if (offline) {
      message = switch (lock) {
        _ when inGroup => "You're offline · the group session continues when you're back",
        null when hasDownloads => "You're offline · downloaded music still plays · $sync",
        null => "You're offline · download music to play it without a connection",
        LockReason.clock => "You're offline · downloads are locked because this device's clock went back",
        final LockReason l when hasDownloads => "You're offline · downloads are locked: ${l.title.toLowerCase()}",
        _ => "You're offline · $sync",
      };
    } else {
      message = switch (lock) {
        LockReason.clock => "Downloads are locked: this device's clock went back. Fix the date or check in.",
        LockReason.disabled => 'Downloads are turned off for your account',
        LockReason.signedOut => 'Sign in again to unlock your downloads',
        _ => 'Downloads are locked until this device checks in with your server',
      };
    }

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
