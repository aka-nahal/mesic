// Playlist page: collage (or custom cover) hero with the description, play / shuffle / smart
// shuffle, edit mode (drag to reorder, remove with undo), edit details, change / remove cover,
// rules, collaborators, share, delete, multi-select.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_error.dart';
import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/shell/sidebar.dart' show sidebarPlaylistsProvider;
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import '../social/group/lobby.dart' show showStartGroupSheet;
import 'playlist/collaborators_sheet.dart';
import 'playlist/playlist_details_sheet.dart';
import 'playlist/playlist_state.dart';
import 'playlist/smart_rules.dart';
import 'playlist/smart_rules_editor.dart';
import 'widgets/collection_common.dart';
import 'widgets/track_row.dart';
import 'widgets/track_selection.dart';

class PlaylistScreen extends ConsumerWidget {
  const PlaylistScreen({super.key, required this.id});

  final int id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(playlistProvider(id));
    return switch (detail) {
      AsyncValue(:final value?) => _PlaylistView(detail: value),
      AsyncValue(:final error?) => MesicPage(
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: ErrorState(error: error, onRetry: () => ref.invalidate(playlistProvider(id))),
          ),
        ],
      ),
      _ => const MesicPage(slivers: [SliverToBoxAdapter(child: CollectionSkeleton())]),
    };
  }
}

class _PlaylistView extends ConsumerStatefulWidget {
  const _PlaylistView({required this.detail});
  final PlaylistDetail detail;

  @override
  ConsumerState<_PlaylistView> createState() => _PlaylistViewState();
}

class _PlaylistViewState extends ConsumerState<_PlaylistView> {
  final _selection = TrackSelection();
  bool _editing = false;
  bool _warned = false;
  bool _coverBusy = false;

  Playlist get _p => widget.detail.playlist;
  List<Track> get _tracks => widget.detail.tracks;
  Id get _id => _p.id;

  @override
  void didUpdateWidget(_PlaylistView old) {
    super.didUpdateWidget(old);
    _selection.clamp(_tracks.length);
  }

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  PlaylistController get _ctl => ref.read(playlistProvider(_id).notifier);

  Future<void> _remove(List<int> positions) async {
    final sorted = positions.toList()..sort();
    final removed = [for (final i in sorted) _tracks[i]];
    // For Undo, which can be tapped after leaving this page.
    final id = _id;
    final container = ProviderScope.containerOf(context, listen: false);
    final shell = Navigator.of(context).context;
    try {
      await _ctl.remove(sorted);
      if (!mounted) return;
      showToast(
        context,
        sorted.length == 1 ? 'Removed from ${_p.name}' : 'Removed ${plural(sorted.length, 'song')}',
        icon: Icons.remove_circle_outline_rounded,
        actionLabel: 'Undo',
        onAction: () => restoreToPlaylist(container, id, sorted, removed).catchError((Object _) {
          if (shell.mounted) showToast(shell, "Couldn't put the songs back", error: true);
        }),
      );
    } catch (_) {
      if (mounted) showToast(context, "Couldn't remove from the playlist", error: true);
    }
  }

  Future<void> _reorder(int oldIndex, int newIndex) async {
    try {
      await _ctl.reorder(oldIndex, newIndex);
    } catch (_) {
      if (mounted) showToast(context, "Couldn't move the song", error: true);
    }
  }

  Future<void> _editDetails() async {
    final edit = await showEditPlaylistDetails(context, _p);
    if (edit == null) return;
    try {
      await _ctl.editDetails(name: edit.name, description: edit.description);
    } catch (_) {
      if (mounted) showToast(context, "Couldn't save the playlist details", error: true);
    }
  }

