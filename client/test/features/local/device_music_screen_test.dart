// On this device in the real app: the list, playing a file, and server features kept out.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/local/local_library.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/router/router.dart';

import '../../helpers.dart';
import '../collections/collections_harness.dart';

class _FixedLibrary extends LocalLibrary {
  _FixedLibrary(this.tracks);
  final List<LocalTrack> tracks;

  @override
  LocalLibraryState build() =>
      LocalLibraryState(loaded: true, access: LocalAccess.granted, tracks: tracks, folders: const ['/music']);

  @override
  Future<LocalTrack?> lookup(Id id) async => tracks.where((t) => t.id == id).firstOrNull;

  @override
  Future<void> rescan() async {}
}

void main() {
  late Directory tmp;
  late List<LocalTrack> tracks;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mesic_device_screen');
    tracks = [
      for (final (i, title) in ['Morning Light', 'Night Drive'].indexed)
        LocalTrack(
          path: (File('${tmp.path}/$i.mp3')..writeAsBytesSync([0])).path,
          modifiedMs: 0,
          size: 1,
          title: title,
          artist: 'Local Band',
          album: 'Home Tapes',
          trackNo: i + 1,
          durationMs: 180000,
          codec: 'MP3',
        ),
    ];
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  testWidgets('lists the songs and plays the file itself, without telling the server', (tester) async {
    final (c, adapter) = await pumpCollections(
      tester,
      routes: const {},
      overrides: [localLibraryProvider.overrideWith(() => _FixedLibrary(tracks))],
    );
    unawaited(c.read(routerProvider).push('/device'));
    await pumpFor(tester);
    expect(find.text('On this device'), findsWidgets);
    expect(find.text('Morning Light'), findsOneWidget);
    expect(find.text('Night Drive'), findsOneWidget);

    await tester.tap(find.text('Night Drive'));
    // The player checks the file on disk (real I/O).
    for (var i = 0; i < 5 && (c.read(audioEngineProvider) as FakeEngine).loads.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await pumpFor(tester);
    final player = c.read(playerProvider);
    expect(player.track?.title, 'Night Drive');
    expect(isLocalId(player.track!.id), isTrue);
    final engine = c.read(audioEngineProvider) as FakeEngine;
    expect(engine.loads.last.source.url, Uri.file(tracks[1].path));
    expect(adapter.count('GET tracks/${player.track!.id}/stream-url'), 0);
  });
}
