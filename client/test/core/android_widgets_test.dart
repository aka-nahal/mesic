import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/platform/android_widgets.dart';
import 'package:mesic/core/platform/deep_links.dart';
import 'package:mesic/core/player/media_art.dart';
import 'package:mesic/core/player/media_session.dart';
import 'package:mesic/core/player/player_controller.dart';
import 'package:mesic/core/player/queue.dart';

import '../helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('widget state', () {
    test('nothing queued', () {
      expect(widgetStateFor(const PlayerSnapshot(), artPath: '/x', liked: true), {
        'hasTrack': false,
        'title': '',
        'artist': '',
        'artPath': null,
        'playing': false,
        'liked': null,
        'album': '',
        'shuffle': false,
        'repeat': 'off',
        'upNext': null,
        'positionMs': 0,
        'positionAt': 0,
        'durationMs': 0,
      });
    });

    test('a playing song', () {
      final s = PlayerSnapshot(queue: [QueueEntry(1, track(3))], index: 0, playing: true);
      expect(widgetStateFor(s, artPath: '/a.img', liked: false), {
        'hasTrack': true,
        'title': 'Track 3',
        'artist': 'Artist',
        'artPath': '/a.img',
        'playing': true,
        'liked': false,
        'album': track(3).album,
        'shuffle': false,
        'repeat': 'off',
        'upNext': null,
        'positionMs': 0,
        'positionAt': 0,
        'durationMs': track(3).durationMs,
      });
    });

    test('how far the song is, and when that was', () {
      final s = PlayerSnapshot(queue: [QueueEntry(1, track(3))], index: 0, playing: true);
      const p = PositionState(Duration(seconds: 42), Duration.zero, Duration(seconds: 200));
      final m = widgetStateFor(s, position: p, nowMs: 1234);
      expect([m['positionMs'], m['positionAt'], m['durationMs']], [42000, 1234, 200000]);
      // The player doesn't know the length yet: the track's.
      final early = widgetStateFor(s, position: PositionState.zero, nowMs: 1);
      expect(early['durationMs'], track(3).durationMs);
    });

    test('what plays next follows the queue and repeat', () {
      final q = [QueueEntry(1, track(1)), QueueEntry(2, track(2))];
      expect(widgetStateFor(PlayerSnapshot(queue: q, index: 0))['upNext'], 'Track 2 · Artist');
      expect(widgetStateFor(PlayerSnapshot(queue: q, index: 1))['upNext'], isNull);
      expect(widgetStateFor(PlayerSnapshot(queue: q, index: 1, repeat: QueueRepeat.all))['upNext'], 'Track 1 · Artist');
      final one = widgetStateFor(PlayerSnapshot(queue: q, index: 1, repeat: QueueRepeat.one, shuffle: true));
      expect(one['upNext'], 'Track 2 · Artist');
      expect(one['repeat'], 'one');
      expect(one['shuffle'], true);
    });
  });

  group('sync', () {
    const channel = MethodChannel('test/widgets');
    late List<Map<Object?, Object?>> sent;
    late Directory tmp;

    setUp(() {
      sent = [];
      tmp = Directory.systemTemp.createTempSync('mesic_widgets_');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'update');
        sent.add(call.arguments as Map<Object?, Object?>);
        return null;
      });
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      tmp.deleteSync(recursive: true);
    });

    test('sends the song, then its cover, then play state and likes; no repeats', () async {
      final engine = FakeEngine();
      final c = PlayerController(
        engine: engine,
        resolveStreamUrl: (t, tier) async => StreamUrl(url: 'http://s/stream/${t.id}', expiresAt: 1 << 40),
        reportPlay: (_) async {},
        store: MemoryQueueStore(),
      );
      final likeChanges = StreamController<void>.broadcast();
      final liked = <int>{};
      final sync = AndroidWidgetSync(
        c,
        channel: channel,
        art: MediaArtCache(
          coverUrl: (id, size) => Uri.parse('http://s/covers/$id'),
          directory: () async => tmp,
          fetch: (_, _) async => Uint8List.fromList([1]),
        ),
        likes: MediaLikes(
          available: () => true,
          isLiked: (t) => liked.contains(t.id),
          toggle: (_) async {},
          changes: likeChanges.stream,
        ),
      )..start();

      await Future<void>.delayed(Duration.zero);
      expect(sent.single['hasTrack'], false);

      await c.playTracks([track(1)]);
      for (var i = 0; i < 100 && (sent.isEmpty || sent.last['artPath'] == null); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(sent.last['title'], 'Track 1');
      expect(sent.last['playing'], true);
      expect(sent.last['liked'], false);
      expect(File(sent.last['artPath']! as String).existsSync(), isTrue);

      final before = sent.length;
      liked.add(1);
      likeChanges.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(sent.last['liked'], true);
      expect(sent.length, before + 1);

      likeChanges.add(null); // nothing changed: nothing sent
      await Future<void>.delayed(Duration.zero);
      expect(sent.length, before + 1);

      await c.pause();
      await Future<void>.delayed(Duration.zero);
      expect(sent.last['playing'], false);

      // A seek moves the bar and the time on the widgets.
      final beforeSeek = sent.length;
      await c.seek(const Duration(seconds: 90));
      for (var i = 0; i < 50 && sent.length == beforeSeek; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(sent.length, greaterThan(beforeSeek));
      expect(sent.last['positionMs'], 90000);
      await sync.dispose();
    });
  });

  group('launcher shortcuts', () {
    test('parse', () {
      expect(parseShortcut('mesic://shortcut/shuffle-liked'), ShortcutAction.shuffleLiked);
      expect(parseShortcut('mesic://shortcut/resume/'), ShortcutAction.resume);
      expect(parseShortcut('MESIC://shortcut/Device'), ShortcutAction.device);
      expect(parseShortcut('mesic://shortcut/search'), ShortcutAction.search);
      expect(parseShortcut('mesic://shortcut/other'), isNull);
      expect(parseShortcut('mesic://join/ABC123'), isNull);
    });

    test('are handled as actions, not routes', () async {
      final routes = <String>[];
      final actions = <ShortcutAction>[];
      final links = DeepLinks(routes.add, onShortcut: actions.add);
      expect(links.handle('mesic://shortcut/resume'), isTrue);
      expect(links.handle('mesic://join/ABC123'), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(actions, [ShortcutAction.resume]);
      expect(routes, ['/join/ABC123']);
    });
  });
}
