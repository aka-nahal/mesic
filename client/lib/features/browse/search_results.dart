// Search results: top result, songs, artists, albums, playlists and lyric hits, grouped
// ("All") or one kind at a time. Every result can be reached with the arrow keys.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'browse_cards.dart';
import 'search_state.dart';

/// Runs a result: songs play (within their list), everything else opens.
void activateEntry(BuildContext context, WidgetRef ref, SearchEntry e) => switch (e) {
  ItemEntry(:final item, :final siblings) => activateItem(context, ref, item, siblings: siblings),
  LyricEntry(:final hit, :final siblings) => activateItem(context, ref, TrackItem(hit.track), siblings: siblings),
};

/// Keyboard highlight shared by the field and the results.
class SearchNav extends InheritedWidget {
  const SearchNav({super.key, required this.highlight, required this.index, required super.child});

  /// Index of the highlighted entry (-1: none).
  final ValueNotifier<int> highlight;

  /// Entry key → index in on-screen order.
  final Map<String, int> index;

  static SearchNav? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<SearchNav>();

  @override
  bool updateShouldNotify(SearchNav old) => old.highlight != highlight || old.index != index;
}

/// Draws the keyboard highlight around [child] and scrolls it into view when it gets it.
class Navigable extends StatefulWidget {
  const Navigable({super.key, required this.entryKey, required this.child, this.radius = Radii.md});
  final String entryKey;
  final Widget child;
  final double radius;

  @override
  State<Navigable> createState() => _NavigableState();
}

class _NavigableState extends State<Navigable> {
  ValueNotifier<int>? _hl;
  bool _on = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nav = SearchNav.of(context);
    if (!identical(nav?.highlight, _hl)) {
      _hl?.removeListener(_changed);
      _hl = nav?.highlight;
      _hl?.addListener(_changed);
    }
    _changed();
  }

  void _changed() {
    final nav = SearchNav.of(context);
    final i = nav?.index[widget.entryKey];
    final on = i != null && nav!.highlight.value == i;
    if (on == _on) return;
    if (!mounted) return;
    setState(() => _on = on);
    if (on) WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  /// Scrolls the highlighted result to the middle, but only when it is (partly) hidden:
  /// under the pinned search bar, behind the player chrome, or off a shelf's edge.
  void _reveal() {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;
    final r = box.localToGlobal(Offset.zero) & box.size;
    final screen = MediaQuery.sizeOf(context);
    final bottomChrome = context.shellBottomInset < 100 ? 100.0 : context.shellBottomInset;
    var hidden = r.top < 220 || r.bottom > screen.height - bottomChrome;
    final shelf = Scrollable.maybeOf(context);
    final shelfBox = shelf?.context.findRenderObject() as RenderBox?;
    if (!hidden && shelf != null && shelf.position.axis == Axis.horizontal && shelfBox != null) {
      final s = shelfBox.localToGlobal(Offset.zero) & shelfBox.size;
      hidden = r.left < s.left || r.right > s.right;
    }
    if (!hidden) return;
    Scrollable.ensureVisible(
      context,
      alignment: 0.5,
      duration: Motion.medium,
      curve: Motion.emphasized,
      alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
    );
  }

  @override
  void dispose() {
    _hl?.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AnimatedContainer(
      duration: Motion.fast,
      decoration: BoxDecoration(
        color: _on ? c.accent.withValues(alpha: 0.1) : c.accent.withValues(alpha: 0),
        borderRadius: Radii.circular(widget.radius),
        border: Border.all(color: _on ? c.accent : c.accent.withValues(alpha: 0), width: 1.5),
      ),
      child: widget.child,
    );
  }
}

// ---------- all / filtered ----------

