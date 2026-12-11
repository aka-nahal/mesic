import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/media_art.dart';
import 'package:mesic/core/player/media_session.dart';
import 'package:mesic/core/player/player_controller.dart';
import 'package:mesic/core/player/queue.dart';

import '../helpers.dart';

Track localTrack(int id, String cover) => Track.fromJson({...trackJson(id), 'cover_id': '$localCoverPrefix$cover'});

List<String?> customNames(PlaybackState s) => [
  for (final c in s.controls)
    if (c.action == MediaAction.custom) c.androidIcon,
];

Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Waits (real time: the art cache does file I/O) until [ok] holds.
Future<void> until(bool Function() ok) async {
  for (var i = 0; i < 200 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ok(), isTrue);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mesic_media_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('playback state', () {
    PlayerSnapshot snap(Track t, {bool shuffle = false, QueueRepeat repeat = QueueRepeat.off}) =>
        PlayerSnapshot(queue: [QueueEntry(1, t)], index: 0, playing: true, shuffle: shuffle, repeat: repeat);

    test('server songs get like and shuffle in the two custom slots', () {
      final s = buildPlaybackState(snap(track(1)), position: Duration.zero, liked: false);
      expect(s.controls.take(3).map((c) => c.action), [
        MediaAction.skipToPrevious,
        MediaAction.pause,
        MediaAction.skipToNext,
      ]);
      expect(customNames(s), [
        'drawable/ic_media_favorite_border',
        'drawable/ic_media_shuffle_off',
        'drawable/ic_media_repeat_off',
      ]);
      expect(s.androidCompactActionIndices, [0, 1, 2]);
      expect(s.systemActions, contains(MediaAction.seek));
    });

    test('liked, shuffled and repeat-one show their own icons', () {
      final s = buildPlaybackState(
        snap(track(1), shuffle: true, repeat: QueueRepeat.one),
        position: Duration.zero,
        liked: true,
      );
      expect(customNames(s), [
        'drawable/ic_media_favorite',
        'drawable/ic_media_shuffle_on',
        'drawable/ic_media_repeat_one',
      ]);
      expect(s.shuffleMode, AudioServiceShuffleMode.all);
      expect(s.repeatMode, AudioServiceRepeatMode.one);
    });

    test('songs that cannot be liked get shuffle and repeat instead', () {
      final s = buildPlaybackState(snap(localTrack(-3, '/m/c.jpg')), position: Duration.zero);
      expect(customNames(s), ['drawable/ic_media_shuffle_off', 'drawable/ic_media_repeat_off']);
    });

    test('nothing queued: standard buttons only, idle', () {
      final s = buildPlaybackState(const PlayerSnapshot(), position: Duration.zero, liked: false);
      expect(customNames(s), isEmpty);
      expect(s.processingState, AudioProcessingState.idle);
    });
  });

  test('who can like what', () {
    MediaLikes likes({required bool signedIn}) => MediaLikes(
      available: () => signedIn,
      isLiked: (t) => t.id == -3,
      toggle: (_) async {},
      changes: const Stream.empty(),
    );
    final device = localTrack(-3, '/m/c.jpg');
    expect(likedState(null, likes(signedIn: true)), isNull);
    expect(likedState(track(1), null), isNull);
    expect(likedState(track(1), likes(signedIn: true)), isFalse);
    expect(likedState(track(1), likes(signedIn: false)), isNull, reason: 'server songs need an account');
    expect(likedState(device, likes(signedIn: false)), isTrue, reason: 'device songs are liked on the device');
  });

  test('media item carries title, artist, album, length and the art file', () {
    final i = mediaItemFor(track(4), artPath: '/cache/media_art/x.img', position: 3, count: 12);
    expect(i.extras, {'android.media.metadata.TRACK_NUMBER': 3, 'android.media.metadata.NUM_TRACKS': 12});
    expect(i.title, 'Track 4');
    expect(i.artist, 'Artist');
    expect(i.album, 'Album 1');
    expect(i.duration, const Duration(milliseconds: 200000));
    expect(i.artUri, Uri.file('/cache/media_art/x.img'));
  });

  group('art cache', () {
    test('fetches a server cover once into a file with a safe name', () async {
      var fetches = 0;
      final art = MediaArtCache(
        coverUrl: (id, size) => Uri.parse('http://s/api/v1/covers/$id?size=$size'),
        directory: () async => tmp,
        fetch: (url, key) async {
          fetches++;
          expect(url.queryParameters['size'], '512');
          expect(key, 'c1_512');
          return Uint8List.fromList([1, 2, 3]);
        },
      );
      final paths = await Future.wait([art.resolve('c1'), art.resolve('c1')]);
      expect(fetches, 1);
      expect(paths[0], paths[1]);
      expect(File(paths[0]!).readAsBytesSync(), [1, 2, 3]);
      expect(paths[0]!.split(Platform.pathSeparator).last, matches(RegExp(r'^[0-9a-f]{40}\.img$')));
      expect(art.cached('c1'), paths[0]);
    });

    test('copies covers of songs on this device, even from awkward folders', () async {
      final folder = Directory('${tmp.path}/#1 Hits [100%]?')..createSync();
      final cover = File('${folder.path}/cover.jpg')..writeAsBytesSync([9, 9]);
      final art = MediaArtCache(coverUrl: (_, _) => null, directory: () async => Directory('${tmp.path}/art'));
      final path = await art.resolve('$localCoverPrefix${cover.path}');
      expect(path, isNotNull);
      expect(path, isNot(contains('#')));
      expect(File(path!).readAsBytesSync(), [9, 9]);
    });

    test('no art while signed out or when the file is gone, and no throw on fetch errors', () async {
      final art = MediaArtCache(
        coverUrl: (id, size) => id == 'boom' ? Uri.parse('http://s/x') : null,
        directory: () async => tmp,
        fetch: (_, _) => throw const SocketException('offline'),
      );
      expect(await art.resolve('c1'), isNull);
      expect(await art.resolve('$localCoverPrefix/nope/cover.jpg'), isNull);
      expect(await art.resolve('boom'), isNull);
    });

    test('keeps at most maxFiles covers', () async {
      final art = MediaArtCache(
        coverUrl: (id, size) => Uri.parse('http://s/$id'),
        directory: () async => tmp,
        fetch: (_, _) async => Uint8List.fromList([1]),
        maxFiles: 2,
      );
      for (final id in ['a', 'b', 'c', 'd']) {
        await art.resolve(id);
        await settle();
      }
      expect(tmp.listSync().whereType<File>(), hasLength(lessThanOrEqualTo(2)));
      expect(art.cached('d'), isNotNull);
    });
  });

  group('handler', () {
    late FakeEngine engine;
    late PlayerController c;
    late StreamController<void> likeChanges;
    final liked = <int>{};
    final fetch = Completer<Uint8List>();

    setUp(() {
      engine = FakeEngine();
      c = PlayerController(
        engine: engine,
        resolveStreamUrl: (t, tier) async => StreamUrl(url: 'http://s/stream/${t.id}', expiresAt: 1 << 40),
        reportPlay: (_) async {},
        store: MemoryQueueStore(),
      );
      likeChanges = StreamController<void>.broadcast();
      liked.clear();
    });

    MesicAudioHandler handler({Future<Uint8List> Function(Uri, String)? fetchArt}) => MesicAudioHandler(
      c,
      art: MediaArtCache(
        coverUrl: (id, size) => Uri.parse('http://s/covers/$id'),
        directory: () async => tmp,
        fetch: fetchArt ?? (_, _) => fetch.future,
      ),
      likes: MediaLikes(
        available: () => true,
        isLiked: (t) => liked.contains(t.id),
        toggle: (t) async {
          liked.contains(t.id) ? liked.remove(t.id) : liked.add(t.id);
          likeChanges.add(null);
        },
        changes: likeChanges.stream,
      ),
    );

    test('shows the words at once and the cover when it arrives', () async {
      final h = handler(fetchArt: (_, _) async => Uint8List.fromList([7]));
      await c.playTracks([track(1), track(2)]);
      await settle();
      expect(h.mediaItem.value!.title, 'Track 1');
      await until(() => h.mediaItem.value!.artUri != null);
      final item = h.mediaItem.value!;
      expect(item.artUri!.scheme, 'file');
      expect(File(item.artUri!.toFilePath()).readAsBytesSync(), [7]);
      await h.close();
    });

    test('a cover that arrives after the song changed is not shown for the new song', () async {
      final slow = Completer<Uint8List>();
      var first = true;
      final h = handler(
        fetchArt: (url, _) {
          if (first) {
            first = false;
            return slow.future;
          }
          return Future.value(Uint8List.fromList([2]));
        },
      );
      final t2 = Track.fromJson({...trackJson(2), 'cover_id': 'c2'});
      await c.playTracks([track(1), t2]);
      await settle();
      await c.next();
      await settle();
      await until(() => h.mediaItem.value!.artUri != null);
      slow.complete(Uint8List.fromList([1]));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final item = h.mediaItem.value!;
      expect(item.title, 'Track 2');
      expect(File(item.artUri!.toFilePath()).readAsBytesSync(), [2]);
      await h.close();
    });

    test('like from the media card toggles the like and updates the icon', () async {
      final h = handler();
      await c.playTracks([track(1)]);
      await settle();
      expect(customNames(h.playbackState.value).first, 'drawable/ic_media_favorite_border');
      await h.customAction(MediaActions.like);
      await settle();
      expect(liked, {1});
      expect(customNames(h.playbackState.value).first, 'drawable/ic_media_favorite');
      await h.close();
    });

    test('shuffle and repeat actions drive the player', () async {
      final h = handler();
      await c.playTracks([track(1), track(2)]);
      await h.customAction(MediaActions.shuffle);
      expect(c.state.shuffle, isTrue);
      await h.customAction(MediaActions.repeat);
      expect(c.state.repeat, isNot(QueueRepeat.off));
      await settle();
      expect(h.playbackState.value.shuffleMode, AudioServiceShuffleMode.all);
      await h.close();
    });

    test('the length is corrected once the engine knows it', () async {
      final h = handler();
      await c.playTracks([track(1, durationMs: 0)]);
      await settle();
      expect(h.mediaItem.value!.duration, isNull);
      engine.dur = const Duration(minutes: 4);
      engine.tick(const Duration(seconds: 1));
      await settle();
      expect(h.mediaItem.value!.duration, const Duration(minutes: 4));
      await h.close();
    });
  });
}
