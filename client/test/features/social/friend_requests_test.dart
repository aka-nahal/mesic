// Friend requests: the API surface, pushed updates, the Requests section on the Friends page
// and the badge in the navigation.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/app.dart';
import 'package:mesic/core/api/api_error.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/realtime/realtime_providers.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/router/routes.dart';
import 'package:mesic/core/shell/sidebar.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/features/social/friends/friend_requests.dart';
import 'package:mesic/features/social/social_host.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

Json _entry(int id, String name, {int since = 100}) => {'user_id': id, 'username': name, 'since': since};

/// A fake server holding one user's friends lists; the handlers change it like the real one.
class _Friends {
  List<Json> friends = [_entry(4, 'sam')];
  List<Json> incoming = [_entry(2, 'juniper')];
  List<Json> outgoing = [_entry(3, 'robin')];
  final bodies = <Object?>[];

  Map<String, Handler> routes() => {
    'GET friends': (r) => (200, {'friends': friends, 'incoming': incoming, 'outgoing': outgoing}),
    'POST friends/requests': (r) {
      bodies.add(r.data);
      final name = (r.data as Map)['username'];
      if (name == 'nobody') return (400, {'error': 'unknown user'});
      final e = _entry(9, name as String);
      outgoing = [e, ...outgoing];
      return (200, {'status': 'pending', 'user': e});
    },
    'POST friends/requests/2/accept': (r) {
      friends = [...friends, ...incoming.where((e) => e['user_id'] == 2)];
      incoming = [];
      return (204, null);
    },
    'POST friends/requests/2/decline': (r) {
      incoming = [];
      return (204, null);
    },
    'DELETE friends/requests/3': (r) {
      outgoing = [];
      return (204, null);
    },
    'DELETE friends/4': (r) {
      friends = [];
      return (204, null);
    },
  };
}

Future<(ProviderContainer, FakeAdapter, _Friends)> _container({
  Stream<ServerMsg> messages = const Stream.empty(),
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final server = _Friends();
  final adapter = FakeAdapter(server.routes());
  final c = ProviderContainer(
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
      realtimeMessagesProvider.overrideWith((ref) => messages),
    ],
    retry: (_, _) => null,
  );
  addTearDown(c.dispose);
  return (c, adapter, server);
}