/// Results for the current filter, as slivers.
List<Widget> searchResultSlivers(BuildContext context, SearchState s) {
  final r = s.results!;
  final g = Space.gutter(context);
  final desktop = Breakpoints.isDesktop(context);
  final q = s.resultsFor;
  Widget empty(String what) => SliverToBoxAdapter(
    child: EmptyState(compact: true, icon: Icons.search_off_rounded, title: 'No $what for “$q”'),
  );
  switch (s.filter) {
    case SearchFilter.all:
      return [SliverToBoxAdapter(child: _AllResults(state: s))];
    case SearchFilter.songs:
      if (r.tracks.isEmpty) return [empty('songs')];
      return [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
          sliver: SliverList.builder(
            itemCount: r.tracks.length,
            itemBuilder: (context, i) => _SongRow(track: r.tracks[i], list: r.tracks, showAlbum: desktop),
          ),
        ),
      ];
    case SearchFilter.lyrics:
      if (s.lyrics.isEmpty) return [empty('lyrics')];
      return [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
          sliver: SliverList.builder(
            itemCount: s.lyrics.length,
            itemBuilder: (context, i) => LyricHitTile(hit: s.lyrics[i], all: s.lyrics),
          ),
        ),
      ];
    case SearchFilter.artists:
      if (r.artists.isEmpty) return [empty('artists')];
      return [
        _grid([for (final a in r.artists) ArtistItem(a)]),
      ];
    case SearchFilter.albums:
      if (r.albums.isEmpty) return [empty('albums')];
      return [
        _grid([for (final a in r.albums) AlbumItem(a)]),
      ];
    case SearchFilter.playlists:
      if (r.playlists.isEmpty) return [empty('playlists')];
      return [
        _grid([for (final p in r.playlists) PlaylistItem(p)]),
      ];
  }
}

Widget _grid(List<LibraryItem> items) => ItemGrid(items: items, keyOf: (i) => _keyOf(i));

String _keyOf(LibraryItem i) => switch (i) {
  AlbumItem(:final album) => 'album:${album.id}',
  ArtistItem(:final artist) => 'artist:${artist.id}',
  PlaylistItem(:final playlist) => 'playlist:${playlist.id}',
  MixItem(:final mix) => 'mix:${mix.id}',
  TrackItem(:final track) => 'track:${track.id}',
};

/// Responsive grid of [BrowseCard]s (a sliver).
class ItemGrid extends StatelessWidget {
  const ItemGrid({super.key, required this.items, this.keyOf});
  final List<LibraryItem> items;

  /// Navigation key per item (wraps cards in [Navigable]).
  final String Function(LibraryItem item)? keyOf;

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(g, Space.sm, g, 0),
      sliver: SliverLayoutBuilder(
        builder: (context, box) {
          final max = desktop ? 196.0 : 172.0;
          final cols = (box.crossAxisExtent / max).ceil().clamp(2, 8);
          const gap = Space.lg;
          final w = (box.crossAxisExtent - gap * (cols - 1)) / cols;
          return SliverGrid.builder(
            itemCount: items.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              crossAxisSpacing: gap,
              mainAxisSpacing: Space.xl,
              mainAxisExtent: w + 62,
            ),
            itemBuilder: (context, i) {
              final card = BrowseCard(item: items[i]);
              final k = keyOf?.call(items[i]);
              return k == null ? card : Navigable(entryKey: k, child: card);
            },
          );
        },
      ),
    );
  }
}

class _AllResults extends ConsumerWidget {
  const _AllResults({required this.state});
  final SearchState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = state.results!;
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final notifier = ref.read(searchProvider.notifier);
    final songs = r.tracks.take(allSongsShown(desktop: desktop)).toList();
    final top = r.top;

    Widget header(String title, {SearchFilter? more, int? total, int? shown}) => SectionHeader(
      title: title,
      padding: const EdgeInsets.fromLTRB(Space.sm, Space.xl, Space.sm, Space.sm),
      actionLabel: more != null && (total ?? 0) > (shown ?? 0) ? 'See all' : null,
      onAction: more == null ? null : () => notifier.setFilter(more),
    );

