// Browse cards and menus shared by Home, Search and Mix: every kind of item opens or plays
// its real contents (the old Tiles component played every tile the same way), and every
// card has a context menu (long-press on touch, right-click on desktop).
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

// ---------- radio ----------

enum RadioSeedKind { track, artist, album }

/// Mix-page id for a radio station: `radio-track-12`, `radio-artist-3`, `radio-album-5`.
/// The mix screen understands these alongside the server's `daily-N` / `discover-weekly`.
String radioMixId(RadioSeedKind kind, Id id) => 'radio-${kind.name}-$id';

/// Opens the radio page for a seed.
void openRadio(BuildContext context, RadioSeedKind kind, Id id) => context.openMix(radioMixId(kind, id));

// ---------- queue helpers ----------

/// Loads tracks (album/playlist/artist) and hands them to [use], with toasts for the
/// empty and failure cases.
Future<void> withTracks(
  BuildContext context,
  Future<List<Track>> Function() load,
  void Function(List<Track> tracks) use, {
  String? done,
  IconData doneIcon = Icons.queue_music_rounded,
}) async {
  try {
    final tracks = await load();
    if (!context.mounted) return;
    if (tracks.isEmpty) {
      showToast(context, 'Nothing to play here');
      return;
    }
    use(tracks);
    if (done != null) showToast(context, done, icon: doneIcon);
  } catch (_) {
    if (context.mounted) showToast(context, "Couldn't load the songs", error: true);
  }
}

List<MenuAction> _queueActions(BuildContext context, WidgetRef ref, Future<List<Track>> Function() load) {
  final player = ref.read(playerProvider.notifier);
  return [
    MenuAction(
      label: 'Play next',
      icon: Icons.playlist_play_rounded,
      onSelected: () =>
          withTracks(context, load, player.playNext, done: 'Playing next', doneIcon: Icons.playlist_play_rounded),
    ),
    MenuAction(
      label: 'Add to queue',
      icon: Icons.queue_music_rounded,
      onSelected: () => withTracks(context, load, player.enqueue, done: 'Added to queue'),
    ),
  ];
}

// ---------- menus ----------

List<MenuAction> albumMenu(BuildContext context, WidgetRef ref, Album a) {
  Future<List<Track>> load() async => (await ref.read(apiProvider).album(a.id)).tracks;
  return [
    MenuAction(label: 'Play', icon: Icons.play_arrow_rounded, onSelected: () => playAlbum(context, ref, a.id)),
    MenuAction(
      label: 'Shuffle',
      icon: Icons.shuffle_rounded,
      onSelected: () => playAlbum(context, ref, a.id, shuffle: true),
    ),
    ..._queueActions(context, ref, load),
    MenuAction(
      label: 'Start radio',
      icon: Icons.sensors_rounded,
      onSelected: () => openRadio(context, RadioSeedKind.album, a.id),
    ),
    MenuAction(label: 'Go to album', icon: Icons.album_rounded, onSelected: () => context.openAlbum(a.id)),
    MenuAction(label: 'Go to artist', icon: Icons.person_rounded, onSelected: () => context.openArtist(a.artistId)),
  ];
}

List<MenuAction> artistMenu(BuildContext context, WidgetRef ref, Artist a) => [
  MenuAction(label: 'Shuffle play', icon: Icons.shuffle_rounded, onSelected: () => playArtist(context, ref, a.id)),
  MenuAction(
    label: 'Start radio',
    icon: Icons.sensors_rounded,
    onSelected: () => openRadio(context, RadioSeedKind.artist, a.id),
  ),
  MenuAction(label: 'Go to artist', icon: Icons.person_rounded, onSelected: () => context.openArtist(a.id)),
];

List<MenuAction> playlistMenu(BuildContext context, WidgetRef ref, Playlist p) {
  Future<List<Track>> load() async => (await ref.read(apiProvider).playlist(p.id)).tracks;
  return [
    MenuAction(label: 'Play', icon: Icons.play_arrow_rounded, onSelected: () => playPlaylist(context, ref, p.id)),
    MenuAction(
      label: 'Shuffle',
      icon: Icons.shuffle_rounded,
      onSelected: () => playPlaylist(context, ref, p.id, shuffle: true),
    ),
    ..._queueActions(context, ref, load),
    MenuAction(label: 'Open playlist', icon: Icons.queue_music_rounded, onSelected: () => context.openPlaylist(p.id)),
  ];
}

