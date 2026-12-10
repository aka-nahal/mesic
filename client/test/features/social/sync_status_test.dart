// The group stage's sync line shows the real state: in sync, catching up (with the measured
// drift), reconnecting while the link is down, never "In sync" whatever the numbers.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/realtime/realtime_providers.dart';
import 'package:mesic/core/theme/app_theme.dart';
import 'package:mesic/features/social/group/group_controller.dart';
import 'package:mesic/features/social/group/stage.dart';

GroupState _playing() => GroupState.fromJson({
  'code': 'ABC123',
  'mode': 'listen_together',
  'locked': false,
  'members': [
    {'id': 'm1', 'name': 'admin', 'is_host': true, 'is_guest': false, 'joined_at': 0},
  ],
  'permissions': {'add': 'everyone', 'skip': 'everyone', 'reorder': 'host', 'play_pause': 'everyone'},
  'now_playing': {'item_id': 'i1', 'track_id': 1, 'added_by': 'm1', 'added_by_name': 'admin', 'duration_ms': 200000},
  'state': 'playing',
  'position_ms': 1000,
  'server_time_ms': 0,
});

class _Group extends GroupController {
  _Group(this.drift);
  final int? drift;
  @override
  GroupSession build() => GroupSession(code: 'ABC123', st: _playing(), memberId: 'm1', drift: drift);
}

class _Link extends RealtimeStateNotifier {
  _Link(this.status);
  final RealtimeStatus status;
  @override
  RealtimeState build() => RealtimeState(status: status);
}

Future<String> _label(
  WidgetTester tester, {
  required int? drift,
  RealtimeStatus link = RealtimeStatus.connected,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        groupProvider.overrideWith(() => _Group(drift)),
        realtimeStateProvider.overrideWith(() => _Link(link)),
      ],
      child: MaterialApp(
        theme: MesicTheme.dark(),
        home: const Scaffold(body: Center(child: SyncStatus())),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
  return tester.widget<Text>(find.descendant(of: find.byType(SyncStatus), matching: find.byType(Text))).data!;
}

void main() {
  testWidgets('in sync only when the drift is small', (tester) async {
    expect(await _label(tester, drift: 12), 'In sync with everyone · 12 ms');
    expect(await _label(tester, drift: -40), 'In sync with everyone · 40 ms');
  });

  testWidgets('a large drift reads "Catching up", not "In sync"', (tester) async {
    expect(await _label(tester, drift: 450), 'Catching up · 450 ms');
    expect(await _label(tester, drift: -2300), 'Catching up · 2300 ms');
  });

  testWidgets('no measurement yet reads "Syncing…"', (tester) async {
    expect(await _label(tester, drift: null), 'Syncing…');
  });

  testWidgets('a lost link reads "Reconnecting…" even with a good last drift', (tester) async {
    expect(await _label(tester, drift: 5, link: RealtimeStatus.waiting), 'Reconnecting…');
    expect(await _label(tester, drift: 5, link: RealtimeStatus.connecting), 'Reconnecting…');
  });
}
