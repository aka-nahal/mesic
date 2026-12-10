// The hook between playback / likes and the offline engine.
//
// The player asks `ref.read(offlineSourceProvider).streamUrl(track, tier)` instead of the API
// directly: a downloaded copy wins when one exists (always while offline; online only when it
// is at least the requested tier, so choosing a higher quality still streams it), served
// decrypted over loopback. Play reports and likes made without a connection are queued in the
// offline database and sent when the server answers again.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../models/models.dart';
import 'download_manager.dart';
import 'local_server.dart';
import 'offline_providers.dart';

/// See the file comment. Created at app start by the player (which also boots the engine).
final offlineSourceProvider = Provider<OfflineSource>((ref) {
  final m = ref.watch(downloadManagerProvider);
  final server = m == null ? null : LocalAudioServer(m.localFile);
  ref.onDispose(() => server?.close());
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
    if (!m.isOffline && have != null && have.index < tier.index) return null;
    final url = await s.urlFor(track.id);
    final expires = DateTime.now().add(_localLifetime).millisecondsSinceEpoch ~/ 1000;
    return StreamUrl(url: url.toString(), expiresAt: expires);
  }

  /// What the player plays: the download when there is one, else a signed stream URL.
  Future<StreamUrl> streamUrl(Track track, Tier tier) async =>
      await localStream(track, tier) ?? await _ref.read(apiProvider).streamUrl(track.id, tier);

  /// Reports a play (queued while offline).
  Future<void> reportPlay(PlayReport report) async {
    final m = _manager;
    Future<void> send() => _ref.read(apiProvider).reportPlay(report);
    return m == null ? send() : m.reportPlay(report, send);
  }

  /// Likes or unlikes a track (queued while offline).
  Future<void> setLiked(Id trackId, bool liked) async {
    final m = _manager;
    Future<void> send() => _ref.read(apiProvider).setLiked(trackId, liked);
    return m == null ? send() : m.setLiked(trackId, liked, send);
  }
}
