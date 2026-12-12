// Google Play screenshots of the real app, rendered headless against an invented library.
//
//   flutter test test_store/
//
// Writes store/screenshots/phone/*.png (1080x1920), store/screenshots/tablet/*.png
// (1920x1200) and store/feature_graphic.png (1024x500), all opaque RGB PNGs.
//
// This is a test outside test/, so the analyzer doesn't know it may use test-only hooks.
// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart' show RequestOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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
import 'package:mesic/core/shell/shell_state.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../test/helpers.dart';
import 'feature_graphic.dart';
import 'library.dart';
import 'png.dart';

final _out = '${Directory.current.path}/store';
final _covers = <String, Uint8List>{};
final _now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
const _mb = 1024 * 1024;

/// Physical size and device pixel ratio. Phone: 1080x1920 at 2.625 (411x731 logical, a
/// common Android phone width). Tablet: 1920x1200 at 1.5 (1280x800 logical).
const _phone = (Size(1080, 1920), 2.625);
const _tablet = (Size(1920, 1200), 1.5);

/// Android status bar height (logical px).
const _statusBar = 24.0;

Future<void> _loadFonts() async {
  final flutterRoot = Platform.environment['FLUTTER_ROOT'] ?? '${Platform.environment['HOME']}/flutter';
  Future<ByteData> file(String p) async => ByteData.sublistView(await File(p).readAsBytes());
  final figtree = FontLoader('Figtree');
  for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold', 'Black']) {
    figtree.addFont(file('assets/fonts/Figtree-$w.ttf'));
  }
  await figtree.load();
  final material = '$flutterRoot/bin/cache/artifacts/material_fonts';
  final roboto = FontLoader('Roboto');
  for (final w in ['Regular', 'Medium', 'Bold']) {
    roboto.addFont(file('$material/Roboto-$w.ttf'));
  }
  await roboto.load();
  await (FontLoader('MaterialIcons')..addFont(file('$material/MaterialIcons-Regular.otf'))).load();
}

Future<void> _paintCovers() async {
  for (final a in albums) {
    _covers['album${a.id}'] = await paintCover(a.cover);
  }
  for (final a in artists) {
    _covers['artist${a.id}'] = await paintCover(a.cover);
  }
}

// ---------- fake server ----------

List<Json> _page(List<Json> all, RequestOptions r) {
  final q = r.uri.queryParameters;
  final offset = int.tryParse(q['offset'] ?? '') ?? 0;
  final limit = int.tryParse(q['limit'] ?? '') ?? all.length;
  return all.skip(offset).take(limit).toList();
}

List<Json> get _allAlbums => [for (final a in albums.reversed) albumJsonOf(a)];
List<Json> _songs(Iterable<int> ids) => [for (final id in ids) songById(id)!];

Map<String, Object?> _search(String q) {
  final s = q.toLowerCase();
  bool hit(String x) => x.toLowerCase().contains(s);
  final ar = [
    for (final a in artists)
      if (hit(a.name)) artistJsonOf(a),
  ];
  final al = [
    for (final a in albums)
      if (hit(a.title) || hit(artistById(a.artistId).name)) albumJsonOf(a),
  ];
  final tr = [
    for (final a in albums)
      for (var i = 0; i < a.songs.length; i++)
        if (hit(a.songs[i].$1) || hit(artistById(a.artistId).name)) songJson(a, i),
  ];
  return {
    'top': ar.isNotEmpty ? {'kind': 'artist', ...ar.first} : null,
    'tracks': tr.take(8).toList(),
    'artists': ar,
    'albums': al,
    'playlists': <Object>[],
  };
}

