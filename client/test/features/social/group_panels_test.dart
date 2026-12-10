// Group chat: sending with Enter keeps the focus in the field, so the next keystrokes are
// typed there and never reach the app's global shortcuts.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/core/theme/app_theme.dart';
import 'package:mesic/core/widgets/context_menu.dart';
import 'package:mesic/core/widgets/track_actions.dart';
import 'package:mesic/features/social/group/group_controller.dart';
import 'package:mesic/features/social/group/panels.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

class _Group extends GroupController {
  final sent = <String>[];
  @override
  GroupSession build() => const GroupSession(code: 'ABC123');
  @override
  void sendChat(String text) => sent.add(text);
}

void main() {
  testWidgets('Enter sends the chat message and keeps the field focused', (tester) async {
    final g = _Group();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [groupProvider.overrideWith(() => g)],
        child: MaterialApp(
          theme: MesicTheme.dark(),
          home: const Scaffold(body: SingleChildScrollView(child: GroupChatPanel())),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    expect(g.sent, ['hello']);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    final focused = FocusManager.instance.primaryFocus?.context;
    expect(focused, isNotNull);
    expect(
      focused!.widget is EditableText || focused.findAncestorWidgetOfExactType<EditableText>() != null,
      isTrue,
      reason: 'focus must stay in the text field',
    );
    // A second message goes out the same way, without clicking the field again.
    await tester.enterText(find.byType(TextField), 'again');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    expect(g.sent, ['hello', 'again']);
  });

  testWidgets('every track menu offers radio, share and a group session (no duplicates)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    late List<MenuAction> plain;
    late List<MenuAction> withShare;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          sessionStoreProvider.overrideWithValue(MemorySessionStore()),
          initialSessionProvider.overrideWithValue(
            StoredSession(server: Uri.parse('http://music.test/'), tokens: TokenPair.fromJson(tokensJson())),
          ),
          audioEngineProvider.overrideWithValue(FakeEngine()),
          groupProvider.overrideWith(_Idle.new),
        ],
        child: MaterialApp(
          theme: MesicTheme.dark(),
          home: Consumer(
            builder: (context, ref, _) {
              plain = trackMenuActions(context, ref, track(1));
              withShare = trackMenuActions(
                context,
                ref,
                track(1),
                extra: [MenuAction(label: 'Share', icon: Icons.link, onSelected: () {})],
              );
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    final labels = plain.map((a) => a.label).toList();
    expect(labels, containsAll(['Start radio', 'Share', 'Start group session']));
    expect(withShare.where((a) => a.label == 'Share'), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 5));
  });
}

class _Idle extends GroupController {
  @override
  GroupSession build() => const GroupSession();
}