    final topBlock = top == null
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header('Top result'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                child: Navigable(
                  entryKey: 'top',
                  radius: Radii.lg,
                  child: TopResultCard(item: top),
                ),
              ),
            ],
          );
    final songsBlock = songs.isEmpty
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header('Songs', more: SearchFilter.songs, total: r.tracks.length, shown: songs.length),
              for (final t in songs) _SongRow(track: t, list: r.tracks, showAlbum: desktop),
            ],
          );

    final children = <Widget>[];
    if (desktop) {
      children.add(
        Padding(
          padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (topBlock != null) Expanded(flex: 5, child: topBlock),
              if (topBlock != null && songsBlock != null) const SizedBox(width: Space.xxl),
              if (songsBlock != null) Expanded(flex: 7, child: songsBlock),
            ],
          ),
        ),
      );
    } else {
      if (topBlock != null) {
        children.add(
          Padding(
            padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
            child: topBlock,
          ),
        );
      }
      if (songsBlock != null) {
        children.add(
          Padding(
            padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
            child: songsBlock,
          ),
        );
      }
    }
    Widget shelf(String title, List<LibraryItem> items, SearchFilter filter) => Shelf(
      title: title,
      actionLabel: items.length > 4 ? 'See all' : null,
      onAction: () => notifier.setFilter(filter),
      itemWidth: items.first is ArtistItem ? (desktop ? 160 : 132) : (desktop ? 176 : 148),
      height: (items.first is ArtistItem ? (desktop ? 160 : 132) : (desktop ? 176 : 148)) + 70,
      itemCount: items.length,
      itemBuilder: (context, i) => Padding(
        padding: const EdgeInsets.all(Space.xs),
        child: Navigable(
          entryKey: _keyOf(items[i]),
          child: BrowseCard(item: items[i]),
        ),
      ),
    );
    if (r.artists.isNotEmpty) {
      children.add(shelf('Artists', [for (final a in r.artists) ArtistItem(a)], SearchFilter.artists));
    }
    if (r.albums.isNotEmpty) {
      children.add(shelf('Albums', [for (final a in r.albums) AlbumItem(a)], SearchFilter.albums));
    }
    if (r.playlists.isNotEmpty) {
      children.add(shelf('Playlists', [for (final p in r.playlists) PlaylistItem(p)], SearchFilter.playlists));
    }
    if (state.lyrics.isNotEmpty) {
      children.add(
        Padding(
          padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SectionHeader(
                title: 'In lyrics',
                padding: const EdgeInsets.fromLTRB(Space.sm, Space.x3, Space.sm, Space.sm),
                actionLabel: state.lyrics.length > allLyricsShown ? 'See all' : null,
                onAction: () => notifier.setFilter(SearchFilter.lyrics),
              ),
              for (final h in state.lyrics.take(allLyricsShown)) LyricHitTile(hit: h, all: state.lyrics),
            ],
          ),
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: children);
  }
}

class _SongRow extends ConsumerWidget {
  const _SongRow({required this.track, required this.list, this.showAlbum = false});
  final Track track;
  final List<Track> list;
  final bool showAlbum;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Navigable(
    entryKey: 'track:${track.id}',
    radius: Radii.sm,
    child: TrackTile(
      track: track,
      showAlbum: showAlbum,
      extraActions: radioExtra(context, ref, track),
      onTap: () => ref.read(playerProvider.notifier).playTracks(list, start: list.indexOf(track)),
    ),
  );
}

/// The big "Top result" card, lit by its artwork's palette.
class TopResultCard extends ConsumerWidget {
  const TopResultCard({super.key, required this.item});
  final LibraryItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final cover = switch (item) {
      AlbumItem(:final album) => album.coverId,
      ArtistItem(:final artist) => artist.coverId,
      PlaylistItem(:final playlist) => playlist.coverId,
      MixItem(:final mix) => mix.coverIds.firstOrNull,
      TrackItem(:final track) => track.coverId,
    };
    final kind = switch (item) {
      AlbumItem() => 'ALBUM',
      ArtistItem() => 'ARTIST',
      PlaylistItem() => 'PLAYLIST',
      MixItem() => 'MIX',
      TrackItem() => 'SONG',
    };
    final sub = switch (item) {
      AlbumItem(:final album) => dotJoin([album.artist, album.year?.toString()]),
      TrackItem(:final track) => dotJoin([track.artist, track.album]),
      PlaylistItem(:final playlist) => dotJoin([playlist.owner, plural(playlist.trackCount, 'song')]),
      ArtistItem(:final artist) => artist.albumCount > 0 ? plural(artist.albumCount, 'album') : null,
      MixItem(:final mix) => plural(mix.tracks.length, 'song'),
    };
    final art = desktop ? 112.0 : 84.0;
    List<MenuAction> menu() => itemMenu(context, ref, item);
    return Pressable(
      onTap: () => activateItem(context, ref, item),
      onLongPress: () => showContextMenu(context, actions: menu()),
      onSecondaryTapUp: (d) => showContextMenu(context, actions: menu(), position: d.globalPosition),
      scale: 0.985,
      borderRadius: Radii.circular(Radii.lg),
      semanticLabel: itemTitle(item),
      builder: (context, hovered, child) => ClipRRect(
        borderRadius: Radii.circular(Radii.lg),
        child: ArtworkBackdrop(coverId: cover, intensity: hovered ? 0.7 : 0.5, animate: false, child: child),
      ),
      child: Padding(
        padding: EdgeInsets.all(desktop ? Space.xxl : Space.lg),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ItemArtwork(item: item, size: art, radius: Radii.artCard),
                  SizedBox(height: desktop ? Space.xl : Space.md),
                  Text(
                    itemTitle(item),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: (desktop ? t.headline : t.titleLarge).copyWith(
                      color: c.textPrimary,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -0.6,
                    ),
                  ),
                  const SizedBox(height: Space.sm),
                  Row(
                    children: [
                      Tag(kind, color: c.textPrimary, filled: true),
                      if (sub != null && sub.isNotEmpty) ...[
                        const SizedBox(width: Space.sm),
                        Flexible(
                          child: Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodySmall.copyWith(color: c.textPrimary.withValues(alpha: 0.8)),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: Space.md),
            PlayButton(playing: false, size: desktop ? 52 : 46, onPressed: () => playItem(context, ref, item)),
          ],
        ),
      ),
    );
  }
}

