// Friends: add friends by username and answer requests, what your friends are playing now (and
// in the last 15 minutes), your own "Share what I'm playing" switch, play along, and start
// listening together.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'friends/friend_requests.dart';
import 'friends/friends_panel.dart';
import 'friends/friends_state.dart';
import 'group/group_controller.dart';
import 'group/lobby.dart';
import 'widgets/member_avatar.dart';

class FriendsScreen extends ConsumerStatefulWidget {
  const FriendsScreen({super.key});

  @override
  ConsumerState<FriendsScreen> createState() => _FriendsScreenState();
}

class _FriendsScreenState extends ConsumerState<FriendsScreen> {
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    // Refreshes while the page is open.
    _poll = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) ref.invalidate(friendsFeedProvider);
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final feed = ref.watch(friendsFeedProvider);
    final inGroup = ref.watch(groupProvider.select((s) => s.active));
    final gutter = Space.gutter(context);
    return MesicPage(
      title: 'Friends',
      onRefresh: () async {
        await ref.read(friendsOverviewProvider.notifier).refresh();
        ref.invalidate(friendsFeedProvider);
        await ref.read(friendsFeedProvider.future);
      },
      actions: [
        MesicButton.tonal(
          label: inGroup ? 'Your session' : 'Listen together',
          icon: Icons.groups_rounded,
          size: ButtonSize.small,
          onPressed: () => inGroup ? context.goTo(AppRoutes.group) : showStartGroupSheet(context, tracks: const []),
        ),
        const SizedBox(width: Space.sm),
      ],
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          sliver: const SliverToBoxAdapter(child: _SharingCard()),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          sliver: const SliverToBoxAdapter(child: FriendsPanel()),
        ),
        switch (feed) {
          AsyncValue(:final value?) when !value.sharing => const SliverToBoxAdapter(child: _SharingOff()),
          AsyncValue(:final value?) when value.isEmpty => const SliverToBoxAdapter(
            child: EmptyState(
              icon: Icons.people_alt_rounded,
              title: 'Nothing playing yet',
              message:
                  'When your friends turn on “Share what I’m playing”, their songs show up here. '
                  'Tell them to flip the switch.',
            ),
          ),
          AsyncValue(:final value?) => _Feed(feed: value),
          AsyncValue(:final error?) => SliverToBoxAdapter(
            child: ErrorState(error: error, onRetry: () => ref.invalidate(friendsFeedProvider)),
          ),
          _ => SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: gutter, vertical: Space.xl),
            sliver: const SliverToBoxAdapter(child: SkeletonTrackList(count: 5)),
          ),
        },
      ],
    );
  }
}

class _SharingCard extends ConsumerWidget {
  const _SharingCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final privacy = ref.watch(privacyProvider);
    final t = context.text;
    final c = context.colors;
    final on = privacy.value?.shareActivity ?? false;
    return Container(
      margin: const EdgeInsets.only(top: Space.sm, bottom: Space.md),
      padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: Radii.circular(Radii.lg),
        border: Border.all(color: on ? c.accent.withValues(alpha: 0.4) : c.outline),
      ),
      child: MergeSemantics(
        child: Row(
          children: [
            AnimatedContainer(
              duration: Motion.medium,
              width: 40,
              height: 40,
              decoration: BoxDecoration(color: on ? c.accentSoft : c.surfaceHigh, shape: BoxShape.circle),
              child: Icon(
                on ? Icons.podcasts_rounded : Icons.visibility_off_rounded,
                color: on ? c.accent : c.textSecondary,
                size: 20,
              ),
            ),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Share what I’m playing', style: t.bodyStrong),
                  Text(
                    on
                        ? 'Your friends see your song while you play and for 15 minutes after.'
                        : 'Off: nobody sees what you play, and you don’t see them either.',
                    style: t.caption.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: Space.md),
            Switch(value: on, onChanged: privacy.hasValue ? (v) => _toggle(context, ref, v) : null),
          ],
        ),
      ),
    );
  }
}

Future<void> _toggle(BuildContext context, WidgetRef ref, bool on) async {
  try {
    await ref.read(privacyProvider.notifier).setSharing(on);
  } catch (e) {
    if (context.mounted) showToast(context, 'Couldn’t change sharing. Try again.', error: true);
  }
}

class _SharingOff extends ConsumerWidget {
  const _SharingOff();

  @override
  Widget build(BuildContext context, WidgetRef ref) => EmptyState(
    icon: Icons.visibility_off_rounded,
    title: 'Sharing is off',
    message: 'Friends’ listening shows up once you share yours too. Only your friends see it.',
    action: MesicButton.primary(
      label: 'Turn on sharing',
      icon: Icons.podcasts_rounded,
      onPressed: () => _toggle(context, ref, true),
    ),
  );
}

class _Feed extends StatelessWidget {
  const _Feed({required this.feed});
  final FriendsFeed feed;