FakeAdapter _server() => FakeAdapter({
  'GET version': (r) => (200, {'version': '0.3.2', 'commit': null}),
  'GET me': (r) => (200, {'id': 1, 'username': 'alex', 'role': 'admin', 'allow_original': true}),
  'GET home': (r) => (
    200,
    [
      {
        'id': 'jump_back_in',
        'title': 'Jump back in',
        'items': [
          for (final id in [1, 5, 2, 4, 8, 6]) {'kind': 'album', ...albumJsonOf(albumById(id))},
        ],
      },
      {
        'id': 'new_in_library',
        'title': 'New in library',
        'items': [
          for (final id in [10, 6, 4, 1, 5]) {'kind': 'album', ...albumJsonOf(albumById(id))},
        ],
      },
      {
        'id': 'made_for_you',
        'title': 'Made for you',
        'items': [
          for (final m in mixes) {'kind': 'mix', ...m},
        ],
      },
      {
        'id': 'recently_played',
        'title': 'Recently played',
        'items': [
          for (final id in [102, 504, 801, 403, 1003, 205, 902, 604]) {'kind': 'track', ...songById(id)!},
        ],
      },
      {
        'id': 'top_songs_month',
        'title': 'Your top songs this month',
        'items': [
          for (final id in [101, 202, 806, 501, 403]) {'kind': 'track', ...songById(id)!},
        ],
      },
    ],
  ),
  'GET albums': (r) => (200, _page(_allAlbums, r)),
  'GET artists': (r) => (
    200,
    _page([for (final a in artists) artistJsonOf(a)]..sort((a, b) => '${a['name']}'.compareTo('${b['name']}')), r),
  ),
  for (final a in albums) 'GET albums/${a.id}': (r) => (200, {'album': albumJsonOf(a), 'tracks': songsOf(a)}),
  for (final a in artists)
    'GET artists/${a.id}': (r) => (
      200,
      {
        'artist': artistJsonOf(a),
        'albums': [
          for (final x in albums)
            if (x.artistId == a.id) albumJsonOf(x),
        ],
      },
    ),
  'GET mixes': (r) => (200, mixes),
  for (final m in mixes) 'GET mixes/${m['id']}': (r) => (200, m),
  'GET playlists': (r) => (200, [for (final p in playlists) playlistJsonOf(p)]),
  for (final p in playlists)
    'GET playlists/${p.$1}': (r) => (200, {'playlist': playlistJsonOf(p), 'tracks': _songs(p.$4)}),
  'GET me/liked': (r) => (200, _songs(likedIds)),
  'GET me/albums': (r) => (
    200,
    [
      for (final id in [1, 5, 2, 6]) albumJsonOf(albumById(id)),
    ],
  ),
  'GET me/artists': (r) => (
    200,
    [
      for (final id in [1, 2, 9, 4]) artistJsonOf(artistById(id)),
    ],
  ),
  'GET search/recent': (r) => (200, ['velvet harbor', 'moon garden', 'lo-fi', 'tidewater']),
  'GET search': (r) => (200, _search(r.uri.queryParameters['q'] ?? '')),
  'GET search/lyrics': (r) => (200, <Object>[]),
  'GET friends/activity': (r) => (
    200,
    [
      {
        'user_id': 2,
        'username': 'maya',
        'track': songById(503),
        'at': _now - 60,
        'playing_now': true,
        'position_ms': 64000,
      },
      {'user_id': 3, 'username': 'jonas', 'track': songById(904), 'at': _now - 1500, 'playing_now': false},
      {'user_id': 4, 'username': 'priya', 'track': songById(602), 'at': _now - 7200, 'playing_now': false},
    ],
  ),
  'GET friends': (r) => (200, <Object>[]),
  for (final id in [nowPlayingId, nowPlayingId + 1]) 'GET tracks/$id/spectrum': (r) => (200, _spectrum()),
  'GET recommend/settings': (r) => (200, {'autoplay_default': true}),
  'GET tracks/$nowPlayingId/lyrics': (r) => (
    200,
    {
      'synced': true,
      'source': 'sidecar',
      'lines': [
        for (final (t, l) in lyrics) {'time_ms': t, 'text': l},
      ],
    },
  ),
  'GET tracks/$nowPlayingId/rating': (r) => (200, {'rating': 5}),
  for (final a in albums)
    for (var i = 1; i <= a.songs.length; i++)
      'GET tracks/${songId(a.id, i)}/stream-url': (r) => (
        200,
        {
          'url': '/api/v1/stream/${songId(a.id, i)}?sig=x',
          'expires_at': 4102444800,
          'tier': 'original',
          'codec': 'FLAC',
          'bitrate_kbps': 1012,
          'sample_rate': 48000,
          'lossless': true,
        },
      ),
  'POST plays': (r) => (204, null),
  'POST devices/checkin': (r) => (
    200,
    {
      'device_id': 'dev',
      'download_key': 'k',
      'downloads_allowed': true,
      'checkin_interval_days': 30,
      'server_time': _now,
    },
  ),
});

