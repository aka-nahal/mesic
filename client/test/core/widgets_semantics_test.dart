// What a screen reader gets from the shared controls.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/theme/app_theme.dart';
import 'package:mesic/core/widgets/widgets.dart';
import 'package:mesic/features/settings/settings_widgets.dart';

import '../features/collections/collections_harness.dart';
import '../helpers.dart';

void main() {
  testWidgets('a settings switch reads as one named switch', (tester) async {
    final semantics = tester.ensureSemantics();
    var on = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: MesicTheme.dark(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, set) => SettingsSwitch(
              title: 'Autoplay',
              subtitle: 'Keep playing',
              value: on,
              onChanged: (v) => set(() => on = v),
            ),
          ),
        ),
      ),
    );
    final node = tester.getSemantics(find.text('Autoplay'));
    expect(node, isSemantics(label: 'Autoplay\nKeep playing', hasToggledState: true, isToggled: false));
    await tester.tap(find.text('Autoplay'));
    await tester.pumpAndSettle();
    expect(tester.getSemantics(find.text('Autoplay')), isSemantics(hasToggledState: true, isToggled: true));
    semantics.dispose();
  });

  testWidgets('a toast is announced', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: MesicTheme.dark(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(onPressed: () => showToast(context, 'Saved'), child: const Text('go')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.getSemantics(find.text('Saved')), isSemantics(label: 'Saved', isLiveRegion: true));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    semantics.dispose();
  });

  testWidgets('the seek bar is a slider with steps', (tester) async {
    final semantics = tester.ensureSemantics();
    final (container, _) = await pumpCollections(tester, routes: {});
    final player = container.read(playerProvider.notifier);
    await tester.runAsync(() => player.playTracks([track(1)]));
    await pumpFor(tester);
    final node = tester.getSemantics(find.bySemanticsLabel('Position in song'));
    expect(node, isSemantics(isSlider: true, hasIncreaseAction: true, hasDecreaseAction: true));
    expect(node.value, '0:00 of 3:20');
    semantics.dispose();
  });
}
