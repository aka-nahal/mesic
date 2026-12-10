// Joining a group session without an account: the guest join page (server, name, "Join as
// guest", servers without guests, full sessions), the guest's limited app (join and group
// screens only, streams with the guest pass) and the way back to sign-in when it ends.
import 'dart:async';
import 'dart:convert';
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
import 'package:mesic/core/realtime/realtime_providers.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/shell/sidebar.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/core/widgets/widgets.dart';
import 'package:mesic/features/social/group/group_controller.dart';
import 'package:mesic/features/social/guest/guest_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

int _now() => DateTime.now().millisecondsSinceEpoch;

Map<String, dynamic> _state() => {
  'code': 'ABC123',
  'mode': 'listen_together',
  'locked': false,
  'members': [
    {'id': 'u1', 'name': 'admin', 'user_id': 1, 'is_host': true, 'is_guest': false, 'joined_at': 1, 'connected': true},
    {'id': 'gx', 'name': 'Sam (guest)', 'is_host': false, 'is_guest': true, 'joined_at': 2, 'connected': true},
  ],
  'permissions': {
    'add': 'everyone',
    'skip': 'vote',
    'reorder': 'vote',
    'play_pause': 'vote',
    'max_queued_per_member': 10,
    'fair_queue': true,
    'guests_can_control': false,
  },
  'now_playing': {
    'item_id': 'i1',
    'track_id': 1,
    'added_by': 'u1',
    'added_by_name': 'admin',
    'votes': 0,
    'duration_ms': 180000,
  },
  'state': 'playing',
  'position_ms': 1000,
  'server_time_ms': _now(),
  'queue': <Object>[],
  'skip_votes': 0,
};

Map<String, dynamic> _lookup({bool guests = true, bool full = false}) => {
  'code': 'ABC123',
  'mode': 'listen_together',
  'host': 'admin',
  'member_count': full ? 5 : 1,
  'max_members': 5,
  'locked': false,
  'full': full,
  'guest_join_enabled': guests,
};

FakeAdapter _adapter({bool guests = true, bool full = false, List<Object?>? guestBodies}) => FakeAdapter({
  'GET group/ABC123': (r) => (200, _lookup(guests: guests, full: full)),
  'POST group/ABC123/guest': (r) {
    guestBodies?.add(r.data);
    return (200, {'token': 'gtok', 'expires_at': _now() ~/ 1000 + 3600, 'member_id': 'gx', 'state': _state()});
  },
  'GET group/ABC123/tracks/1': (r) => (200, trackJson(1, durationMs: 180000)),
  'GET group/ABC123/stream-url/1': (r) => (200, {'url': '/api/v1/stream/1?sig=g', 'expires_at': 4102444800}),
  'POST group/ABC123/leave': (r) => (200, {'ok': true}),
});

List<Override> _overrides(SharedPreferences prefs, FakeAdapter adapter, FakeEngine engine) => [
  sharedPreferencesProvider.overrideWithValue(prefs),
  sessionStoreProvider.overrideWithValue(MemorySessionStore()),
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
];

Future<ProviderContainer> _pump(WidgetTester tester, FakeAdapter adapter, {Size size = const Size(1800, 1000)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  CoverImage.debugFetch = (_) async => Uint8List(0);
  addTearDown(() => CoverImage.debugFetch = null);
  final c = ProviderContainer(overrides: _overrides(prefs, adapter, FakeEngine()), retry: (_, _) => null);
  addTearDown(c.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MesicApp()));
  await _settle(tester);
  return c;
}

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

String _path(ProviderContainer c) => c.read(routerProvider).routerDelegate.currentConfiguration.uri.path;

const _invite = '/join/ABC123?server=http%3A%2F%2Fmusic.test';

