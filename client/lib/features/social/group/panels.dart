// Session side panels: the shared queue (fair-queue rounds, upvotes, host reordering),
// the people in the room (presence, host tools) and the chat.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/util/format.dart';
import '../../../core/widgets/widgets.dart';
import '../widgets/member_avatar.dart';
import 'group_controller.dart';
import 'group_rules.dart';
import 'stage.dart';

/// Rounded panel card used by the session screen.
class GroupCard extends StatelessWidget {
  const GroupCard({super.key, required this.child, this.title, this.trailing, this.padding});
  final Widget child;
  final String? title;
  final Widget? trailing;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Container(
      decoration: BoxDecoration(
        color: c.surface.withValues(alpha: 0.82),
        borderRadius: Radii.circular(Radii.lg),
        border: Border.all(color: c.outline),
      ),
      padding: padding ?? const EdgeInsets.all(Space.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null) ...[
            Row(
              children: [
                Expanded(
                  child: Text(title!.toUpperCase(), style: t.overline.copyWith(color: c.textSecondary)),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: Space.md),
          ],
          child,
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Queue

class GroupQueuePanel extends ConsumerWidget {
  const GroupQueuePanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(groupProvider);
    final st = s.st;
    final t = context.text;
    final c = context.colors;
    if (st == null) return const SizedBox.shrink();
    final rows = displayQueue(st.queue, s.me, st.permissions);
    final room = queueRoom(st.queue, s.me, st.permissions);
    final canAdd = allow(s.me, st.permissions.add, st.permissions, guestOk: true) != null && (room == null || room > 0);
    // Guests (no account) can't search the library, so they have nothing to add from.
    final guest = ref.watch(sessionProvider.select((x) => x.isGuest));
    return GroupCard(
      title: 'Up next${st.queue.isEmpty ? '' : ' · ${st.queue.length}'}',
      trailing: guest
          ? null
          : MesicButton.tonal(
              label: 'Add songs',
              icon: Icons.add_rounded,
              size: ButtonSize.small,
              onPressed: canAdd ? () => openAddSongs(context) : null,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (room != null && !guest)
            Padding(
              padding: const EdgeInsets.only(bottom: Space.sm),
              child: Text(
                room == 0
                    ? 'You’ve queued as many songs as the host allows. More once one plays.'
                    : 'You can queue ${plural(room, 'more song')}.',
                style: t.caption.copyWith(color: c.textSecondary),
              ),
            ),
          if (rows.isEmpty)
            EmptyState(
              compact: true,
              icon: Icons.playlist_add_rounded,
              title: 'Nothing queued',
              message: guest
                  ? 'Songs the others add show up here.'
                  : 'Find a song in Search and tap it: it joins the group queue.',
            )
          else
            for (final (i, r) in rows.indexed) ...[
              if (r.newRound)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.sm),
                  child: Row(
                    children: [
                      Expanded(child: Divider(color: c.outline, height: 1)),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                        child: Text(
                          'ROUND ${r.round}',
                          style: t.overline.copyWith(color: c.textTertiary, fontSize: 10),
                        ),
                      ),
                      Expanded(child: Divider(color: c.outline, height: 1)),
                    ],
                  ),
                ),
              _QueueTile(row: r, index: i, count: rows.length, track: s.trackOf(r.item)),
            ],
        ],
      ),
    );
  }
}

