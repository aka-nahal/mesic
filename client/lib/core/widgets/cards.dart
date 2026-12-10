// Album / artist / playlist / mix cards for shelves and grids, plus compact quick tiles.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/session.dart';
import '../models/models.dart';
import '../player/player_providers.dart';
import '../router/routes.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import 'artwork.dart';
import 'buttons.dart';
import 'context_menu.dart';
import 'pressable.dart';
import 'toast.dart';

// ---------- play helpers (also used by detail pages) ----------

Future<void> _play(
  BuildContext context,
  Future<List<Track>> Function() load, {
  bool shuffle = false,
  PlayContext? from,
}) async {
  final player = ProviderScope.containerOf(context, listen: false).read(playerProvider.notifier);
  try {
    final tracks = await load();
    if (tracks.isEmpty) {
      if (context.mounted) showToast(context, 'Nothing to play here');
      return;
    }
    await player.playTracks(tracks, shuffle: shuffle, from: from);
  } catch (e) {
    if (context.mounted) showToast(context, "Couldn't start playback", error: true);
  }
}

Future<void> playAlbum(BuildContext context, WidgetRef ref, Id id, {bool shuffle = false}) => _play(
  context,
  () async => (await ref.read(apiProvider).album(id)).tracks,
  shuffle: shuffle,
  from: PlayContext.album(id),
);

Future<void> playPlaylist(BuildContext context, WidgetRef ref, Id id, {bool shuffle = false}) => _play(
  context,
  () async => (await ref.read(apiProvider).playlist(id)).tracks,
  shuffle: shuffle,
  from: PlayContext.playlist(id),
);

/// An artist's catalogue, album by album (shuffled by default, like most players do).
Future<void> playArtist(BuildContext context, WidgetRef ref, Id id, {bool shuffle = true}) => _play(
  context,
  () async {
    final api = ref.read(apiProvider);
    final detail = await api.artist(id);
    final albums = await Future.wait(detail.albums.map((a) => api.album(a.id)));
    return [for (final a in albums) ...a.tracks.where((t) => t.artistId == id || a.album.artistId == id)];
  },
  shuffle: shuffle,
  from: PlayContext.artist(id),
);

Future<void> playMix(BuildContext context, Mix mix, {bool shuffle = false}) =>
    _play(context, () async => mix.tracks, shuffle: shuffle, from: PlayContext.mix(mix.id));

// ---------- cards ----------

/// Shared card layout: artwork (with a play button rising on hover), title, subtitle.
class MediaCard extends StatelessWidget {
  const MediaCard({
    super.key,
    required this.artwork,
    required this.title,
    this.subtitle,
    this.onTap,
    this.onPlay,
    this.circle = false,
    this.menu,
    this.centered = false,
  });

  final Widget artwork;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final VoidCallback? onPlay;
  final bool circle;
  final bool centered;
  final List<MenuAction> Function()? menu;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Pressable(
      onTap: onTap,
      scale: 0.97,
      onLongPress: menu == null ? null : () => showContextMenu(context, actions: menu!()),
      onSecondaryTapUp: menu == null
          ? null
          : (d) => showContextMenu(context, actions: menu!(), position: d.globalPosition),
      semanticLabel: title,
      builder: (context, hovered, _) => Column(
        crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          Stack(
            children: [
              AnimatedContainer(
                duration: Motion.medium,
                curve: Motion.soft,
                decoration: BoxDecoration(
                  borderRadius: circle ? null : Radii.circular(Radii.artCard),
                  shape: circle ? BoxShape.circle : BoxShape.rectangle,
                  boxShadow: hovered ? Elevation.card(Colors.black) : const [],
                ),
                child: artwork,
              ),
              if (onPlay != null)
                Positioned(
                  right: 8,
                  bottom: 8,
                  child: AnimatedSlide(
                    offset: hovered ? Offset.zero : const Offset(0, 0.35),
                    duration: Motion.medium,
                    curve: Motion.emphasized,
                    child: AnimatedOpacity(
                      opacity: hovered ? 1 : 0,
                      duration: Motion.fast,
                      child: PlayButton(playing: false, onPressed: onPlay, size: 46),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: centered ? TextAlign.center : TextAlign.start,
            style: t.bodyStrong,
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 3),
            Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: centered ? TextAlign.center : TextAlign.start,
              style: t.bodySmall.copyWith(color: c.textSecondary),
            ),
          ],
        ],
      ),
      child: const SizedBox.shrink(),
    );
  }
}

class AlbumCard extends ConsumerWidget {
  const AlbumCard({super.key, required this.album, this.subtitle, this.heroTag});
  final Album album;

  /// Defaults to the artist name.
  final String? subtitle;