  Future<void> _changeCover() async {
    final PickedCover? picked;
    try {
      picked = await pickCoverImage();
    } on CoverPickException catch (e) {
      if (mounted) showToast(context, e.message, error: true);
      return;
    } catch (_) {
      if (mounted) showToast(context, "Couldn't open the image", error: true);
      return;
    }
    if (picked == null || !mounted) return;
    setState(() => _coverBusy = true);
    try {
      await _ctl.setCover(picked.bytes, filename: picked.name);
      if (mounted) showToast(context, 'Cover updated', icon: Icons.image_rounded);
    } on ApiException catch (e) {
      if (!mounted) return;
      final refused = (e.statusCode ?? 0) >= 400 && (e.statusCode ?? 0) < 500 && e is! ForbiddenException;
      showToast(
        context,
        refused ? "That image can't be used. Pick a JPEG, PNG or WebP under 5 MB." : "Couldn't change the cover",
        error: true,
      );
    } finally {
      if (mounted) setState(() => _coverBusy = false);
    }
  }

  Future<void> _removeCover() async {
    setState(() => _coverBusy = true);
    try {
      await _ctl.removeCover();
    } catch (_) {
      if (mounted) showToast(context, "Couldn't remove the cover", error: true);
    } finally {
      if (mounted) setState(() => _coverBusy = false);
    }
  }

  Future<void> _delete() async {
    final ok = await confirmAction(
      context,
      title: 'Delete playlist?',
      message:
          '"${_p.name}" will be deleted for you${_p.collaborative ? ' and its collaborators' : ''}. '
          "The songs stay in your library. This can't be undone.",
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await _ctl.delete();
      if (!mounted) return;
      final name = _p.name;
      final router = GoRouter.of(context);
      router.canPop() ? router.pop() : context.goTo(AppRoutes.library);
      showToast(context, 'Deleted $name', icon: Icons.delete_outline_rounded);
    } catch (_) {
      if (mounted) showToast(context, "Couldn't delete the playlist", error: true);
    }
  }

  Future<void> _editRules() => showSmartRulesEditor(
    context,
    rules: _p.smartRules,
    onSave: (r) async {
      try {
        await _ctl.saveRules(r.rules);
      } catch (e) {
        if (mounted) showToast(context, "Couldn't save the rules", error: true);
        rethrow;
      }
    },
  );

  void _setSmartShuffle(bool on) {
    _warned = false;
    ref.read(smartShuffleProvider(_id).notifier).set(on);
    if (on) ref.invalidate(smartShuffleListProvider(_id));
  }

