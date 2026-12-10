// Unit tests for collection logic: selection, smart rules, playlist edits, sorting,
// history grouping, the A-Z index, popular ranking and the add-to-playlist helpers.
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/widgets/add_to_playlist.dart';
import 'package:mesic/core/widgets/playlist_artwork.dart';
import 'package:mesic/features/collections/artist/artist_state.dart';
import 'package:mesic/features/collections/history/history_state.dart';
import 'package:mesic/features/collections/library/library_state.dart';
import 'package:mesic/features/collections/liked/liked_state.dart';
import 'package:mesic/features/collections/playlist/playlist_state.dart';
import 'package:mesic/features/collections/playlist/smart_rules.dart';
import 'package:mesic/features/collections/widgets/track_selection.dart';

import '../../helpers.dart';

Track t(int id, {String title = '', String artist = 'Artist', String album = 'Album', int? no, String? cover}) =>
    Track.fromJson({
      ...trackJson(id, cover: cover),
      'title': title.isEmpty ? 'Track $id' : title,
      'artist': artist,
      'album': album,
      'track_no': no ?? id,
    });

Playlist pl(int id, {String name = 'P', int owner = 1, int count = 0, bool collab = false, Object? rules}) =>
    Playlist.fromJson({
      'id': id,
      'name': name,
      'owner_id': owner,
      'owner': 'u$owner',
      'track_count': count,
      'duration_ms': 0,
      'collaborative': collab,
      'smart_rules': rules,
    });

HistoryEntry h(int id, DateTime at, {bool skipped = false, int listened = 120000, int track = 1}) =>
    HistoryEntry.fromJson({
      'id': id,
      'played_at': at.millisecondsSinceEpoch ~/ 1000,
      'listened_ms': listened,
      'skipped': skipped,
      'device_name': 'Phone',
      'track': trackJson(track),
    });

