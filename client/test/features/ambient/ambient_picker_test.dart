// The ambient display's design tiles (Settings > Appearance on Android).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/theme/app_theme.dart';
import 'package:mesic/features/ambient/ambient_picker.dart';
import 'package:mesic/features/ambient/ambient_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('a tile per design; tapping one keeps it', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(sp)]);
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: MesicTheme.dark(),
          home: const Scaffold(body: AmbientDesignPicker()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final d in AmbientDesign.values) {
      expect(find.text(d.label), findsOneWidget);
    }
    await tester.tap(find.text('Turntable'));
    await tester.pumpAndSettle();
    expect(c.read(ambientPrefsProvider).design, AmbientDesign.disc);
    expect(sp.getString(PrefKeys.ambient), contains('"design":"disc"'));
    expect(tester.takeException(), isNull);
  });
}
