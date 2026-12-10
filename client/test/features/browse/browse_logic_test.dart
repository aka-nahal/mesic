// Pure logic of the browse feature: recent-search cleanup, genres, lyric snippets, keyboard
// order of search results, mix ids and the home feed assembly.
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/features/browse/browse_cards.dart';
import 'package:mesic/features/browse/home_feed.dart';
import 'package:mesic/features/browse/home_widgets.dart';
import 'package:mesic/features/browse/mix_source.dart';
import 'package:mesic/features/browse/search_state.dart';

import '../../helpers.dart';

Album album(int id, {String? genre, int artistId = 7, String? cover}) => Album.fromJson({
  ...albumJson(id),
  'genre': genre,
  'artist_id': artistId,
  'artist': 'Artist $artistId',
  'cover_id': cover ?? 'cover$id',
});

Mix mix(String id, {int tracks = 2}) =>
    Mix(id: id, title: 'Mix $id', tracks: [for (var i = 1; i <= tracks; i++) track(i)]);

void main() {
  group('cleanRecents', () {
    test('collapses the partial queries search-as-you-type leaves behind', () {
      expect(cleanRecents(['neon', 'neo', 'ne', 'jazz', 'ja']), ['neon', 'jazz']);
    });

    test('keeps an older search that a later, unrelated one does not extend', () {
      expect(cleanRecents(['nebula', 'nebu', 'neon', 'neo']), ['nebula', 'neon']);
    });

    test('dedupes case-insensitively, trims, drops blanks and caps the list', () {
      expect(cleanRecents([' Rock ', 'rock', '', 'Pop']), ['Rock', 'Pop']);
      expect(cleanRecents([for (var i = 0; i < 30; i++) 'q$i x'], max: 5), hasLength(5));
    });
  });

  group('genres', () {
    test('splitGenres handles separators', () {
      expect(splitGenres('Rock; Pop'), ['Rock', 'Pop']);
      expect(splitGenres('Electronic/Ambient, Chill'), ['Electronic', 'Ambient', 'Chill']);
      expect(splitGenres(null), isEmpty);
      expect(splitGenres('  '), isEmpty);
    });

    test('buildGenres groups by genre, biggest first, most common spelling wins', () {
      final g = buildGenres([
        album(1, genre: 'Rock'),
        album(2, genre: 'rock; Jazz', artistId: 8),
        album(3, genre: 'Rock'),
        album(4, genre: 'Ambient'),
        album(5),
      ]);
      expect(g.map((x) => x.name), ['Rock', 'Ambient', 'Jazz']);
      expect(g.first.albums.map((a) => a.id), [1, 2, 3]);
      expect(g.first.artists.map((a) => a.id), [7, 8]);
      expect(g.first.coverIds(max: 2), ['cover1', 'cover2']);
      expect(g.first.trackCount, 6);
    });
  });

  group('top result', () {
    test('nameScore ranks exact, prefix, word prefix, substring', () {
      expect(nameScore('Glass Tiger Club', 'glass tiger club'), 4);
      expect(nameScore('Glass Tiger Club', 'glass'), 3);
      expect(nameScore('Glass Tiger Club', 'tig'), 2);
      expect(nameScore('Glass Tiger Club', 'ass'), 1);
      expect(nameScore('Slow Neon', 'glass'), 0);
    });

    test('an artist whose name matches beats a song found through its artist', () {
      final artist = Artist.fromJson({'id': 3, 'name': 'Glass Tiger Club'});
      final r = SearchResults(top: TrackItem(track(1)), tracks: [track(1)], artists: [artist]);
      final top = withBestTop(r, 'glass').top;
      expect(top, isA<ArtistItem>());
      expect((top! as ArtistItem).artist.id, 3);
    });

    test("the server's pick stays on a tie", () {
      final r = SearchResults(top: TrackItem(track(1)), tracks: [track(1), track(2)]);
      expect(identical(withBestTop(r, 'track').top, r.top), isTrue);
      expect(withBestTop(const SearchResults(), 'x').top, isNull);
    });
  });

  test('parseSnippet marks [matches]', () {
    expect(parseSnippet('…under the [neon] [lights] tonight'), [
      (text: '…under the ', match: false),
      (text: 'neon', match: true),
      (text: ' ', match: false),
      (text: 'lights', match: true),
      (text: ' tonight', match: false),
    ]);
    expect(parseSnippet('no marks'), [(text: 'no marks', match: false)]);
    expect(parseSnippet('open [only'), [(text: 'open [only', match: false)]);
  });

  group('searchEntries', () {
    final results = SearchResults(
      top: ArtistItem(Artist.fromJson({'id': 7, 'name': 'Artist'})),
      tracks: [for (var i = 1; i <= 6; i++) track(i)],
      artists: [
        Artist.fromJson({'id': 7, 'name': 'Artist'}),
      ],
      albums: [album(1), album(2)],
    );
    final lyrics = [LyricsHit(track: track(9), snippet: 'x')];

    test('All: top result, a few songs, then shelves and lyrics, in screen order', () {
      final keys = searchEntries(results, lyrics, SearchFilter.all, desktop: true).map((e) => e.key).toList();
      expect(keys, ['top', 'track:1', 'track:2', 'track:3', 'track:4', 'artist:7', 'album:1', 'album:2', 'lyric:9']);
      final phone = searchEntries(results, lyrics, SearchFilter.all, desktop: false);
      expect(phone.whereType<ItemEntry>().where((e) => e.item is TrackItem), hasLength(5));
    });

    test('a filter lists every result of that kind; songs play within the full list', () {
      final songs = searchEntries(results, lyrics, SearchFilter.songs, desktop: true);
      expect(songs, hasLength(6));
      expect((songs.last as ItemEntry).siblings, hasLength(6));
      expect(searchEntries(results, lyrics, SearchFilter.lyrics, desktop: true).single, isA<LyricEntry>());
      expect(searchEntries(results, lyrics, SearchFilter.playlists, desktop: true), isEmpty);
    });
  });

  test('SearchState filters only offer kinds with results', () {
    final s = SearchState(
      query: 'x',
      resultsFor: 'x',
      results: SearchResults(tracks: [track(1)], albums: [album(1)]),
    );
    expect(s.availableFilters, [SearchFilter.all, SearchFilter.songs, SearchFilter.albums]);
    expect(s.stale, isFalse);
    expect(const SearchState(query: 'y', resultsFor: 'x', results: SearchResults()).stale, isTrue);
    expect(const SearchState(query: 'y', resultsFor: 'y', results: SearchResults()).noResults, isTrue);
  });

  group('mix ids', () {
    test('radio ids round-trip; anything else is a server mix', () {
      final id = radioMixId(RadioSeedKind.artist, 12);
      expect(id, 'radio-artist-12');
      final s = MixSource.parse(id) as RadioMix;
      expect((s.kind, s.seed), (RadioSeedKind.artist, 12));
      expect(MixSource.parse('daily-3'), isA<ServerMix>());
      expect(MixSource.parse('radio-planet-3'), isA<ServerMix>());
    });

    test('mixCovers puts the seed first and dedupes', () {
      final t = [track(1), track(2)];
      expect(mixCovers('seed', t), ['seed', 'c1']);
      expect(mixCovers(null, t), ['c1']);
    });
  });

  group('HomeFeed', () {
    HomeSection sec(String id, List<LibraryItem> items) => HomeSection(id: id, title: id, items: items);

    test('drops empty sections and injects Made for you after the second section', () {
      final feed = HomeFeed.assemble(
        home: [
          sec('jump_back_in', [AlbumItem(album(1))]),
          sec('recently_played', [TrackItem(track(1))]),
          sec('forgotten_favorites', []),
          sec('new_in_library', [AlbumItem(album(2))]),
        ],
        mixes: [mix('daily-1'), mix('daily-2', tracks: 0)],
      );
      expect(feed.sections.map((s) => s.id), ['jump_back_in', 'recently_played', 'made_for_you', 'new_in_library']);
      expect(feed.mixes.map((m) => m.id), ['daily-1'], reason: 'empty mixes are left out');
    });

    test('keeps the server mixes when the feed already has them', () {
      final feed = HomeFeed.assemble(
        home: [
          sec('made_for_you', [MixItem(mix('daily-1'))]),
        ],
        mixes: [mix('daily-2')],
      );
      expect(feed.sections, hasLength(1));
      expect(feed.mixes.single.id, 'daily-1');
    });

    test('empty feed with no library', () {
      expect(HomeFeed.assemble(home: [sec('x', [])]).isEmpty, isTrue);
    });

    test('spotlight prefers New in library; quick picks never repeat', () {
      final feed = HomeFeed.assemble(
        home: [
          sec('jump_back_in', [AlbumItem(album(1)), AlbumItem(album(2))]),
          sec('new_in_library', [AlbumItem(album(3))]),
        ],
        newest: [album(1), album(4), album(5)],
        mixes: [mix('daily-1')],
      );
      expect(feed.spotlight().map((a) => a.id), [3]);
      final picks = feed.quickPicks(7).map(itemKey).toList();
      expect(picks.toSet(), hasLength(picks.length));
      expect(picks.first, 'album:1');
      expect(picks, containsAll(['mix:daily-1', 'album:4', 'album:5']));
      expect(feed.quickPicks(2), hasLength(2));
    });
  });

  test('time of day', () {
    expect(dayPart(DateTime(2026, 1, 1, 3)), DayPart.night);
    expect(dayPart(DateTime(2026, 1, 1, 9)), DayPart.morning);
    expect(dayPart(DateTime(2026, 1, 1, 15)), DayPart.afternoon);
    expect(dayPart(DateTime(2026, 1, 1, 20)), DayPart.evening);
    expect(homeDate(DateTime(2026, 12, 10)), 'Thursday 10 December');
    expect(homeGreeting(DateTime(2026, 1, 1, 9), 'sam'), 'Good morning, sam');
    expect(homeGreeting(DateTime(2026, 1, 1, 9), null), 'Good morning');
  });
}
