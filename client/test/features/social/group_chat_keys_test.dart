// Typing in the group chat inside the real shell: after Enter sends, the field keeps the focus,
// and keys that are global shortcuts elsewhere (Space, arrows, "/", Ctrl+L) stay in the field.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/app.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/features/social/group/group_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

GroupState _state() => GroupState.fromJson({
  'code': 'ABC123',
  'mode': 'listen_together',
  'locked': false,
  'members': [
    {'id': 'm1', 'name': 'admin', 'user_id': 1, 'is_host': true, 'is_guest': false, 'joined_at': 0},
  ],
  'permissions': {'add': 'everyone', 'skip': 'everyone', 'reorder': 'host_only', 'play_pause': 'everyone'},
  'state': 'paused',
  'position_ms': 0,
  'server_time_ms': 0,
});

class _Group extends GroupController {
  final sent = <String>[];
  @override
  GroupSession build() => GroupSession(code: 'ABC123', st: _state(), memberId: 'm1');
  @override
  void sendChat(String text) => sent.add(text);
}

void main() {
  testWidgets('desktop shell: chat keeps focus after Enter and global shortcuts never fire while typing', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    CoverImage.debugFetch = (_) async => Uint8List(0);
    addTearDown(() => CoverImage.debugFetch = null);
    final group = _Group();
    final adapter = FakeAdapter({
      'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin'}),
      'GET playlists': (r) => (200, <Object>[]),
      'GET tracks/1/stream-url': (r) => (200, {'url': '/api/v1/stream/1?sig=x', 'expires_at': 4102444800}),
      'POST plays': (r) => (204, null),
    });
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
        initialSessionProvider.overrideWithValue(
          StoredSession(server: Uri.parse('http://music.test/'), tokens: TokenPair.fromJson(tokensJson())),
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
        groupProvider.overrideWith(() => group),
      ],
      retry: (_, _) => null,
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MesicApp()));
    container.read(routerProvider).go('/group');
    Future<void> frames([int n = 6]) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await frames();
    final field = find.widgetWithText(TextField, 'Message everyone');
    expect(field, findsOneWidget);
    String location() => container.read(routerProvider).routerDelegate.currentConfiguration.uri.toString();
    final volume = container.read(playerProvider).volume;

    await tester.ensureVisible(field);
    await frames(2);
    await tester.tap(field);
    await tester.enterText(field, 'hello');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await frames(2);
    expect(group.sent, ['hello']);

    // Still focused: shortcut keys go to the field, not to the player or the router.
    bool typing() {
      final ctx = FocusManager.instance.primaryFocus?.context;
      return ctx != null && (ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null);
    }

    expect(typing(), isTrue, reason: 'focus stays in the chat field after Enter');
    for (final key in [
      LogicalKeyboardKey.space,
      LogicalKeyboardKey.slash,
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowRight,
    ]) {
      await tester.sendKeyEvent(key);
    }
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames(2);
    // No shortcut ran: no search page, no play, no volume change, no like.
    expect(location(), '/group');
    expect(container.read(playerProvider).playing, isFalse);
    expect(container.read(playerProvider).volume, volume);
    expect(adapter.requests.where((r) => r.method == 'PUT' || r.uri.path.contains('like')), isEmpty);
    expect(typing(), isTrue);

    // The next message goes out without clicking the field again.
    await tester.enterText(field, 'again');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await frames(2);
    expect(group.sent, ['hello', 'again']);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 5));
  });
}
