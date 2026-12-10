// Group session: the lobby (start or join), the live session, or the recap once it ended.
// State and sync live in group/group_controller.dart (kept alive by the social host while
// you browse the rest of the app).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';
import 'group/group_controller.dart';
import 'group/live_view.dart';
import 'group/lobby.dart';
import 'group/recap_view.dart';

class GroupScreen extends ConsumerWidget {
  const GroupScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(groupProvider);
    final Widget child = switch (s) {
      GroupSession(inSession: false, joining: true) => const MesicPage(
        title: 'Group session',
        slivers: [SliverToBoxAdapter(child: SkeletonTrackList())],
      ),
      GroupSession(inSession: false) => const GroupLobby(),
      GroupSession(ended: _?) => const GroupRecapView(),
      _ => const GroupLiveView(),
    };
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 280),
      child: KeyedSubtree(key: ValueKey(child.runtimeType), child: child),
    );
  }
}
