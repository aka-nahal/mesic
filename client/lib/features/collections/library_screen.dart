// Library: playlists, albums, artists and liked songs; filter, sort, grid/list (remembered
// per tab), A-Z fast scrolling, new playlist / smart playlist, quick links on phones.
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/shell/sidebar.dart' show sidebarPlaylistsProvider;
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import '../social/friends/friend_requests.dart' show incomingFriendRequestsProvider;
import 'album_screen.dart' show savedAlbumIdsProvider;
import 'artist/artist_state.dart' show followedArtistIdsProvider;
import 'library/library_state.dart';
import 'liked/liked_state.dart';
import 'playlist/smart_rules_editor.dart';
import 'widgets/alphabet_scrubber.dart';
import 'widgets/collection_common.dart';
import 'widgets/list_toolbar.dart';
import 'widgets/track_row.dart';
import 'widgets/track_selection.dart';

enum _Only { all, mine, smart, saved, following }

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  final _scroll = ScrollController();
  final _filter = TextEditingController();
  final _contentKey = GlobalKey();
  final _selection = TrackSelection();
  _Only _only = _Only.all;

  @override
  void dispose() {
    _scroll.dispose();
    _filter.dispose();
    _selection.dispose();
    super.dispose();
  }

  LibraryView get _view => ref.read(libraryViewProvider);
  LibraryViewSettings get _settings => ref.read(libraryViewProvider.notifier);

  void _setTab(LibraryTab t) {
    if (t == _view.tab) return;
    _selection.clear();
    setState(() => _only = _Only.all);
    _settings.update((v) => v.copyWith(tab: t));
  }

  Future<void> _newPlaylist() async {
    final name = await promptText(context, title: 'New playlist', hint: 'Playlist name', confirmLabel: 'Create');
    if (name == null || !mounted) return;
    try {
      final p = await ref.read(apiProvider).createPlaylist(name);
      ref.invalidate(sidebarPlaylistsProvider);
      if (mounted) context.openPlaylist(p.id);
    } catch (_) {
      if (mounted) showToast(context, "Couldn't create the playlist", error: true);
    }
  }

  Future<void> _newSmartPlaylist() => showSmartRulesEditor(
    context,
    askName: true,
    title: 'New smart playlist',
    saveLabel: 'Create',
    onSave: (r) async {
      try {
        final name = (r.name ?? '').isEmpty ? 'Smart playlist' : r.name!;
        final p = await ref.read(apiProvider).createPlaylist(name, smartRules: r.rules);
        ref.invalidate(sidebarPlaylistsProvider);
        if (mounted) context.openPlaylist(p.id);
      } catch (e) {
        if (mounted) showToast(context, "Couldn't create the smart playlist", error: true);
        rethrow;
      }
    },
  );

  Future<void> _refresh() async {
    ref.invalidate(sidebarPlaylistsProvider);
    ref.invalidate(libraryAlbumsProvider);
    ref.invalidate(libraryArtistsProvider);
    ref.invalidate(likedTracksProvider);
    try {
      await Future.wait<Object>([
        ref.read(sidebarPlaylistsProvider.future),
        ref.read(libraryAlbumsProvider.future),
        ref.read(libraryArtistsProvider.future),
      ]);
    } catch (_) {
      // The tabs show their own error state.
    }
  }

  /// Scrolls so item [i] of the content sliver is at the top (below the bar).
  void _jumpTo(int i, _Geometry geo) {
    final ro = _contentKey.currentContext?.findRenderObject();
    if (ro is! RenderSliver || !_scroll.hasClients) return;
    final start = ro.constraints.precedingScrollExtent;
    final bar = MediaQuery.paddingOf(context).top + (Breakpoints.isDesktop(context) ? 64 : 56);
    final target = start + geo.offsetOf(i) - bar - Space.sm;
    _scroll.jumpTo(target.clamp(0.0, _scroll.position.maxScrollExtent));
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) => _build(context, box.maxWidth));
  }

  Widget _build(BuildContext context, double width) {
    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final view = ref.watch(libraryViewProvider);
    final tab = view.tab;
    final me = ref.watch(currentUserProvider)?.id;
    final query = _filter.text;

    // ---------- data for the current tab ----------
    late final AsyncValue<Object> source;
    var items = <Object>[];
    var names = <String>[];
    var alphaSorted = false;
    var count = '';
    var pinned = 0;
    final chips = <(_Only, String)>[];
    switch (tab) {
      case LibraryTab.playlists:
        final async = ref.watch(sidebarPlaylistsProvider);
        source = async;
        var list = sortPlaylists(async.value ?? const [], view.playlistSort, me, query: query);
        if (list.any((p) => p.ownerId != me) || list.any((p) => p.isSmart)) {
          chips.addAll([(_Only.all, 'All'), (_Only.mine, 'By you'), (_Only.smart, 'Smart')]);
        }
        list = switch (_only) {
          _Only.mine => list.where((p) => p.ownerId == me).toList(),
          _Only.smart => list.where((p) => p.isSmart).toList(),
          _ => list,
        };
        pinned = query.isEmpty && _only == _Only.all ? 1 : 0;
        items = [if (pinned == 1) const _LikedPin(), ...list];
        names = [for (final p in list) p.name];
        alphaSorted = view.playlistSort == PlaylistSort.name;
        count = plural(list.length, 'playlist');
      case LibraryTab.albums:
        final async = ref.watch(libraryAlbumsProvider);
        source = async;
        final saved = ref.watch(savedAlbumIdsProvider).value ?? const <Id>{};
        if (saved.isNotEmpty) chips.addAll([(_Only.all, 'All'), (_Only.saved, 'Saved')]);
        var list = sortAlbums(async.value ?? const [], view.albumSort, query: query);
        if (_only == _Only.saved) list = list.where((a) => saved.contains(a.id)).toList();
        items = list;
        names = [for (final a in list) view.albumSort == AlbumSort.artist ? a.artist : a.title];
        alphaSorted = view.albumSort == AlbumSort.name || view.albumSort == AlbumSort.artist;
        count = plural(list.length, 'album');
      case LibraryTab.artists:
        final async = ref.watch(libraryArtistsProvider);
        source = async;
        final followed = ref.watch(followedArtistIdsProvider).value ?? const <Id>{};
        if (followed.isNotEmpty) chips.addAll([(_Only.all, 'All'), (_Only.following, 'Following')]);
        var list = sortArtists(async.value ?? const [], view.artistSort, query: query);
        if (_only == _Only.following) list = list.where((a) => followed.contains(a.id)).toList();
        items = list;
        names = [for (final a in list) a.name];
        alphaSorted = view.artistSort == ArtistSort.name;
        count = plural(list.length, 'artist');
      case LibraryTab.songs:
        final async = ref.watch(likedTracksProvider);
        source = async;
        final overrides = ref.watch(likeOverridesProvider);
        final sort = ref.watch(likedSortProvider);
        final list = filterTracks(sortTracks(visibleLiked(async.value ?? const [], overrides), sort), query);
        items = list;
        count = plural(list.length, 'liked song');
    }

    final grid = view.isGrid(tab);
    final showScrubber = alphaSorted && names.length >= 30 && query.isEmpty;
    final contentWidth = width - 2 * g - (showScrubber ? 28 : 0);
    final geo = _Geometry.of(
      grid: grid,
      width: contentWidth,
      desktop: desktop,
      pinned: pinned,
      circle: tab == LibraryTab.artists,
    );
    final letters = showScrubber ? letterIndex(names) : const <String, int>{};

    // ---------- header ----------
    final header = Padding(
      padding: EdgeInsets.fromLTRB(g, MediaQuery.paddingOf(context).top + (desktop ? 64 : 56), g, Space.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('YOUR COLLECTION', style: t.overline.copyWith(color: c.accentStrong)),
                const SizedBox(height: Space.xs),
                Text('Library', style: desktop ? t.headlineLarge : t.headline),
              ],
            ),
          ),
          if (desktop) ...[
            MesicButton.ghost(
              label: 'Smart playlist',
              icon: Icons.auto_awesome_rounded,
              size: ButtonSize.small,
              onPressed: _newSmartPlaylist,
            ),
            const SizedBox(width: Space.sm),
            MesicButton.primary(
              label: 'New playlist',
              icon: Icons.add_rounded,
              size: ButtonSize.small,
              onPressed: _newPlaylist,
            ),
          ] else
            Builder(
              builder: (ctx) => CircleIconButton(
                icon: Icons.add_rounded,
                tooltip: 'Create',
                filled: true,
                size: 44,
                onPressed: () => showContextMenu(
                  context,
                  actions: [
                    MenuAction(label: 'New playlist', icon: Icons.queue_music_rounded, onSelected: _newPlaylist),
                    MenuAction(
                      label: 'New smart playlist',
                      icon: Icons.auto_awesome_rounded,
                      onSelected: _newSmartPlaylist,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );

    final friendRequests = ref.watch(incomingFriendRequestsProvider);
    final quickLinks = desktop
        ? null
        : SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: g),
              children: [
                for (final (label, icon, route) in [
                  ('History', Icons.history_rounded, AppRoutes.history),
                  ('Downloads', Icons.download_rounded, AppRoutes.downloads),
                  ('On this device', Icons.phone_android_rounded, AppRoutes.device),
                  ('Friends', Icons.people_alt_rounded, AppRoutes.friends),
                  ('Wrapped', Icons.auto_graph_rounded, AppRoutes.wrapped),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: Space.sm),
                    child: Pill(
                      // Friend requests waiting show as a count on Friends.
                      label: route == AppRoutes.friends && friendRequests > 0 ? '$label · $friendRequests' : label,
                      icon: icon,
                      selected: route == AppRoutes.friends && friendRequests > 0,
                      onTap: () => context.open(route),
                    ),
                  ),
              ],
            ),
          );

    final tabs = SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: g),
        children: [
          for (final tb in LibraryTab.values)
            Padding(
              padding: const EdgeInsets.only(right: Space.sm),
              child: _TabPill(label: tb.label, selected: tb == tab, onTap: () => _setTab(tb)),
            ),
        ],
      ),
    );

    final sortButton = switch (tab) {
      LibraryTab.playlists => SortButton<PlaylistSort>(
        value: view.playlistSort,
        options: PlaylistSort.values,
        label: (s) => s.label,
        onChanged: (s) => _settings.update((v) => v.copyWith(playlistSort: s)),
      ),
      LibraryTab.albums => SortButton<AlbumSort>(
        value: view.albumSort,
        options: AlbumSort.values,
        label: (s) => s.label,
        onChanged: (s) => _settings.update((v) => v.copyWith(albumSort: s)),
      ),
      LibraryTab.artists => SortButton<ArtistSort>(
        value: view.artistSort,
        options: ArtistSort.values,
        label: (s) => s.label,
        onChanged: (s) => _settings.update((v) => v.copyWith(artistSort: s)),
      ),
      LibraryTab.songs => SortButton<TrackSort>(
        value: ref.watch(likedSortProvider),
        options: TrackSort.values,
        label: (s) => s.label,
        onChanged: (s) {
          _selection.clear();
          ref.read(likedSortProvider.notifier).set(s);
        },
      ),
    };

    final toolbar = Padding(
      padding: EdgeInsets.fromLTRB(g, Space.lg, g, Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FilterField(
                    controller: _filter,
                    hint: 'Find in ${tab.label.toLowerCase()}',
                    width: desktop ? 300 : null,
                    onChanged: (_) => setState(_selection.clear),
                  ),
                ),
              ),
              const SizedBox(width: Space.xs),
              sortButton,
              if (tab != LibraryTab.songs)
                CircleIconButton(
                  icon: grid ? Icons.view_list_rounded : Icons.grid_view_rounded,
                  tooltip: grid ? 'Show as list' : 'Show as grid',
                  size: 40,
                  iconColor: c.textSecondary,
                  onPressed: () => _settings.toggleGrid(tab),
                ),
            ],
          ),
          const SizedBox(height: Space.md),
          Row(
            children: [
              if (chips.isNotEmpty)
                for (final (o, label) in chips)
                  Padding(
                    padding: const EdgeInsets.only(right: Space.sm),
                    child: _FilterChip(label: label, selected: _only == o, onTap: () => setState(() => _only = o)),
                  ),
              const Spacer(),
              if (source.hasValue) Text(count, style: t.caption.copyWith(color: c.textTertiary)),
            ],
          ),
        ],
      ),
    );

    // ---------- content ----------
    final Widget content;
    if (!source.hasValue) {
      content = source.hasError
          ? SliverToBoxAdapter(
              child: ErrorState(error: source.error!, onRetry: _refresh),
            )
          : SliverToBoxAdapter(
              child: Shimmer(
                child: grid ? SkeletonShelf(circle: tab == LibraryTab.artists) : const SkeletonTrackList(count: 8),
              ),
            );
    } else if (items.isEmpty) {
      content = SliverToBoxAdapter(child: _empty(tab, query));
    } else if (tab == LibraryTab.songs) {
      final list = items.cast<Track>();
      final player = ref.read(playerProvider.notifier);
      content = SliverPadding(
        key: _contentKey,
        padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
        sliver: SliverList.builder(
          itemCount: list.length,
          itemBuilder: (context, i) => CollectionTrackRow(
            track: list[i],
            index: i,
            selection: _selection,
            showAlbum: desktop,
            onPlay: () => player.playTracks(list, start: i, from: PlayContext.liked),
          ),
        ),
      );
    } else if (grid) {
      content = SliverPadding(
        key: _contentKey,
        padding: EdgeInsets.only(left: g, right: g + (showScrubber ? 28 : 0)),
        sliver: SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: geo.cols,
            mainAxisExtent: geo.extent,
            mainAxisSpacing: geo.mainSpacing,
            crossAxisSpacing: geo.crossSpacing,
          ),
          itemCount: items.length,
          itemBuilder: (context, i) => _card(items[i], me),
        ),
      );
    } else {
      content = SliverPadding(
        key: _contentKey,
        padding: EdgeInsets.only(left: g - Space.sm, right: g - Space.sm + (showScrubber ? 28 : 0)),
        sliver: SliverFixedExtentList(
          itemExtent: geo.extent,
          delegate: SliverChildBuilderDelegate((context, i) => _row(items[i], me), childCount: items.length),
        ),
      );
    }

    Widget page = MesicPage(
      title: 'Library',
      controller: _scroll,
      showBack: false,
      header: header,
      revealAt: 90,
      onRefresh: desktop ? null : _refresh,
      slivers: [
        if (quickLinks != null) SliverToBoxAdapter(child: quickLinks),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: Space.md),
            child: tabs,
          ),
        ),
        SliverToBoxAdapter(child: toolbar),
        content,
      ],
    );

    if (showScrubber) {
      page = Stack(
        children: [
          Positioned.fill(child: page),
          Positioned(
            right: desktop ? Space.md : Space.xs,
            top: MediaQuery.paddingOf(context).top + (desktop ? 120 : 110),
            bottom: context.shellBottomInset + Space.lg,
            child: AlphabetScrubber(
              available: letters.keys.toSet(),
              onLetter: (l) {
                final i = jumpIndex(letters, l);
                if (i != null) _jumpTo(i + pinned, geo);
              },
            ),
          ),
        ],
      );
    }

    if (tab == LibraryTab.songs) {
      final list = items.cast<Track>();
      return SelectionScope(
        selection: _selection,
        length: list.length,
        actions: () => [
          ...standardBulkActions(context, ref, list).where((a) => a.label != 'Like'),
          BulkAction(
            label: 'Remove from Liked Songs',
            icon: Icons.heart_broken_rounded,
            destructive: true,
            onSelected: (idx) {
              final likes = ref.read(likeOverridesProvider.notifier);
              for (final i in idx) {
                likes.toggle(list[i]).ignore();
              }
            },
          ),
        ],
        child: ListenableBuilder(listenable: _selection, builder: (context, _) => page),
      );
    }
    return page;
  }

  Widget _empty(LibraryTab tab, String query) {
    if (query.isNotEmpty || _only != _Only.all) {
      return EmptyState(
        compact: true,
        icon: Icons.search_off_rounded,
        title: 'No matches',
        message: query.isNotEmpty ? 'Nothing here matches "${query.trim()}".' : 'Nothing here with this filter.',
        action: MesicButton.tonal(
          label: 'Clear filters',
          onPressed: () => setState(() {
            _filter.clear();
            _only = _Only.all;
          }),
        ),
      );
    }
    return switch (tab) {
      LibraryTab.playlists => EmptyState(
        icon: Icons.queue_music_rounded,
        title: 'Make your first playlist',
        message: 'Collect songs for any mood, or let a smart playlist fill itself.',
        action: MesicButton.primary(label: 'New playlist', icon: Icons.add_rounded, onPressed: _newPlaylist),
      ),
      LibraryTab.songs => EmptyState(
        icon: Icons.favorite_border_rounded,
        title: 'No liked songs yet',
        message: 'Tap the heart on any song to keep it here.',
        action: MesicButton.tonal(
          label: 'Find music',
          icon: Icons.search_rounded,
          onPressed: () => context.goTo(AppRoutes.search),
        ),
      ),
      _ => const EmptyState(
        icon: Icons.library_music_rounded,
        title: 'Your library is empty',
        message: 'Add music to the server folder and scan it from the admin page.',
      ),
    };
  }

  List<MenuAction> _playlistMenu(Playlist p, Id? me) => [
    MenuAction(label: 'Play', icon: Icons.play_arrow_rounded, onSelected: () => playPlaylist(context, ref, p.id)),
    MenuAction(
      label: 'Shuffle',
      icon: Icons.shuffle_rounded,
      onSelected: () => playPlaylist(context, ref, p.id, shuffle: true),
    ),
    MenuAction(label: 'Open', icon: Icons.open_in_new_rounded, onSelected: () => context.openPlaylist(p.id)),
    MenuAction(
      label: 'Share',
      icon: Icons.ios_share_rounded,
      onSelected: () => shareLink(context, ref, ShareKind.playlist, p.id),
    ),
    if (p.ownerId == me)
      MenuAction(
        label: 'Delete playlist',
        icon: Icons.delete_outline_rounded,
        destructive: true,
        onSelected: () async {
          final ok = await confirmAction(
            context,
            title: 'Delete playlist?',
            message: '"${p.name}" will be deleted. The songs stay in your library.',
            confirmLabel: 'Delete',
            destructive: true,
          );
          if (!ok || !mounted) return;
          try {
            await ref.read(apiProvider).deletePlaylist(p.id);
            ref.invalidate(sidebarPlaylistsProvider);
            if (mounted) showToast(context, 'Deleted ${p.name}', icon: Icons.delete_outline_rounded);
          } catch (_) {
            if (mounted) showToast(context, "Couldn't delete the playlist", error: true);
          }
        },
      ),
  ];

  List<MenuAction> _albumMenu(Album a) {
    final saved = ref.read(savedAlbumIdsProvider).value?.contains(a.id) ?? false;
    return [
      MenuAction(label: 'Play', icon: Icons.play_arrow_rounded, onSelected: () => playAlbum(context, ref, a.id)),
      MenuAction(
        label: 'Shuffle',
        icon: Icons.shuffle_rounded,
        onSelected: () => playAlbum(context, ref, a.id, shuffle: true),
      ),
      MenuAction(
        label: saved ? 'Remove from your library' : 'Save to your library',
        icon: saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        onSelected: () => ref.read(savedAlbumIdsProvider.notifier).toggle(a.id).catchError((Object _) {
          if (mounted) showToast(context, "Couldn't update your library", error: true);
          return saved;
        }),
      ),
      MenuAction(label: 'Go to artist', icon: Icons.person_rounded, onSelected: () => context.openArtist(a.artistId)),
    ];
  }

  List<MenuAction> _artistMenu(Artist a) {
    final followed = ref.read(followedArtistIdsProvider).value?.contains(a.id) ?? false;
    return [
      MenuAction(label: 'Play', icon: Icons.play_arrow_rounded, onSelected: () => playArtist(context, ref, a.id)),
      MenuAction(
        label: followed ? 'Unfollow' : 'Follow',
        icon: followed ? Icons.person_remove_rounded : Icons.person_add_alt_rounded,
        onSelected: () => ref.read(followedArtistIdsProvider.notifier).toggle(a.id).catchError((Object _) {
          if (mounted) showToast(context, "Couldn't update who you follow", error: true);
          return followed;
        }),
      ),
    ];
  }

  Widget _card(Object item, Id? me) => switch (item) {
    _LikedPin() => _LikedCard(onTap: () => context.goTo(AppRoutes.liked)),
    Playlist p => MediaCard(
      artwork: PlaylistArtwork(playlist: p),
      title: p.name,
      subtitle: dotJoin([p.isSmart ? 'Smart playlist' : plural(p.trackCount, 'song'), if (p.ownerId != me) p.owner]),
      onTap: () => context.openPlaylist(p.id),
      onPlay: () => playPlaylist(context, ref, p.id),
      menu: () => _playlistMenu(p, me),
    ),
    Album a => MediaCard(
      artwork: Artwork(coverId: a.coverId, seed: a.title, heroTag: 'album-${a.id}'),
      title: a.title,
      subtitle: dotJoin([a.artist, a.year?.toString()]),
      onTap: () => context.openAlbum(a.id),
      onPlay: () => playAlbum(context, ref, a.id),
      menu: () => _albumMenu(a),
    ),
    Artist a => MediaCard(
      circle: true,
      centered: true,
      artwork: Artwork(coverId: a.coverId, circle: true, seed: a.name, icon: Icons.person_rounded),
      title: a.name,
      subtitle: plural(a.albumCount, 'album'),
      onTap: () => context.openArtist(a.id),
      onPlay: () => playArtist(context, ref, a.id),
      menu: () => _artistMenu(a),
    ),
    _ => const SizedBox.shrink(),
  };

  Widget _row(Object item, Id? me) => switch (item) {
    _LikedPin() => _LikedRow(onTap: () => context.goTo(AppRoutes.liked)),
    Playlist p => _LibraryRow(
      leading: PlaylistArtwork(playlist: p, size: 56, radius: Radii.artSmall),
      title: p.name,
      subtitle: dotJoin([
        p.isSmart ? 'Smart playlist' : 'Playlist',
        // The list endpoint doesn't evaluate smart rules, so its count is meaningless.
        if (!p.isSmart) plural(p.trackCount, 'song'),
        if (p.ownerId != me) p.owner,
      ]),
      onTap: () => context.openPlaylist(p.id),
      onPlay: () => playPlaylist(context, ref, p.id),
      menu: () => _playlistMenu(p, me),
    ),
    Album a => _LibraryRow(
      leading: Artwork(coverId: a.coverId, size: 56, radius: Radii.artSmall, seed: a.title),
      title: a.title,
      subtitle: dotJoin([a.artist, a.year?.toString(), plural(a.trackCount, 'song')]),
      onTap: () => context.openAlbum(a.id),
      onPlay: () => playAlbum(context, ref, a.id),
      menu: () => _albumMenu(a),
    ),
    Artist a => _LibraryRow(
      leading: Artwork(coverId: a.coverId, size: 56, circle: true, seed: a.name, icon: Icons.person_rounded),
      title: a.name,
      subtitle: dotJoin(['Artist', plural(a.albumCount, 'album')]),
      onTap: () => context.openArtist(a.id),
      onPlay: () => playArtist(context, ref, a.id),
      menu: () => _artistMenu(a),
    ),
    _ => const SizedBox.shrink(),
  };
}

