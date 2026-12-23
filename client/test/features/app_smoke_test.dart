// End-to-end smoke tests of the real app widget tree against a fake server and audio engine.
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/app.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/shell/shell_state.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers.dart';

final _server = Uri.parse('http://music.test/');

FakeAdapter fakeServer() => FakeAdapter({
  'GET version': (r) => (200, {'version': '0.1.6', 'commit': null}),
  'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin'}),
  'GET home': (r) => (
    200,
    [
      {
        'id': 'new_in_library',
        'title': 'New in library',
        'items': [
          {'kind': 'album', ...albumJson(1)},
          {'kind': 'album', ...albumJson(2)},
        ],
      },
    ],
  ),
  'GET albums': (r) => (200, [albumJson(1), albumJson(2)]),
  'GET artists': (r) => (200, <Object>[]),
  'GET mixes': (r) => (200, <Object>[]),
  'GET playlists': (r) => (200, <Object>[]),
  'GET albums/1': (r) => (
    200,
    {
      'album': albumJson(1),
      'tracks': [trackJson(1), trackJson(2)],
    },
  ),
  'GET artists/7': (r) => (404, {'error': 'not here'}),
  'GET tracks/1/stream-url': (r) => (200, {'url': '/api/v1/stream/1?sig=x', 'expires_at': 4102444800}),
  'GET tracks/2/stream-url': (r) => (200, {'url': '/api/v1/stream/2?sig=x', 'expires_at': 4102444800}),
  'POST plays': (r) => (204, null),
});

Future<ProviderContainer> pumpApp(
  WidgetTester tester, {
  required Size size,
  bool signedIn = true,
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final adapter = fakeServer();
  final engine = FakeEngine();
  CoverImage.debugFetch = (_) async => Uint8List(0);
  addTearDown(() => CoverImage.debugFetch = null);

  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      sessionStoreProvider.overrideWithValue(MemorySessionStore()),
      initialSessionProvider.overrideWithValue(
        signedIn ? StoredSession(server: _server, tokens: TokenPair.fromJson(tokensJson())) : null,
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
      audioEngineProvider.overrideWithValue(engine),
      ...overrides,
    ],
    retry: (_, _) => null,
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MesicApp()));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return container;
}

/// Lets the shell's endless animations (shimmer, backdrops) tick without pumpAndSettle.
Future<void> pumpFor(WidgetTester tester, [Duration d = const Duration(milliseconds: 800)]) async {
  for (var t = Duration.zero; t < d; t += const Duration(milliseconds: 100)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('signed out: the onboarding asks for a server', (tester) async {
    await pumpApp(tester, size: const Size(400, 860), signedIn: false);
    expect(find.text('Connect to your server'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'music.test');
    await tester.tap(find.text('Continue'));
    await pumpFor(tester);
    expect(find.text('Sign in'), findsWidgets);
  });

  testWidgets('phone: home, album, play, mini player, now playing', (tester) async {
    final container = await pumpApp(tester, size: const Size(400, 860));
    await pumpFor(tester);
    expect(find.text('Home'), findsOneWidget, reason: 'bottom navigation');
    expect(find.text('Album 1'), findsWidgets);

    await tester.tap(find.text('Album 1').first);
    await pumpFor(tester);
    expect(find.text('Track 1'), findsOneWidget);

    await tester.tap(find.text('Track 2'));
    await pumpFor(tester);
    final s = container.read(playerProvider);
    expect(s.track?.id, 2);
    expect(s.playing, isTrue);
    expect(find.text('Track 2'), findsWidgets);

    container.read(nowPlayingPanelProvider.notifier).expand();
    await pumpFor(tester);
    expect(find.text('PLAYING FROM ALBUM'), findsOneWidget);
  });

  testWidgets('desktop: sidebar and player bar', (tester) async {
    await pumpApp(tester, size: const Size(1440, 900));
    await pumpFor(tester);
    expect(find.text('Liked Songs'), findsWidgets);
    expect(find.text('Group session'), findsOneWidget);
    expect(find.text('Nothing playing'), findsOneWidget);
    expect(find.text('Album 2'), findsWidgets);
  });
}
