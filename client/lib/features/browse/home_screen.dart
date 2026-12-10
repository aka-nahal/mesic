// Home: greeting, quick picks, a palette-lit spotlight and shelves from GET /home, padded
// out with mixes, artists and albums so a fresh library still feels alive.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';

@immutable
class HomeFeed {
  const HomeFeed({
    required this.sections,
    required this.newest,
    required this.albums,
    required this.artists,
    required this.mixes,
    required this.playlists,
  });

  /// Server sections that have items.
  final List<HomeSection> sections;
  final List<Album> newest;
  final List<Album> albums;
  final List<Artist> artists;
  final List<Mix> mixes;
  final List<Playlist> playlists;

  bool get isEmpty => sections.isEmpty && albums.isEmpty && artists.isEmpty;
}

final homeFeedProvider = FutureProvider.autoDispose<HomeFeed>((ref) async {
  final api = ref.watch(apiProvider);
  Future<List<T>> soft<T>(Future<List<T>> f) => f.catchError((Object _) => <T>[]);
  final (home, newest, albums, artists, mixes, playlists) = await (
    api.home(),
    soft(api.albums(sort: 'newest', limit: 20)),
    soft(api.albums(sort: 'name', limit: 30)),
    soft(api.artists(limit: 30)),
    soft(api.mixes()),
    soft(api.playlists()),
  ).wait;
  return HomeFeed(
    sections: home.where((s) => s.items.isNotEmpty).toList(),
    newest: newest,
    albums: albums,
    artists: artists,
    mixes: mixes,
    playlists: playlists,
  );
});

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final feed = ref.watch(homeFeedProvider);
    final desktop = Breakpoints.isDesktop(context);
    return MesicPage(
      title: greeting(),
      showBack: false,
      onRefresh: desktop ? null : () => ref.refresh(homeFeedProvider.future),
      actions: [
        if (!desktop)
          CircleIconButton(
            icon: Icons.settings_rounded,
            tooltip: 'Settings',
            onPressed: () => context.goTo(AppRoutes.settings),
          ),
      ],
      slivers: [
        switch (feed) {
          AsyncValue(:final value?) => _FeedView(feed: value),
          AsyncValue(:final error?) => SliverFillRemaining(
            hasScrollBody: false,
            child: ErrorState(error: error, onRetry: () => ref.invalidate(homeFeedProvider)),
          ),
          _ => const SliverToBoxAdapter(child: _HomeSkeleton()),
        },
      ],
    );
  }
}

class _FeedView extends StatelessWidget {
  const _FeedView({required this.feed});
  final HomeFeed feed;

  @override
  Widget build(BuildContext context) {
    if (feed.isEmpty) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: EmptyState(
          icon: Icons.library_music_rounded,
          title: 'Your library is empty',
          message: 'Add music to the server\'s library folder and run a scan from the admin panel.',
        ),
      );
    }
    final spotlight = feed.newest.firstOrNull ?? feed.albums.firstOrNull;
    return SliverList.list(
      children: [
        _QuickPicks(feed: feed),
        if (spotlight != null) _Spotlight(album: spotlight),
        for (final s in feed.sections)
          Shelf(
            title: s.title,
            itemCount: s.items.length,
            itemBuilder: (context, i) => LibraryItemCard(item: s.items[i]),
          ),
        if (feed.mixes.isNotEmpty)
          Shelf(
            title: 'Made for you',
            subtitle: 'Mixes',
            itemCount: feed.mixes.length,
            itemBuilder: (context, i) => MixCard(mix: feed.mixes[i]),
          ),
        if (feed.artists.isNotEmpty)
          Shelf(
            title: 'Artists',
            itemWidth: 150,
            itemCount: feed.artists.length,
            itemBuilder: (context, i) => ArtistCard(artist: feed.artists[i]),
          ),
        if (feed.playlists.isNotEmpty)
          Shelf(
            title: 'Your playlists',
            itemCount: feed.playlists.length,
            itemBuilder: (context, i) => PlaylistCard(playlist: feed.playlists[i]),
          ),
        if (feed.albums.isNotEmpty)
          Shelf(
            title: 'Albums A–Z',
            itemCount: feed.albums.length,
            itemBuilder: (context, i) => AlbumCard(album: feed.albums[i]),
          ),
      ],
    );
  }
}

