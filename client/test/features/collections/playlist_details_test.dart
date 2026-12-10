// Playlist description and custom cover: model, API calls, the edit dialog and the cover menu.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/shell/sidebar.dart' show sidebarPlaylistsProvider;
import 'package:mesic/core/widgets/widgets.dart' show Artwork, MosaicArtwork, PlaylistArtwork;
import 'package:mesic/features/collections/playlist/playlist_details_sheet.dart';

import '../../helpers.dart';
import 'collections_harness.dart';

const _cover = '0123456789abcdef0123456789abcdef';

/// Phone layout: menus open as sheets (the desktop popup is too narrow for the test font).
const _phone = Size(800, 1000);

void main() {
  group('Playlist model', () {
    test('parses the description; blank or missing is none', () {
      expect(Playlist.fromJson({...playlistJson(1), 'description': 'Late drives'}).description, 'Late drives');
      expect(Playlist.fromJson({...playlistJson(1), 'description': '   '}).description, isNull);
      expect(Playlist.fromJson(playlistJson(1)).description, isNull);
    });
  });

  group('pickCoverImage', () {
    test('returns the bytes and name of an accepted image', () async {
      final picked = await pickCoverImage(
        picker: () async => XFile.fromData(Uint8List.fromList([1, 2, 3]), name: 'art.WEBP', path: '/tmp/art.WEBP'),
      );
      expect(picked!.name, 'art.WEBP');
      expect(picked.bytes, [1, 2, 3]);
    });

    test('cancel is null', () async {
      expect(await pickCoverImage(picker: () async => null), isNull);
    });

    test('refuses other types and files over 5 MB before uploading', () async {
      await expectLater(
        pickCoverImage(
          picker: () async => XFile.fromData(Uint8List(10), name: 'anim.gif', mimeType: 'image/gif'),
        ),
        throwsA(isA<CoverPickException>()),
      );
      await expectLater(
        pickCoverImage(
          picker: () async => XFile.fromData(Uint8List(5 * 1024 * 1024 + 1), name: 'huge.png', path: '/tmp/huge.png'),
        ),
        throwsA(isA<CoverPickException>().having((e) => e.message, 'message', contains('5 MB'))),
      );
    });
  });

  group('playlist page', () {
    late Json playlist;
    late Map<String, Handler> routes;

    setUp(() {
      playlist = {...playlistJson(5), 'description': 'Songs for late drives'};
      routes = {
        'GET playlists': (r) => (200, [playlist]),
        'GET playlists/5': (r) => (
          200,
          {
            'playlist': playlist,
            'tracks': [trackJson(1), trackJson(2), trackJson(3), trackJson(4)],
          },
        ),
        'PATCH playlists/5': (r) {
          final body = r.data as Map<String, dynamic>;
          playlist = {
            ...playlist,
            if (body.containsKey('name')) 'name': body['name'],
            if (body.containsKey('description'))
              'description': (body['description'] as String).isEmpty ? null : body['description'],
          };
          return (200, playlist);
        },
        'POST playlists/5/cover': (r) {
          playlist = {...playlist, 'cover_id': _cover};
          return (204, null);
        },
        'DELETE playlists/5/cover': (r) {
          playlist = {...playlist, 'cover_id': null};
          return (204, null);
        },
      };
    });
    tearDown(() => debugPickCoverFile = null);

    Future<void> openMenuItem(WidgetTester tester, String label) async {
      await tester.tap(find.byTooltip('More').first);
      await pumpFor(tester, const Duration(milliseconds: 500));
      await tester.tap(find.text(label).last);
      await pumpFor(tester, const Duration(milliseconds: 600));
    }

    testWidgets('shows the description and edits it in the details dialog', (tester) async {
      final (container, adapter) = await pumpCollections(tester, routes: routes, size: _phone);
      unawaited(container.read(routerProvider).push('/playlist/5'));
      await pumpFor(tester);
      expect(find.text('Songs for late drives'), findsOneWidget);

      await openMenuItem(tester, 'Edit details');
      expect(find.text('Edit details'), findsWidgets);
      await tester.enterText(find.byKey(const ValueKey('playlist-description')), '  Windows down, volume up  ');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await pumpFor(tester);

      final patch = adapter.requests.lastWhere((r) => r.method == 'PATCH');
      // Only what changed is sent, trimmed.
      expect(patch.data, {'description': 'Windows down, volume up'});
      expect(find.text('Windows down, volume up'), findsOneWidget);
      expect(find.text('Songs for late drives'), findsNothing);

      // Clearing it sends an empty string and the line goes away.
      await openMenuItem(tester, 'Edit details');
      await tester.enterText(find.byKey(const ValueKey('playlist-description')), '');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await pumpFor(tester);
      expect(adapter.requests.lastWhere((r) => r.method == 'PATCH').data, {'description': ''});
      expect(find.byKey(const ValueKey('collection-subtitle')), findsNothing);
    });

    testWidgets('owner changes and removes the cover; it replaces the collage', (tester) async {
      final (container, adapter) = await pumpCollections(tester, routes: routes, size: _phone);
      unawaited(container.read(routerProvider).push('/playlist/5'));
      await pumpFor(tester);
      Finder heroArt() => find.descendant(of: find.byType(PlaylistArtwork).first, matching: find.byType(Artwork));
      expect(find.byType(MosaicArtwork), findsWidgets);
      expect(find.text('Remove cover'), findsNothing);

      debugPickCoverFile = () async => XFile.fromData(
        Uint8List.fromList(utf8.encode('png bytes')),
        name: 'cover.png',
        path: '/tmp/cover.png',
        mimeType: 'image/png',
      );
      await openMenuItem(tester, 'Change cover');
      await pumpFor(tester);

      final upload = adapter.requests.lastWhere((r) => r.method == 'POST' && r.path.endsWith('playlists/5/cover'));
      final form = upload.data as FormData;
      expect(form.files.single.key, 'file');
      expect(form.files.single.value.filename, 'cover.png');
      expect(find.text('Cover updated'), findsOneWidget);
      // The hero shows the uploaded cover (a content-hash id, so a new URL), and the playlist
      // list behind the sidebar, library and home tiles is refetched with it.
      expect(tester.widgetList<Artwork>(heroArt()).map((a) => a.coverId), contains(_cover));
      expect(container.read(sidebarPlaylistsProvider).value!.single.coverId, _cover);

      await pumpFor(tester, const Duration(seconds: 4)); // toast away
      await openMenuItem(tester, 'Remove cover');
      await pumpFor(tester);
      expect(adapter.count('DELETE playlists/5/cover'), 1);
      expect(tester.widgetList<Artwork>(find.byType(Artwork)).where((a) => a.coverId == _cover), isEmpty);
    });

    testWidgets('a refused upload explains what images work', (tester) async {
      routes['POST playlists/5/cover'] = (r) => (400, {'error': 'invalid image'});
      final (container, _) = await pumpCollections(tester, routes: routes, size: _phone);
      unawaited(container.read(routerProvider).push('/playlist/5'));
      await pumpFor(tester);
      debugPickCoverFile = () async => XFile.fromData(Uint8List(4), name: 'broken.jpg', path: '/tmp/broken.jpg');
      await openMenuItem(tester, 'Change cover');
      await pumpFor(tester);
      expect(find.textContaining('JPEG, PNG or WebP under 5 MB'), findsOneWidget);
      await pumpFor(tester, const Duration(seconds: 6)); // let the toast time out
    });

    testWidgets("someone else's playlist has no edit or cover actions", (tester) async {
      playlist = {...playlistJson(5, ownerId: 2), 'description': 'Shared with me'};
      final (container, _) = await pumpCollections(tester, routes: routes, size: _phone);
      unawaited(container.read(routerProvider).push('/playlist/5'));
      await pumpFor(tester);
      expect(find.text('Shared with me'), findsOneWidget);
      await tester.tap(find.byTooltip('More').first);
      await pumpFor(tester, const Duration(milliseconds: 500));
      expect(find.text('Edit details'), findsNothing);
      expect(find.text('Change cover'), findsNothing);
      expect(find.text('Remove cover'), findsNothing);
    });
  });
}
