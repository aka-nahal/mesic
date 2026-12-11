// On this device: ids, the index format, folder scans, tag fallbacks and lyrics lookup order.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/local/local_library.dart';
import 'package:mesic/core/local/local_tags.dart';
import 'package:mesic/core/models/models.dart';

class _FakePlatform extends DeviceMusicPlatform {
  const _FakePlatform(this.root);
  final String root;

  @override
  bool get usesMediaStore => false;
  @override
  bool get usesFolders => true;
  @override
  Future<bool> hasPermission() async => true;
  @override
  List<String> defaultFolders() => [root];
}

void main() {
  late Directory tmp;
  late Directory music;
  late Directory data;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mesic_local_test');
    music = Directory('${tmp.path}/Music')..createSync();
    data = Directory('${tmp.path}/data');
    Directory('${data.path}/covers').createSync(recursive: true);
    Directory('${data.path}/lyrics').createSync(recursive: true);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [
        deviceMusicPlatformProvider.overrideWithValue(_FakePlatform(music.path)),
        localMusicDirProvider.overrideWithValue(Future.value(data)),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('local ids are negative, stable and distinct', () {
    final a = localIdFor('/sdcard/Music/a.mp3');
    expect(a, isNegative);
    expect(localIdFor('/sdcard/Music/a.mp3'), a);
    expect(localIdFor('/sdcard/Music/b.mp3'), isNot(a));
    expect(isLocalId(a), isTrue);
    expect(isLocalId(42), isFalse);
    expect(a.abs(), lessThan(1 << 53), reason: 'fits a JSON number');
  });

  test('a local song becomes a track with a local cover and round-trips through the index', () {
    const t = LocalTrack(
      path: '/m/x.flac',
      modifiedMs: 5,
      size: 9,
      title: 'Song',
      artist: 'Band',
      album: 'Record',
      trackNo: 3,
      year: 2001,
      durationMs: 1234,
      cover: '/covers/a.jpg',
      hasLyrics: true,
      codec: 'FLAC',
    );
    final track = t.toTrack(liked: true);
    expect(track.id, t.id);
    expect(isLocalId(track.albumId), isTrue);
    expect(localCoverPath(track.coverId), '/covers/a.jpg');
    expect(track.liked, isTrue);
    final back = LocalTrack.fromJson(t.toJson())!;
    expect(back.toJson(), t.toJson());
    expect(const LocalTrack(path: '/m/y.mp3', modifiedMs: 0, size: 0, title: 'y').toTrack().artist, 'Unknown artist');
  });

  test('an unreadable file still becomes a song named after the file', () {
    final f = File('${music.path}/07 Night Drive.mp3')..writeAsBytesSync(List.filled(64, 1));
    final t = readOne(DeviceFile(path: f.path, artist: '<unknown>'), '${data.path}/covers')!;
    expect(t.title, '07 Night Drive');
    expect(t.artist, isNull, reason: "MediaStore's <unknown> is no artist");
    expect(t.codec, 'MP3');
    expect(readOne(DeviceFile(path: '${music.path}/gone.mp3'), data.path), isNull);
  });

  test('folder walks find songs, skip hidden folders and other files', () {
    File('${music.path}/a.flac').writeAsBytesSync([0]);
    Directory('${music.path}/Album').createSync();
    File('${music.path}/Album/b.M4A').writeAsBytesSync([0]);
    File('${music.path}/Album/cover.jpg').writeAsBytesSync([0]);
    Directory('${music.path}/.cache').createSync();
    File('${music.path}/.cache/c.mp3').writeAsBytesSync([0]);
    final found = walkFolders([music.path, '${tmp.path}/nope']).map((f) => f.path.split('/').last).toSet();
    expect(found, {'a.flac', 'b.M4A'});
  });

  test('scan, likes, and lyrics: imported beats synced .lrc beats nothing', () async {
    final song = File('${music.path}/Track.mp3')..writeAsBytesSync(List.filled(32, 0));
    final c = container();
    final lib = c.read(localLibraryProvider.notifier);
    await lib.ready;
    await lib.rescan();
    final s = c.read(localLibraryProvider);
    expect(s.access, LocalAccess.granted);
    expect(s.tracks.map((t) => t.path), [song.path]);
    final id = s.tracks.single.id;
    expect(c.read(localTracksProvider).single.id, id);

    expect(await lib.lyrics(id), isNull);
    File('${music.path}/Track.lrc').writeAsStringSync('[00:01.00]Hello\n[00:03.50]World');
    final side = (await lib.lyrics(id))!;
    expect(side.synced, isTrue);
    expect(side.source, 'sidecar');
    expect(side.lines.map((l) => l.text), ['Hello', 'World']);

    await lib.importLyrics(id, 'Just words\nNo stamps');
    final imported = (await lib.lyrics(id))!;
    expect(imported.source, 'imported');
    expect(imported.synced, isFalse);
    await lib.clearImportedLyrics(id);
    expect((await lib.lyrics(id))!.source, 'sidecar');

    await lib.setLiked(id, true);
    expect(c.read(localTracksProvider).single.liked, isTrue);

    // A fresh start reads the saved index (likes included) before any scan.
    final again = container();
    await again.read(localLibraryProvider.notifier).ready;
    expect(again.read(localTracksProvider).single.liked, isTrue);
    await again.read(localLibraryProvider.notifier).rescan(); // its own background scan

    // A removed file leaves at the next scan.
    song.deleteSync();
    await lib.rescan();
    expect(c.read(localLibraryProvider).tracks, isEmpty);
  });

  test('desktop: a song dropped into a watched folder shows up on its own', () async {
    final c = container();
    final lib = c.read(localLibraryProvider.notifier);
    await lib.ready;
    await lib.rescan();
    expect(c.read(localLibraryProvider).tracks, isEmpty);
    File('${music.path}/new.ogg').writeAsBytesSync([0]);
    final until = DateTime.now().add(LocalLibrary.watchSettle + const Duration(seconds: 5));
    while (c.read(localLibraryProvider).tracks.isEmpty && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(c.read(localLibraryProvider).tracks.single.title, 'new');
    await lib.rescan(); // let any follow-up scan finish before the folder goes
  });

  group('real files', () {
    // Made with ffmpeg: an ID3v2.3 MP3 with a cover and LRC in USLT, and a FLAC with plain
    // LYRICS plus a SYNCEDLYRICS comment.
    const dir = 'test/core/local/fixtures';

    test('ID3v2.3: tags, the embedded cover and synced USLT lyrics', () {
      final t = readOne(const DeviceFile(path: '$dir/id3v23.mp3'), '${data.path}/covers')!;
      expect(t.title, 'Sine Song');
      expect(t.artist, 'Test Band');
      expect(t.album, 'Test Album');
      expect(t.trackNo, 2);
      expect(t.year, 2024);
      expect(t.genre, 'Electronic');
      expect(t.codec, 'MP3');
      expect(t.hasLyrics, isTrue);
      expect(t.cover, isNotNull);
      expect(File(t.cover!).lengthSync(), greaterThan(0));
      final l = Lyrics.parseLrc(readEmbeddedLyrics(t.path)!);
      expect([for (final x in l.lines) (x.timeMs, x.text)], [(1000, 'Hello there'), (3000, 'Second line')]);
    });

    test('Vorbis comments: synced lyrics win over plain ones; MediaStore length wins', () {
      final t = readOne(const DeviceFile(path: '$dir/vorbis.flac', durationMs: 1000), '${data.path}/covers')!;
      expect(t.title, 'Flac Tune');
      expect(t.trackNo, 1);
      expect(t.durationMs, 1000);
      final l = Lyrics.parseLrc(readEmbeddedLyrics(t.path)!);
      expect(l.synced, isTrue);
      expect(l.lines.single.text, 'Synced flac');
    });
  });
}