  @override
  Widget build(BuildContext context) {
    final gutter = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter, Space.sm, gutter, Space.x4),
      sliver: SliverList.list(
        children: [
          if (feed.now.isNotEmpty) ...[
            _Heading(title: 'Listening now', live: true, count: feed.now.length),
            LayoutBuilder(
              builder: (context, box) {
                final cols = desktop ? (box.maxWidth / 360).floor().clamp(1, 3) : 1;
                final w = (box.maxWidth - Space.lg * (cols - 1)) / cols;
                return Wrap(
                  spacing: Space.lg,
                  runSpacing: Space.lg,
                  children: [
                    for (final a in feed.now)
                      SizedBox(
                        width: w,
                        child: _NowCard(a: a),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: Space.x3),
          ],
          if (feed.recent.isNotEmpty) ...[
            _Heading(title: 'Recently', count: feed.recent.length),
            for (final a in feed.recent) _RecentTile(a: a),
          ],
        ],
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading({required this.title, this.live = false, required this.count});
  final String title;
  final bool live;
  final int count;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: Space.md, bottom: Space.md),
      child: Row(
        children: [
          if (live) ...[
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
            ),
            const SizedBox(width: Space.sm),
          ],
          Text(title, style: t.titleLarge),
          const SizedBox(width: Space.sm),
          Text('$count', style: t.titleLarge.copyWith(color: c.textTertiary)),
        ],
      ),
    );
  }
}

List<MenuAction> _friendActions(BuildContext context, WidgetRef ref, FriendActivity a) => [
  MenuAction(label: 'Play along', icon: Icons.play_arrow_rounded, onSelected: () => playAlong(ref, a)),
  ...trackMenuActions(
    context,
    ref,
    a.track,
    extra: [
      // Replaces the default "Start group session" (named after the friend's song).
      MenuAction(
        label: 'Start group session',
        icon: Icons.groups_rounded,
        onSelected: () => showStartGroupSheet(context, tracks: [a.track], from: '${a.username}’s song'),
      ),
    ],
  ),
];

/// Plays [a]'s song from where they are in it now (from the start for a past play).
Future<void> playAlong(WidgetRef ref, FriendActivity a) =>
    ref.read(playerProvider.notifier).playTracksAt([a.track], position: Duration(milliseconds: a.positionNowMs()));

class _NowCard extends ConsumerWidget {
  const _NowCard({required this.a});
  final FriendActivity a;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.text;
    final c = context.colors;
    final tr = a.track;
    return ContextMenuRegion(
      actions: () => _friendActions(context, ref, a),
      child: Pressable(
        onTap: () => ref.read(playerProvider.notifier).playTracks([tr]),
        child: ClipRRect(
          borderRadius: Radii.circular(Radii.lg),
          child: SizedBox(
            height: 156,
            child: ArtworkBackdrop(
              coverId: tr.coverId,
              intensity: 0.8,
              animate: false,
              child: Padding(
                padding: const EdgeInsets.all(Space.lg),
                child: Row(
                  children: [
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Artwork(coverId: tr.coverId, size: 120, radius: Radii.artCard, seed: tr.album, shadow: true),
                        Positioned(left: -8, bottom: -8, child: MemberAvatar(name: a.username, size: 40)),
                      ],
                    ),
                    const SizedBox(width: Space.lg),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              EqualizerBars(playing: true, size: 12, color: c.accent),
                              const SizedBox(width: Space.sm),
                              Flexible(
                                child: Text(
                                  a.username.toUpperCase(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.overline.copyWith(color: c.textPrimary),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: Space.sm),
                          Text(
                            tr.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: t.title.copyWith(fontWeight: FontWeight.w800, height: 1.15),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            tr.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodySmall.copyWith(color: c.textPrimary.withValues(alpha: 0.75)),
                          ),
                          const Spacer(),
                          Row(
                            children: [
                              Consumer(
                                builder: (context, ref, _) {
                                  // Playing along right now: the button pauses.
                                  final on = ref.watch(playerProvider.select((s) => s.playing && s.track?.id == tr.id));
                                  return PlayButton(
                                    playing: on,
                                    size: 36,
                                    tooltip: on ? 'Pause' : 'Play along',
                                    onPressed: () => on ? ref.read(playerProvider.notifier).pause() : playAlong(ref, a),
                                  );
                                },
                              ),
                              const SizedBox(width: Space.sm),
                              CircleIconButton(
                                icon: Icons.groups_rounded,
                                size: 36,
                                iconSize: 18,
                                tooltip: 'Listen together',
                                onPressed: () =>
                                    showStartGroupSheet(context, tracks: [tr], from: '${a.username}’s song'),
                              ),
                              const Spacer(),
                              CircleIconButton(
                                icon: Icons.more_horiz_rounded,
                                size: 36,
                                tooltip: 'More',
                                onPressed: () => showContextMenu(context, actions: _friendActions(context, ref, a)),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RecentTile extends ConsumerWidget {
  const _RecentTile({required this.a});
  final FriendActivity a;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.text;
    final c = context.colors;
    final tr = a.track;
    return ContextMenuRegion(
      actions: () => _friendActions(context, ref, a),
      child: HoverBuilder(
        builder: (context, hover) => Pressable(
          onTap: () => ref.read(playerProvider.notifier).playTracks([tr]),
          child: AnimatedContainer(
            duration: Motion.fast,
            padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.sm),
            decoration: BoxDecoration(
              color: hover ? c.surface : Colors.transparent,
              borderRadius: Radii.circular(Radii.md),
            ),
            child: Row(
              children: [
                MemberAvatar(name: a.username, size: 40, online: false),
                const SizedBox(width: Space.md),
                Artwork(coverId: tr.coverId, size: 48, radius: Radii.artSmall, seed: tr.album),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(text: a.username, style: t.bodyStrong.copyWith(fontSize: 14)),
                            TextSpan(
                              text: ' played',
                              style: t.body.copyWith(fontSize: 14, color: c.textSecondary),
                            ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        dotJoin([tr.title, tr.artist]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.bodySmall.copyWith(color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                Text(
                  timeAgo(DateTime.fromMillisecondsSinceEpoch(a.at * 1000)),
                  style: t.caption.copyWith(color: c.textTertiary),
                ),
                CircleIconButton(
                  icon: Icons.more_horiz_rounded,
                  size: 36,
                  tooltip: 'More',
                  onPressed: () => showContextMenu(context, actions: _friendActions(context, ref, a)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
