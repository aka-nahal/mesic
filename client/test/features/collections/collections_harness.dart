// Pumps the real app against a scriptable fake server for collection screen tests.
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Size;
import 'package:mesic/app.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

final _server = Uri.parse('http://music.test/');

Json playlistJson(int id, {String name = 'Road trip', int ownerId = 1, int tracks = 3, Object? rules}) => {
  'id': id,
  'name': name,
  'owner_id': ownerId,
  'owner': ownerId == 1 ? 'admin' : 'someone',
  'track_count': tracks,
  'duration_ms': tracks * 200000,
  'collaborative': false,
  'smart_rules': rules,
  'cover_id': null,
};

/// Routes every collection screen needs; tests add or override entries.
Map<String, Handler> baseRoutes() => {
  'GET version': (r) => (200, {'version': '0.2.0', 'commit': null}),
  'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin'}),
  'GET home': (r) => (200, <Object>[]),
  'GET albums': (r) => (200, [albumJson(1), albumJson(2)]),
  'GET artists': (r) => (200, <Object>[]),
  'GET mixes': (r) => (200, <Object>[]),
  'GET playlists': (r) => (200, [playlistJson(5)]),
  'GET me/albums': (r) => (200, <Object>[]),
  'GET me/artists': (r) => (200, <Object>[]),
  'GET me/liked': (r) => (200, <Object>[]),
  'GET me/history': (r) => (200, <Object>[]),
  'POST plays': (r) => (204, null),
  for (final id in [1, 2, 3, 4])
    'GET tracks/$id/stream-url': (r) => (200, {'url': '/api/v1/stream/$id?sig=x', 'expires_at': 4102444800}),
};

Future<(ProviderContainer, FakeAdapter)> pumpCollections(
  WidgetTester tester, {
  required Map<String, Handler> routes,
  Size size = const Size(1440, 900),
  Map<String, Object> prefs = const {},
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues(prefs);
  final sp = await SharedPreferences.getInstance();
  final adapter = FakeAdapter({...baseRoutes(), ...routes});
  CoverImage.debugFetch = (_) async => Uint8List(0);
  addTearDown(() => CoverImage.debugFetch = null);
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(sp),
      sessionStoreProvider.overrideWithValue(MemorySessionStore()),
      initialSessionProvider.overrideWithValue(
        StoredSession(server: _server, tokens: TokenPair.fromJson(tokensJson())),
      ),
      apiFactoryProvider.overrideWithValue(
        ({required server, tokens, onTokens, onSessionExpired}) => MesicApi(
          server: server,
          tokens: tokens,
          onTokens: onTokens,
          onSessionExpired: onSessionExpired,
          adapter: adapter,
        ),
      ),
      audioEngineProvider.overrideWithValue(FakeEngine()),
      ...overrides,
    ],
    retry: (_, _) => null,
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MesicApp()));
  await pumpFor(tester, const Duration(milliseconds: 600));
  return (container, adapter);
}

/// Lets endless animations tick without pumpAndSettle.
Future<void> pumpFor(WidgetTester tester, [Duration d = const Duration(milliseconds: 800)]) async {
  for (var t = Duration.zero; t < d; t += const Duration(milliseconds: 100)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
