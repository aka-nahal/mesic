// Playlists and the library when something goes wrong: undo after leaving the page, a failed
// "Add to playlist", and lists that failed while the server was unreachable.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/offline/offline_providers.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/router/routes.dart';
import 'package:mesic/core/widgets/widgets.dart';
import 'package:mesic/features/collections/library/library_state.dart';

import '../../helpers.dart';
import 'collections_harness.dart';

class _Offline extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool v) => state = v;
}

final _offline = NotifierProvider<_Offline, bool>(_Offline.new);

Map<String, Handler> _playlist() => {
  'GET playlists/5': (r) => (
    200,
    {
      'playlist': playlistJson(5),
      'tracks': [trackJson(1), trackJson(2), trackJson(3)],
    },
  ),
  'DELETE playlists/5/tracks': (r) => (204, null),
  'POST playlists/5/tracks': (r) => (204, null),
};

void main() {
  testWidgets('Undo puts the song back after leaving the playlist', (tester) async {
    final (container, adapter) = await pumpCollections(tester, routes: _playlist());
    final router = container.read(routerProvider);
    unawaited(router.push('/playlist/5'));
    await pumpFor(tester);
    await tester.tap(find.byTooltip('Edit songs'));
    await pumpFor(tester);
    await tester.tap(find.byTooltip('Remove from playlist').at(1));
    await pumpFor(tester, const Duration(milliseconds: 400));
    expect(adapter.count('DELETE playlists/5/tracks'), 1);
    router.pop();
    await pumpFor(tester);
    await tester.tap(find.text('Undo'));
    await pumpFor(tester);
    expect(tester.takeException(), isNull);
    final add = adapter.requests.lastWhere((r) => r.method == 'POST' && r.path == 'playlists/5/tracks');
    expect((add.data as Map)['track_ids'], [2]);
    expect((add.data as Map)['position'], 1);
    await pumpFor(tester, const Duration(seconds: 4));
  });

  testWidgets('Add to playlist: a failed list says so and can be retried', (tester) async {
    var up = false;
    await pumpCollections(
      tester,
      routes: {
        'GET playlists': (r) => up ? (200, [playlistJson(5)]) : (500, {'error': 'down'}),
      },
    );
    final context = shellNavigatorKey.currentContext!;
    unawaited(showAddToPlaylist(context, [track(1)]));
    await pumpFor(tester);
    expect(find.textContaining('No playlists yet'), findsNothing);
    up = true;
    await tester.tap(find.text('Try again').last);
    await pumpFor(tester);
    expect(find.text('Road trip'), findsWidgets);
    await pumpFor(tester, const Duration(seconds: 4));
  });

  testWidgets('Add to playlist: retrying after the songs failed makes one playlist, not two', (tester) async {
    var ok = false;
    final (_, adapter) = await pumpCollections(
      tester,
      routes: {
        'POST playlists': (r) => (200, playlistJson(9, name: 'Focus', tracks: 0)),
        'POST playlists/9/tracks': (r) => ok ? (204, null) : (500, {'error': 'down'}),
      },
    );
    final context = shellNavigatorKey.currentContext!;
    unawaited(showAddToPlaylist(context, [track(1)]));
    await pumpFor(tester);
    await tester.tap(find.text('New playlist').last);
    await pumpFor(tester);
    await tester.enterText(find.byType(TextField).last, 'Focus');
    await tester.pump();
    await tester.tap(find.text('Create'));
    await pumpFor(tester);
    expect(adapter.count('POST playlists/9/tracks'), 1);
    expect(find.text("Created Focus, but couldn't add the songs"), findsOneWidget);
    ok = true;
    await tester.tap(find.text('Create'));
    await pumpFor(tester);
    expect(adapter.count('POST playlists/9/tracks'), 2);
    expect(adapter.count('POST playlists'), 1);
    expect(find.text('Added to Focus'), findsOneWidget);
    await pumpFor(tester, const Duration(seconds: 4));
  });

  testWidgets('albums and artists that failed while offline load again once the server answers', (tester) async {
    var up = false;
    final (container, _) = await pumpCollections(
      tester,
      routes: {
        'GET albums': (r) => up ? (200, [albumJson(1)]) : (500, {'error': 'down'}),
        'GET artists': (r) => up ? (200, <Object>[]) : (500, {'error': 'down'}),
      },
      overrides: [offlineModeProvider.overrideWith((ref) => ref.watch(_offline))],
    );
    container.read(_offline.notifier).set(true);
    container.read(libraryViewProvider.notifier).update((v) => v.copyWith(tab: LibraryTab.albums));
    container.read(routerProvider).go(AppRoutes.library);
    await pumpFor(tester);
    expect(find.text('Try again'), findsOneWidget);
    up = true;
    container.read(_offline.notifier).set(false);
    await pumpFor(tester);
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Album 1'), findsOneWidget);
  });

  testWidgets('Search says when browsing could not load instead of staying blank', (tester) async {
    var up = false;
    final (container, _) = await pumpCollections(
      tester,
      size: const Size(400, 860),
      routes: {
        'GET albums': (r) => up ? (200, [albumJson(1)]) : (500, {'error': 'down'}),
      },
    );
    container.read(routerProvider).go(AppRoutes.search);
    await pumpFor(tester);
    up = true;
    await tester.tap(find.text('Try again'));
    await pumpFor(tester);
    expect(find.text('Browse by genre'), findsOneWidget);
  });
}