/// A lively, smooth spectrum timeline for the visualizer ring (see helpers.spectrumBytes).
Uint8List _spectrum() => spectrumBytes(
  frames: 25 * 240,
  value: (f, c) {
    if (c == 32) return 190; // loudness
    if (c == 33) return f % 12 == 0 ? 255 : 12; // onsets
    final tilt = 170 - c * 3;
    final wobble = 22 * math.sin(f * .21 + c * .7) + 14 * math.sin(f * .05 + c * .23);
    return (tilt + wobble).round();
  },
);

// ---------- downloads snapshot ----------

class _FixedDownloads extends DownloadsNotifier {
  _FixedDownloads(this.snap);
  final DownloadsSnapshot snap;
  @override
  DownloadsSnapshot build() => snap;
}

DownloadsSnapshot _downloads() {
  final a1 = songsOf(albumById(1)).map(Track.fromJson).toList();
  final a5 = songsOf(albumById(5)).map(Track.fromJson).toList();
  final a4 = songsOf(albumById(4)).map(Track.fromJson).toList();
  final pl = playlists[0];
  final plTracks = [for (final id in pl.$4) songTrack(id)];
  final done = {...a1, ...a5, ...plTracks};
  final items = <DownloadItem>[
    for (final t in done)
      DownloadItem(track: t, state: DownloadState.done, bytes: (t.durationMs ~/ 1000) * 40000, doneAt: _now - 3600),
    DownloadItem(track: a4[0], state: DownloadState.done, bytes: 9 * _mb, doneAt: _now),
    DownloadItem(track: a4[1], state: DownloadState.done, bytes: 8 * _mb, doneAt: _now),
    DownloadItem(track: a4[2], state: DownloadState.downloading, bytes: 5 * _mb, total: 9 * _mb),
    for (final t in a4.skip(3)) DownloadItem(track: t, state: DownloadState.queued),
  ];
  final used = items.fold<int>(0, (s, i) => s + (i.state == DownloadState.done ? i.bytes : 0));
  DownloadCollection album(int id, List<Track> ts) => DownloadCollection(
    kind: DownloadKind.album,
    id: '$id',
    title: albumById(id).title,
    subtitle: artistById(albumById(id).artistId).name,
    coverId: 'album$id',
    trackIds: [for (final t in ts) t.id],
    addedAt: _now - id * 600,
  );
  return DownloadsSnapshot(
    ready: true,
    lock: null,
    online: true,
    licence: Licence(hasKey: true, lastOk: _now - 2 * 86400, days: 30),
    usedBytes: used,
    items: items,
    collections: [
      album(4, a4),
      album(1, a1),
      album(5, a5),
      DownloadCollection(
        kind: DownloadKind.playlist,
        id: '${pl.$1}',
        title: pl.$2,
        subtitle: '${pl.$4.length} songs',
        coverId: null,
        trackIds: pl.$4,
        addedAt: _now - 86400,
      ),
    ],
  );
}

// ---------- harness ----------

class Shot {
  Shot(this.tester, this.container, this.engine, this.boundary, this.dpr);
  final WidgetTester tester;
  final ProviderContainer container;
  final FakeEngine engine;
  final GlobalKey boundary;
  final double dpr;