void main() {
  group('TrackSelection', () {
    test('plain click is not a selection gesture', () {
      final s = TrackSelection();
      expect(s.click(2), isFalse);
      expect(s.isActive, isFalse);
    });

    test('ctrl toggles, shift selects a range from the anchor', () {
      final s = TrackSelection();
      expect(s.click(2, toggle: true), isTrue);
      expect(s.click(5, range: true), isTrue);
      expect(s.sorted, [2, 3, 4, 5]);
      s.click(3, toggle: true);
      expect(s.sorted, [2, 4, 5]);
      // Shift without ctrl replaces the selection with the new range from the anchor (3).
      s.click(1, range: true);
      expect(s.sorted, [1, 2, 3]);
    });

    test('ctrl+shift extends instead of replacing', () {
      final s = TrackSelection()..click(0, toggle: true);
      s.click(8, toggle: true);
      s.click(10, toggle: true, range: true);
      expect(s.sorted, [0, 8, 9, 10]);
    });

    test('touch mode: taps toggle until cleared', () {
      final s = TrackSelection()..begin(4);
      expect(s.touchMode, isTrue);
      expect(s.click(6), isTrue);
      expect(s.click(4), isTrue);
      expect(s.sorted, [6]);
      s.clear();
      expect(s.touchMode, isFalse);
      expect(s.click(6), isFalse);
    });

    test('select all, clamp and pick', () {
      final s = TrackSelection()..selectAll(5);
      expect(s.count, 5);
      s.clamp(3);
      expect(s.sorted, [0, 1, 2]);
      expect(s.pick(['a', 'b', 'c', 'd']), ['a', 'b', 'c']);
    });

    test('notifies listeners', () {
      final s = TrackSelection();
      var n = 0;
      s.addListener(() => n++);
      s.click(1, toggle: true);
      s.clear();
      s.clear(); // no-op
      expect(n, 2);
    });
  });

  group('smart rules', () {
    test('round-trips the server JSON', () {
      final json = {
        'match': 'any',
        'rules': [
          {'field': 'genre', 'op': 'contains', 'value': 'rock'},
          {
            'field': 'year',
            'op': 'between',
            'value': [1990, 1999],
          },
          {'field': 'liked', 'op': 'eq', 'value': false},
          {'field': 'last_played', 'op': 'not_in_last_days', 'value': 30},
        ],
        'limit': 50,
        'sort': 'play_count',
        'order': 'desc',
      };
      expect(RulesForm.fromJson(json).toJson(), json);
    });

    test('drops unknown fields and defaults sensibly', () {
      final f = RulesForm.fromJson({
        'rules': [
          {'field': 'mood', 'op': 'eq', 'value': 'happy'},
        ],
        'sort': 'nonsense',
      });
      expect(f.rows.single.field, 'genre');
      expect(f.match, 'all');
      expect(f.sort, '');
      expect(RulesForm.fromJson(null).rows, hasLength(1));
    });

    test('validates rows with readable messages', () {
      final f = RulesForm(rows: [RuleRow.fresh('artist')]);
      expect(() => f.toJson(), throwsA(isA<FormatException>().having((e) => e.message, 'm', 'Rule 1: enter a value')));
      f.rows = [RuleRow(field: 'year', op: 'between', value: '2010', value2: 'x')];
      expect(() => f.toJson(), throwsA(isA<FormatException>()));
      f.rows = [RuleRow(field: 'year', op: 'between', value: '2010', value2: '2000')];
      expect((f.toJson()['rules'] as List).single, {
        'field': 'year',
        'op': 'between',
        'value': [2000, 2010],
      });
      f.rows = [RuleRow(field: 'added_at', op: 'in_last_days', value: '-3')];
      expect(() => f.toJson(), throwsA(isA<FormatException>()));
      f.rows = [RuleRow.fresh('liked')];
      f.limit = '9000';
      expect(() => f.toJson(), throwsA(isA<FormatException>().having((e) => e.message, 'm', contains('Limit'))));
      f.limit = '';
      expect(f.toJson(), {
        'match': 'all',
        'rules': [
          {'field': 'liked', 'op': 'eq', 'value': true},
        ],
      });
    });

    test('changing a field resets operator and value', () {
      final r = RuleRow.fresh('added_at');
      expect(r.op, 'in_last_days');
      expect(RuleRow.fresh('liked').value, 'true');
    });

    test('describes rules for the playlist header', () {
      expect(
        describeRules({
          'match': 'all',
          'rules': [
            {'field': 'genre', 'op': 'contains', 'value': 'jazz'},
            {'field': 'added_at', 'op': 'in_last_days', 'value': 30},
          ],
        }),
        'Genre contains jazz · Added in the last 30 days',
      );
    });
  });

  group('playlist edits', () {
    test('moved() follows the server reorder semantics', () {
      expect(moved([0, 1, 2, 3], 0, 2), [1, 2, 0, 3]);
      expect(moved([0, 1, 2, 3], 3, 0), [3, 0, 1, 2]);
    });

    test('playlistWith recomputes counts', () {
      final p = playlistWith(pl(1, count: 9), tracks: [track(1, durationMs: 1000), track(2, durationMs: 2500)]);
      expect(p.trackCount, 2);
      expect(p.durationMs, 3500);
      expect(playlistWith(p, name: 'New').name, 'New');
    });

    test('smart shuffle preference is per playlist', () {
      expect(readSmartShuffle({'5': true, '6': false}, 5), isTrue);
      expect(readSmartShuffle({'5': true}, 6), isFalse);
      expect(readSmartShuffle(null, 5), isFalse);
    });

    test('collage covers are the first four distinct', () {
      final tracks = [
        for (final (i, c) in [(1, 'a'), (2, 'a'), (3, null), (4, 'b'), (5, 'c'), (6, 'd'), (7, 'e')]) t(i, cover: c),
      ];
      expect(coverIdsOf(tracks), ['a', 'b', 'c', 'd']);
    });
  });

  group('add to playlist', () {
    test('only editable, non-smart playlists are offered', () {
      final all = [
        pl(1),
        pl(2, owner: 9),
        pl(3, owner: 9, collab: true),
        pl(4, rules: {'rules': <Object>[]}),
      ];
      expect([for (final p in editablePlaylists(all, 1)) p.id], [1, 3]);
    });

    test('missingTracks skips what is already there', () {
      expect(
        [
          for (final x in missingTracks([t(1), t(2), t(3)], [t(2)])) x.id,
        ],
        [1, 3],
      );
      expect(missingTracks([t(2)], [t(2)]), isEmpty);
    });
  });

  group('liked songs', () {
    test('session unlikes hide songs right away', () {
      final list = [t(1), t(2), t(3)];
      expect(
        [
          for (final x in visibleLiked(list, {2: false, 9: true})) x.id,
        ],
        [1, 3],
      );
    });

    test('sorts are stable and case-insensitive', () {
      final list = [t(1, title: 'beta', artist: 'Zed'), t(2, title: 'Alpha', artist: 'abba'), t(3, title: 'alpha')];
      expect([for (final x in sortTracks(list, TrackSort.title)) x.id], [2, 3, 1]);
      expect([for (final x in sortTracks(list, TrackSort.artist)) x.id], [2, 3, 1]);
      expect(sortTracks(list, TrackSort.recent), same(list));
    });

    test('filter matches every word across title, artist and album', () {
      final list = [t(1, title: 'Blue Monday', artist: 'New Order'), t(2, title: 'Blue', artist: 'Joni')];
      expect([for (final x in filterTracks(list, 'blue order')) x.id], [1]);
      expect(filterTracks(list, '  '), hasLength(2));
    });
  });

  group('history', () {
    final now = DateTime(2026, 12, 10, 15);

    test('day labels', () {
      expect(dayLabel(DateTime(2026, 12, 10, 1), now), 'Today');
      expect(dayLabel(DateTime(2026, 12, 9, 23), now), 'Yesterday');
      expect(dayLabel(DateTime(2026, 12, 7), now), 'Monday');
      expect(dayLabel(DateTime(2026, 11, 30), now), 'Monday, Nov 30');
      expect(dayLabel(DateTime(2025, 12, 9), now), 'Tue, Dec 9, 2025');
    });

    test('groups by local day with summaries and flat indexes', () {
      final entries = [
        h(5, DateTime(2026, 12, 10, 14)),
        h(4, DateTime(2026, 12, 10, 9), skipped: true, listened: 4000),
        h(3, DateTime(2026, 12, 9, 22)),
        h(2, DateTime(2026, 12, 1, 8)),
      ];
      final days = groupByDay(entries, now: now);
      expect([for (final d in days) d.label], ['Today', 'Yesterday', 'Tuesday, Dec 1']);
      expect(days[0].entries, hasLength(2));
      expect(days[0].plays, 1);
      expect(days[0].listenedMs, 124000);
      expect([for (final d in days) d.start], [0, 2, 3]);
      expect(groupByDay(const []), isEmpty);
    });

    test('pages merge without duplicates', () {
      final a = [h(3, now), h(2, now)];
      final b = [h(2, now), h(1, now)];
      expect([for (final e in mergePages(a, b)) e.id], [3, 2, 1]);
    });

    test('clock time', () => expect(clockTime(DateTime(2026, 1, 1, 7, 5)), '07:05'));
  });

  group('library', () {
    test('fetchAll pages until a short page', () async {
      final calls = <(int, int)>[];
      final all = await fetchAll((limit, offset) async {
        calls.add((limit, offset));
        return List.generate(offset < 4 ? 2 : 1, (i) => offset + i);
      }, pageSize: 2);
      expect(all, [0, 1, 2, 3, 4]);
      expect(calls, [(2, 0), (2, 2), (2, 4)]);
    });

    test('artist sort ignores a leading "The"', () {
      final list = [
        Artist.fromJson({'id': 1, 'name': 'The Zombies', 'album_count': 1}),
        Artist.fromJson({'id': 2, 'name': 'Abba', 'album_count': 5}),
        Artist.fromJson({'id': 3, 'name': 'the Beatles', 'album_count': 3}),
      ];
      expect([for (final a in sortArtists(list, ArtistSort.name)) a.id], [2, 3, 1]);
      expect([for (final a in sortArtists(list, ArtistSort.albums)) a.id], [2, 3, 1]);
      expect([for (final a in sortArtists(list, ArtistSort.name, query: 'beat')) a.id], [3]);
    });

    test('album sorts keep server order on ties', () {
      final list = [
        Album.fromJson({...albumJson(1), 'title': 'b', 'year': 2001, 'artist': 'X'}),
        Album.fromJson({...albumJson(2), 'title': 'a', 'year': 2010, 'artist': 'X'}),
        Album.fromJson({...albumJson(3), 'title': 'c', 'year': 2001, 'artist': 'A'}),
      ];
      expect([for (final a in sortAlbums(list, AlbumSort.recent)) a.id], [1, 2, 3]);
      expect([for (final a in sortAlbums(list, AlbumSort.name)) a.id], [2, 1, 3]);
      expect([for (final a in sortAlbums(list, AlbumSort.year)) a.id], [2, 1, 3]);
      expect([for (final a in sortAlbums(list, AlbumSort.artist)) a.id], [3, 2, 1]);
    });

    test('playlist sorts', () {
      final list = [pl(1, name: 'b', count: 1), pl(2, name: 'a', owner: 2, count: 5), pl(3, name: 'c', count: 5)];
      expect([for (final p in sortPlaylists(list, PlaylistSort.name, 1)) p.id], [2, 1, 3]);
      expect([for (final p in sortPlaylists(list, PlaylistSort.songs, 1)) p.id], [2, 3, 1]);
      expect([for (final p in sortPlaylists(list, PlaylistSort.mine, 1)) p.id], [1, 3, 2]);
    });

    test('A-Z index folds accents and jumps to the nearest letter', () {
      expect(indexLetter('Édith Piaf'), 'E');
      expect(indexLetter('The Who'), 'W');
      expect(indexLetter('2Pac'), '#');
      final idx = letterIndex(['2Pac', 'Abba', 'Air', 'Bjork', 'Muse']);
      expect(idx, {'#': 0, 'A': 1, 'B': 3, 'M': 4});
      expect(jumpIndex(idx, 'C'), 4);
      expect(jumpIndex(idx, 'Z'), 4);
      expect(jumpIndex(idx, 'A'), 1);
      expect(jumpIndex(const {}, 'A'), isNull);
    });

    test('view settings survive a JSON round trip', () {
      const v = LibraryView(
        tab: LibraryTab.artists,
        albumSort: AlbumSort.year,
        artistSort: ArtistSort.albums,
        grid: {LibraryTab.playlists},
      );
      final back = LibraryView.fromJson(v.toJson());
      expect(back.tab, LibraryTab.artists);
      expect(back.albumSort, AlbumSort.year);
      expect(back.artistSort, ArtistSort.albums);
      expect(back.isGrid(LibraryTab.playlists), isTrue);
      expect(back.isGrid(LibraryTab.albums), isFalse);
      expect(LibraryView.fromJson({'tab': 'bogus'}).tab, LibraryTab.playlists);
    });
  });

  group('artist', () {
    test('popular ranks your plays, then likes, then opening tracks', () {
      final tracks = [t(1, no: 5), t(2, no: 1), t(3, no: 2), t(4, no: 1), t(2, no: 1)];
      final ranked = rankPopular(tracks, {3: 2}, (x) => x.id == 1, take: 4);
      expect([for (final x in ranked) x.id], [3, 1, 2, 4]);
    });

    test('play counts ignore skips', () {
      final now = DateTime(2026);
      expect(playCounts([h(1, now, track: 4), h(2, now, track: 4), h(3, now, track: 5, skipped: true)]), {4: 2});
    });

    test('singles and EPs vs albums', () {
      Album a(int n, int minutes) =>
          Album.fromJson({...albumJson(1), 'track_count': n, 'duration_ms': minutes * 60000});
      expect(releaseKind(a(1, 4)), ReleaseKind.single);
      expect(releaseLabel(a(2, 8)), 'Single');
      expect(releaseLabel(a(5, 20)), 'EP');
      expect(releaseLabel(a(5, 40)), 'Album');
      expect(releaseLabel(a(12, 50)), 'Album');
    });

    test('appears on: other albums with the artist', () {
      final tracks = [
        Track.fromJson({...trackJson(1, albumId: 10), 'artist_id': 7}),
        Track.fromJson({...trackJson(2, albumId: 11), 'artist_id': 7}),
        Track.fromJson({...trackJson(3, albumId: 11), 'artist_id': 7}),
        Track.fromJson({...trackJson(4, albumId: 12), 'artist_id': 8}),
      ];
      expect(
        [
          for (final a in appearsOn(tracks, 7, {10})) a.id,
        ],
        [11],
      );
    });
  });
}
