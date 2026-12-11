// Cover files for the OS media controls (Android notification, Quick Settings card, lock
// screen, Bluetooth; MPRIS; Windows SMTC; macOS Now Playing).
//
// The OS reads the artwork itself, so it has to be a plain file it can open: audio_service
// turns a file:// art URI into the bitmap it hands to the system. We fetch server covers
// through the app's own cover cache (the same bytes the app shows) and copy them, and the
// covers of songs on this device, to a file with a safe name: the plugin parses the path as a
// URI on Android, so a folder cover such as `.../#1 Hits [2003]/cover.jpg` would not load.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';
import '../storage/cover_cache.dart';

/// Edge of the server cover we ask for: the media card is at most ~400 dp tall-ish on a
/// tablet; 512 px is sharp there and far below the system's bitmap limits.
const mediaArtSize = 512;

class MediaArtCache {
  MediaArtCache({
    required this.coverUrl,
    Future<Directory?> Function()? directory,
    Future<Uint8List> Function(Uri url, String cacheKey)? fetch,
    this.maxFiles = 120,
  }) : _directory = directory ?? _defaultDirectory,
       _fetch = fetch ?? CoverImage.bytes;

  /// The server URL of a cover (null while signed out).
  final Uri? Function(String coverId, int size) coverUrl;
  final Future<Directory?> Function() _directory;
  final Future<Uint8List> Function(Uri url, String cacheKey) _fetch;

  /// Older art files beyond this many are removed (each is ~30–80 KB).
  final int maxFiles;

  final _ready = <String, String>{};
  final _pending = <String, Future<String?>>{};
  Future<Directory?>? _dir;

  static Future<Directory?> _defaultDirectory() async {
    try {
      final base = await getApplicationCacheDirectory();
      return Directory('${base.path}${Platform.pathSeparator}media_art');
    } catch (_) {
      return null;
    }
  }

  /// The art file for [coverId] if it is already on disk (no I/O).
  String? cached(String coverId) => _ready[coverId];

  /// The art file for [coverId], fetching or copying it first; null when there is none
  /// (signed out, offline without a cached cover, missing file). Never throws.
  Future<String?> resolve(String coverId) {
    final hit = _ready[coverId];
    if (hit != null) return Future.value(hit);
    // Block body: returning the removed future from whenComplete would make it wait on itself.
    return _pending[coverId] ??= _resolve(coverId).whenComplete(() {
      _pending.remove(coverId);
    });
  }

  Future<String?> _resolve(String coverId) async {
    try {
      final dir = await (_dir ??= _directory().then((d) async {
        await d?.create(recursive: true);
        return d;
      }));
      if (dir == null) return null;
      final out = File('${dir.path}${Platform.pathSeparator}${artFileName(coverId)}');
      if (!await out.exists() || await out.length() == 0) {
        final Uint8List bytes;
        final local = localCoverPath(coverId);
        if (local != null) {
          final src = File(local);
          if (!await src.exists()) return null;
          bytes = await src.readAsBytes();
        } else {
          final url = coverUrl(coverId, mediaArtSize);
          if (url == null) return null;
          bytes = await _fetch(url, '${coverId}_$mediaArtSize');
        }
        if (bytes.isEmpty) return null;
        // Through a temp file: the OS must never read a half-written cover.
        final tmp = File('${out.path}.part');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(out.path);
        await _prune(dir);
      }
      return _ready[coverId] = out.path;
    } catch (e) {
      debugPrint('Media art for $coverId: $e');
      return null;
    }
  }

  Future<void> _prune(Directory dir) async {
    try {
      final files = await dir.list().where((e) => e is File && !e.path.endsWith('.part')).cast<File>().toList();
      if (files.length <= maxFiles) return;
      final dated = [for (final f in files) (f, (await f.stat()).modified)]..sort((a, b) => a.$2.compareTo(b.$2));
      // Oldest first; the cover on screen right now was just written, so it is never one.
      for (final (f, _) in dated.take(files.length - maxFiles)) {
        _ready.removeWhere((_, path) => path == f.path);
        await f.delete();
      }
    } catch (_) {}
  }
}

/// A file name for [coverId] that is safe in any path and as a URI: hex digest only.
@visibleForTesting
String artFileName(String coverId) => '${sha1.convert(utf8.encode(coverId))}.img';
