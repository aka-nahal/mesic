// Drag and drop: what a drop adds to On this device, which songs it plays and in what order,
// and playing versus queueing.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/local/local_library.dart';
import 'package:mesic/core/platform/file_drop.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers.dart';

LocalTrack _song(String path, {String? album}) =>
    LocalTrack(path: path, modifiedMs: 0, size: 1, title: path.split('/').last, album: album, durationMs: 1000);

/// A library with fixed songs; adding a folder "finds" the songs [onDisk] holds under it.
class _FakeLibrary extends LocalLibrary {
  _FakeLibrary(this.start, this.onDisk);
  final List<LocalTrack> start;
  final List<LocalTrack> onDisk;
  final added = <String>[];

  @override
  LocalLibraryState build() =>
      LocalLibraryState(loaded: true, tracks: start, folders: const ['/music'], liked: const {'/music/b/2.mp3'});

  @override
  Future<void> get ready async {}

  @override
  Future<void> addFolder(String path) async {
    added.add(path);
    state = state.copyWith(
      folders: [...state.folders, path],
      tracks: [
        ...state.tracks,
        for (final t in onDisk)
          if (t.path.startsWith('$path/')) t,
      ],
    );
  }

  @override
  Future<void> rescan() async {}
}

void main() {
  bool dirs(String p) => const {'/music/b', '/home/me/Downloads/live', '/music'}.contains(p);

  group('plan', () {
    test('folders join unless already scanned; songs bring their folder; other files are ignored', () {
      final p = planDrop(
        [
          '/music/b',
          '/home/me/Downloads/live',
          '/home/me/Desktop/demo.FLAC',
          '/home/me/Desktop/take2.mp3',
          '/music/a/1.mp3',
          '/home/me/notes.txt',
        ],
        folders: ['/music'],
        isDir: dirs,
      );
      expect(p.dirs, ['/music/b', '/home/me/Downloads/live']);
      expect(p.files, ['/home/me/Desktop/demo.FLAC', '/home/me/Desktop/take2.mp3', '/music/a/1.mp3']);
      expect(p.addFolders, [
        '/home/me/Downloads/live',
        '/home/me/Desktop',
      ], reason: 'once each, /music already scanned');
    });

    test('only unsupported files: nothing to do', () {
      expect(planDrop(['/a/b.txt', '/a/c.pdf'], folders: const [], isDir: (_) => false).isEmpty, isTrue);
    });

    test('Windows paths', () {
      final p = planDrop([r'C:\Users\me\Music\x.mp3'], folders: [r'C:\Users\me\Music'], isDir: (_) => false, sep: r'\');
      expect(p.addFolders, isEmpty);
      expect(p.files, [r'C:\Users\me\Music\x.mp3']);
    });
  });

  test('songs: dropped files first in drop order, then each folder, no repeats, likes kept', () {
    final library = [_song('/music/a/1.mp3'), _song('/music/b/1.mp3'), _song('/music/b/2.mp3'), _song('/x/9.mp3')];
    final plan = planDrop(['/music/b/2.mp3', '/music/b'], folders: ['/music'], isDir: dirs);
    final tracks = tracksForDrop(plan, library, liked: {'/music/b/2.mp3'});
    expect(tracks.map((t) => t.title), ['2.mp3', '1.mp3']);
    expect(tracks.first.liked, isTrue);
    expect(tracks.every((t) => t.id < 0), isTrue, reason: 'songs on this device');
  });

  group('drop', () {
    late ProviderContainer c;
    late _FakeLibrary lib;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      lib = _FakeLibrary([_song('/music/a/1.mp3'), _song('/music/b/2.mp3')], [_song('/home/me/Desktop/demo.mp3')]);
      c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          audioEngineProvider.overrideWithValue(FakeEngine()),
          localLibraryProvider.overrideWith(() => lib),
        ],
      );
      addTearDown(c.dispose);
    });

    test('nothing playing: plays the drop, adding a new folder', () async {
      final msg = await runDrop(c.read, ['/home/me/Desktop/demo.mp3'], isDir: (_) => false);
      expect(lib.added, ['/home/me/Desktop']);
      expect(msg, 'Playing “demo.mp3” · its folder is now in On this device');
      expect(c.read(playerProvider).track!.title, 'demo.mp3');
    });

    test('something playing: the drop goes to the end of the queue', () async {
      await c.read(playerProvider.notifier).playTracks([track(1)]);
      final msg = await runDrop(c.read, ['/music/b', '/music/a/1.mp3'], isDir: dirs);
      expect(lib.added, isEmpty);
      expect(msg, 'Added 2 songs to the queue');
      expect(c.read(playerProvider).queue.map((e) => e.track.title), ['Track 1', '1.mp3', '2.mp3']);
    });

    test('nothing playable', () async {
      expect(
        await runDrop(c.read, ['/home/me/a.txt'], isDir: (_) => false),
        'Drop music files or folders to play them',
      );
    });
  });
}
