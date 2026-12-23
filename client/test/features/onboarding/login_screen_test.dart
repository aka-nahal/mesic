// The sign-in and first-run setup screens.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/api/api_error.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/router/routes.dart';
import 'package:mesic/core/storage/prefs.dart';

import '../app_smoke_test.dart' show pumpApp, pumpFor;

void main() {
  testWidgets('leaving the screen while it connects is fine when the server never answers', (tester) async {
    final gate = Completer<(Uri, Never)>();
    final c = await pumpApp(
      tester,
      size: const Size(400, 860),
      signedIn: false,
      overrides: [sessionProvider.overrideWith(() => _SlowProbe(gate.future))],
    );
    await tester.enterText(find.byType(TextField).first, 'http://music.test');
    await tester.tap(find.text('Continue'));
    await pumpFor(tester, const Duration(milliseconds: 200));
    c.read(routerProvider).go('/join/ABC123');
    await pumpFor(tester);
    expect(find.text('Connect to your server'), findsNothing);
    gate.completeError(const NetworkException('unreachable'));
    await pumpFor(tester);
    expect(tester.takeException(), isNull);
  });

  for (final size in const [Size(1000, 560), Size(1280, 640)]) {
    testWidgets('first-run setup fits a short window, $size', (tester) async {
      final c = await pumpApp(tester, size: size);
      await c.read(sharedPreferencesProvider).setBool(PrefKeys.setupPending, true);
      c.read(routerProvider).go(AppRoutes.setup);
      await pumpFor(tester);
      expect(find.text('Make it yours'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('"Change" is a button, and a sign-in error is announced', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpApp(tester, size: const Size(400, 860), signedIn: false);
    await tester.enterText(find.byType(TextField).first, 'music.test');
    await tester.tap(find.text('Continue'));
    await pumpFor(tester);
    expect(tester.getSemantics(find.text('Change')), isSemantics(isButton: true, isFocusable: true));

    await tester.ensureVisible(find.text('Sign in').last);
    await tester.tap(find.text('Sign in').last);
    await pumpFor(tester);
    expect(tester.getSemantics(find.text('Enter your username and password.')), isSemantics(isLiveRegion: true));
    await tester.ensureVisible(find.text('Change'));
    await tester.tap(find.text('Change'));
    await pumpFor(tester);
    expect(find.text('Connect to your server'), findsOneWidget);
    semantics.dispose();
  });
}

class _SlowProbe extends SessionController {
  _SlowProbe(this.answer);
  final Future<(Uri, Never)> answer;

  @override
  Future<(Uri, Never)> probe(Uri server) => answer;
}
