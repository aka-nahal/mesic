// The Downloads screen against a fixed engine snapshot, at desktop and phone sizes.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/app.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/offline/download_manager.dart';
import 'package:mesic/core/offline/key_store.dart';
import 'package:mesic/core/offline/offline_providers.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/router/routes.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../helpers.dart';

class _Fixed extends DownloadsNotifier {
  _Fixed(this.snap);
  final DownloadsSnapshot snap;
  @override
  DownloadsSnapshot build() => snap;
}

final _now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
const _mb = 1024 * 1024;

DownloadsSnapshot snapshot({bool online = true}) {
  final album = [for (var i = 1; i <= 3; i++) track(i)];
  final single = Track.fromJson(trackJson(9, albumId: 4));
  return DownloadsSnapshot(
    ready: true,
    lock: null,
    online: online,
    licence: Licence(hasKey: true, lastOk: _now - 2 * 86400 - 60, days: 30),
    usedBytes: 26 * _mb,
    items: [
      for (final t in album) DownloadItem(track: t, state: DownloadState.done, bytes: 8 * _mb, doneAt: _now),
      DownloadItem(track: single, state: DownloadState.done, bytes: 2 * _mb, doneAt: _now),
      DownloadItem(track: track(5), state: DownloadState.downloading, bytes: 3 * _mb, total: 6 * _mb),
      DownloadItem(track: track(6), state: DownloadState.queued),
    ],
    collections: [
      DownloadCollection(
        kind: DownloadKind.album,
        id: '1',
        title: 'Neon Nights',
        subtitle: 'Artist 1',
        coverId: 'c1',
        trackIds: [for (final t in album) t.id],
        addedAt: _now,
      ),
    ],
  );
}

Future<void> pumpDownloads(WidgetTester tester, Size size, DownloadsSnapshot snap) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final adapter = FakeAdapter({
    'GET version': (r) => (200, {'version': '0.1.6', 'commit': null}),
    'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin'}),
  });
  CoverImage.debugFetch = (_) async => Uint8List(0);
  addTearDown(() => CoverImage.debugFetch = null);
  // Never started: the screen only needs to know downloads are available here.
  final manager = DownloadManager(
    env: OfflineEnvironment(
      dataDir: () async => Directory.systemTemp,
      databaseFactory: databaseFactoryFfi,
      keyStore: (_) => MemoryKeyStore(),
    ),
    backend: () => null,
  );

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
      downloadManagerProvider.overrideWithValue(manager),
      downloadsProvider.overrideWith(() => _Fixed(snap)),
    ],
    retry: (_, _) => null,
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MesicApp()));
  await pumpFor(tester);
  container.read(routerProvider).go(AppRoutes.downloads);
  await pumpFor(tester);
}

Future<void> pumpFor(WidgetTester tester, [Duration d = const Duration(milliseconds: 800)]) async {
  for (var t = Duration.zero; t < d; t += const Duration(milliseconds: 100)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Scrolls the page (the outer vertical scrollable) until [f] is built.
Future<void> reveal(WidgetTester tester, Finder f) async {
  final page = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
  await tester.scrollUntilVisible(f, 200, scrollable: page);
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  for (final (name, size) in [('desktop', const Size(1440, 900)), ('phone', const Size(400, 860))]) {
    testWidgets('downloads screen on $name: queue, albums, singles, storage and licence', (tester) async {
      await pumpDownloads(tester, size, snapshot());
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Checked in 2 days ago'), findsWidgets);
      expect(find.textContaining('26 MB'), findsWidgets);
      await reveal(tester, find.textContaining('Downloading 50%'));
      expect(find.textContaining('Queued'), findsWidgets);
      await reveal(tester, find.text('Neon Nights'));
      await reveal(tester, find.text('Track 9'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('offline: banner points at downloads, which stay browsable', (tester) async {
    await pumpDownloads(tester, const Size(400, 860), snapshot(online: false));
    expect(tester.takeException(), isNull);
    expect(find.textContaining('offline'), findsWidgets);
    await reveal(tester, find.text('Neon Nights'));
  });
}