List<MenuAction> mixMenu(BuildContext context, WidgetRef ref, Mix m) => [
  MenuAction(label: 'Play', icon: Icons.play_arrow_rounded, onSelected: () => playMix(context, m)),
  MenuAction(label: 'Shuffle', icon: Icons.shuffle_rounded, onSelected: () => playMix(context, m, shuffle: true)),
  ..._queueActions(context, ref, () async => m.tracks),
  MenuAction(label: 'Open mix', icon: Icons.auto_awesome_rounded, onSelected: () => context.openMix(m.id)),
];

/// "Start radio" for [TrackTile.extraActions] (empty when the shared menu already has it).
List<MenuAction> radioExtra(BuildContext context, WidgetRef ref, Track t) {
  if (trackMenuActions(context, ref, t).any((a) => a.label == 'Start radio')) return const [];
  return [
    MenuAction(
      label: 'Start radio',
      icon: Icons.sensors_rounded,
      onSelected: () => openRadio(context, RadioSeedKind.track, t.id),
    ),
  ];
}

/// The standard track menu plus "Start radio".
List<MenuAction> browseTrackMenu(BuildContext context, WidgetRef ref, Track t) =>
    trackMenuActions(context, ref, t, extra: radioExtra(context, ref, t));

/// Menu for any [LibraryItem].
List<MenuAction> itemMenu(BuildContext context, WidgetRef ref, LibraryItem item) => switch (item) {
  AlbumItem(:final album) => albumMenu(context, ref, album),
  ArtistItem(:final artist) => artistMenu(context, ref, artist),
  PlaylistItem(:final playlist) => playlistMenu(context, ref, playlist),
  MixItem(:final mix) => mixMenu(context, ref, mix),
  TrackItem(:final track) => browseTrackMenu(context, ref, track),
};

/// What tapping an item does: tracks play (within [siblings] when given, so a shelf of
/// songs keeps going), everything else opens its page.
void activateItem(BuildContext context, WidgetRef ref, LibraryItem item, {List<Track>? siblings}) {
  if (item case TrackItem(:final track)) {
    final list = siblings ?? [track];
    final i = list.indexWhere((t) => t.id == track.id);
    ref.read(playerProvider.notifier).playTracks(list, start: i < 0 ? 0 : i);
    return;
  }
  context.openItem(item);
}

/// What the hover play button does: the item's real contents.
void playItem(BuildContext context, WidgetRef ref, LibraryItem item, {List<Track>? siblings}) => switch (item) {
  AlbumItem(:final album) => playAlbum(context, ref, album.id),
  ArtistItem(:final artist) => playArtist(context, ref, artist.id),
  PlaylistItem(:final playlist) => playPlaylist(context, ref, playlist.id),
  MixItem(:final mix) => playMix(context, mix),
  TrackItem() => activateItem(context, ref, item, siblings: siblings),
};

String itemTitle(LibraryItem item) => switch (item) {
  AlbumItem(:final album) => album.title,
  ArtistItem(:final artist) => artist.name,
  PlaylistItem(:final playlist) => playlist.name,
  MixItem(:final mix) => mix.title,
  TrackItem(:final track) => track.title,
};

/// "Album · Artist", "Artist", "Playlist · owner", "Song · Artist".
String itemSubtitle(LibraryItem item) => switch (item) {
  AlbumItem(:final album) => dotJoin(['Album', album.artist]),
  ArtistItem() => 'Artist',
  PlaylistItem(:final playlist) => dotJoin(['Playlist', playlist.owner]),
  MixItem(:final mix) => mix.description.isEmpty ? plural(mix.tracks.length, 'song') : mix.description,
  TrackItem(:final track) => dotJoin(['Song', track.artist]),
};

// ---------- artwork ----------

/// Artwork for any item (round for artists, a branded mosaic for mixes).
class ItemArtwork extends StatelessWidget {
  const ItemArtwork({super.key, required this.item, this.size, this.radius = Radii.artCard, this.showTitle = true});
  final LibraryItem item;
  final double? size;
  final double radius;

  /// Mix covers print their title on the art.
  final bool showTitle;

  @override
  Widget build(BuildContext context) => switch (item) {
    AlbumItem(:final album) => Artwork(coverId: album.coverId, size: size, radius: radius, seed: album.title),
    ArtistItem(:final artist) => Artwork(
      coverId: artist.coverId,
      size: size,
      circle: true,
      seed: artist.name,
      icon: Icons.person_rounded,
    ),
    PlaylistItem(:final playlist) => PlaylistArtwork(playlist: playlist, size: size, radius: radius),
    MixItem(:final mix) => MixArtwork(mix: mix, size: size, radius: radius, showTitle: showTitle),
    TrackItem(:final track) => Artwork(coverId: track.coverId, size: size, radius: radius, seed: track.album),
  };
}