/// The "Liked Songs" entry pinned first in Playlists.
class _LikedPin {
  const _LikedPin();
}

/// Item placement for the A-Z jump (fixed extents, so offsets are exact).
class _Geometry {
  const _Geometry({
    required this.cols,
    required this.extent,
    required this.mainSpacing,
    required this.crossSpacing,
    required this.grid,
  });

  factory _Geometry.of({
    required bool grid,
    required double width,
    required bool desktop,
    required int pinned,
    required bool circle,
  }) {
    if (!grid) return const _Geometry(cols: 1, extent: 72, mainSpacing: 0, crossSpacing: 0, grid: false);
    final spacing = desktop ? Space.xl : Space.lg;
    final maxExtent = desktop ? 200.0 : 180.0;
    final cols = ((width + spacing) / (maxExtent + spacing)).ceil().clamp(2, 12);
    final itemW = (width - (cols - 1) * spacing) / cols;
    return _Geometry(
      cols: cols,
      extent: itemW + 62,
      mainSpacing: desktop ? Space.xxl : Space.xl,
      crossSpacing: spacing,
      grid: true,
    );
  }

  final int cols;
  final double extent;
  final double mainSpacing;
  final double crossSpacing;
  final bool grid;

  double offsetOf(int i) => grid ? (i ~/ cols) * (extent + mainSpacing) : i * extent;
}

