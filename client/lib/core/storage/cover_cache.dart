// Cover art image provider with a disk cache. Covers are immutable (ids are content hashes),
// so a file once fetched never needs revalidation.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';

/// Loads `url` (a public cover URL) through an on-disk cache keyed by [cacheKey].
@immutable
class CoverImage extends ImageProvider<CoverImage> {
  const CoverImage(this.url, {required this.cacheKey});

  final Uri url;

  /// Stable file-system-safe key, e.g. `<coverId>_<size>`.
  final String cacheKey;

  static Future<Directory?>? _dir;
  static final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..maxConnectionsPerHost = 6;

  /// Overridden in tests (no disk, no network).
  @visibleForTesting
  static Future<Uint8List> Function(Uri url)? debugFetch;

  static Future<Directory?> _cacheDir() => _dir ??= () async {
    try {
      final base = await getApplicationCacheDirectory();
      final d = Directory('${base.path}${Platform.pathSeparator}covers');
      await d.create(recursive: true);
      return d;
    } catch (_) {
      return null; // no disk cache (tests, sandbox quirks): network only
    }
  }();

  /// Raw bytes of a cover (cached). Used by palette extraction too.
  static Future<Uint8List> bytes(Uri url, String cacheKey) async {
    if (debugFetch != null) return debugFetch!(url);
    // Covers of songs on this device (core/local) are files already.
    if (url.scheme == 'file') return File.fromUri(url).readAsBytes();
    final dir = await _cacheDir();
    final file = dir == null ? null : File('${dir.path}${Platform.pathSeparator}$cacheKey');
    if (file != null && await file.exists()) {
      try {
        final b = await file.readAsBytes();
        if (b.isNotEmpty) return b;
      } catch (_) {}
    }
    final req = await _http.getUrl(url);
    final res = await req.close();
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw HttpException('cover ${res.statusCode}', uri: url);
    }
    final b = await consolidateHttpClientResponseBytes(res);
    if (file != null) {
      // Write via a temp file so a crash never leaves a truncated cover behind.
      final tmp = File('${file.path}.part');
      unawaited(tmp.writeAsBytes(b, flush: true).then((_) => tmp.rename(file.path)).catchError((_) => tmp));
    }
    return b;
  }

  @override
  Future<CoverImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(CoverImage key, ImageDecoderCallback decode) => MultiFrameImageStreamCompleter(
    codec: _load(key, decode),
    scale: 1.0,
    debugLabel: key.cacheKey,
    informationCollector: () => [DiagnosticsProperty<Uri>('Cover', key.url)],
  );

  Future<ui.Codec> _load(CoverImage key, ImageDecoderCallback decode) async {
    final b = await bytes(key.url, key.cacheKey);
    return decode(await ui.ImmutableBuffer.fromUint8List(b));
  }

  @override
  bool operator ==(Object other) => other is CoverImage && other.cacheKey == cacheKey && other.url == url;

  @override
  int get hashCode => Object.hash(cacheKey, url);

  @override
  String toString() => 'CoverImage($cacheKey)';
}

/// Server cover sizes (it rounds up to these anyway).
int coverBucket(double logicalPx, double devicePixelRatio) {
  final px = logicalPx * devicePixelRatio;
  if (px <= 64) return 64;
  if (px <= 128) return 128;
  if (px <= 256) return 256;
  return 512;
}
