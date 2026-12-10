// Artist page: palette-lit hero with the artist's picture, play / shuffle / follow / radio,
// popular songs (from your listening), discography grouped into albums and singles & EPs,
// and albums the artist appears on.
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
import 'album_screen.dart' show artistDetailProvider;
import 'artist/artist_state.dart';
import 'playlist_screen.dart' show CollectionSkeleton;
import 'widgets/collection_common.dart';
import 'widgets/track_row.dart';
import 'widgets/track_selection.dart';

class ArtistScreen extends ConsumerWidget {
  const ArtistScreen({super.key, required this.id});

  final int id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(artistDetailProvider(id));
    return switch (detail) {
      AsyncValue(:final value?) => _ArtistView(detail: value),
      AsyncValue(:final error?) => MesicPage(
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: ErrorState(error: error, onRetry: () => ref.invalidate(artistDetailProvider(id))),
          ),
        ],
      ),
      _ => const MesicPage(slivers: [SliverToBoxAdapter(child: CollectionSkeleton(circle: true))]),
    };
  }
}

enum _Disco { all, albums, singles }

class _ArtistView extends ConsumerStatefulWidget {
  const _ArtistView({required this.detail});
  final ArtistDetail detail;

  @override
  ConsumerState<_ArtistView> createState() => _ArtistViewState();
}

class _ArtistViewState extends ConsumerState<_ArtistView> {
  final _selection = TrackSelection();
  bool _morePopular = false;
  _Disco _disco = _Disco.all;

  Artist get _artist => widget.detail.artist;

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  Future<void> _radio() async {
    try {
      final tracks = await ref.read(apiProvider).radio(seedArtist: _artist.id, limit: 50);
      if (!mounted) return;
      if (tracks.isEmpty) {
        showToast(context, 'No radio for this artist yet');
        return;
      }
      await ref.read(playerProvider.notifier).playTracks(tracks);
      if (mounted) showToast(context, '${_artist.name} radio', icon: Icons.radio_rounded);
    } catch (_) {
      if (mounted) showToast(context, "Couldn't start the radio", error: true);
    }
  }