/// Two/four-column grid of compact tiles: Liked Songs plus recent or new albums.
class _QuickPicks extends ConsumerWidget {
  const _QuickPicks({required this.feed});
  final HomeFeed feed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final g = Space.gutter(context);
    final width = MediaQuery.sizeOf(context).width;
    final cols = width >= 1400 ? 4 : (width >= 640 ? 3 : 2);
    final recent = [
      for (final s in feed.sections)
        if (s.id == 'jump_back_in' || s.id == 'recently_played') ...s.items,
    ];
    final tiles = <Widget>[
      QuickTile(
        title: 'Liked Songs',
        artwork: const DecoratedBox(
          decoration: BoxDecoration(gradient: Brand.signature),
          child: Icon(Icons.favorite_rounded, color: Colors.white, size: 26),
        ),
        onTap: () => context.goTo(AppRoutes.liked),
      ),
      for (final item in recent.take(cols * 2 - 1))
        switch (item) {
          AlbumItem(:final album) => _albumTile(context, ref, album),
          PlaylistItem(:final playlist) => QuickTile(
            title: playlist.name,
            artwork: Artwork(coverId: playlist.coverId, radius: 0, seed: playlist.name),
            onTap: () => context.openPlaylist(playlist.id),
            onPlay: () => playPlaylist(context, ref, playlist.id),
          ),
          ArtistItem(:final artist) => QuickTile(
            title: artist.name,
            artwork: Artwork(coverId: artist.coverId, radius: 0, seed: artist.name),
            onTap: () => context.openArtist(artist.id),
          ),
          MixItem(:final mix) => QuickTile(
            title: mix.title,
            artwork: MosaicArtwork(coverIds: mix.coverIds, radius: 0),
            onTap: () => context.openMix(mix.id),
            onPlay: () => playMix(context, mix),
          ),
          TrackItem(:final track) => QuickTile(
            title: track.title,
            artwork: Artwork(coverId: track.coverId, radius: 0, seed: track.album),
            onTap: () => context.openAlbum(track.albumId),
          ),
        },
    ];
    for (final a in feed.newest) {
      if (tiles.length >= cols * 2) break;
      tiles.add(_albumTile(context, ref, a));
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.xs, g, Space.sm),
      child: LayoutBuilder(
        builder: (context, box) {
          const gap = Space.sm;
          final w = (box.maxWidth - gap * (cols - 1)) / cols;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [for (final t in tiles) SizedBox(width: w, child: t)],
          );
        },
      ),
    );
  }

  Widget _albumTile(BuildContext context, WidgetRef ref, Album a) => QuickTile(
    title: a.title,
    artwork: Artwork(coverId: a.coverId, radius: 0, seed: a.title),
    onTap: () => context.openAlbum(a.id),
    onPlay: () => playAlbum(context, ref, a.id),
  );
}

/// Big palette-lit banner for the newest album.
class _Spotlight extends ConsumerWidget {
  const _Spotlight({required this.album});
  final Album album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final g = Space.gutter(context);
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final artSize = desktop ? 196.0 : 128.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.xxl, g, 0),
      child: Pressable(
        onTap: () => context.openAlbum(album.id),
        scale: 0.985,
        child: ClipRRect(
          borderRadius: Radii.circular(Radii.lg),
          child: ArtworkBackdrop(
            coverId: album.coverId,
            child: Padding(
              padding: EdgeInsets.all(desktop ? Space.x3 : Space.xl),
              child: Row(
                children: [
                  Artwork(
                    coverId: album.coverId,
                    size: artSize,
                    radius: Radii.artCard,
                    shadow: true,
                    seed: album.title,
                  ),
                  SizedBox(width: desktop ? Space.x3 : Space.xl),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'NEW IN YOUR LIBRARY',
                          style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.75)),
                        ),
                        const SizedBox(height: Space.sm),
                        Text(
                          album.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: (desktop ? t.headlineLarge : t.headline).copyWith(color: c.textPrimary),
                        ),
                        const SizedBox(height: Space.xs),
                        Text(
                          dotJoin([album.artist, album.year?.toString(), plural(album.trackCount, 'song')]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.8)),
                        ),
                        SizedBox(height: desktop ? Space.xl : Space.lg),
                        Row(
                          children: [
                            PlayButton(
                              playing: false,
                              size: desktop ? 52 : 44,
                              onPressed: () => playAlbum(context, ref, album.id),
                            ),
                            const SizedBox(width: Space.md),
                            if (desktop)
                              CircleIconButton(
                                icon: Icons.shuffle_rounded,
                                tooltip: 'Shuffle',
                                iconColor: c.textPrimary,
                                onPressed: () => playAlbum(context, ref, album.id, shuffle: true),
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
    );
  }
}

class _HomeSkeleton extends StatelessWidget {
  const _HomeSkeleton();

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    return Shimmer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: g),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [for (var i = 0; i < 6; i++) const SkeletonBox(width: 170, height: 60, radius: Radii.sm)],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(g, Space.xxl, g, 0),
            child: const SkeletonBox(height: 180, radius: Radii.lg),
          ),
          const SkeletonShelf(),
          const SkeletonShelf(circle: true, cardWidth: 150),
        ],
      ),
    );
  }
}
