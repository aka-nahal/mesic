// The Home feed: GET /home's sections (server order) plus the library extras that make a
// fresh install feel alive (mixes, newest albums, playlists, artists, friends).
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/session.dart';
import '../../core/models/models.dart';

/// Known `/home` section ids (crates/server/src/api.rs `home`).
abstract final class HomeSections {
  static const jumpBackIn = 'jump_back_in';
  static const recentlyPlayed = 'recently_played';
  static const madeForYou = 'made_for_you';
  static const newInLibrary = 'new_in_library';
  static const topSongsMonth = 'top_songs_month';
  static const forgottenFavorites = 'forgotten_favorites';
}

@immutable
class HomeFeed {
  const HomeFeed({
    required this.sections,
    this.newest = const [],
    this.artists = const [],
    this.playlists = const [],
    this.friends = const [],
  });

  /// Builds the feed: drops empty sections, keeps server order, and (like the old app)
  /// injects "Made for you" from GET /mixes after the second section when the server's
  /// feed has no mixes.
  factory HomeFeed.assemble({
    required List<HomeSection> home,
    List<Mix> mixes = const [],
    List<Album> newest = const [],
    List<Artist> artists = const [],
    List<Playlist> playlists = const [],
    List<FriendActivity> friends = const [],
  }) {
    final sections = home.where((s) => s.items.isNotEmpty).toList();
    final hasMixes = sections.any((s) => s.items.any((i) => i is MixItem));
    final playable = mixes.where((m) => m.tracks.isNotEmpty).toList();
    if (!hasMixes && playable.isNotEmpty) {
      final at = sections.length < 2 ? sections.length : 2;
      sections.insert(
        at,
        HomeSection(id: HomeSections.madeForYou, title: 'Made for you', items: [for (final m in playable) MixItem(m)]),
      );
    }
    return HomeFeed(sections: sections, newest: newest, artists: artists, playlists: playlists, friends: friends);
  }

  /// Non-empty sections in server order.
  final List<HomeSection> sections;
  final List<Album> newest;
  final List<Artist> artists;
  final List<Playlist> playlists;
  final List<FriendActivity> friends;

  bool get isEmpty => sections.isEmpty && newest.isEmpty && artists.isEmpty && playlists.isEmpty;

  HomeSection? section(String id) => sections.where((s) => s.id == id).firstOrNull;

  List<Mix> get mixes => [
    for (final s in sections)
      for (final i in s.items)
        if (i is MixItem) i.mix,
  ];

  /// Albums for the hero carousel: newest in the library first.
  List<Album> spotlight({int max = 5}) {
    final fromFeed = [
      for (final i in section(HomeSections.newInLibrary)?.items ?? const <LibraryItem>[])
        if (i is AlbumItem) i.album,
    ];
    return (fromFeed.isNotEmpty ? fromFeed : newest).take(max).toList();
  }

  /// The quick-pick grid (after the Liked Songs tile): albums you were playing, then
  /// mixes, playlists and new albums, without repeats.
  List<LibraryItem> quickPicks(int count) {
    final out = <LibraryItem>[];
    final seen = <String>{};
    void add(LibraryItem i) {
      if (out.length >= count) return;
      if (seen.add(itemKey(i))) out.add(i);
    }

    section(HomeSections.jumpBackIn)?.items.take(count ~/ 2 + 1).forEach(add);
    for (final m in mixes.take(2)) {
      add(MixItem(m));
    }
    for (final p in playlists.take(2)) {
      add(PlaylistItem(p));
    }
    section(HomeSections.jumpBackIn)?.items.forEach(add);
    for (final a in newest) {
      add(AlbumItem(a));
    }
    return out;
  }
}

/// Stable identity of an item ("album:3").
String itemKey(LibraryItem i) => switch (i) {
  AlbumItem(:final album) => 'album:${album.id}',
  ArtistItem(:final artist) => 'artist:${artist.id}',
  PlaylistItem(:final playlist) => 'playlist:${playlist.id}',
  MixItem(:final mix) => 'mix:${mix.id}',
  TrackItem(:final track) => 'track:${track.id}',
};

final homeFeedProvider = FutureProvider.autoDispose<HomeFeed>((ref) async {
  final api = ref.watch(apiProvider);
  Future<List<T>> soft<T>(Future<List<T>> f) => f.catchError((Object _) => <T>[]);
  final homeF = api.home();
  final extras = (
    soft(api.mixes()),
    soft(api.albums(sort: 'newest', limit: 20)),
    soft(api.artists(limit: 30)),
    soft(api.playlists()),
    // 403 until the user opts in to sharing their activity: then there's just no strip.
    soft(api.friendsActivity()),
  ).wait;
  // Awaited on its own so a failure surfaces as the ApiException (not a ParallelWaitError).
  final home = await homeF;
  final (mixes, newest, artists, playlists, friends) = await extras;
  return HomeFeed.assemble(
    home: home,
    mixes: mixes,
    newest: newest,
    artists: artists,
    playlists: playlists,
    friends: friends,
  );
});
