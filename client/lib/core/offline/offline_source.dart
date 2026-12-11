// The hook between playback / likes and the offline engine.
//
// The player asks `ref.read(offlineSourceProvider).streamUrl(track, tier)` instead of the API
// directly: a downloaded, unlocked copy wins (as in the old client), served decrypted over
// loopback by a server running in its own isolate. Online, a copy below a quality the user
// picked explicitly (not Auto) is skipped so that choice streams. The URL reports the copy's
// real tier and format and is marked `downloaded`. Play reports and likes made without a
// connection are queued in the offline database and sent when the server answers again;
// Liked Songs falls back to the last list seen.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_error.dart';
import '../auth/session.dart';
import '../local/local_library.dart';
import '../models/models.dart';
import '../player/player_providers.dart' show networkKindProvider, qualityPrefsProvider;
import 'download_manager.dart';
import 'local_server.dart';
import 'mcache.dart';
import 'offline_providers.dart';

/// See the file comment. Created at app start by the player (which also boots the engine).
final offlineSourceProvider = Provider<OfflineSource>((ref) {
  final m = ref.watch(downloadManagerProvider);
  final server = m == null ? null : LocalAudioServer();
  StreamSubscription<Id>? sub;
  if (m != null && server != null) {
    sub = server.damaged.listen((id) async {
      await server.forget(id);
      await m.markDamaged(id);
    });
  }
  ref.onDispose(() {
    unawaited(sub?.cancel());
    unawaited(server?.close());
  });
  return OfflineSource(ref, m, server);
});

class OfflineSource {
  OfflineSource(this._ref, this._manager, this._server);

  final Ref _ref;
  final DownloadManager? _manager;
  final LocalAudioServer? _server;

  /// Local URLs never need re-signing.
  static const _localLifetime = Duration(days: 365);

  /// A loopback URL for the downloaded copy of [track], or null to stream it.
  Future<StreamUrl?> localStream(Track track, Tier tier) async {
    final m = _manager, s = _server;
    if (m == null || s == null) return null;
    final f = await m.localFile(track.id);
    if (f == null) return null;
    final have = f.tier;
    if (!m.isOffline && have != null && have.index < tier.index) {
      // Online: only a quality the user picked by hand beats the download.
      final choice = _ref.read(qualityPrefsProvider).forNetwork(_ref.read(networkKindProvider));
      if (choice != TierChoice.auto) return null;
    }
    final Uri url;
    try {
      await s.precheck(f);
      url = await s.urlFor(track.id, f);
    } on McacheException {
      await m.markDamaged(track.id);
      return null;
    } catch (e) {
      debugPrint('Local playback unavailable: $e');
      return null;
    }
    unawaited(m.verifyOnce(track.id)); // the whole file, in the background
    final expires = DateTime.now().add(_localLifetime).millisecondsSinceEpoch ~/ 1000;
    final fmt = f.format;
    return StreamUrl(
      url: url.toString(),
      expiresAt: expires,
      tier: have,
      codec: fmt?.codec ?? (have == null || have == Tier.original ? null : 'AAC'),
      bitrateKbps: fmt?.kbps ?? (have == null || have == Tier.original ? null : have.kbps),
      sampleRate: fmt?.sampleRate,
      lossless: fmt?.lossless ?? false,
      downloaded: true,
    );
  }

  /// What the player plays: the download when there is one, else a signed stream URL.
  /// Offline without a playable download, the error says why.
  Future<StreamUrl> streamUrl(Track track, Tier tier) async {
    if (isLocalId(track.id)) return deviceStream(track);
    final local = await localStream(track, tier);
    if (local != null) return local;
    try {
      return await _ref.read(apiProvider).streamUrl(track.id, tier);
    } on NetworkException {
      throw NetworkException(_unavailable(track));
    }
  }

  /// A song from this device's own storage (core/local): its file, as it is.
  Future<StreamUrl> deviceStream(Track track) async {
    final t = await _ref.read(localLibraryProvider.notifier).lookup(track.id);
    if (t == null || !await File(t.path).exists()) {
      throw const NotFoundException(serverMessage: 'This song is no longer on this device.');
    }
    final expires = DateTime.now().add(_localLifetime).millisecondsSinceEpoch ~/ 1000;
    const lossless = {'FLAC', 'WAV', 'AIFF', 'ALAC'};
    return StreamUrl(
      url: Uri.file(t.path).toString(),
      expiresAt: expires,
      tier: Tier.original,
      codec: t.codec,
      bitrateKbps: t.bitrateKbps,
      sampleRate: t.sampleRate,
      lossless: lossless.contains(t.codec),
      downloaded: true,
    );
  }

  String _unavailable(Track track) {
    final snap = _manager?.snapshot;
    final item = snap?.item(track.id);
    final lock = snap?.lock;
    if (item != null && item.isDone && lock != null) {
      return "You're offline and downloads are locked: ${lock.title}.";
    }
    if (item != null && item.state == DownloadState.failed) {
      return "You're offline and the download of this song failed.";
    }
    return "You're offline and this song isn't downloaded.";
  }

  /// Reports a play (queued while offline).
  Future<void> reportPlay(PlayReport report) async {
    if (isLocalId(report.trackId)) return; // the server doesn't know this device's songs
    final m = _manager;
    Future<void> send() => _ref.read(apiProvider).reportPlay(report);
    return m == null ? send() : m.reportPlay(report, send);
  }

  /// Likes or unlikes a track (queued while offline).
  Future<void> setLiked(Id trackId, bool liked) async {
    if (isLocalId(trackId)) return _ref.read(localLibraryProvider.notifier).setLiked(trackId, liked);
    final m = _manager;
    Future<void> send() => _ref.read(apiProvider).setLiked(trackId, liked);
    return m == null ? send() : m.setLiked(trackId, liked, send);
  }

  /// Liked Songs; offline, the last list seen plus this device's offline likes and unlikes.
  Future<List<Track>> liked() {
    final m = _manager;
    Future<List<Track>> fetch() => _ref.read(apiProvider).liked();
    return m == null ? fetch() : m.liked(fetch);
  }
}
