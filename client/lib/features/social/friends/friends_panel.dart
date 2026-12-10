// The people part of the Friends page: add a friend by username, requests waiting on either
// side (accept, decline, cancel) and your friends (remove).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/util/format.dart';
import '../../../core/widgets/widgets.dart';
import '../widgets/member_avatar.dart';
import 'friend_requests.dart';

class FriendsPanel extends ConsumerWidget {
  const FriendsPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(friendsOverviewProvider);
    final o = overview.value;
    final desktop = Breakpoints.isDesktop(context);
    final requests = o == null || (o.incoming.isEmpty && o.outgoing.isEmpty) ? null : _Requests(overview: o);
    final friends = _FriendsList(overview: overview);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AddFriendField(),
        const SizedBox(height: Space.lg),
        if (desktop && requests != null)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: requests),
              const SizedBox(width: Space.xl),
              Expanded(child: friends),
            ],
          )
        else ...[
          ?requests,
          if (requests != null) const SizedBox(height: Space.lg),
          friends,
        ],
        const SizedBox(height: Space.lg),
      ],
    );
  }
}

/// "Add a friend": a username and Send request.
class AddFriendField extends ConsumerStatefulWidget {
  const AddFriendField({super.key});

  @override
  ConsumerState<AddFriendField> createState() => _AddFriendFieldState();
}

class _AddFriendFieldState extends ConsumerState<AddFriendField> {
  final _name = TextEditingController();
  String? _error;
  bool _sending = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final name = _name.text.trim();
    if (name.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final outcome = await ref.read(friendsOverviewProvider.notifier).send(name);
      _name.clear();
      if (mounted) {
        showToast(
          context,
          outcome == FriendRequestOutcome.accepted ? 'You and $name are friends now' : 'Request sent to $name',
          icon: Icons.person_add_alt_1_rounded,
        );
      }
    } catch (e) {
      if (mounted) setState(() => _error = friendErrorText(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: TextField(
            controller: _name,
            autocorrect: false,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _send(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(
              hintText: 'Add a friend by username',
              prefixIcon: const Icon(Icons.person_add_alt_1_rounded),
              errorText: _error,
              errorMaxLines: 2,
            ),
          ),
        ),
        const SizedBox(width: Space.sm),
        Padding(
          padding: const EdgeInsets.only(top: Space.xs),
          child: ValueListenableBuilder(
            valueListenable: _name,
            builder: (context, v, _) => MesicButton.primary(
              label: 'Send request',
              loading: _sending,
              onPressed: v.text.trim().isEmpty ? null : _send,
            ),
          ),
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, {required this.count, this.highlight = false});
  final String title;
  final int count;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.sm),
      child: Row(
        children: [
          Text(title.toUpperCase(), style: t.overline.copyWith(color: c.textSecondary)),
          const SizedBox(width: Space.sm),
          if (count > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              decoration: BoxDecoration(
                color: highlight ? c.accent : c.surfaceHigh,
                borderRadius: Radii.circular(Radii.pill),
              ),
              child: Text(
                '$count',
                style: t.caption.copyWith(color: highlight ? c.onAccent : c.textSecondary, fontWeight: FontWeight.w800),
              ),
            ),
        ],
      ),
    );
  }
}

