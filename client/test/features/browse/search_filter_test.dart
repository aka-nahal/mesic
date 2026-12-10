// Search filters fall back to All when they have nothing to show, never strand the user
// without pills, and reset when the field is cleared or the page is left; genres page
// through every album.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/router/routes.dart';
import 'package:mesic/features/browse/search_state.dart';

import '../../helpers.dart';
import 'browse_app.dart';

Json _results({bool songs = false, bool playlists = false}) => {
  'top': null,
  'tracks': [if (songs) trackJson(1)],
  'artists': <Object>[],
  'albums': <Object>[],
  'playlists': [
    if (playlists)
      {
        'id': 5,
        'name': 'Workout',
        'owner_id': 1,
        'owner': 'admin',
        'track_count': 3,
        'duration_ms': 600000,
        'collaborative': false,
        'smart_rules': null,
        'cover_id': null,
      },
  ],
};

void main() {
  testWidgets('a filter with no results for the new query falls back to All', (tester) async {
    final app = await pumpBrowseApp(
      tester,
      size: const Size(1440, 900),
      routes: {
        'GET search': (r) => (200, r.queryParameters['q'] == 'run' ? _results(songs: true) : _results(playlists: true)),
      },
    );
    final search = app.container.read(searchProvider.notifier);
    app.container.read(routerProvider).go(AppRoutes.search);
    await pumpFor(tester);

    await tester.enterText(find.byType(TextField), 'run');
    await pumpFor(tester);
    // "See all" songs: only All + Songs exist, but with a filter on the pills must show.
    search.setFilter(SearchFilter.songs);
    await pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.text('All'), findsOneWidget, reason: 'the way back to All');

    await tester.enterText(find.byType(TextField), 'Workout');
    await pumpFor(tester);
    expect(app.container.read(searchProvider).filter, SearchFilter.all);
    expect(find.text('Workout'), findsWidgets);
    expect(find.textContaining('No songs'), findsNothing);

    // Clearing the field resets the filter.
    search.setFilter(SearchFilter.playlists);
    await tester.enterText(find.byType(TextField), '');
    await pumpFor(tester, const Duration(milliseconds: 300));
    expect(app.container.read(searchProvider).filter, SearchFilter.all);

    // Leaving the page resets it too (the query is kept).
    await tester.enterText(find.byType(TextField), 'Workout');
    await pumpFor(tester);
    search.setFilter(SearchFilter.playlists);
    await pumpFor(tester, const Duration(milliseconds: 300));
    app.container.read(routerProvider).go(AppRoutes.home);
    await pumpFor(tester);
    expect(app.container.read(searchProvider).filter, SearchFilter.all);
    expect(app.container.read(searchProvider).query, 'Workout');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpFor(tester, const Duration(seconds: 3));
  });

  test('genres are built from every album, paged past the server cap', () async {
    final offsets = <String?>[];
    var maxLimit = 0;
    final adapter = FakeAdapter({
      'GET albums': (r) {
        offsets.add(r.queryParameters['offset']?.toString());
        final offset = int.parse('${r.queryParameters['offset'] ?? 0}');
        final limit = int.parse('${r.queryParameters['limit']}');
        if (limit > maxLimit) maxLimit = limit;
        const total = 620;
        final n = (total - offset).clamp(0, limit);
        return (
          200,
          [
            for (var i = 0; i < n; i++) {...albumJson(offset + i + 1), 'genre': (offset + i) >= 600 ? 'Jazz' : 'Rock'},
          ],
        );
      },
    });
    final container = ProviderContainer(
      overrides: [apiProvider.overrideWithValue(MesicApi(server: Uri.parse('http://music.test/'), adapter: adapter))],
    );
    addTearDown(container.dispose);
    final sub = container.listen(genresProvider, (_, _) {});
    addTearDown(sub.close);
    final genres = await container.read(genresProvider.future);
    expect(offsets, ['0', '500']);
    expect(maxLimit, lessThanOrEqualTo(500), reason: 'the server caps a page at 500');
    expect(genres.map((g) => g.name), containsAll(['Rock', 'Jazz']));
  });
}