void main() {
  group('model and messages', () {
    test('overview parses all three lists', () {
      final o = FriendsOverview.fromJson({
        'friends': [_entry(4, 'sam', since: 7)],
        'incoming': [_entry(2, 'juniper')],
        'outgoing': <Object>[],
      });
      expect(o.friends.single.username, 'sam');
      expect(o.friends.single.since, 7);
      expect(o.incoming.single.userId, 2);
      expect(o.without(2).incoming, isEmpty);
    });

    test('friend_update frames decode; requests and acceptances toast, the rest refresh quietly', () {
      final m = ServerMsg.fromJson(
        jsonDecode('{"type":"friend_update","event":"request","user_id":5,"username":"ana"}') as Json,
      );
      expect(m, isA<FriendUpdateMsg>().having((f) => f.userId, 'userId', 5).having((f) => f.username, 'name', 'ana'));
      expect(friendToastText(m as FriendUpdateMsg), 'ana wants to be friends');
      expect(
        friendToastText(const FriendUpdateMsg(event: 'accepted', userId: 5, username: 'ana')),
        'ana accepted your friend request',
      );
      expect(friendToastText(const FriendUpdateMsg(event: 'changed', userId: 5, username: 'ana')), isNull);
    });

    test('errors read as people would say them', () {
      expect(friendErrorText(ServerException(400, 'unknown user')), 'No one on this server goes by that name.');
      expect(friendErrorText(const RateLimitedException()), contains('Wait a minute'));
      expect(
        friendErrorText(ServerException(400, 'You have 50 requests waiting. Cancel some before sending more')),
        'You have 50 requests waiting. Cancel some before sending more.',
      );
    });
  });

  group('controller', () {
    test('send, accept, decline, cancel and unfriend call the server and update the lists', () async {
      final (c, adapter, server) = await _container();
      final o = await c.read(friendsOverviewProvider.future);
      expect(o.incoming.single.username, 'juniper');
      expect(c.read(incomingFriendRequestsProvider), 1);
      final n = c.read(friendsOverviewProvider.notifier);

      expect(await n.send(' ana '), FriendRequestOutcome.pending);
      expect(server.bodies.single, {'username': 'ana'});
      expect(c.read(friendsOverviewProvider).value!.outgoing.first.username, 'ana');
      await expectLater(n.send('nobody'), throwsA(isA<ServerException>()));

      await n.accept(o.incoming.single);
      expect(adapter.count('POST friends/requests/2/accept'), 1);
      expect(c.read(friendsOverviewProvider).value!.friends.map((f) => f.username), ['sam', 'juniper']);
      expect(c.read(incomingFriendRequestsProvider), 0);

      await n.cancel(o.outgoing.single);
      expect(adapter.count('DELETE friends/requests/3'), 1);
      await n.unfriend(o.friends.single);
      expect(adapter.count('DELETE friends/4'), 1);
      expect(c.read(friendsOverviewProvider).value!.friends, isEmpty);
    });

    test('a failed change puts the lists back', () async {
      final (c, _, _) = await _container();
      final o = await c.read(friendsOverviewProvider.future);
      await expectLater(
        c.read(friendsOverviewProvider.notifier).decline(const FriendEntry(userId: 77, username: 'x', since: 0)),
        throwsA(isA<NotFoundException>()),
      );
      expect(c.read(friendsOverviewProvider).value!.incoming.length, o.incoming.length);
    });

    test('a pushed friend_update refreshes without a reload', () async {
      final pushes = StreamController<ServerMsg>();
      addTearDown(pushes.close);
      final (c, adapter, server) = await _container(messages: pushes.stream);
      final sub = c.listen(friendsOverviewProvider, (_, _) {});
      addTearDown(sub.close);
      await c.read(friendsOverviewProvider.future);
      expect(adapter.count('GET friends'), 1);
      server.incoming = [...server.incoming, _entry(5, 'ana')];
      pushes.add(const FriendUpdateMsg(event: 'request', userId: 5, username: 'ana'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(adapter.count('GET friends'), 2);
      expect(c.read(incomingFriendRequestsProvider), 2);
    });
  });

  group('screens', () {
    Future<(ProviderContainer, FakeAdapter)> pump(WidgetTester tester, Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final server = _Friends();
      final adapter = FakeAdapter({
        ...server.routes(),
        'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin'}),
        'GET home': (r) => (200, <Object>[]),
        'GET albums': (r) => (200, <Object>[]),
        'GET artists': (r) => (200, <Object>[]),
        'GET mixes': (r) => (200, <Object>[]),
        'GET playlists': (r) => (200, <Object>[]),
        'GET me/privacy': (r) => (200, {'share_activity': true}),
        'GET friends/activity': (r) => (200, <Object>[]),
      });
      CoverImage.debugFetch = (_) async => Uint8List(0);
      addTearDown(() => CoverImage.debugFetch = null);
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
        ],
        retry: (_, _) => null,
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MesicApp()));
      await settle(tester);
      return (container, adapter);
    }

    testWidgets('desktop: badge in the sidebar, requests on the Friends page, accept and send', (tester) async {
      final (c, adapter) = await pump(tester, const Size(1400, 900));
      // One request waiting: a count next to Friends in the sidebar.
      expect(find.descendant(of: find.byType(Sidebar), matching: find.text('1')), findsOneWidget);

      c.read(routerProvider).go(AppRoutes.friends);
      await settle(tester, 12);
      expect(find.text('REQUESTS'), findsOneWidget);
      expect(find.text('juniper'), findsOneWidget);
      expect(find.textContaining('Wants to be friends'), findsOneWidget);
      expect(find.textContaining('Request sent'), findsOneWidget);
      expect(find.text('sam'), findsOneWidget);

      await tester.tap(find.text('Accept'));
      await settle(tester);
      expect(adapter.count('POST friends/requests/2/accept'), 1);
      expect(find.textContaining('Wants to be friends'), findsNothing);
      expect(find.descendant(of: find.byType(Sidebar), matching: find.text('1')), findsNothing);
      expect(find.text('juniper'), findsOneWidget, reason: 'now among the friends');

      await tester.enterText(find.byType(TextField).first, 'ana');
      await tester.pump();
      await tester.tap(find.text('Send request'));
      await settle(tester);
      expect(adapter.count('POST friends/requests'), 1);
      expect(find.text('Request sent to ana'), findsOneWidget);
      expect(find.text('ana'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'nobody');
      await tester.pump();
      await tester.tap(find.text('Send request'));
      await settle(tester);
      expect(find.text('No one on this server goes by that name.'), findsOneWidget);
      await settle(tester, 40);
    });

    testWidgets('phone: the Library tab carries the request count', (tester) async {
      await pump(tester, const Size(400, 860));
      expect(find.widgetWithText(Badge, '1'), findsOneWidget);
      await settle(tester, 40);
    });
  });
}

Future<void> settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