  /// Opt-in Hero tag. Must be unique on the page; the album page uses `'album-<id>'`.
  final Object? heroTag;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MediaCard(
    artwork: Artwork(coverId: album.coverId, seed: album.title, heroTag: heroTag),
    title: album.title,
    subtitle: subtitle ?? album.artist,
    onTap: () => context.openAlbum(album.id),
    onPlay: () => playAlbum(context, ref, album.id),
    menu: () => [
      MenuAction(label: 'Play', icon: Icons.play_arrow_rounded, onSelected: () => playAlbum(context, ref, album.id)),
      MenuAction(
        label: 'Shuffle',
        icon: Icons.shuffle_rounded,
        onSelected: () => playAlbum(context, ref, album.id, shuffle: true),
      ),
      MenuAction(
        label: 'Go to artist',
        icon: Icons.person_rounded,
        onSelected: () => context.openArtist(album.artistId),
      ),
    ],
  );
}

class ArtistCard extends ConsumerWidget {
  const ArtistCard({super.key, required this.artist});
  final Artist artist;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MediaCard(
    circle: true,
    centered: true,
    artwork: Artwork(coverId: artist.coverId, circle: true, seed: artist.name, icon: Icons.person_rounded),
    title: artist.name,
    subtitle: 'Artist',
    onTap: () => context.openArtist(artist.id),
    onPlay: () => playArtist(context, ref, artist.id),
  );
}

class PlaylistCard extends ConsumerWidget {
  const PlaylistCard({super.key, required this.playlist});
  final Playlist playlist;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MediaCard(
    artwork: Artwork(coverId: playlist.coverId, seed: playlist.name, icon: Icons.queue_music_rounded),
    title: playlist.name,
    subtitle: 'Playlist · ${playlist.owner}',
    onTap: () => context.openPlaylist(playlist.id),
    onPlay: () => playPlaylist(context, ref, playlist.id),
  );
}

class MixCard extends StatelessWidget {
  const MixCard({super.key, required this.mix});
  final Mix mix;

  @override
  Widget build(BuildContext context) => MediaCard(
    artwork: Stack(
      children: [
        MosaicArtwork(coverIds: mix.coverIds, seed: mix.title),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: Radii.circular(Radii.artCard),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Brand.pink.withValues(alpha: 0.55)],
              ),
            ),
          ),
        ),
        Positioned(
          left: 12,
          bottom: 10,
          right: 12,
          child: Text(
            mix.title,
            maxLines: 2,
            style: context.text.title.copyWith(color: Colors.white, fontWeight: FontWeight.w800, height: 1.05),
          ),
        ),
      ],
    ),
    title: mix.title,
    subtitle: mix.description.isEmpty ? '${mix.tracks.length} songs' : mix.description,
    onTap: () => context.openMix(mix.id),
    onPlay: () => playMix(context, mix),
  );
}

/// Card for any [LibraryItem] (home sections, search).
class LibraryItemCard extends StatelessWidget {
  const LibraryItemCard({super.key, required this.item});
  final LibraryItem item;

  @override
  Widget build(BuildContext context) => switch (item) {
    AlbumItem(:final album) => AlbumCard(album: album),
    ArtistItem(:final artist) => ArtistCard(artist: artist),
    PlaylistItem(:final playlist) => PlaylistCard(playlist: playlist),
    MixItem(:final mix) => MixCard(mix: mix),
    TrackItem(:final track) => _TrackCard(track: track),
  };
}

class _TrackCard extends ConsumerWidget {
  const _TrackCard({required this.track});
  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MediaCard(
    artwork: Artwork(coverId: track.coverId, seed: track.album),
    title: track.title,
    subtitle: track.artist,
    onTap: () => ref.read(playerProvider.notifier).playTracks([track]),
    onPlay: () => ref.read(playerProvider.notifier).playTracks([track]),
  );
}

/// Compact horizontal tile (art + title) for the home "quick picks" grid.
class QuickTile extends StatelessWidget {
  const QuickTile({super.key, required this.title, required this.artwork, this.onTap, this.onPlay});
  final String title;
  final Widget artwork;
  final VoidCallback? onTap;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Pressable(
      onTap: onTap,
      scale: 0.97,
      borderRadius: Radii.circular(Radii.sm),
      builder: (context, hovered, _) => AnimatedContainer(
        duration: Motion.fast,
        height: 60,
        decoration: BoxDecoration(
          color: hovered ? c.textPrimary.withValues(alpha: 0.14) : c.textPrimary.withValues(alpha: 0.075),
          borderRadius: Radii.circular(Radii.sm),
        ),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            SizedBox.square(dimension: 60, child: artwork),
            const SizedBox(width: Space.md),
            Expanded(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.text.label.copyWith(fontSize: 13.5, height: 1.2),
              ),
            ),
            if (onPlay != null)
              AnimatedOpacity(
                opacity: hovered ? 1 : 0,
                duration: Motion.fast,
                child: Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: PlayButton(playing: false, onPressed: onPlay, size: 36),
                ),
              )
            else
              const SizedBox(width: Space.sm),
          ],
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}
