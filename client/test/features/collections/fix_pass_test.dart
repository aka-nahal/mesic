// Regression tests for navigation, play context, collation and layout faults.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/widgets/widgets.dart' show PlayButton;
import 'package:mesic/features/browse/home_screen.dart';
import 'package:mesic/features/collections/library/library_state.dart';
import 'package:mesic/features/collections/playlist_screen.dart';

import '../../helpers.dart';
import 'collections_harness.dart';

Map<String, Handler> _playlist() => {
  'GET playlists/5': (r) => (
    200,
    {
      'playlist': playlistJson(5),
      'tracks': [trackJson(1), trackJson(2), trackJson(3)],
    },
  ),
};

/// The big Play button of a collection hero (56 px).
PlayButton _heroPlay(WidgetTester tester) =>
    tester.widgetList<PlayButton>(find.byType(PlayButton)).firstWhere((b) => b.size == 56);

void main() {
  testWidgets('pushing the same page twice keeps distinct page keys (no navigator assert)', (tester) async {
    final (container, _) = await pumpCollections(tester, routes: _playlist());
    final router = container.read(routerProvider);
    unawaited(router.push('/playlist/5'));
    await pumpFor(tester);
    unawaited(router.push('/playlist/5'));
    await pumpFor(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(PlaylistScreen, skipOffstage: false), findsNWidgets(2));
    router.pop();
    await pumpFor(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(PlaylistScreen), findsOneWidget);
    expect(find.text('Road trip'), findsWidgets);
  });

  testWidgets('Play on a playlist starts it even when the current song (from Liked) is in it', (tester) async {
    final (container, _) = await pumpCollections(tester, routes: _playlist());
    final player = container.read(playerProvider.notifier);
    unawaited(player.playTracks([Track.fromJson(trackJson(1))], from: PlayContext.liked));
    await pumpFor(tester);
    expect(container.read(playingFromProvider(PlayContext.liked)), isTrue);

    unawaited(container.read(routerProvider).push('/playlist/5'));
    await pumpFor(tester);
    expect(_heroPlay(tester).playing, isFalse, reason: 'the queue came from Liked Songs');

    _heroPlay(tester).onPressed!();
    await pumpFor(tester);
    expect(container.read(playContextProvider), PlayContext.playlist(5));
    expect(container.read(playerProvider).queue.length, 3);
    expect(_heroPlay(tester).playing, isTrue);

    // A queue without a source (a single song) marks no collection as playing.
    unawaited(player.playTracks([Track.fromJson(trackJson(2))]));
    await pumpFor(tester);
    expect(container.read(playingFromProvider(PlayContext.playlist(5))), isFalse);
    await pumpFor(tester, const Duration(seconds: 3));
  });

  testWidgets('desktop player bar fits at 900 px with a song loaded', (tester) async {
    final (container, _) = await pumpCollections(tester, routes: {}, size: const Size(900, 900));
    unawaited(container.read(playerProvider.notifier).playTracks([Track.fromJson(trackJson(1))]));
    await pumpFor(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('crossing the phone/desktop breakpoint keeps the page and its scroll view', (tester) async {
    final (_, adapter) = await pumpCollections(tester, routes: {});
    Element scrollOf() =>
        find.descendant(of: find.byType(HomeScreen), matching: find.byType(CustomScrollView)).evaluate().first;
    final home = find.byType(HomeScreen).evaluate().first;
    final scroll = scrollOf();
    final fetches = adapter.count('GET home');
    tester.view.physicalSize = const Size(400, 860);
    await pumpFor(tester);
    expect(identical(find.byType(HomeScreen).evaluate().first, home), isTrue);
    expect(identical(scrollOf(), scroll), isTrue);
    tester.view.physicalSize = const Size(1440, 900);
    await pumpFor(tester);
    expect(identical(scrollOf(), scroll), isTrue);
    expect(adapter.count('GET home'), fetches);
  });

  test('A-Z sorts and the scrubber index agree ("The ", accents, symbols)', () {
    Album album(int id, String title) => Album.fromJson({...albumJson(id), 'title': title});
    final albums = [
      album(1, 'Zebra'),
      album(2, 'The Apples'),
      album(3, 'Émile'),
      album(4, 'beta'),
      album(5, '99 Problems'),
      album(6, 'Echo'),
      album(7, '¡Hola!'),
    ];
    final sorted = sortAlbums(albums, AlbumSort.name).map((a) => a.title).toList();
    expect(sorted, ['99 Problems', '¡Hola!', 'The Apples', 'beta', 'Echo', 'Émile', 'Zebra']);
    // Every letter's rows are contiguous and in alphabet order, so a jump lands on its first row.
    final letters = sorted.map(indexLetter).toList();
    final order = letters.map(alphabet.indexOf).toList();
    expect(order, [...order]..sort());
    final index = letterIndex(sorted);
    for (final e in index.entries) {
      expect(letters[e.value], e.key);
      expect(letters.indexOf(e.key), e.value);
    }

    Playlist pl(int id, String name) => Playlist.fromJson({...playlistJson(id), 'name': name});
    final pls = sortPlaylists([pl(1, 'The Zoo'), pl(2, 'Ölfarbe'), pl(3, 'apple')], PlaylistSort.name, 1);
    expect(pls.map((p) => p.name), ['apple', 'Ölfarbe', 'The Zoo']);
  });
}