void main() {
  testWidgets('signed out: an invite opens the guest page; join as guest; only group screens; back to sign-in', (
    tester,
  ) async {
    final bodies = <Object?>[];
    final adapter = _adapter(guestBodies: bodies);
    final c = await _pump(tester, adapter);
    expect(_path(c), '/login');

    c.read(routerProvider).go(_invite);
    await _settle(tester, 12);
    expect(_path(c), '/join/ABC123', reason: 'invites open without an account');
    expect(find.text('admin invited you'), findsOneWidget);
    expect(find.text('http://music.test'), findsOneWidget);
    expect(find.text('Not now'), findsOneWidget);
    expect(find.byType(Sidebar), findsNothing);
    final join = find.widgetWithText(MesicButton, 'Join as guest');
    expect(tester.widget<MesicButton>(join).onPressed, isNull, reason: 'a name first');

    await tester.enterText(find.byKey(const ValueKey('guest-name')), 'Sam${'x' * 40}');
    await tester.pump();
    final typed = tester.widget<TextField>(find.byKey(const ValueKey('guest-name'))).controller!.text;
    expect(typed.length, 32, reason: 'names are at most 32 characters');
    await tester.enterText(find.byKey(const ValueKey('guest-name')), 'Sam');
    await tester.pump();
    await tester.tap(find.text('Join as guest'));
    await _settle(tester, 12);

    expect(bodies.single, {'name': 'Sam'});
    final s = c.read(sessionProvider);
    expect(s.isGuest, isTrue);
    expect(s.isSignedIn, isFalse);
    expect(s.guest?.code, 'ABC123');
    expect(_path(c), '/group');
    expect(c.read(groupProvider).active, isTrue);
    expect(find.byType(GuestShell), findsOneWidget);
    expect(find.byType(Sidebar), findsNothing);
    expect(find.text('GUEST'), findsOneWidget);
    expect(find.text('Add songs'), findsNothing, reason: 'guests have no library to add from');

    // Session requests carry the guest pass; nothing account-only is asked for.
    final track = adapter.requests.firstWhere((r) => r.uri.path.endsWith('group/ABC123/tracks/1'));
    expect(track.headers['authorization'], 'Bearer gtok');
    final guestReq = adapter.requests.firstWhere((r) => r.uri.path.endsWith('group/ABC123/guest'));
    expect(guestReq.headers['authorization'], isNull);
    for (final r in adapter.requests) {
      expect(
        r.uri.path,
        isNot(anyOf(endsWith('/me'), endsWith('/devices'), endsWith('/playlists'), endsWith('/home'))),
      );
    }

    // Anything else leads back to the session.
    for (final other in ['/library', '/', '/settings', '/login', '/friends']) {
      c.read(routerProvider).go(other);
      await _settle(tester, 4);
      expect(_path(c), '/group', reason: other);
    }

    // Leaving ends the guest pass: back at sign-in.
    unawaited(c.read(groupProvider.notifier).leave());
    await _settle(tester, 20);
    expect(c.read(sessionProvider).isGuest, isFalse);
    expect(_path(c), '/login');
    expect(adapter.count('POST group/ABC123/leave'), 1);
    expect(find.byType(GuestShell), findsNothing);
    await _settle(tester, 40);
  });

  testWidgets('a server without guests says so and links to sign-in', (tester) async {
    final c = await _pump(tester, _adapter(guests: false));
    c.read(routerProvider).go(_invite);
    await _settle(tester, 12);
    expect(find.text('This server doesn’t allow guests. Sign in to join.'), findsOneWidget);
    expect(find.text('Join as guest'), findsNothing);
    await tester.tap(find.text('Sign in'));
    await _settle(tester, 12);
    final uri = c.read(routerProvider).routerDelegate.currentConfiguration.uri;
    expect(uri.path, '/login');
    expect(uri.queryParameters['from'], '/join/ABC123');
    await _settle(tester, 40);
  });

  testWidgets('a full session disables Join as guest; Not now goes to sign-in', (tester) async {
    final c = await _pump(tester, _adapter(full: true), size: const Size(400, 860));
    c.read(routerProvider).go(_invite);
    await _settle(tester, 12);
    expect(find.text('This session is full.'), findsOneWidget);
    final join = find.widgetWithText(MesicButton, 'Join as guest');
    expect(tester.widget<MesicButton>(join).onPressed, isNull);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
    await _settle(tester, 4);
    await tester.tap(find.text('Not now'));
    await _settle(tester, 12);
    expect(_path(c), '/login');
    await _settle(tester, 40);
  });

  testWidgets('an invite without a server asks for one first', (tester) async {
    final adapter = _adapter();
    final c = await _pump(tester, adapter);
    c.read(routerProvider).go('/join/abc123');
    await _settle(tester, 12);
    expect(find.text('Join session ABC123'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('guest-server')), 'http://music.test');
    await tester.tap(find.text('Continue'));
    await _settle(tester, 12);
    expect(find.text('admin invited you'), findsOneWidget);
    expect(adapter.count('GET group/ABC123'), 1);
    await _settle(tester, 40);
  });

  test('over the socket: the guest pass opens it without a refresh, and the end drops the guest to sign-in', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final adapter = _adapter();
    final socket = _Socket();
    Uri? opened;
    final engine = FakeEngine();
    final c = ProviderContainer(
      overrides: [
        ..._overrides(prefs, adapter, engine),
        realtimeEnabledProvider.overrideWithValue(true),
        wsConnectorProvider.overrideWithValue((url) async {
          opened = url;
          return socket;
        }),
      ],
      retry: (_, _) => null,
    );
    addTearDown(c.dispose);
    final api = c.read(sessionProvider.notifier).publicApi(Uri.parse('http://music.test/'));
    final r = await api.request<Map<String, dynamic>>(
      'POST',
      'group/ABC123/guest',
      body: {'name': 'Sam'},
      auth: false,
      parse: (o) => (o! as Map).cast<String, dynamic>(),
    );
    c
        .read(sessionProvider.notifier)
        .startGuest(
          Uri.parse('http://music.test/'),
          r['token'] as String,
          const GuestPass(code: 'ABC123', name: 'Sam', memberId: 'gx', expiresAt: 1 << 40),
        );
    c.read(groupProvider);
    await c.read(groupProvider.notifier).enterAsGuest('ABC123', 'gx', GroupState.fromJson(_state()));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(opened?.queryParameters['token'], 'gtok');
    expect(adapter.count('GET me'), 0, reason: 'a guest pass has no `me` and no refresh');
    socket.serve({'type': 'welcome', 'version': 1, 'device_id': 'gx', 'server_time_ms': _now()});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(socket.sent.map((m) => m['type']), containsAll(['hello', 'group_join']));
    expect(socket.sent.map((m) => m['type']), isNot(contains('update_playback')), reason: 'no Connect for guests');

    socket.serve({'type': 'group_ended', 'reason': 'ended_by_host'});
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final s = c.read(sessionProvider);
    expect(s.isGuest, isFalse);
    expect(s.isSignedIn, isFalse);
    expect(s.notice, 'The host ended the session');
    expect(s.server.toString(), 'http://music.test/', reason: 'the sign-in form starts on that server');
    expect(engine.isPlaying, isFalse);
    expect(adapter.count('POST plays'), 0);
  });
}

class _Socket implements WsSocket {
  final _in = StreamController<Object?>();
  final sent = <Map<String, dynamic>>[];
  @override
  Stream<Object?> get frames => _in.stream;
  @override
  void send(String text) => sent.add(jsonDecode(text) as Map<String, dynamic>);
  @override
  Future<void> close() async {
    if (!_in.isClosed) unawaited(_in.close());
  }

  void serve(Map<String, Object?> m) => _in.add(jsonEncode(m));
}