  Future<void> settle([Duration d = const Duration(milliseconds: 900)]) async {
    for (var t = Duration.zero; t < d; t += const Duration(milliseconds: 100)) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Lets real async work (image decoding, palette extraction) finish between frames.
  Future<void> images([int rounds = 6]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> go(String location) async {
    container.read(routerProvider).go(location);
    await settle();
    await images();
  }

  Future<void> push(String location) async {
    unawaited(container.read(routerProvider).push(location));
    await settle();
    await images();
  }

  /// Scrolls the page's main (outermost vertical) list to [offset].
  Future<void> scrollTo(double offset) async {
    final st = find
        .byType(Scrollable)
        .evaluate()
        .map((e) => (e as StatefulElement).state as ScrollableState)
        .firstWhere((s) => s.axisDirection == AxisDirection.down && s.position.maxScrollExtent > 0);
    st.position.jumpTo(offset.clamp(0, st.position.maxScrollExtent));
    await settle();
    await images();
  }

  /// Puts [nowPlayingId] in the player, playing from its album, at [nowPlayingPosition].
  Future<void> startPlaying() async {
    final album = albumById(nowPlayingId ~/ 100);
    final tracks = songsOf(album).map(Track.fromJson).toList();
    final start = nowPlayingId % 100 - 1;
    engine.dur = tracks[start].duration;
    final done = container
        .read(playerProvider.notifier)
        .playTracksAt(tracks, start: start, position: nowPlayingPosition);
    await settle();
    await done;
    container.read(playContextProvider.notifier).set(PlayContext.album(album.id));
    engine.isPlaying = true;
    engine.playingCtl.add(true);
    engine.tick(nowPlayingPosition);
    await settle();
    await images();
  }

  Future<void> capture(String path) async {
    await images(3);
    final ro = boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final img = await ro.toImage(pixelRatio: dpr);
      await writeOpaquePng(img, '$_out/$path', background: 0xFF0E0E12);
      img.dispose();
    });
  }
}

/// A plain Android status bar over the app (time left, radios and battery right).
class _StatusBar extends StatelessWidget {
  const _StatusBar();

  @override
  Widget build(BuildContext context) {
    const color = Color(0xFFF2F2F5);
    return const SizedBox(
      height: _statusBar,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          children: [
            Text(
              '9:41',
              style: TextStyle(fontFamily: 'Roboto', fontSize: 13, fontWeight: FontWeight.w500, color: color),
            ),
            Spacer(),
            Icon(Icons.wifi_rounded, size: 15, color: color),
            SizedBox(width: 4),
            Icon(Icons.signal_cellular_alt_rounded, size: 15, color: color),
            SizedBox(width: 4),
            RotatedBox(quarterTurns: 1, child: Icon(Icons.battery_full_rounded, size: 15, color: color)),
          ],
        ),
      ),
    );
  }
}

Future<Shot> pumpShot(WidgetTester tester, (Size, double) device, {bool statusBar = true}) async {
  final (physical, dpr) = device;
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  tester.view.physicalSize = physical;
  tester.view.devicePixelRatio = dpr;
  if (statusBar) {
    tester.view.padding = FakeViewPadding(top: _statusBar * dpr);
    tester.view.viewPadding = FakeViewPadding(top: _statusBar * dpr);
  }
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final engine = FakeEngine();
  final adapter = _server();
  CoverImage.debugFetch = (url) async {
    final id = Uri.decodeComponent(url.pathSegments.last);
    return _covers[id] ?? _covers['album1']!;
  };
  addTearDown(() => CoverImage.debugFetch = null);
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
        StoredSession(
          server: Uri.parse('https://music.example.org/'),
          tokens: TokenPair.fromJson(tokensJson()..['user'] = {'id': 1, 'username': 'alex', 'role': 'admin'}),
        ),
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
      audioEngineProvider.overrideWithValue(engine),
      downloadManagerProvider.overrideWithValue(manager),
      downloadsProvider.overrideWith(() => _FixedDownloads(_downloads())),
    ],
    retry: (_, _) => null,
  );
  addTearDown(container.dispose);
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  final boundary = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: [
            UncontrolledProviderScope(container: container, child: const MesicApp()),
            if (statusBar) const Positioned(top: 0, left: 0, right: 0, child: _StatusBar()),
          ],
        ),
      ),
    ),
  );
  final shot = Shot(tester, container, engine, boundary, dpr);
  await shot.settle();
  await shot.images();
  addTearDown(() {
    final missing = {
      for (final r in adapter.requests)
        if (!adapter.routes.containsKey('${r.method} ${r.uri.path.replaceFirst(RegExp(r'^.*/api/v1/'), '')}'))
          '${r.method} ${r.uri.path}',
    };
    if (missing.isNotEmpty) debugPrint('unanswered: $missing');
  });
  return shot;
}