class _TabPill extends StatelessWidget {
  const _TabPill({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    child: Pill(label: label, selected: selected, onTap: onTap),
  );
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Pressable(
      onTap: onTap,
      borderRadius: Radii.circular(Radii.pill),
      child: AnimatedContainer(
        duration: Motion.fast,
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: Space.md),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? c.accent.withValues(alpha: 0.16) : Colors.transparent,
          border: Border.all(color: selected ? c.accent.withValues(alpha: 0.7) : c.outline),
          borderRadius: Radii.circular(Radii.pill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selected) ...[Icon(Icons.check_rounded, size: 14, color: c.accentStrong), const SizedBox(width: 4)],
            Text(label, style: context.text.label.copyWith(color: selected ? c.accentStrong : c.textSecondary)),
          ],
        ),
      ),
    );
  }
}

class _LibraryRow extends StatelessWidget {
  const _LibraryRow({
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.onPlay,
    this.menu,
  });
  final Widget leading;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final VoidCallback? onPlay;
  final List<MenuAction> Function()? menu;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    return Pressable(
      onTap: onTap,
      scale: 0.985,
      hoverColor: c.textPrimary.withValues(alpha: 0.06),
      borderRadius: Radii.circular(Radii.sm),
      onLongPress: menu == null ? null : () => showContextMenu(context, actions: menu!()),
      onSecondaryTapUp: menu == null
          ? null
          : (d) => showContextMenu(context, actions: menu!(), position: d.globalPosition),
      semanticLabel: title,
      builder: (context, hovered, _) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.sm),
        child: Row(
          children: [
            leading,
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
                  const SizedBox(height: 2),
                  Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                ],
              ),
            ),
            if (onPlay != null && desktop)
              AnimatedOpacity(
                opacity: hovered ? 1 : 0,
                duration: Motion.fast,
                child: PlayButton(playing: false, size: 36, onPressed: onPlay),
              ),
            if (menu != null)
              MoreButton(actions: menu!, size: 36)
            else
              Icon(Icons.chevron_right_rounded, color: c.textTertiary),
          ],
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}