class _QueueTile extends ConsumerWidget {
  const _QueueTile({required this.row, required this.index, required this.count, required this.track});
  final QueueRow row;
  final int index;
  final int count;
  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final g = ref.read(groupProvider.notifier);
    final t = context.text;
    final c = context.colors;
    final item = row.item;
    final by = row.autoplay ? 'Autoplay' : (row.mine ? 'You' : item.addedByName);
    return HoverBuilder(
      builder: (context, hover) => AnimatedContainer(
        duration: Motion.fast,
        padding: const EdgeInsets.symmetric(vertical: Space.xs + 2, horizontal: Space.xs),
        decoration: BoxDecoration(
          color: hover ? c.surfaceHigh.withValues(alpha: 0.6) : Colors.transparent,
          borderRadius: Radii.circular(Radii.sm),
        ),
        child: Row(
          children: [
            Artwork(coverId: track.coverId, size: 44, radius: Radii.artSmall, seed: track.album),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodyStrong.copyWith(fontSize: 14),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (!row.autoplay) ...[
                        MemberAvatar(name: item.addedByName, size: 16),
                        const SizedBox(width: Space.xs),
                      ],
                      Flexible(
                        child: Text(
                          dotJoin([track.artist, by]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.caption.copyWith(color: c.textSecondary),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            _Upvote(votes: item.votes, onTap: () => g.upvote(item)),
            if (row.move != null || row.remove != null)
              CircleIconButton(
                icon: Icons.more_vert_rounded,
                size: 36,
                iconSize: 20,
                tooltip: 'More',
                onPressed: () => showContextMenu(
                  context,
                  actions: [
                    if (row.move != null && index > 0)
                      MenuAction(
                        label: row.move == Allow.vote ? 'Vote to move up' : 'Move up',
                        icon: Icons.arrow_upward_rounded,
                        onSelected: () => g.move(item, index - 1),
                      ),
                    if (row.move != null && index > 0)
                      MenuAction(
                        label: row.move == Allow.vote ? 'Vote to play next' : 'Play next',
                        icon: Icons.vertical_align_top_rounded,
                        onSelected: () => g.move(item, 0),
                      ),
                    if (row.move != null && index < count - 1)
                      MenuAction(
                        label: row.move == Allow.vote ? 'Vote to move down' : 'Move down',
                        icon: Icons.arrow_downward_rounded,
                        onSelected: () => g.move(item, index + 1),
                      ),
                    if (row.remove != null)
                      MenuAction(
                        label: row.remove == Allow.vote ? 'Vote to remove' : 'Remove',
                        icon: Icons.remove_circle_outline_rounded,
                        onSelected: () => g.remove(item),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Upvote extends StatelessWidget {
  const _Upvote({required this.votes, required this.onTap});
  final int votes;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final on = votes > 0;
    return Tooltip(
      message: 'Upvote: moves it up the queue',
      child: Pressable(
        onTap: onTap,
        child: AnimatedContainer(
          duration: Motion.fast,
          margin: const EdgeInsets.only(left: Space.sm),
          padding: const EdgeInsets.symmetric(horizontal: Space.sm + 2, vertical: Space.xs + 2),
          decoration: BoxDecoration(color: on ? c.accentSoft : c.surfaceHigh, borderRadius: Radii.circular(Radii.pill)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.arrow_upward_rounded, size: 16, color: on ? c.accent : c.textSecondary),
              if (on) ...[
                const SizedBox(width: Space.xxs),
                Text(
                  '$votes',
                  style: t.label.copyWith(color: c.accent, fontWeight: FontWeight.w800),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// People

class GroupPeoplePanel extends ConsumerWidget {
  const GroupPeoplePanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(groupProvider);
    final st = s.st;
    final t = context.text;
    final c = context.colors;
    if (st == null) return const SizedBox.shrink();
    final g = ref.read(groupProvider.notifier);
    final live = st.members.where((m) => m.connected).length;
    final members = [...st.members]
      ..sort((a, b) => a.isHost != b.isHost ? (a.isHost ? -1 : 1) : a.joinedAt.compareTo(b.joinedAt));
    return GroupCard(
      title: 'Who’s listening · $live of ${st.members.length}',
      trailing: st.locked ? Tag('LOCKED', color: c.warning) : null,
      child: Column(
        children: [
          for (final m in members)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.xs),
              child: Row(
                children: [
                  MemberAvatar(name: m.name, size: 40, online: m.connected, host: m.isHost),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          m.id == s.memberId ? '${m.name} (you)' : m.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.bodyStrong.copyWith(fontSize: 14),
                        ),
                        Text(
                          dotJoin([
                            if (m.isHost) 'Host',
                            if (m.isGuest) 'Guest',
                            m.connected ? 'Listening' : 'Reconnecting…',
                          ]),
                          style: t.caption.copyWith(color: m.connected ? c.textSecondary : c.warning),
                        ),
                      ],
                    ),
                  ),
                  if (s.isHost && m.id != s.memberId)
                    CircleIconButton(
                      icon: Icons.more_horiz_rounded,
                      size: 36,
                      tooltip: 'Manage ${m.name}',
                      onPressed: () => showContextMenu(
                        context,
                        actions: [
                          if (!m.isGuest)
                            MenuAction(
                              label: 'Make host',
                              icon: Icons.star_outline_rounded,
                              onSelected: () => g.makeHost(m),
                            ),
                          MenuAction(
                            label: 'Remove from session',
                            icon: Icons.person_remove_alt_1_rounded,
                            onSelected: () => g.kick(m),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Chat

class GroupChatPanel extends ConsumerStatefulWidget {
  const GroupChatPanel({super.key, this.expand = false});

  /// Fill the available height (phone tab) instead of a fixed-height card.
  final bool expand;

  @override
  ConsumerState<GroupChatPanel> createState() => _GroupChatPanelState();
}

class _GroupChatPanelState extends ConsumerState<GroupChatPanel> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode(debugLabel: 'group chat');
  late final GroupController _g = ref.read(groupProvider.notifier);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _g.setChatOpen(true));
  }

  @override
  void dispose() {
    _g.setChatOpen(false);
    _text.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _send() {
    final v = _text.text;
    if (v.trim().isEmpty) return;
    _g.sendChat(v);
    _text.clear();
    // Keep typing: losing focus here sent the next keystrokes to the global shortcuts.
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final chat = ref.watch(groupProvider.select((s) => s.chat));
    final t = context.text;
    final c = context.colors;
    ref.listen(groupProvider.select((s) => s.chat.length), (_, _) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.animateTo(_scroll.position.maxScrollExtent, duration: Motion.medium, curve: Motion.emphasized);
        }
      });
    });
    final list = chat.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(Space.lg),
              child: Text(
                'Say hi 👋\nMessages are only seen by people in this session.',
                textAlign: TextAlign.center,
                style: t.bodySmall.copyWith(color: c.textSecondary),
              ),
            ),
          )
        : ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(vertical: Space.sm),
            itemCount: chat.length,
            itemBuilder: (context, i) {
              final l = chat[i];
              final grouped = i > 0 && chat[i - 1].memberId == l.memberId;
              return _Bubble(line: l, showName: !grouped);
            },
          );
    return GroupCard(
      title: 'Chat',
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.lg, Space.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.expand)
            Flexible(child: SizedBox(height: 360, child: list))
          else
            SizedBox(height: 260, child: list),
          const SizedBox(height: Space.sm),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _text,
                  maxLength: 500,
                  maxLengthEnforcement: MaxLengthEnforcement.enforced,
                  focusNode: _focus,
                  textInputAction: TextInputAction.send,
                  // A no-op completion keeps the focus in the field after Enter.
                  onEditingComplete: () {},
                  onSubmitted: (_) => _send(),
                  decoration: const InputDecoration(hintText: 'Message everyone', counterText: '', isDense: true),
                ),
              ),
              const SizedBox(width: Space.sm),
              CircleIconButton(icon: Icons.send_rounded, filled: true, tooltip: 'Send', onPressed: _send),
            ],
          ),
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.line, required this.showName});
  final ChatLine line;
  final bool showName;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final mine = line.mine;
    final time = TimeOfDay.fromDateTime(DateTime.fromMillisecondsSinceEpoch(line.at)).format(context);
    return Padding(
      padding: EdgeInsets.only(top: showName ? Space.sm : Space.xxs),
      child: Row(
        mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!mine) SizedBox(width: 28, child: showName ? MemberAvatar(name: line.name, size: 24) : null),
          if (!mine) const SizedBox(width: Space.xs),
          Flexible(
            child: Column(
              crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                if (showName && !mine)
                  Padding(
                    padding: const EdgeInsets.only(left: Space.sm, bottom: Space.xxs),
                    child: Text('${line.name} · $time', style: t.caption.copyWith(color: c.textTertiary)),
                  ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
                  decoration: BoxDecoration(
                    color: mine ? c.accent : c.surfaceHigh,
                    borderRadius: BorderRadius.only(
                      topLeft: const Radius.circular(Radii.md),
                      topRight: const Radius.circular(Radii.md),
                      bottomLeft: Radius.circular(mine ? Radii.md : Radii.xs),
                      bottomRight: Radius.circular(mine ? Radii.xs : Radii.md),
                    ),
                  ),
                  child: Text(
                    line.text,
                    style: t.body.copyWith(color: mine ? c.onAccent : c.textPrimary, fontSize: 14),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
