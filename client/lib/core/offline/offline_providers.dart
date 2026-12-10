// Riverpod surface of the offline feature: the download engine, its snapshot, offline mode,
// and the actions UI calls (download an album / playlist / mix / track, remove, pause, ...).
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../api/mesic_api.dart';
import '../auth/session.dart';
import '../models/models.dart';
import '../player/player_providers.dart';
import '../storage/cover_cache.dart';
import '../visualizer/spectrum_store.dart';
import 'download_manager.dart';
import 'download_models.dart';
import 'key_store.dart';

export 'download_models.dart';
export 'licence.dart' show LockReason, Licence;

/// Where downloads live. Null disables the offline engine (web, widget tests).
final offlineEnvironmentProvider = Provider<OfflineEnvironment?>((ref) {
  if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return null;
  final DatabaseFactory factory;
  if (Platform.isLinux || Platform.isWindows) {
    sqfliteFfiInit();
    factory = databaseFactoryFfi;
  } else {
    factory = sqflite.databaseFactory;
  }
  return OfflineEnvironment(
    dataDir: getApplicationSupportDirectory,
    databaseFactory: factory,
    keyStore: (dir) => SecureKeyStore(dir),
  );
});

/// The server, for the engine (built per call so it follows sign-in changes).
class ApiOfflineBackend implements OfflineBackend {
  ApiOfflineBackend(this.api);
  final MesicApi api;

  static final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..autoUncompress = false;

  @override
  Future<DeviceCheckin> checkin() => api.checkin();
  @override
  Future<StreamUrl> streamUrl(Id trackId, Tier tier) => api.streamUrl(trackId, tier);
  @override
  Future<void> setLiked(Id trackId, bool liked) => api.setLiked(trackId, liked);
  @override
  Future<void> reportPlay(PlayReport report) => api.reportPlay(report);
  @override
  Future<List<Track>> liked() => api.liked();

  @override
  Future<FetchResponse> fetch(Uri url, {int from = 0, String? ifRange}) async {
    final req = await _http.getUrl(url);
    if (from > 0) {
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-');
      if (ifRange != null) req.headers.set(HttpHeaders.ifRangeHeader, ifRange);
    }
    final token = api.tokens?.accessToken;
    if (token != null) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    final res = await req.close();
    return FetchResponse(
      status: res.statusCode,
      body: res,
      contentRange: res.headers.value(HttpHeaders.contentRangeHeader),
      contentType: res.headers.contentType?.mimeType,
      contentLength: res.contentLength >= 0 ? res.contentLength : null,
      etag: res.headers.value(HttpHeaders.etagHeader),
      acceptRanges: res.headers.value(HttpHeaders.acceptRangesHeader),
      abort: () {
        // After the response arrived this errors its body stream, ending the read loop.
        try {
          req.abort();
        } catch (_) {}
      },
    );
  }
}

/// The download engine (null when offline features are unavailable). Starts at first read:
/// the player reads it at launch, so queued downloads resume and the device checks in.
final downloadManagerProvider = Provider<DownloadManager?>((ref) {
  final env = ref.watch(offlineEnvironmentProvider);
  if (env == null) return null;
  final m = DownloadManager(
    env: env,
    backend: () {
      // Accounts only: a guest pass can't check in, sync likes or report plays.
      final s = ref.read(sessionProvider);
      final api = s.isSignedIn ? s.api : null;
      return api == null ? null : ApiOfflineBackend(api);
    },
    prefetchCover: (id) async {
      final api = ref.read(sessionProvider).api;
      if (api == null) return;
      for (final size in const [128, 256, 512]) {
        await CoverImage.bytes(api.coverUrl(id, size: size), '${id}_$size');
      }
    },
    // The visualizer's timeline of each downloaded song, pinned (accounts only, like covers).
    prefetchSpectrum: (id) async {
      final s = ref.read(sessionProvider);
      final api = s.isSignedIn ? s.api : null;
      if (api == null) return;
      await ref.read(spectrumStoreProvider).pin(id, () => api.spectrum(id));
    },
    forgetSpectrum: (id) => ref.read(spectrumStoreProvider).forget(id),
  );
  m.setNetwork(ref.read(networkKindProvider));
  void tier() => m.setTier(
    resolveDownloadTier(ref.read(qualityPrefsProvider), originalAllowed: ref.read(originalDownloadsAllowedProvider)),
  );
  tier();
  ref.listen(networkKindProvider, (_, n) => m.setNetwork(n));
  ref.listen(qualityPrefsProvider, (_, _) => tier());
  ref.listen(originalDownloadsAllowedProvider, (_, _) => tier());
  // Only an explicit Sign out deletes downloads. A session that ends on its own (expired,
  // device revoked) leaves them locked for the same account to sign in again.
  ref.listen(sessionProvider, (was, now) {
    if (was?.isSignedIn == true && !now.isSignedIn) {
      unawaited(now.notice == null ? m.wipe() : m.sessionEnded());
    }
    if (now.isSignedIn && was?.isSignedIn != true) unawaited(m.sessionStarted(_owner(now)));
    if (now.isSignedIn && was?.isSignedIn == true && was?.user?.id != now.user?.id) {
      unawaited(m.sessionStarted(_owner(now)));
    }
  });
  final reach = MesicApi.reachability.listen(m.reportReachable);
  unawaited(
    m
        .start()
        .then((_) async {
          final s = ref.read(sessionProvider);
          if (s.isSignedIn) await m.sessionStarted(_owner(s));
        })
        .catchError((Object e) => debugPrint('Downloads unavailable: $e')),
  );
  ref.onDispose(() {
    unawaited(reach.cancel());
    unawaited(m.dispose());
  });
  return m;
});

