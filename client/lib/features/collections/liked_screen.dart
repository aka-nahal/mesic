// Liked Songs: gradient hero, play / shuffle, filter and sort, per-row hearts with undo,
// multi-select.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'liked/liked_state.dart';
import 'playlist_screen.dart' show CollectionSkeleton;
import 'widgets/collection_common.dart';
import 'widgets/list_toolbar.dart';
import 'widgets/track_row.dart';
import 'widgets/track_selection.dart';

class LikedScreen extends ConsumerStatefulWidget {
  const LikedScreen({super.key});

  @override
  ConsumerState<LikedScreen> createState() => _LikedScreenState();
}

class _LikedScreenState extends ConsumerState<LikedScreen> {
  final _selection = TrackSelection();
  final _filter = TextEditingController();

  @override
  void dispose() {
    _selection.dispose();
    _filter.dispose();
    super.dispose();
  }

  /// Unlike with an Undo (the row leaves the list right away).
  Future<void> _unlike(List<Track> tracks) async {
    final likes = ref.read(likeOverridesProvider.notifier);
    var failed = 0;
    await Future.wait(
      tracks.where(likes.isLiked).map((t) async {
        try {
          await likes.toggle(t);
        } catch (_) {
          failed++;
        }
      }),
    );
    if (!mounted) return;
    if (failed > 0) {
      showToast(context, "Couldn't update Liked Songs", error: true);
      return;
    }
    showToast(
      context,
      tracks.length == 1 ? 'Removed from Liked Songs' : 'Removed ${plural(tracks.length, 'song')} from Liked Songs',
      icon: Icons.heart_broken_rounded,
      actionLabel: 'Undo',
      onAction: () {
        for (final t in tracks) {
          if (!likes.isLiked(t)) likes.toggle(t).ignore();
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(likedTracksProvider);
    final overrides = ref.watch(likeOverridesProvider);
    final sort = ref.watch(likedSortProvider);
    final server = async.value;
    if (server == null) {
      return MesicPage(
        title: 'Liked Songs',
        slivers: [
          if (async.hasError)
            SliverFillRemaining(
              hasScrollBody: false,
              child: ErrorState(error: async.error!, onRetry: () => ref.invalidate(likedTracksProvider)),
            )
          else
            const SliverToBoxAdapter(child: CollectionSkeleton()),
        ],
      );
    }

    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final all = visibleLiked(server, overrides);
    final list = filterTracks(sortTracks(all, sort), _filter.text);
    final player = ref.read(playerProvider.notifier);
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    final isThis = ref.watch(playingFromProvider(PlayContext.liked));
    final user = ref.watch(currentUserProvider)?.username ?? '';
    final total = all.fold(0, (a, tr) => a + tr.durationMs);
    final width = MediaQuery.sizeOf(context).width;

    final hero = CollectionHero(
      coverId: null,
      overline: 'PLAYLIST',
      title: 'Liked Songs',
      art: (size) => GradientArt(size: size, icon: Icons.favorite_rounded),
      meta: Text(
        dotJoin([user, plural(all.length, 'song'), if (total > 0) formatLongDuration(Duration(milliseconds: total))]),
        style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.78)),
      ),
    );

    final toolbar = Padding(
      padding: EdgeInsets.fromLTRB(g, 0, g, Space.md),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilterField(
                controller: _filter,
                hint: 'Find in Liked Songs',
                width: desktop ? 320 : null,
                onChanged: (_) => setState(_selection.clear),
              ),
            ),
          ),
          const SizedBox(width: Space.sm),
          SortButton<TrackSort>(
            value: sort,
            options: TrackSort.values,
            label: (s) => s.label,
            onChanged: (s) {
              _selection.clear();
              ref.read(likedSortProvider.notifier).set(s);
            },
          ),
        ],
      ),
    );

    final Widget body;
    if (all.isEmpty) {
      body = SliverToBoxAdapter(
        child: EmptyState(
          icon: Icons.favorite_border_rounded,
          title: 'Songs you like live here',
          message: 'Tap the heart on any song to save it to Liked Songs.',
          action: MesicButton.tonal(
            label: 'Find music',
            icon: Icons.search_rounded,
            onPressed: () => context.goTo(AppRoutes.search),
          ),
        ),
      );
    } else if (list.isEmpty) {
      body = SliverToBoxAdapter(
        child: EmptyState(
          compact: true,
          icon: Icons.search_off_rounded,
          title: 'No matches',
          message: 'Nothing in Liked Songs matches "${_filter.text.trim()}".',
        ),
      );
    } else {
      body = SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
        sliver: SliverList.builder(
          itemCount: list.length,
          itemBuilder: (context, i) => CollectionTrackRow(
            track: list[i],
            index: i,
            selection: _selection,
            showAlbum: desktop,
            showArtwork: true,
            onPlay: () => player.playTracks(list, start: i, from: PlayContext.liked),
            onLikeTap: () => _unlike([list[i]]),
          ),
        ),
      );
    }

    return SelectionScope(
      selection: _selection,
      length: list.length,
      actions: () => [
        ...standardBulkActions(context, ref, list).where((a) => a.label != 'Like'),
        BulkAction(
          label: 'Remove from Liked Songs',
          icon: Icons.heart_broken_rounded,
          destructive: true,
          onSelected: (idx) => _unlike([for (final i in idx) list[i]]),
        ),
      ],
      child: ListenableBuilder(
        listenable: _selection,
        builder: (context, _) => MesicPage(
          title: 'Liked Songs',
          revealAt: desktop ? 300 : (width * 0.56).clamp(150, 260) + 200,
          header: hero,
          onRefresh: desktop ? null : () => ref.refresh(likedTracksProvider.future),
          slivers: [
            SliverToBoxAdapter(
              child: CollectionActionRow(
                playing: isThis && playing,
                onPlay: list.isEmpty
                    ? null
                    : () => isThis ? player.toggle() : player.playTracks(list, from: PlayContext.liked),
                onShuffle: list.isEmpty ? null : () => player.playTracks(list, shuffle: true, from: PlayContext.liked),
                leading: [
                  MoreButton(
                    actions: () => [
                      MenuAction(
                        label: 'Play next',
                        icon: Icons.playlist_play_rounded,
                        enabled: list.isNotEmpty,
                        onSelected: () => player.playNext(list),
                      ),
                      MenuAction(
                        label: 'Add to queue',
                        icon: Icons.queue_music_rounded,
                        enabled: list.isNotEmpty,
                        onSelected: () => player.enqueue(list),
                      ),
                      MenuAction(
                        label: 'Add all to playlist',
                        icon: Icons.playlist_add_rounded,
                        enabled: list.isNotEmpty,
                        onSelected: () => showAddToPlaylist(context, list),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (all.isNotEmpty) SliverToBoxAdapter(child: toolbar),
            body,
          ],
        ),
      ),
    );
  }
}
