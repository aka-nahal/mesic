// The live group session lays itself out from the width the page gets (the window minus the
// sidebar on desktop), so nothing overflows from a narrow desktop window to an ultrawide one
// and on phones.
import 'dart:typed_data';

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
import 'package:mesic/features/social/group/stage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

GroupState _state() => GroupState.fromJson({
  'code': 'ABC123',
  'mode': 'listen_together',
  'locked': false,
  'members': [
    {'id': 'u1', 'name': 'admin', 'user_id': 1, 'is_host': true, 'is_guest': false, 'joined_at': 1, 'connected': true},
    {'id': 'u2', 'name': 'robin', 'user_id': 2, 'is_host': false, 'is_guest': false, 'joined_at': 2, 'connected': true},
    {'id': 'gx', 'name': 'Sam (guest)', 'is_host': false, 'is_guest': true, 'joined_at': 3, 'connected': true},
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
  'server_time_ms': DateTime.now().millisecondsSinceEpoch,
  'queue': [
    for (var i = 2; i <= 4; i++)
      {'item_id': 'i$i', 'track_id': i, 'added_by': 'u2', 'added_by_name': 'robin', 'votes': 0, 'duration_ms': 200000},
  ],
  'skip_votes': 1,
});

/// A host in a live session; nothing is sent anywhere.
class _Live extends GroupController {
  @override
  GroupSession build() => GroupSession(
    code: 'ABC123',
    st: _state(),
    memberId: 'u1',
    shareUrl: 'http://music.test/join/ABC123',
    tracks: {for (var i = 1; i <= 4; i++) i: track(i)},
  );
}

Future<void> _show(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  CoverImage.debugFetch = (_) async => Uint8List(0);
  addTearDown(() => CoverImage.debugFetch = null);
  final adapter = FakeAdapter({
    'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'is_admin': true}),
    'GET playlists': (r) => (200, <Object>[]),
  });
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
      audioEngineProvider.overrideWithValue(FakeEngine()),
      groupProvider.overrideWith(_Live.new),
    ],
    retry: (_, _) => null,
  );
  addTearDown(c.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MesicApp()));
  await tester.pump(const Duration(milliseconds: 200));
  c.read(routerProvider).go('/group');
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  // (window, whether the info column sits beside the stage)
  const sizes = <(Size, bool?)>[
    (Size(900, 900), false),
    (Size(900, 760), false),
    (Size(900, 700), false),
    (Size(1024, 768), true),
    (Size(1280, 800), true),
    (Size(1440, 900), true),
    (Size(2560, 1080), true),
    (Size(3440, 1440), true),
    (Size(800, 900), null),
    (Size(412, 915), null),
    (Size(360, 740), null),
  ];
  for (final (size, beside) in sizes) {
    testWidgets('live session at ${size.width.toInt()}x${size.height.toInt()} fits', (tester) async {
      await _show(tester, size);
      // A RenderFlex overflow is reported as an exception and fails the test on its own.
      expect(tester.takeException(), isNull);
      final stage = find.byType(GroupStage);
      expect(stage, findsOneWidget);
      // The progress bar spans the info column.
      final info = find.byType(GroupProgress);
      final stageBox = tester.getRect(stage);
      final infoBox = tester.getRect(info);
      expect(infoBox.width, greaterThanOrEqualTo(260), reason: 'the title and controls have room');
      if (beside != null) {
        final side = infoBox.left >= stageBox.right;
        expect(side, beside, reason: beside ? 'wide enough to sit beside the stage' : 'too narrow: stacked');
      }
      // Nothing of the header sticks out of the page on the right.
      expect(infoBox.right, lessThanOrEqualTo(size.width));
      expect(stageBox.right, lessThanOrEqualTo(size.width));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 5));
    });
  }
}