String _owner(AuthState s) => '${s.server}|${s.user?.id}';

/// Whether downloads may use the Original tier: the server's `allow_original` (from `GET me`,
/// the same source the player and Settings use). Unknown (offline, older server) counts as
/// not allowed, so Original is never offered by mistake. (Not the player's state: the player
/// resolves URLs through the offline engine, so watching it here would be a dependency cycle.)
final originalDownloadsAllowedProvider = Provider<bool>((ref) => ref.watch(originalAllowedProvider).value ?? false);

/// Downloaded tracks found damaged (removed and ready to download again), for a toast.
final damagedDownloadProvider = StreamProvider<Track>((ref) {
  final m = ref.watch(downloadManagerProvider);
  return m == null ? const Stream.empty() : m.damaged;
});

/// Live downloads state (items, collections, licence, storage, offline queue).
final downloadsProvider = NotifierProvider<DownloadsNotifier, DownloadsSnapshot>(DownloadsNotifier.new);

class DownloadsNotifier extends Notifier<DownloadsSnapshot> {
  @override
  DownloadsSnapshot build() {
    final m = ref.watch(downloadManagerProvider);
    if (m == null) return const DownloadsSnapshot();
    final sub = m.changes.listen((s) => state = s);
    ref.onDispose(sub.cancel);
    return m.snapshot;
  }
}

/// True without a connection or while the server doesn't answer: downloaded music plays,
/// likes and plays wait in the offline queue.
final offlineModeProvider = Provider<bool>((ref) {
  if (ref.watch(networkKindProvider) == NetworkKind.offline) return true;
  return !ref.watch(downloadsProvider.select((s) => s.online));
});

/// The download row of one track (null when not downloaded / queued).
final trackDownloadProvider = Provider.family<DownloadItem?, Id>(
  (ref, id) => ref.watch(downloadsProvider.select((s) => s.item(id))),
);

/// Download state of a whole collection (album, playlist, mix) or a single track.
final collectionDownloadProvider = Provider.family<CollectionProgress, (DownloadKind, String)>((ref, k) {
  final snap = ref.watch(downloadsProvider);
  final (kind, id) = k;
  if (kind == DownloadKind.track) {
    final tid = int.tryParse(id);
    return tid == null ? CollectionProgress.none : progressOf(snap, [tid]);
  }
  final c = snap.collection(kind, id);
  return c == null ? CollectionProgress.none : progressOf(snap, c.trackIds);
});

/// Actions on downloads, resolving what to download from the server when needed.
final downloadActionsProvider = Provider<DownloadActions>(DownloadActions.new);

class DownloadActions {
  DownloadActions(this.ref);
  final Ref ref;

  DownloadManager get _m => ref.read(downloadManagerProvider) ?? (throw const DownloadsUnavailable());

  bool get available => ref.read(downloadManagerProvider) != null;

  /// Downloads [kind]/[id]. Pass [tracks] (and the titles) when the caller already has them;
  /// otherwise they're fetched. Returns how many tracks were queued.
  Future<int> download(
    DownloadKind kind,
    Object id, {
    List<Track>? tracks,
    String? title,
    String? subtitle,
    String? coverId,
    List<String>? coverIds,
  }) async {
    final m = _m;
    final api = ref.read(apiProvider);
    if (kind == DownloadKind.track) {
      final t = tracks?.firstOrNull ?? await api.track(id as int);
      await m.addTracks([t]);
      return 1;
    }
    var list = tracks;
    var name = title, sub = subtitle, cover = coverId, covers = coverIds;
    if (list == null || name == null) {
      switch (kind) {
        case DownloadKind.album:
          final d = await api.album(id as int);
          list ??= d.tracks;
          name ??= d.album.title;
          sub ??= [d.album.artist, if (d.album.year != null) '${d.album.year}'].join(' · ');
          cover ??= d.album.coverId;
        case DownloadKind.playlist:
          final d = await api.playlist(id as int);
          list ??= d.tracks;
          name ??= d.playlist.name;
          sub ??= 'by ${d.playlist.owner}';
          cover ??= d.playlist.coverId;
        case DownloadKind.mix:
          final d = await api.mix(id as String);
          list ??= d.tracks;
          name ??= d.title;
          sub ??= d.description;
          covers ??= d.coverIds;
        case DownloadKind.track:
          break;
      }
    }
    final mosaic = covers ?? <String>{for (final t in list!) ?t.coverId}.take(4).toList();
    await m.addCollection(
      DownloadCollection(
        kind: kind,
        id: '$id',
        title: name ?? kind.label,
        subtitle: sub ?? '',
        coverId: cover ?? mosaic.firstOrNull,
        coverIds: mosaic,
        trackIds: [for (final t in list!) t.id],
        addedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ),
      list,
    );
    return list.length;
  }

  /// Removes the download of [kind]/[id] (a collection keeps tracks other downloads need).
  Future<void> remove(DownloadKind kind, Object id) async {
    if (kind == DownloadKind.track) return _m.remove([id as int]);
    return _m.removeCollection(kind, '$id');
  }

  Future<void> removeTracks(Iterable<Id> ids) => _m.remove(ids);
  Future<void> pause(Iterable<Id> ids) => _m.pause(ids);
  Future<void> resume(Iterable<Id> ids) => _m.resume(ids);
  Future<void> retry(Iterable<Id> ids) => _m.retry(ids);
  Future<void> setPaused(bool paused) => _m.setPaused(paused);
  Future<void> setSettings(DownloadSettings s) => _m.setSettings(s);
  Future<bool> checkin() => _m.checkin();
}

class DownloadsUnavailable implements Exception {
  const DownloadsUnavailable();
  String get message => 'Downloads aren\'t available on this device.';
  @override
  String toString() => message;
}
