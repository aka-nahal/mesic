// Album page: palette-lit hero, play/shuffle/save, track list (by disc), more by the artist.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import '../social/group/lobby.dart' show showStartGroupSheet;
import 'widgets/collection_common.dart' show shareLink;
import 'widgets/track_row.dart';
import 'widgets/track_selection.dart';

final albumDetailProvider = FutureProvider.autoDispose.family<AlbumDetail, Id>(
  (ref, id) => ref.watch(apiProvider).album(id),
);

final artistDetailProvider = FutureProvider.autoDispose.family<ArtistDetail, Id>(
  (ref, id) => ref.watch(apiProvider).artist(id),
);

/// Ids of the albums saved to the library (for the save toggle), updated optimistically.
final savedAlbumIdsProvider = AsyncNotifierProvider<SavedAlbumIds, Set<Id>>(SavedAlbumIds.new);

class SavedAlbumIds extends AsyncNotifier<Set<Id>> {
  @override
  Future<Set<Id>> build() async => {for (final a in await ref.watch(apiProvider).savedAlbums()) a.id};

  Future<bool> toggle(Id id) async {
    final now = {...?state.value};
    final save = !now.contains(id);
    save ? now.add(id) : now.remove(id);
    state = AsyncData(now);
    try {
      await ref.read(apiProvider).setAlbumSaved(id, save);
    } catch (_) {
      ref.invalidateSelf();
      rethrow;
    }
    return save;
  }
}

class AlbumScreen extends ConsumerWidget {
  const AlbumScreen({super.key, required this.id});
  final Id id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(albumDetailProvider(id));
    return switch (detail) {
      AsyncValue(:final value?) => _AlbumView(detail: value),
      AsyncValue(:final error?) => MesicPage(
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: ErrorState(error: error, onRetry: () => ref.invalidate(albumDetailProvider(id))),
          ),
        ],
      ),
      _ => const MesicPage(slivers: [SliverToBoxAdapter(child: _AlbumSkeleton())]),
    };
  }
}

class _AlbumView extends ConsumerStatefulWidget {
  const _AlbumView({required this.detail});
  final AlbumDetail detail;

  @override
  ConsumerState<_AlbumView> createState() => _AlbumViewState();
}

class _AlbumViewState extends ConsumerState<_AlbumView> {
  final _selection = TrackSelection();

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final detail = widget.detail;
    final album = detail.album;
    final tracks = detail.tracks;
    final c = context.colors;
    final desktop = Breakpoints.isDesktop(context);
    final g = Space.gutter(context);
    final palette = ref.watch(artworkPaletteProvider(album.coverId)).value;
    final b = c.brightness;
    final barColor = palette == null ? null : Color.lerp(context.pageColor, palette.backdrop(b), 0.9);
    final discs = tracks.map((t) => t.discNo ?? 1).toSet();
    final multiDisc = discs.length > 1;
    final width = MediaQuery.sizeOf(context).width;

    void play(int i) =>
        ref.read(playerProvider.notifier).playTracks(tracks, start: i, from: PlayContext.album(album.id));

    final rows = <Widget>[];
    int? lastDisc;
    for (var i = 0; i < tracks.length; i++) {
      final t = tracks[i];
      final disc = t.discNo ?? 1;
      if (multiDisc && disc != lastDisc) {
        rows.add(
          Padding(
            padding: EdgeInsets.fromLTRB(Space.sm, i == 0 ? 0 : Space.xl, 0, Space.sm),
            child: Row(
              children: [
                Icon(Icons.album_rounded, size: 18, color: c.textSecondary),
                const SizedBox(width: Space.sm),
                Text('Disc $disc', style: context.text.label.copyWith(color: c.textSecondary)),
              ],
            ),
          ),
        );
      }
      lastDisc = disc;
      rows.add(
        CollectionTrackRow(
          track: t,
          index: i,
          selection: _selection,
          number: t.trackNo ?? i + 1,
          showArtwork: false,
          showArtist: t.artist != album.artist,
          onPlay: () => play(i),
        ),
      );
    }

