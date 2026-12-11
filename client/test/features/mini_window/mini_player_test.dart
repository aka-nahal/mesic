// The desktop mini player in the real app tree (what the window is asked to do, the card at
// its real size), the tray menu model and the window settings.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/app.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/platform/desktop_window.dart';
import 'package:mesic/core/platform/tray.dart';
import 'package:mesic/core/platform/window_mode.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/router/routes.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/features/mini_window/mini_player_window.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';
import '../app_smoke_test.dart' show fakeServer;

Future<ProviderContainer> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final adapter = fakeServer();
  CoverImage.debugFetch = (_) async => Uint8List(0);
  addTearDown(() => CoverImage.debugFetch = null);
  WindowMode.debugCalls.clear();
  const channel = MethodChannel('mesic/window');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async => null);
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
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
  await _pumpFor(tester);
  return container;
}

Future<void> _pumpFor(WidgetTester tester, [Duration d = const Duration(milliseconds: 800)]) async {
  for (var t = Duration.zero; t < d; t += const Duration(milliseconds: 100)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('mini player: small window on top, controls, back to the full window', (tester) async {
    final c = await _pump(tester);
    unawaited(c.read(playerProvider.notifier).playTracks([track(1), track(2)]));
    c.read(routerProvider).go(AppRoutes.settings);
    await _pumpFor(tester);
    final page = find.byWidgetPredicate((w) => w.runtimeType.toString() == 'SettingsScreen');
    expect(page, findsOneWidget);
    final pageState = tester.element(page);

    await c.read(miniPlayerProvider.notifier).enter();
    tester.view.physicalSize = const Size(380, 132); // what the runner resizes to
    await _pumpFor(tester);
    expect(tester.takeException(), isNull, reason: 'no overflow at the mini size');
    expect(WindowMode.debugCalls, containsAllInOrder(['setMiniMode(true)', 'setAlwaysOnTop(true)', 'showWindow()']));
    expect(find.byType(MiniPlayerWindow), findsOneWidget);
    expect(find.text('Track 1'), findsOneWidget);

    await tester.tap(find.byTooltip('Next'));
    await _pumpFor(tester);
    expect(c.read(playerProvider).track!.id, 2);

    await tester.tap(find.byTooltip('Stop keeping on top'));
    await _pumpFor(tester);
    expect(WindowMode.debugCalls.last, 'setAlwaysOnTop(false)');
    expect(c.read(sharedPreferencesProvider).getJson(PrefKeys.desktopWindow)!['mini_on_top'], false);

    await tester.tap(find.byTooltip('Back to the full window'));
    tester.view.physicalSize = const Size(1280, 800);
    await _pumpFor(tester);
    expect(c.read(miniPlayerProvider), isFalse);
    expect(WindowMode.debugCalls, contains('setMiniMode(false)'));
    expect(find.byType(MiniPlayerWindow), findsNothing);
    expect(tester.element(page), same(pageState), reason: 'the page behind the mini player was kept, not rebuilt');
    unawaited(c.read(playerProvider.notifier).pause());
    await _pumpFor(tester);
  });

  testWidgets('nothing playing: the card says so and the controls are off', (tester) async {
    final c = await _pump(tester);
    await c.read(miniPlayerProvider.notifier).enter();
    tester.view.physicalSize = const Size(300, 100); // the runner's smallest
    await _pumpFor(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Nothing playing'), findsOneWidget);
    await c.read(miniPlayerProvider.notifier).exit();
    tester.view.physicalSize = const Size(1280, 800);
    await _pumpFor(tester);
  });

  group('tray menu', () {
    test('playing', () {
      final m = trayMenuFor(track: track(1), playing: true, mini: false);
      expect(m.map((e) => e.toString()), [
        'Track 1 · Artist (off)',
        '---',
        'Pause',
        'Next',
        'Previous',
        '---',
        'Mini player',
        'Show Mesic',
        '---',
        'Quit Mesic',
      ]);
      expect(m.firstWhere((e) => e.action == TrayAction.mini).checked, isFalse);
    });

    test('nothing playing, mini player on', () {
      final m = trayMenuFor(playing: false, mini: true);
      expect(m.first.label, 'Nothing playing');
      expect(m.firstWhere((e) => e.action == TrayAction.toggle).enabled, isFalse);
      expect(m.firstWhere((e) => e.action == TrayAction.mini).checked, isTrue);
    });

    test('long titles are shortened', () {
      final long = Track.fromJson({...trackJson(1), 'title': 'A' * 80});
      expect(trayMenuFor(track: long, playing: false, mini: false).first.label.length, lessThanOrEqualTo(48));
      expect(trayTooltipFor(null), 'Mesic');
    });
  });

  test('window prefs: defaults and round trip', () {
    expect(DesktopWindowPrefs.fromJson(null), const DesktopWindowPrefs());
    const p = DesktopWindowPrefs(closeToTray: false, miniOnTop: false);
    expect(DesktopWindowPrefs.fromJson(p.toJson()), p);
  });

  test('close to tray needs both the setting and a tray icon', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    TestWidgetsFlutterBinding.ensureInitialized();
    WindowMode.debugCalls.clear();
    final c = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(c.dispose);
    c.listen(closeToTrayBindingProvider, (_, _) {});
    await Future<void>.delayed(Duration.zero);
    expect(WindowMode.debugCalls.last, 'setCloseToTray(false)', reason: 'no tray yet');
    c.read(trayAvailableProvider.notifier).set(true);
    await Future<void>.delayed(Duration.zero);
    expect(WindowMode.debugCalls.last, 'setCloseToTray(true)');
    c.read(desktopWindowPrefsProvider.notifier).set(const DesktopWindowPrefs(closeToTray: false));
    await Future<void>.delayed(Duration.zero);
    expect(WindowMode.debugCalls.last, 'setCloseToTray(false)');
  });
}