void main() {
  setUpAll(() async {
    // Start clean so renamed or dropped shots don't linger.
    final old = Directory('$_out/screenshots');
    if (old.existsSync()) old.deleteSync(recursive: true);
    await _loadFonts();
    await _paintCovers();
  });

  group('phone', () {
    testWidgets('01 home', (tester) async {
      final s = await pumpShot(tester, _phone);
      await s.startPlaying();
      await s.go(AppRoutes.home);
      await s.capture('screenshots/phone/01-home.png');
    });

    testWidgets('02 now playing', (tester) async {
      final s = await pumpShot(tester, _phone);
      await s.startPlaying();
      s.container.read(nowPlayingPanelProvider.notifier).expand();
      await s.settle();
      await s.images();
      await s.capture('screenshots/phone/02-now-playing.png');
    });

    testWidgets('03 lyrics', (tester) async {
      final s = await pumpShot(tester, _phone);
      await s.startPlaying();
      s.container.read(nowPlayingPanelProvider.notifier).expand();
      await s.settle();
      await tester.tap(find.text('Lyrics').last);
      await s.settle(const Duration(milliseconds: 1500));
      await s.images();
      await s.capture('screenshots/phone/03-lyrics.png');
    });

    testWidgets('04 album', (tester) async {
      final s = await pumpShot(tester, _phone);
      await s.startPlaying();
      await s.push(AppRoutes.album(5));
      await s.scrollTo(160);
      await s.capture('screenshots/phone/04-album.png');
    });

    testWidgets('05 library', (tester) async {
      final s = await pumpShot(tester, _phone);
      await s.startPlaying();
      await s.go(AppRoutes.library);
      await tester.tap(find.text('Albums').first);
      await s.settle();
      await s.images();
      await s.capture('screenshots/phone/05-library.png');
    });

    testWidgets('06 search', (tester) async {
      final s = await pumpShot(tester, _phone);
      await s.startPlaying();
      await s.go(AppRoutes.search);
      await s.capture('screenshots/phone/06-search.png');
    });

    testWidgets('07 downloads', (tester) async {
      final s = await pumpShot(tester, _phone);
      await s.startPlaying();
      await s.go(AppRoutes.downloads);
      await s.capture('screenshots/phone/07-downloads.png');
    });

    testWidgets('08 settings', (tester) async {
      final s = await pumpShot(tester, _phone);
      await s.startPlaying();
      await s.go(AppRoutes.settings);
      await s.capture('screenshots/phone/08-settings.png');
    });
  });

  group('tablet', () {
    testWidgets('01 home', (tester) async {
      final s = await pumpShot(tester, _tablet, statusBar: false);
      await s.startPlaying();
      await s.go(AppRoutes.home);
      await s.capture('screenshots/tablet/01-home.png');
    });

    testWidgets('02 album', (tester) async {
      final s = await pumpShot(tester, _tablet, statusBar: false);
      await s.startPlaying();
      await s.push(AppRoutes.album(1));
      await s.capture('screenshots/tablet/02-album.png');
    });

    testWidgets('03 now playing', (tester) async {
      final s = await pumpShot(tester, _tablet, statusBar: false);
      await s.startPlaying();
      s.container.read(nowPlayingPanelProvider.notifier).expand();
      await s.settle();
      await s.images();
      await s.capture('screenshots/tablet/03-now-playing.png');
    });

    testWidgets('04 library', (tester) async {
      final s = await pumpShot(tester, _tablet, statusBar: false);
      await s.startPlaying();
      await s.go(AppRoutes.library);
      await tester.tap(find.text('Albums').first);
      await s.settle();
      await s.images();
      await s.capture('screenshots/tablet/04-library.png');
    });
  });

  testWidgets('feature graphic', (tester) async {
    tester.view.physicalSize = const Size(1024, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    final covers = [_covers['album5']!, _covers['album2']!, _covers['album1']!];
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: FeatureGraphic(covers: covers),
      ),
    );
    await tester.runAsync(() async {
      for (final c in covers) {
        await precacheImage(MemoryImage(c), key.currentContext!);
      }
    });
    await tester.pump();
    final ro = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final img = await ro.toImage();
      await writeOpaquePng(img, '$_out/feature_graphic.png');
      img.dispose();
    });
  });
}