  /// Turns smart shuffle off for now when the server can't do it (like the old app).
  void _handleShuffleFailure(AsyncValue<List<ShuffleItem>?> v) {
    if (_warned) return;
    final unavailable = v is AsyncData<List<ShuffleItem>?> && v.value == null;
    if (!unavailable && !v.hasError) return;
    _warned = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(smartShuffleProvider(_id).notifier).suspend();
      showToast(
        context,
        unavailable ? "Smart shuffle isn't available on this server" : "Couldn't smart shuffle this playlist",
        error: !unavailable,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final me = ref.watch(currentUserProvider)?.id;
    final owner = me != null && _p.ownerId == me;
    final mine = ref.watch(sidebarPlaylistsProvider).value?.any((p) => p.id == _id) ?? false;
    final canEdit = !_p.isSmart && (owner || (_p.collaborative && mine));
    final player = ref.read(playerProvider.notifier);

    final smartOn = ref.watch(smartShuffleProvider(_id));
    final shuffled = smartOn ? ref.watch(smartShuffleListProvider(_id)) : null;
    if (shuffled != null) _handleShuffleFailure(shuffled);
    final shuffleItems = shuffled?.value;
    final showShuffled = smartOn && shuffleItems != null && !_editing;
    final list = showShuffled ? [for (final s in shuffleItems) s.track] : _tracks;

    final from = PlayContext.playlist(_id);
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    final isThis = ref.watch(playingFromProvider(from));

    final coverIds = coverIdsOf(_tracks);
    final coverId = _p.coverId ?? coverIds.firstOrNull;
    final palette = ref.watch(artworkPaletteProvider(coverId)).value;
    final barColor = palette == null ? null : Color.lerp(context.pageColor, palette.backdrop(c.brightness), 0.9);
    final width = MediaQuery.sizeOf(context).width;

    void play([int start = 0]) => player.playTracks(list, start: start, from: from);
    void shuffle() {
      if (smartOn && shuffleItems != null) return play();
      player.playTracks(_tracks, shuffle: true, from: from);
    }

    List<MenuAction> menu() => [
      if (owner) MenuAction(label: 'Edit details', icon: Icons.edit_rounded, onSelected: _editDetails),
      if (owner) MenuAction(label: 'Change cover', icon: Icons.image_rounded, onSelected: _changeCover),
      if (owner && _p.coverId != null)
        MenuAction(label: 'Remove cover', icon: Icons.hide_image_rounded, onSelected: _removeCover),
      if (canEdit && _tracks.isNotEmpty)
        MenuAction(label: 'Edit songs', icon: Icons.reorder_rounded, onSelected: () => setState(() => _editing = true)),
      if (owner && _p.isSmart) MenuAction(label: 'Edit rules', icon: Icons.tune_rounded, onSelected: _editRules),
      if (owner && !_p.isSmart)
        MenuAction(
          label: 'Collaborators',
          icon: Icons.group_add_rounded,
          onSelected: () => showCollaborators(context, _id),
        ),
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
        label: 'Add to another playlist',
        icon: Icons.playlist_add_rounded,
        enabled: _tracks.isNotEmpty,
        onSelected: () => showAddToPlaylist(context, _tracks),
      ),
      MenuAction(
        label: 'Start a group session',
        icon: Icons.groups_rounded,
        enabled: list.isNotEmpty,
        onSelected: () => showStartGroupSheet(context, tracks: list, from: _p.name),
      ),
      MenuAction(
        label: 'Share',
        icon: Icons.ios_share_rounded,
        onSelected: () => shareLink(context, ref, ShareKind.playlist, _id),
      ),
      if (owner)
        MenuAction(
          label: 'Delete playlist',
          icon: Icons.delete_outline_rounded,
          destructive: true,
          onSelected: _delete,
        ),
    ];

    final overline = _p.isSmart
        ? 'SMART PLAYLIST'
        : _p.collaborative
        ? 'COLLABORATIVE PLAYLIST'
        : 'PLAYLIST';
    final hero = CollectionHero(
      coverId: coverId,
      overline: overline,
      title: _p.name,
      subtitle: _p.description,
      onTitleTap: owner ? _editDetails : null,
      titleTapTooltip: 'Edit details',
      art: (size) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: Radii.circular(Radii.artHero),
          boxShadow: Elevation.art(palette?.dominant ?? Brand.pink),
        ),
        child: Stack(
          children: [
            PlaylistArtwork(playlist: _p, coverIds: coverIds, size: size, radius: Radii.artHero),
            if (_coverBusy)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: c.background.withValues(alpha: 0.55),
                    borderRadius: Radii.circular(Radii.artHero),
                  ),
                  child: const Center(child: CircularProgressIndicator()),
                ),
              ),
          ],
        ),
      ),
      meta: Wrap(
        alignment: desktop ? WrapAlignment.start : WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Space.sm,
        children: [
          CircleAvatar(
            radius: 11,
            backgroundColor: c.accent,
            child: Text(
              _p.owner.isEmpty ? '?' : _p.owner[0].toUpperCase(),
              style: t.caption.copyWith(color: c.onAccent, fontWeight: FontWeight.w800),
            ),
          ),
          Text(_p.owner, style: t.bodyStrong.copyWith(color: c.textPrimary)),
          Text(
            '·  ${dotJoin([plural(_p.trackCount, 'song'), if (_p.durationMs > 0) formatLongDuration(Duration(milliseconds: _p.durationMs))])}',
            style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.75)),
          ),
        ],
      ),
      detail: _p.isSmart
          ? Text(
              describeRules(_p.smartRules),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: desktop ? TextAlign.start : TextAlign.center,
              style: t.bodySmall.copyWith(color: c.textPrimary.withValues(alpha: 0.7)),
            )
          : null,
    );

    final Widget actions = _editing
        ? Padding(
            padding: EdgeInsets.fromLTRB(g, Space.sm, g, Space.lg),
            child: Container(
              padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.sm, Space.sm),
              decoration: BoxDecoration(
                color: c.accent.withValues(alpha: 0.12),
                borderRadius: Radii.circular(Radii.md),
              ),
              child: Row(
                children: [
                  Icon(Icons.reorder_rounded, color: c.accentStrong, size: 20),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Text(
                      desktop
                          ? 'Drag songs by the handle to reorder. Remove with the minus.'
                          : 'Drag to reorder, tap minus to remove.',
                      style: t.bodySmall.copyWith(color: c.textPrimary),
                    ),
                  ),
                  MesicButton.primary(
                    label: 'Done',
                    size: ButtonSize.small,
                    onPressed: () => setState(() => _editing = false),
                  ),
                ],
              ),
            ),
          )
        : CollectionActionRow(
            playing: isThis && playing,
            onPlay: list.isEmpty ? null : () => isThis ? player.toggle() : play(),
            onShuffle: list.isEmpty ? null : shuffle,
            shuffleTooltip: smartOn ? 'Play smart shuffle' : 'Shuffle',
            leading: [
              TogglePill(
                label: 'Smart shuffle',
                icon: Icons.auto_awesome_rounded,
                on: smartOn,
                onTap: () => _setSmartShuffle(!smartOn),
              ),
              const SizedBox(width: Space.sm),
              if (_tracks.isNotEmpty) ...[
                DownloadButton(
                  DownloadKind.playlist,
                  _id,
                  tracks: _tracks,
                  title: _p.name,
                  coverId: coverId,
                  size: 44,
                  color: c.textSecondary,
                ),
                const SizedBox(width: Space.xs),
              ],
              if (canEdit && _tracks.isNotEmpty && desktop) ...[
                CircleIconButton(
                  icon: Icons.edit_note_rounded,
                  tooltip: 'Edit songs',
                  size: 44,
                  iconColor: c.textSecondary,
                  onPressed: () => setState(() => _editing = true),
                ),
              ],
              MoreButton(actions: menu),
            ],
          );

    final Widget? shuffleStrip = smartOn && !_editing
        ? Padding(
            padding: EdgeInsets.fromLTRB(g, 0, g, Space.md),
            child: Row(
              children: [
                Icon(Icons.auto_awesome_rounded, size: 16, color: c.accentStrong),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Text(
                    shuffled?.isLoading ?? false ? 'Shuffling…' : 'Smart shuffle mixes in recommendations, marked REC.',
                    style: t.bodySmall.copyWith(color: c.textSecondary),
                  ),
                ),
                MesicButton.ghost(
                  label: 'Reshuffle',
                  icon: Icons.refresh_rounded,
                  size: ButtonSize.small,
                  onPressed: shuffled?.isLoading ?? false ? null : () => ref.invalidate(smartShuffleListProvider(_id)),
                ),
              ],
            ),
          )
        : null;

    Widget row(int i) {
      final tr = list[i];
      return CollectionTrackRow(
        track: tr,
        index: i,
        selection: _selection,
        showAlbum: desktop,
        tag: showShuffled && shuffleItems[i].recommended ? 'REC' : null,
        editing: _editing,
        onRemove: canEdit ? () => _remove([i]) : null,
        onPlay: () => play(i),
        extraActions: [
          if (canEdit && !showShuffled)
            MenuAction(
              label: 'Remove from this playlist',
              icon: Icons.remove_circle_outline_rounded,
              destructive: true,
              onSelected: () => _remove([i]),
            ),
        ],
      );
    }

    final Widget body;
    if (list.isEmpty) {
      body = SliverToBoxAdapter(
        child: EmptyState(
          icon: _p.isSmart ? Icons.auto_awesome_rounded : Icons.queue_music_rounded,
          title: _p.isSmart ? 'No songs match yet' : 'Nothing here yet',
          message: _p.isSmart
              ? 'Songs that match the rules appear here automatically.'
              : 'Add songs from any song menu with "Add to playlist".',
          action: _p.isSmart && owner
              ? MesicButton.tonal(label: 'Edit rules', icon: Icons.tune_rounded, onPressed: _editRules)
              : MesicButton.tonal(
                  label: 'Find songs',
                  icon: Icons.search_rounded,
                  onPressed: () => context.goTo(AppRoutes.search),
                ),
        ),
      );
    } else if (_editing) {
      final keys = _occurrenceKeys(list);
      body = SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
        sliver: SliverReorderableList(
          itemCount: list.length,
          onReorderItem: _reorder,
          proxyDecorator: (child, i, anim) => Material(
            color: c.surfaceHigh,
            elevation: 8,
            shadowColor: Colors.black54,
            borderRadius: Radii.circular(Radii.sm),
            child: child,
          ),
          itemBuilder: (context, i) => KeyedSubtree(key: keys[i], child: row(i)),
        ),
      );
    } else {
      body = SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
        sliver: SliverList.builder(itemCount: list.length, itemBuilder: (context, i) => row(i)),
      );
    }

    return SelectionScope(
      selection: _selection,
      length: list.length,
      actions: () => [
        ...standardBulkActions(context, ref, list),
        if (canEdit && !showShuffled)
          BulkAction(
            label: 'Remove',
            icon: Icons.remove_circle_outline_rounded,
            destructive: true,
            onSelected: _remove,
          ),
      ],
      child: ListenableBuilder(
        listenable: _selection,
        builder: (context, _) => MesicPage(
          title: _p.name,
          barColor: barColor,
          revealAt: desktop ? 300 : (width * 0.56).clamp(150, 260) + 220,
          header: hero,
          onRefresh: desktop
              ? null
              : () async {
                  ref.invalidate(playlistProvider(_id));
                  if (smartOn) ref.invalidate(smartShuffleListProvider(_id));
                  await ref.read(playlistProvider(_id).future);
                },
          slivers: [
            SliverToBoxAdapter(child: actions),
            if (shuffleStrip != null) SliverToBoxAdapter(child: shuffleStrip),
            body,
          ],
        ),
      ),
    );
  }
}