  Future<void> _follow() async {
    try {
      final now = await ref.read(followedArtistIdsProvider.notifier).toggle(_artist.id);
      if (mounted) {
        showToast(
          context,
          now ? 'Following ${_artist.name}' : 'Unfollowed ${_artist.name}',
          icon: Icons.person_rounded,
        );
      }
    } catch (_) {
      if (mounted) showToast(context, "Couldn't update who you follow", error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final artist = _artist;
    final albums = widget.detail.albums;
    final coverId = artist.coverId ?? albums.firstOrNull?.coverId;
    final palette = ref.watch(artworkPaletteProvider(coverId)).value;
    final barColor = palette == null ? null : Color.lerp(context.pageColor, palette.backdrop(c.brightness), 0.9);
    final tracksAsync = ref.watch(artistTracksProvider(artist.id));
    final tracks = tracksAsync.value ?? const <Track>[];
    final plays = ref.watch(recentPlayCountsProvider).value ?? const <Id, int>{};
    final overrides = ref.watch(likeOverridesProvider);
    final popular = rankPopular(tracks, plays, (tr) => overrides[tr.id] ?? tr.liked);
    final shownPopular = popular.take(_morePopular ? 10 : 5).toList();
    final followed = ref.watch(followedArtistIdsProvider).value?.contains(artist.id) ?? false;
    final player = ref.read(playerProvider.notifier);
    final from = PlayContext.artist(artist.id);
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    final isThis = ref.watch(playingFromProvider(from));
    final appears = ref.watch(appearsOnProvider((id: artist.id, name: artist.name))).value ?? const <Album>[];

    final albumsOnly = albums.where((a) => releaseKind(a) == ReleaseKind.album).toList();
    final singles = albums.where((a) => releaseKind(a) == ReleaseKind.single).toList();
    final disco = switch (_disco) {
      _Disco.albums => albumsOnly,
      _Disco.singles => singles,
      _Disco.all => albums,
    };

    final hero = _ArtistHero(
      artist: artist,
      coverId: coverId,
      glow: palette?.glow(c.brightness),
      meta: dotJoin([
        plural(albums.length, 'release'),
        if (tracks.isNotEmpty) plural(tracks.length, 'song'),
        if (followed) 'Following',
      ]),
    );

    final actions = CollectionActionRow(
      playing: isThis && playing,
      onPlay: tracks.isEmpty ? null : () => isThis ? player.toggle() : player.playTracks(tracks, from: from),
      onShuffle: tracks.isEmpty ? null : () => player.playTracks(tracks, shuffle: true, from: from),
      leading: [
        MesicButton(
          label: followed ? 'Following' : 'Follow',
          icon: followed ? Icons.check_rounded : Icons.person_add_alt_rounded,
          variant: followed ? ButtonVariant.tonal : ButtonVariant.ghost,
          size: ButtonSize.small,
          onPressed: _follow,
        ),
        const SizedBox(width: Space.sm),
        MesicButton.tonal(label: 'Radio', icon: Icons.radio_rounded, size: ButtonSize.small, onPressed: _radio),
        const SizedBox(width: Space.xs),
        MoreButton(
          actions: () => [
            MenuAction(
              label: 'Play next',
              icon: Icons.playlist_play_rounded,
              enabled: tracks.isNotEmpty,
              onSelected: () => player.playNext(tracks),
            ),
            MenuAction(
              label: 'Add to queue',
              icon: Icons.queue_music_rounded,
              enabled: tracks.isNotEmpty,
              onSelected: () => player.enqueue(tracks),
            ),
            MenuAction(
              label: 'Add all to playlist',
              icon: Icons.playlist_add_rounded,
              enabled: tracks.isNotEmpty,
              onSelected: () => showAddToPlaylist(context, tracks),
            ),
          ],
        ),
      ],
    );

    final cols = desktop ? null : 2;
    return SelectionScope(
      selection: _selection,
      length: shownPopular.length,
      actions: () => standardBulkActions(context, ref, shownPopular),
      child: ListenableBuilder(
        listenable: _selection,
        builder: (context, _) => MesicPage(
          title: artist.name,
          barColor: barColor,
          revealAt: desktop ? 320 : 380,
          header: hero,
          onRefresh: desktop
              ? null
              : () async {
                  ref.invalidate(artistDetailProvider(artist.id));
                  ref.invalidate(artistTracksProvider(artist.id));
                  await ref.read(artistDetailProvider(artist.id).future);
                },
          slivers: [
            SliverToBoxAdapter(child: actions),
            // Popular
            if (tracksAsync.isLoading && tracks.isEmpty)
              const SliverToBoxAdapter(child: Shimmer(child: SkeletonTrackList(count: 5)))
            else if (shownPopular.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: SectionHeader(
                  title: 'Popular',
                  subtitle: plays.keys.any((k) => tracks.any((tr) => tr.id == k)) ? 'Based on your listening' : null,
                  padding: EdgeInsets.fromLTRB(g, Space.sm, g, Space.sm),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
                sliver: SliverList.builder(
                  itemCount: shownPopular.length,
                  itemBuilder: (context, i) => CollectionTrackRow(
                    track: shownPopular[i],
                    index: i,
                    selection: _selection,
                    showArtist: false,
                    showAlbum: true,
                    onPlay: () => player.playTracks(shownPopular, start: i, from: from),
                  ),
                ),
              ),
              if (popular.length > 5)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(g, Space.xs, g, 0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: MesicButton.ghost(
                        label: _morePopular ? 'Show less' : 'Show more',
                        size: ButtonSize.small,
                        onPressed: () => setState(() => _morePopular = !_morePopular),
                      ),
                    ),
                  ),
                ),
            ],
            // Discography
            if (albums.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: SectionHeader(title: 'Discography', padding: EdgeInsets.fromLTRB(g, Space.x3, g, Space.md)),
              ),
              if (albumsOnly.isNotEmpty && singles.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(g, 0, g, Space.lg),
                    child: Wrap(
                      spacing: Space.sm,
                      children: [
                        Pill(
                          label: 'All',
                          selected: _disco == _Disco.all,
                          onTap: () => setState(() => _disco = _Disco.all),
                        ),
                        Pill(
                          label: 'Albums',
                          selected: _disco == _Disco.albums,
                          onTap: () => setState(() => _disco = _Disco.albums),
                        ),
                        Pill(
                          label: 'Singles & EPs',
                          selected: _disco == _Disco.singles,
                          onTap: () => setState(() => _disco = _Disco.singles),
                        ),
                      ],
                    ),
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: g),
                sliver: SliverGrid.builder(
                  gridDelegate: cols != null
                      ? SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          mainAxisSpacing: Space.xl,
                          crossAxisSpacing: Space.lg,
                          childAspectRatio: 0.74,
                        )
                      : const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 210,
                          mainAxisSpacing: Space.xxl,
                          crossAxisSpacing: Space.xl,
                          childAspectRatio: 0.76,
                        ),
                  itemCount: disco.length,
                  itemBuilder: (context, i) {
                    final a = disco[i];
                    return AlbumCard(
                      album: a,
                      heroTag: 'album-${a.id}',
                      subtitle: dotJoin([a.year?.toString(), releaseLabel(a)]),
                    );
                  },
                ),
              ),
            ] else if (!tracksAsync.isLoading)
              SliverToBoxAdapter(
                child: EmptyState(
                  compact: true,
                  icon: Icons.album_rounded,
                  title: 'No releases yet',
                  message: '${artist.name} has no albums in your library.',
                ),
              ),
            // Appears on
            if (appears.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(top: Space.lg),
                  child: Shelf(
                    title: 'Appears on',
                    itemCount: appears.length,
                    itemBuilder: (context, i) {
                      final a = appears[i];
                      return MediaCard(
                        artwork: Artwork(coverId: a.coverId, seed: a.title),
                        title: a.title,
                        subtitle: dotJoin([a.year?.toString(), 'Album']),
                        onTap: () => context.openAlbum(a.id),
                        onPlay: () => playAlbum(context, ref, a.id),
                      );
                    },
                  ),
                ),
              ),
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(g, Space.x3, g, 0),
                child: Text(
                  dotJoin([
                    plural(albumsOnly.length, 'album'),
                    if (singles.isNotEmpty) plural(singles.length, 'single or EP', 'singles and EPs'),
                    if (tracks.isNotEmpty)
                      formatLongDuration(Duration(milliseconds: tracks.fold(0, (a, tr) => a + tr.durationMs))),
                  ]),
                  style: t.caption,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ArtistHero extends StatelessWidget {
  const _ArtistHero({required this.artist, required this.coverId, required this.meta, this.glow});
  final Artist artist;
  final String? coverId;
  final String meta;
  final Color? glow;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final top = MediaQuery.paddingOf(context).top + (desktop ? 64 : 56);
    final g = Space.gutter(context);
    final width = MediaQuery.sizeOf(context).width;
    final edge = desktop ? 220.0 : (width * 0.52).clamp(150.0, 240.0);
    final picture = Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(color: (glow ?? c.accent).withValues(alpha: 0.55), blurRadius: 60, spreadRadius: -6),
          ...Elevation.art(Colors.black),
        ],
      ),
      child: Artwork(
        coverId: coverId,
        size: edge,
        circle: true,
        seed: artist.name,
        icon: Icons.person_rounded,
        heroTag: 'artist-${artist.id}',
      ),
    );
    final overline = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.graphic_eq_rounded, size: 16, color: c.textPrimary.withValues(alpha: 0.8)),
        const SizedBox(width: Space.xs),
        Text('ARTIST', style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.8))),
      ],
    );

    final Widget content;
    if (desktop) {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          picture,
          const SizedBox(width: Space.x4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                overline,
                const SizedBox(height: Space.sm),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    artist.name,
                    maxLines: 1,
                    style: t.display.copyWith(
                      color: c.textPrimary,
                      fontSize: artist.name.length > 18 ? 64 : 88,
                      height: 1.0,
                      letterSpacing: -2.5,
                    ),
                  ),
                ),
                const SizedBox(height: Space.md),
                Text(meta, style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.78))),
              ],
            ),
          ),
        ],
      );
    } else {
      content = Column(
        children: [
          picture,
          const SizedBox(height: Space.xl),
          overline,
          const SizedBox(height: Space.xs),
          Text(
            artist.name,
            textAlign: TextAlign.center,
            style: t.headlineLarge.copyWith(color: c.textPrimary, letterSpacing: -1.2),
          ),
          const SizedBox(height: Space.xs),
          Text(meta, style: t.bodySmall.copyWith(color: c.textPrimary.withValues(alpha: 0.75))),
        ],
      );
    }
    return ArtworkBackdrop(
      coverId: coverId,
      fadeToBackground: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(g, top + (desktop ? Space.xl : Space.md), g, desktop ? Space.x4 : Space.xl),
        child: content,
      ),
    );
  }
}