class _Requests extends ConsumerWidget {
  const _Requests({required this.overview});
  final FriendsOverview overview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    return Container(
      key: const ValueKey('friend-requests'),
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: Radii.circular(Radii.lg),
        border: Border.all(color: overview.incoming.isEmpty ? c.outline : c.accent.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SectionTitle('Requests', count: overview.incoming.length, highlight: true),
          for (final r in overview.incoming)
            _PersonRow(
              person: r,
              subtitle: 'Wants to be friends · ${_ago(r.since)}',
              actions: [
                MesicButton.primary(
                  label: 'Accept',
                  size: ButtonSize.small,
                  onPressed: () => _run(context, () => ref.read(friendsOverviewProvider.notifier).accept(r)),
                ),
                const SizedBox(width: Space.xs),
                MesicButton.ghost(
                  label: 'Decline',
                  size: ButtonSize.small,
                  onPressed: () => _run(context, () => ref.read(friendsOverviewProvider.notifier).decline(r)),
                ),
              ],
            ),
          for (final r in overview.outgoing)
            _PersonRow(
              person: r,
              subtitle: 'Request sent · ${_ago(r.since)}',
              dim: true,
              actions: [
                MesicButton.ghost(
                  label: 'Cancel',
                  size: ButtonSize.small,
                  onPressed: () => _run(context, () => ref.read(friendsOverviewProvider.notifier).cancel(r)),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _FriendsList extends ConsumerWidget {
  const _FriendsList({required this.overview});
  final AsyncValue<FriendsOverview> overview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.text;
    final c = context.colors;
    final friends = overview.value?.friends;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionTitle('Your friends', count: friends?.length ?? 0),
        switch (overview) {
          _ when friends != null && friends.isEmpty => Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.sm),
            child: Text(
              'No friends yet. Send someone on this server a request: once they accept, you see each other’s '
              'listening.',
              style: t.bodySmall.copyWith(color: c.textSecondary),
            ),
          ),
          _ when friends != null => Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [for (final f in friends) _FriendChip(friend: f)],
          ),
          AsyncValue(:final error?) => Row(
            children: [
              Expanded(
                child: Text(friendErrorText(error), style: t.bodySmall.copyWith(color: c.textSecondary)),
              ),
              MesicButton.ghost(
                label: 'Retry',
                size: ButtonSize.small,
                onPressed: () => ref.invalidate(friendsOverviewProvider),
              ),
            ],
          ),
          _ => const SkeletonBox(height: 40),
        },
      ],
    );
  }
}

class _FriendChip extends ConsumerWidget {
  const _FriendChip({required this.friend});
  final FriendEntry friend;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    List<MenuAction> actions() => [
      MenuAction(
        label: 'Remove friend',
        icon: Icons.person_remove_rounded,
        onSelected: () => _confirmUnfriend(context, ref, friend),
      ),
    ];
    return ContextMenuRegion(
      actions: actions,
      child: Pressable(
        onTap: () => showContextMenu(context, actions: actions()),
        child: Container(
          padding: const EdgeInsets.fromLTRB(Space.xs, Space.xs, Space.md, Space.xs),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: Radii.circular(Radii.pill),
            border: Border.all(color: c.outline),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              MemberAvatar(name: friend.username, size: 28, online: false),
              const SizedBox(width: Space.sm),
              Text(friend.username, style: t.bodyStrong.copyWith(fontSize: 14)),
            ],
          ),
        ),
      ),
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({required this.person, required this.subtitle, required this.actions, this.dim = false});
  final FriendEntry person;
  final String subtitle;
  final List<Widget> actions;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xs),
      child: Row(
        children: [
          Opacity(
            opacity: dim ? 0.6 : 1,
            child: MemberAvatar(name: person.username, size: 36, online: false),
          ),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(person.username, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.caption.copyWith(color: c.textTertiary),
                ),
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

String _ago(int unixSeconds) => timeAgo(DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000));

Future<void> _run(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
  } catch (e) {
    if (context.mounted) showToast(context, friendErrorText(e), error: true);
  }
}

Future<void> _confirmUnfriend(BuildContext context, WidgetRef ref, FriendEntry friend) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Remove ${friend.username}?'),
      content: Text(
        'You stop seeing each other’s listening. You can send a new request any time.',
        style: ctx.text.body.copyWith(color: ctx.colors.textSecondary),
      ),
      actions: [
        MesicButton.ghost(label: 'Cancel', onPressed: () => Navigator.of(ctx).pop(false)),
        MesicButton.primary(label: 'Remove', onPressed: () => Navigator.of(ctx).pop(true)),
      ],
    ),
  );
  if ((ok ?? false) && context.mounted) {
    await _run(context, () => ref.read(friendsOverviewProvider.notifier).unfriend(friend));
  }
}