/// Mesic's mix cover: the cover mosaic under a pink wash, the three-bar mark and the title.
class MixArtwork extends StatelessWidget {
  const MixArtwork({super.key, required this.mix, this.size, this.radius = Radii.artCard, this.showTitle = true});
  final Mix mix;
  final double? size;
  final double radius;
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    final art = LayoutBuilder(
      builder: (context, box) {
        final edge = size ?? (box.maxWidth.isFinite ? box.maxWidth : 168);
        final pad = edge * 0.075;
        return ClipRRect(
          borderRadius: Radii.circular(radius),
          child: Stack(
            fit: StackFit.expand,
            children: [
              MosaicArtwork(coverIds: mix.coverIds, radius: 0, seed: mix.title),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Brand.violet.withValues(alpha: 0.18),
                      Colors.transparent,
                      Brand.pinkDeep.withValues(alpha: 0.55),
                      Brand.pinkDeep.withValues(alpha: 0.92),
                    ],
                    stops: const [0, 0.32, 0.62, 1],
                  ),
                ),
              ),
              Positioned(
                left: pad,
                top: pad,
                child: Container(
                  padding: EdgeInsets.all((edge * 0.03).clamp(3, 8)),
                  decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.4), shape: BoxShape.circle),
                  child: MesicLogo(size: (edge * 0.09).clamp(9, 24), wordmark: false, color: Colors.white),
                ),
              ),
              if (showTitle && edge >= 96)
                Positioned(
                  left: pad,
                  right: pad,
                  bottom: pad * 0.9,
                  child: Text(
                    mix.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.title.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      height: 1.02,
                      letterSpacing: -0.4,
                      fontSize: (edge * 0.11).clamp(13, 30),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
    return size != null ? SizedBox.square(dimension: size, child: art) : AspectRatio(aspectRatio: 1, child: art);
  }
}

// ---------- cards ----------

/// Card for any [LibraryItem], with real play behaviour and a context menu.
class BrowseCard extends ConsumerWidget {
  const BrowseCard({super.key, required this.item, this.siblings, this.subtitle});
  final LibraryItem item;

  /// For track items: the list to keep playing (the shelf's songs).
  final List<Track>? siblings;
  final String? subtitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final artist = item is ArtistItem;
    final playingHere = switch (item) {
      TrackItem(:final track) => ref.watch(currentTrackProvider.select((t) => t?.id == track.id)),
      AlbumItem(:final album) => ref.watch(currentTrackProvider.select((t) => t?.albumId == album.id)),
      _ => false,
    };
    final playing = playingHere && ref.watch(playerProvider.select((s) => s.playing));
    return MediaCard(
      artwork: Stack(
        children: [
          ItemArtwork(item: item),
          if (playingHere)
            Positioned(
              left: Space.sm,
              top: Space.sm,
              child: _NowPlayingBadge(playing: playing),
            ),
        ],
      ),
      circle: artist,
      centered: artist,
      title: itemTitle(item),
      subtitle:
          subtitle ??
          switch (item) {
            AlbumItem(:final album) => album.artist,
            TrackItem(:final track) => track.artist,
            PlaylistItem(:final playlist) => 'Playlist · ${playlist.owner}',
            _ => itemSubtitle(item),
          },
      onTap: () => activateItem(context, ref, item, siblings: siblings),
      onPlay: () => playItem(context, ref, item, siblings: siblings),
      menu: () => itemMenu(context, ref, item),
    );
  }
}

class _NowPlayingBadge extends StatelessWidget {
  const _NowPlayingBadge({required this.playing});
  final bool playing;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle, boxShadow: Elevation.card(Colors.black)),
      child: EqualizerBars(playing: playing, size: 14, color: c.onAccent),
    );
  }
}

/// A shelf of [BrowseCard]s for a list of items.
class ItemShelf extends StatelessWidget {
  const ItemShelf({
    super.key,
    required this.title,
    required this.items,
    this.subtitle,
    this.itemWidth,
    this.actionLabel,
    this.onAction,
  });
  final String title;
  final String? subtitle;
  final List<LibraryItem> items;
  final double? itemWidth;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final tracks = [
      for (final i in items)
        if (i is TrackItem) i.track,
    ];
    final allArtists = items.isNotEmpty && items.every((i) => i is ArtistItem);
    final desktop = Breakpoints.isDesktop(context);
    return Shelf(
      title: title,
      subtitle: subtitle,
      actionLabel: actionLabel,
      onAction: onAction,
      itemWidth: itemWidth ?? (allArtists ? (desktop ? 160 : 132) : (desktop ? 176 : 148)),
      itemCount: items.length,
      itemBuilder: (context, i) => BrowseCard(item: items[i], siblings: tracks.isEmpty ? null : tracks),
    );
  }
}