/// Stable keys for a list that may hold the same track twice (`id#n` for the n-th copy).
List<Key> _occurrenceKeys(List<Track> list) {
  final seen = <Id, int>{};
  return [for (final t in list) ValueKey('${t.id}#${seen.update(t.id, (n) => n + 1, ifAbsent: () => 0)}')];
}

/// Loading placeholder for collection pages (hero + rows).
class CollectionSkeleton extends StatelessWidget {
  const CollectionSkeleton({super.key, this.circle = false});
  final bool circle;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top + 64;
    final desktop = Breakpoints.isDesktop(context);
    return Shimmer(
      child: Padding(
        padding: EdgeInsets.only(top: top),
        child: Column(
          children: [
            if (desktop)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: Space.gutter(context)),
                child: Row(
                  children: [
                    SkeletonBox(width: 232, height: 232, radius: Radii.artHero, circle: circle),
                    const SizedBox(width: Space.x3),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SkeletonBox(width: 80, height: 12),
                          SizedBox(height: Space.md),
                          SkeletonBox(width: 380, height: 52),
                          SizedBox(height: Space.md),
                          SkeletonBox(width: 240, height: 14),
                        ],
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              SkeletonBox(width: 220, height: 220, radius: Radii.artHero, circle: circle),
              const SizedBox(height: Space.xxl),
              const SkeletonBox(width: 200, height: 26),
              const SizedBox(height: Space.sm),
              const SkeletonBox(width: 120, height: 14),
            ],
            const SizedBox(height: Space.x3),
            const SkeletonTrackList(count: 7),
          ],
        ),
      ),
    );
  }
}
