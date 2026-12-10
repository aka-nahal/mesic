// Keeps the realtime connection, Connect and the group session alive for the whole signed-in
// shell, and turns their notices (group events, server errors, "resume here?", friend
// requests) into toasts.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/realtime/connect.dart';
import '../../core/realtime/realtime_providers.dart';
import '../../core/router/routes.dart';
import '../../core/widgets/widgets.dart';
import 'friends/friend_requests.dart';
import 'group/group_controller.dart';

/// Group notices ("Added … to the group queue", "The host ended the session").
final groupNoticesProvider = StreamProvider<String>((ref) => ref.watch(groupProvider.notifier).notices);

/// Socket errors worth a toast. `unauthorized` is not: the socket refreshes its token and
/// reconnects by itself (e.g. after another device of this user signed out), and a session
/// that really ended is shown by the sign-in screen.
/// The toast for a pushed friends change (null: just refresh quietly).
String? friendToastText(FriendUpdateMsg f) => switch (f.event) {
  'request' => '${f.username} wants to be friends',
  'accepted' => '${f.username} accepted your friend request',
  _ => null,
};

bool showsServerError(ServerErrorMsg e) => e.message.isNotEmpty && e.code != 'unauthorized';

class SocialHost extends ConsumerWidget {
  const SocialHost({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(realtimeClientProvider, (_, _) {});
    ref.listen(groupProvider.select((g) => g.code), (_, _) {});
    ref.listen(groupNoticesProvider, (_, next) {
      if (next case AsyncData(:final value)) showToast(context, value, icon: Icons.groups_rounded);
    });
    ref.listen(realtimeMessagesProvider, (_, next) {
      if (next case AsyncData(value: final ServerErrorMsg e) when showsServerError(e)) {
        showToast(context, e.message, error: true);
      }
      if (next case AsyncData(value: final FriendUpdateMsg f)) {
        final text = friendToastText(f);
        if (text != null) {
          showToast(
            context,
            text,
            icon: Icons.person_add_alt_1_rounded,
            actionLabel: 'View',
            onAction: () => context.goTo(AppRoutes.friends),
          );
        }
      }
    });
    // Keeps the friends lists (and the request badge) current while signed in.
    if (ref.watch(sessionProvider.select((s) => s.isSignedIn))) ref.listen(friendsOverviewProvider, (_, _) {});
    ref.listen(connectProvider.select((s) => s.resumeOffer), (prev, offer) {
      if (offer == null || identical(prev, offer)) return;
      showToast(
        context,
        'Pick up “${offer.track.title}” here?',
        icon: Icons.devices_rounded,
        actionLabel: 'Resume',
        onAction: () => ref.read(connectProvider.notifier).acceptResume(),
        duration: const Duration(seconds: 10),
      );
    });
    return child;
  }
}