    final page = MesicPage(
      title: album.title,
      barColor: barColor,
      revealAt: desktop ? 300 : (width * 0.62).clamp(0, 300) + 220,
      header: _Hero(album: album),
      slivers: [
        SliverToBoxAdapter(
          child: _Actions(album: album, tracks: tracks, palette: palette),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
          sliver: SliverList.list(children: rows),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(g, Space.xxl, g, 0),
            child: Text(
              dotJoin([
                album.year?.toString(),
                plural(album.trackCount, 'song'),
                formatLongDuration(album.duration),
                album.genre,
              ]),
              style: context.text.caption,
            ),
          ),
        ),
        SliverToBoxAdapter(child: _MoreBy(album: album)),
      ],
    );
    return SelectionScope(
      selection: _selection,
      length: tracks.length,
      actions: () => standardBulkActions(context, ref, tracks),
      child: ListenableBuilder(listenable: _selection, builder: (context, _) => page),
    );
  }
}

class _Hero extends ConsumerWidget {
  const _Hero({required this.album});
  final Album album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final top = MediaQuery.paddingOf(context).top + (desktop ? 64 : 56);
    final g = Space.gutter(context);
    final width = MediaQuery.sizeOf(context).width;
    final meta = dotJoin([
      album.year?.toString(),
      plural(album.trackCount, 'song'),
      formatLongDuration(album.duration),
    ]);
    final artistLink = Pressable(
      onTap: () => context.openArtist(album.artistId),
      child: Text(album.artist, style: t.bodyStrong.copyWith(color: c.textPrimary)),
    );

    final Widget content;
    if (desktop) {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Artwork(
            coverId: album.coverId,
            size: 232,
            radius: Radii.artHero,
            shadow: true,
            seed: album.title,
            heroTag: 'album-${album.id}',
          ),
          const SizedBox(width: Space.x3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('ALBUM', style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.8))),
                const SizedBox(height: Space.sm),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    album.title,
                    maxLines: 1,
                    style: t.display.copyWith(color: c.textPrimary, fontSize: album.title.length > 22 ? 48 : 64),
                  ),
                ),
                const SizedBox(height: Space.md),
                Row(
                  children: [
                    Artwork(coverId: album.coverId, size: 24, circle: true, seed: album.artist),
                    const SizedBox(width: Space.sm),
                    artistLink,
                    Text('  ·  $meta', style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.75))),
                  ],
                ),
              ],
            ),
          ),
        ],
      );
    } else {
      final art = (width * 0.62).clamp(160.0, 300.0);
      content = Column(
        children: [
          Artwork(
            coverId: album.coverId,
            size: art,
            radius: Radii.artCard,
            shadow: true,
            seed: album.title,
            heroTag: 'album-${album.id}',
          ),
          const SizedBox(height: Space.xxl),
          Text(
            album.title,
            textAlign: TextAlign.center,
            style: t.headline.copyWith(color: c.textPrimary),
          ),
          const SizedBox(height: Space.sm),
          artistLink,
          const SizedBox(height: Space.xs),
          Text(
            dotJoin(['Album', album.year?.toString(), album.genre]),
            style: t.bodySmall.copyWith(color: c.textPrimary.withValues(alpha: 0.7)),
          ),
        ],
      );
    }
    return ArtworkBackdrop(
      coverId: album.coverId,
      fadeToBackground: true,
      child: Padding(padding: EdgeInsets.fromLTRB(g, top + Space.md, g, desktop ? Space.x3 : Space.xl), child: content),
    );
  }
}