/// A song found by its lyrics, with the matching words highlighted.
class LyricHitTile extends ConsumerWidget {
  const LyricHitTile({super.key, required this.hit, required this.all});
  final LyricsHit hit;
  final List<LyricsHit> all;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final track = hit.track;
    final parts = parseSnippet(hit.snippet.replaceAll('\n', ' / '));
    List<MenuAction> menu() => browseTrackMenu(context, ref, track);
    return Navigable(
      entryKey: 'lyric:${track.id}',
      radius: Radii.sm,
      child: Pressable(
        onTap: () {
          final list = [for (final h in all) h.track];
          ref.read(playerProvider.notifier).playTracks(list, start: list.indexOf(track));
        },
        onLongPress: () => showContextMenu(context, actions: menu()),
        onSecondaryTapUp: (d) => showContextMenu(context, actions: menu(), position: d.globalPosition),
        hoverColor: c.textPrimary.withValues(alpha: 0.06),
        borderRadius: Radii.circular(Radii.sm),
        scale: 0.985,
        semanticLabel: '${track.title}, lyrics: ${hit.snippet}',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 7),
          child: Row(
            children: [
              Artwork(coverId: track.coverId, size: 48, radius: Radii.artSmall, seed: track.album),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      dotJoin([track.title, track.artist]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodyStrong,
                    ),
                    const SizedBox(height: 2),
                    Text.rich(
                      TextSpan(
                        children: [
                          for (final p in parts)
                            TextSpan(
                              text: p.text,
                              style: p.match ? TextStyle(color: c.accentStrong, fontWeight: FontWeight.w800) : null,
                            ),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodySmall.copyWith(color: c.textSecondary, fontStyle: FontStyle.italic),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Space.sm),
              Icon(Icons.lyrics_rounded, size: 18, color: c.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

/// Placeholder while the first results load.
class SearchSkeleton extends StatelessWidget {
  const SearchSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final topCard = SkeletonBox(height: desktop ? 252 : 190, radius: Radii.lg);
    return Shimmer(
      child: Padding(
        padding: const EdgeInsets.only(top: Space.xl),
        child: desktop
            ? Padding(
                padding: EdgeInsets.symmetric(horizontal: g),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: topCard),
                    const SizedBox(width: Space.xxl),
                    const Expanded(flex: 7, child: Column(children: [SkeletonTrackListRows(count: 4)])),
                  ],
                ),
              )
            : Column(
                children: [
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: g),
                    child: topCard,
                  ),
                  const SizedBox(height: Space.lg),
                  const SkeletonTrackList(count: 5),
                ],
              ),
      ),
    );
  }
}

/// Track-row skeletons without the page gutter (for columns).
class SkeletonTrackListRows extends StatelessWidget {
  const SkeletonTrackListRows({super.key, this.count = 4});
  final int count;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (var i = 0; i < count; i++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              const SkeletonBox(width: 48, height: 48, radius: Radii.artSmall),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SkeletonBox(width: 140.0 + (i * 37 % 90), height: 14),
                    const SizedBox(height: 7),
                    SkeletonBox(width: 80.0 + (i * 23 % 60), height: 11),
                  ],
                ),
              ),
            ],
          ),
        ),
    ],
  );
}
