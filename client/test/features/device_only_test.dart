// Device-only use: no server, the music on this device. Entering it from the sign-in screen,
// what the app shows, that it survives a restart, and connecting a server later.
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/router/routes.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_smoke_test.dart' show pumpApp, pumpFor;

void main() {
  testWidgets('phone: use without a server, then connect one', (tester) async {
    final c = await pumpApp(tester, size: const Size(400, 860), signedIn: false);
    await tester.tap(find.text('Use without a server'));
    await pumpFor(tester);

    expect(c.read(sessionProvider).isDeviceOnly, isTrue);
    expect(c.read(sharedPreferencesProvider).getBool(PrefKeys.deviceOnly), isTrue);
    final router = c.read(routerProvider);
    expect(router.state.uri.path, AppRoutes.device);
    expect(find.text('Music'), findsOneWidget, reason: 'bottom navigation without a server');
    expect(find.text('Home'), findsNothing);
    expect(find.text('Search'), findsNothing);

    // Server screens are out of reach.
    router.go(AppRoutes.search);
    await pumpFor(tester);
    expect(router.state.uri.path, AppRoutes.device);

    router.go(AppRoutes.settings);
    await pumpFor(tester);
    expect(find.text('No server'), findsOneWidget);
    expect(find.text('Audio quality'), findsNothing);
    expect(find.text('Friends & privacy'), findsNothing);
    expect(find.text('Sign out'), findsNothing);

    await tester.tap(find.text('Connect a server'));
    await pumpFor(tester);
    expect(c.read(sessionProvider).status, AuthStatus.signedOut);
    expect(c.read(sharedPreferencesProvider).getBool(PrefKeys.deviceOnly), isNull);
    expect(find.text('Connect to your server'), findsOneWidget);
  });

  testWidgets('desktop: the sidebar has the music, Settings and Connect a server', (tester) async {
    final c = await pumpApp(tester, size: const Size(1280, 900), signedIn: false);
    await c.read(sessionProvider.notifier).useDeviceOnly();
    await pumpFor(tester);
    // The sign-in page's fade-out can clip for a frame (debug-only stripes on a page that is
    // already gone); the settled screen must be clean.
    tester.takeException();
    await pumpFor(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Music'), findsOneWidget);
    expect(find.text('Connect a server'), findsWidgets);
    expect(find.text('Playlists'), findsNothing);
  });

  test('remembered across launches', () async {
    SharedPreferences.setMockInitialValues({PrefKeys.deviceOnly: true});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
      ],
    );
    addTearDown(c.dispose);
    expect(c.read(sessionProvider).isDeviceOnly, isTrue);
    expect(c.read(sessionProvider).api, isNull);
  });
}