class _LikedRow extends ConsumerWidget {
  const _LikedRow({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liked = ref.watch(likedTracksProvider).value;
    final overrides = ref.watch(likeOverridesProvider);
    final list = liked == null ? null : visibleLiked(liked, overrides);
    return _LibraryRow(
      leading: const GradientArt(size: 56, icon: Icons.favorite_rounded),
      title: 'Liked Songs',
      subtitle: dotJoin(['Playlist', if (list != null) plural(list.length, 'song')]),
      onTap: onTap,
      onPlay: list == null || list.isEmpty
          ? null
          : () => ref.read(playerProvider.notifier).playTracks(list, from: PlayContext.liked),
    );
  }
}

class _LikedCard extends ConsumerWidget {
  const _LikedCard({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liked = ref.watch(likedTracksProvider).value;
    final overrides = ref.watch(likeOverridesProvider);
    final n = liked == null ? null : visibleLiked(liked, overrides).length;
    return MediaCard(
      artwork: LayoutBuilder(
        builder: (context, box) => GradientArt(size: box.maxWidth, icon: Icons.favorite_rounded, radius: Radii.artCard),
      ),
      title: 'Liked Songs',
      subtitle: n == null ? 'Playlist' : plural(n, 'song'),
      onTap: onTap,
      onPlay: liked == null || liked.isEmpty
          ? null
          : () => ref.read(playerProvider.notifier).playTracks(visibleLiked(liked, overrides), from: PlayContext.liked),
    );
  }
}