class _Actions extends ConsumerWidget {
  const _Actions({required this.album, required this.tracks, required this.palette});
  final Album album;
  final List<Track> tracks;
  final ArtworkPalette? palette;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final g = Space.gutter(context);
    final player = ref.read(playerProvider.notifier);
    final from = PlayContext.album(album.id);
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    final isThis = ref.watch(playingFromProvider(from));
    final saved = ref.watch(savedAlbumIdsProvider).value?.contains(album.id) ?? false;
    List<MenuAction> menu() => [
      MenuAction(label: 'Play next', icon: Icons.playlist_play_rounded, onSelected: () => player.playNext(tracks)),
      MenuAction(label: 'Add to queue', icon: Icons.queue_music_rounded, onSelected: () => player.enqueue(tracks)),
      MenuAction(
        label: 'Add to playlist',
        icon: Icons.playlist_add_rounded,
        enabled: tracks.isNotEmpty,
        onSelected: () => showAddToPlaylist(context, tracks),
      ),
      MenuAction(
        label: 'Go to artist',
        icon: Icons.person_rounded,
        onSelected: () => context.openArtist(album.artistId),
      ),
      MenuAction(
        label: 'Start a group session',
        icon: Icons.groups_rounded,
        enabled: tracks.isNotEmpty,
        onSelected: () => showStartGroupSheet(context, tracks: tracks, from: album.title),
      ),
      MenuAction(
        label: 'Share',
        icon: Icons.ios_share_rounded,
        onSelected: () => shareLink(context, ref, ShareKind.album, album.id),
      ),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.sm, g, Space.lg),
      child: Row(
        children: [
          CircleIconButton(
            icon: saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            iconColor: saved ? c.accentStrong : c.textSecondary,
            tooltip: saved ? 'Remove from library' : 'Save to library',
            size: 44,
            onPressed: () async {
              try {
                final now = await ref.read(savedAlbumIdsProvider.notifier).toggle(album.id);
                if (context.mounted) {
                  showToast(
                    context,
                    now ? 'Saved to your library' : 'Removed from your library',
                    icon: Icons.favorite_rounded,
                  );
                }
              } catch (_) {
                if (context.mounted) showToast(context, "Couldn't update your library", error: true);
              }
            },
          ),
          if (tracks.isNotEmpty)
            DownloadButton(
              DownloadKind.album,
              album.id,
              tracks: tracks,
              title: album.title,
              subtitle: album.artist,
              coverId: album.coverId,
              size: 44,
              color: c.textSecondary,
            ),
          Builder(
            builder: (ctx) => CircleIconButton(
              icon: Icons.more_horiz_rounded,
              iconColor: c.textSecondary,
              tooltip: 'More',
              size: 44,
              onPressed: () {
                final box = ctx.findRenderObject() as RenderBox?;
                final pos = Breakpoints.isDesktop(context) && box != null
                    ? box.localToGlobal(box.size.bottomLeft(Offset.zero))
                    : null;
                showContextMenu(context, actions: menu(), position: pos);
              },
            ),
          ),
          const Spacer(),
          CircleIconButton(
            icon: Icons.shuffle_rounded,
            tooltip: 'Shuffle',
            size: 44,
            iconColor: c.textSecondary,
            onPressed: tracks.isEmpty ? null : () => player.playTracks(tracks, shuffle: true, from: from),
          ),
          const SizedBox(width: Space.sm),
          PlayButton(
            playing: isThis && playing,
            size: 56,
            onPressed: tracks.isEmpty ? null : () => isThis ? player.toggle() : player.playTracks(tracks, from: from),
          ),
        ],
      ),
    );
  }
}

class _MoreBy extends ConsumerWidget {
  const _MoreBy({required this.album});
  final Album album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final artist = ref.watch(artistDetailProvider(album.artistId)).value;
    final others = artist?.albums.where((a) => a.id != album.id).toList() ?? const [];
    if (others.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: Space.lg),
      child: Shelf(
        title: 'More by ${album.artist}',
        actionLabel: 'See discography',
        onAction: () => context.openArtist(album.artistId),
        itemCount: others.length,
        itemBuilder: (context, i) => AlbumCard(album: others[i], subtitle: others[i].year?.toString() ?? 'Album'),
      ),
    );
  }
}

class _AlbumSkeleton extends StatelessWidget {
  const _AlbumSkeleton();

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
                child: const Row(
                  children: [
                    SkeletonBox(width: 232, height: 232, radius: Radii.artHero),
                    SizedBox(width: Space.x3),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SkeletonBox(width: 60, height: 12),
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
              const SkeletonBox(width: 240, height: 240, radius: Radii.artCard),
              const SizedBox(height: Space.xxl),
              const SkeletonBox(width: 200, height: 26),
              const SizedBox(height: Space.sm),
              const SkeletonBox(width: 120, height: 14),
            ],
            const SizedBox(height: Space.x3),
            const SkeletonTrackList(artwork: false, count: 6),
          ],
        ),
      ),
    );
  }
}
