// Keeps the realtime connection, Connect and the group session alive for the whole signed-in
// shell, and turns their notices (group events, server errors, "resume here?") into toasts.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/realtime/connect.dart';
import '../../core/realtime/realtime_providers.dart';
import '../../core/widgets/widgets.dart';
import 'group/group_controller.dart';

/// Group notices ("Added … to the group queue", "The host ended the session").
final groupNoticesProvider = StreamProvider<String>((ref) => ref.watch(groupProvider.notifier).notices);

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
      if (next case AsyncData(value: ServerErrorMsg(:final message)) when message.isNotEmpty) {
        showToast(context, message, error: true);
      }
    });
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
