// The download engine (port of app/src-tauri/src/downloads.rs): a persistent queue with a
// concurrency limit, pause/resume/cancel, retry with backoff, resumable fetches (HTTP Range
// on a `.part` file, encrypted as it arrives), Wi-Fi-only gating, a storage limit, the
// licence check-in and lock rules, and the offline queue for likes and plays.
//
// Pure Dart (no widgets, no Riverpod): the server, the clock, the key store and the database
// factory are injected, so the state machine is testable without a device.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart' show DatabaseFactory;

import '../api/api_error.dart';
import '../models/models.dart';
import '../player/quality.dart' show NetworkKind;
import 'download_models.dart';
import 'key_store.dart';
import 'licence.dart';
import 'mcache.dart';
import 'offline_db.dart';

/// A streaming HTTP response (the audio body of a signed stream URL).
class FetchResponse {
  FetchResponse({
    required this.status,
    required this.body,
    this.contentRange,
    this.contentType,
    this.contentLength,
    this._abort,
  });

  final int status;
  final Stream<List<int>> body;
  final String? contentRange;
  final String? contentType;
  final int? contentLength;
  final void Function()? _abort;

  /// Closes the connection (cancel / pause).
  void abort() => _abort?.call();
}

/// What the engine needs from the server. Errors are [ApiException]s; [fetch] may also throw
/// socket errors.
abstract interface class OfflineBackend {
  Future<DeviceCheckin> checkin();
  Future<StreamUrl> streamUrl(Id trackId, Tier tier);

  /// GET [url] from byte [from] (a Range request when > 0).
  Future<FetchResponse> fetch(Uri url, {int from = 0});
  Future<void> setLiked(Id trackId, bool liked);
  Future<void> reportPlay(PlayReport report);
  Future<List<Track>> liked();
}

/// Where the engine keeps its state.
class OfflineEnvironment {
  const OfflineEnvironment({required this.dataDir, required this.databaseFactory, required this.keyStore});

  /// App-private folder; the database and `downloads/` live inside.
  final Future<Directory> Function() dataDir;
  final DatabaseFactory databaseFactory;
  final DeviceKeyStore Function(Directory dataDir) keyStore;
}

/// A finished, playable download.
class LocalTrackFile {
  const LocalTrackFile({required this.path, required this.mime, required this.key, this.tier});
  final String path;
  final String mime;
  final DownloadKey key;
  final Tier? tier;
}

int _unixNow() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

bool isNetworkError(Object e) =>
    e is NetworkException ||
    e is SocketException ||
    e is HttpException ||
    e is TimeoutException ||
    e is HandshakeException ||
    e is TlsException;

sealed class _Fail implements Exception {
  const _Fail(this.message);
  final String message;
}

final class _Retry extends _Fail {
  const _Retry(super.message, {this.network = false});
  final bool network;
}

final class _Fatal extends _Fail {
  const _Fatal(super.message);
}

final class _Cancelled extends _Fail {
  const _Cancelled() : super('cancelled');
}

class _Active {
  bool cancelled = false;
  String? name;
  FetchResponse? response;
  int bytes = 0;
  int? total;

  void cancel() {
    cancelled = true;
    response?.abort();
  }
}

class DownloadManager {
  DownloadManager({
    required this.env,
    required this.backend,
    int Function()? clock,
    this.prefetchCover,
    this.checkinEvery = const Duration(hours: 24),
    this.probeEvery = const Duration(minutes: 3),
  }) : _now = clock ?? _unixNow;

  final OfflineEnvironment env;

  /// The signed-in server (null while signed out).
  final OfflineBackend? Function() backend;

  /// Warms the cover cache so downloaded music has art offline.
  final Future<void> Function(String coverId)? prefetchCover;
  final Duration checkinEvery;
  final Duration probeEvery;
  final int Function() _now;

  late final OfflineDb _db;
  late final Directory _dir;
  late final DeviceKeyStore _keys;
  Future<void>? _opening;
  bool _opened = false;
  bool _disposed = false;

  DownloadKey? _key;
  LicenceState? _lic;
  bool _revoked = false;
  NetworkKind _network = NetworkKind.wifi;
  Tier _tier = Tier.high;
  bool _online = true;
  DownloadSettings _settings = const DownloadSettings();

  final Map<Id, _Active> _active = {};
  bool _pumping = false;
  bool _pumpAgain = false;
  Timer? _retryTimer;
  Timer? _checkinTimer;
  DateTime? _checkinDue;
  Timer? _emitTimer;
  Timer? _licenceTimer;
  Future<bool>? _checkingIn;
  bool _flushing = false;
  String? _checkinError;
  final Set<String> _prefetched = {};

  DownloadsSnapshot _snap = const DownloadsSnapshot();
  final _changes = StreamController<DownloadsSnapshot>.broadcast();

  DownloadsSnapshot get snapshot => _snap;
  Stream<DownloadsSnapshot> get changes => _changes.stream;

  /// Server unreachable or no network: play downloads, queue likes and plays.
  bool get isOffline => _network == NetworkKind.offline || !_online;
  NetworkKind get network => _network;
  Tier get tier => _tier;

  String _path(String name) => '${_dir.path}${Platform.pathSeparator}$name';

  // ---------- lifecycle ----------

  /// Opens the database, picks the key, cleans up, then checks in and starts the queue.
  Future<void> start() => _opening ??= _open();

  Future<void> _open() async {
    final base = await env.dataDir();
    _dir = Directory('${base.path}${Platform.pathSeparator}downloads');
    await _dir.create(recursive: true);
    _keys = env.keyStore(base);
    _db = await OfflineDb.open(env.databaseFactory, '${base.path}${Platform.pathSeparator}offline.db');
    _settings = DownloadSettings.fromJson(_decodeJson(await _db.get('settings')));
    final want = await _db.get('key_fp');
    final k = pickKey(await _keys.candidates(), want, (k) => DownloadKey.derive(k).fingerprint);
    _key = k == null ? null : DownloadKey.derive(k);
    _revoked = await _db.get('revoked') != null;
    _lic = await _loadLicence();
    await _removeOrphans();
    _opened = true;
    if (_disposed) return;
    await _refresh();
    _licenceTimer = Timer.periodic(const Duration(minutes: 10), (_) => unawaited(_refresh()));
    unawaited(_checkinLoop());
    unawaited(_pump());
  }

  Future<void> _ready() => start();

  /// Re-evaluates the queue now (app resumed, a backoff should be retried, tests).
  Future<void> kick() async {
    await _ready();
    await _refresh();
    await _pump();
  }

  @visibleForTesting
  OfflineDb get debugDb => _db;

  @visibleForTesting
  Directory get debugDir => _dir;

  static Object? _decodeJson(String? s) {
    if (s == null) return null;
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    for (final a in _active.values) {
      a.cancel();
    }
    _retryTimer?.cancel();
    _checkinTimer?.cancel();
    _emitTimer?.cancel();
    _licenceTimer?.cancel();
    await _changes.close();
  }

  /// Files in the downloads folder the database doesn't know (e.g. after a crash).
  Future<void> _removeOrphans() async {
    final known = await _db.files();
    await for (final e in _dir.list()) {
      final name = e.uri.pathSegments.last;
      final base = name.endsWith('.part') ? name.substring(0, name.length - 5) : name;
      if (!known.contains(base)) {
        try {
          await e.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _deleteFiles(Iterable<String> names) async {
    for (final n in names) {
      for (final p in [_path(n), _path('$n.part')]) {
        try {
          final f = File(p);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }
  }

  // ---------- licence ----------

  Future<LicenceState?> _loadLicence() async {
    final key = _key;
    if (key == null) return null;
    final body = await _db.get('license');
    final tag = await _db.get('license_mac');
    if (body == null || tag == null || !key.verify(body.codeUnits, tag)) return null;
    return LicenceState.decode(body);
  }

  Future<void> _saveLicence(LicenceState s) async {
    final key = _key;
    if (key == null) return;
    final body = s.encode();
    await _db.set('license_mac', key.sign(body.codeUnits));
    await _db.set('license', body);
    _lic = s;
  }

  Licence get licence {
    final s = _lic;
    return Licence(
      hasKey: _key != null,
      revoked: _revoked,
      allowed: s?.allowed ?? true,
      lastOk: s?.lastOk,
      days: s?.days ?? 30,
      highWater: s?.highWater,
    );
  }

  /// Lock state now; also raises the high-water mark (clock rollback check).
  Future<LockReason?> lockNow() async {
    final t = _now();
    final s = _lic;
    if (s != null && t > s.highWater + 60) await _saveLicence(s.withHighWater(t));
    return lockReason(licence, t);
  }

  /// Applies a successful check-in answer.
  Future<void> _applyCheckin(DeviceCheckin c) async {
    final key = DownloadKey.derive(c.downloadKey);
    if (_key?.fingerprint != key.fingerprint) {
      try {
        await _keys.set(c.downloadKey);
      } catch (e) {
        debugPrint('Downloads: could not store the download key ($e)');
      }
    }
    await _deleteFiles(await _db.resetOtherKeys(key.fingerprint));
    await _db.set('key_fp', key.fingerprint);
    _key = key;
    // The server vouched for this moment: the high-water mark restarts here.
    final t = _now();
    await _saveLicence(
      LicenceState(lastOk: t, allowed: c.downloadsAllowed, days: max(1, c.checkinIntervalDays), highWater: t),
    );
    await _db.del('revoked');
    _revoked = false;
  }

  /// Checks in with the server now. Returns whether the server was reachable.
  Future<bool> checkin() => _checkingIn ??= () async {
    try {
      await _ready();
      final b = backend();
      if (b == null) return false;
      _snap = _snap.copyWith(checkingIn: true);
      _emitNow();
      try {
        final c = await b.checkin();
        await _applyCheckin(c);
        _online = true;
        _checkinError = null;
      } on UnauthorizedException {
        // The refresh token was refused too: device revoked or user removed.
        await _keys.delete();
        _key = null;
        _revoked = true;
        await _db.set('revoked', 1);
        _cancelAll();
        _online = true;
      } on NoSessionException {
        return false;
      } catch (e) {
        if (isNetworkError(e)) {
          _online = false;
          return false;
        }
        _online = true;
        _checkinError = e is ApiException ? e.message : '$e';
        return true;
      }
      await flush();
      try {
        await syncLiked();
      } catch (e) {
        debugPrint('Downloads: liked sync failed ($e)');
      }
      return true;
    } finally {
      _checkingIn = null;
      _snap = _snap.copyWith(checkingIn: false);
      if (_opened) {
        await _refresh();
        unawaited(_pump());
      }
    }
  }();

  /// Checks in at launch, then daily (every few minutes while the server is unreachable).
  Future<void> _checkinLoop() async {
    _checkinTimer?.cancel();
    if (_disposed) return;
    final ok = _network == NetworkKind.offline ? false : await checkin();
    if (_disposed) return;
    final wait = ok && _online ? checkinEvery : probeEvery;
    _checkinDue = DateTime.now().add(wait);
    _checkinTimer = Timer(wait, () => unawaited(_checkinLoop()));
  }

  /// The server just failed to answer: try again within [probeEvery] (not right away).
  void _probeSoon() {
    if (_disposed || !_opened) return;
    final due = _checkinDue;
    if (due != null && due.isBefore(DateTime.now().add(probeEvery))) return;
    _checkinTimer?.cancel();
    _checkinDue = DateTime.now().add(probeEvery);
    _checkinTimer = Timer(probeEvery, () => unawaited(_checkinLoop()));
  }

  // ---------- settings / network ----------

  DownloadSettings get settings => _settings;

  Future<void> setSettings(DownloadSettings s) async {
    await _ready();
    _settings = s;
    await _db.set('settings', jsonEncode(s.toJson()));
    await _enforceLimit();
    if (s.autoLiked) unawaited(syncLiked().catchError((_) {}));
    await _refresh();
    unawaited(_pump());
  }

  /// Current connection type (Wi-Fi-only gating, offline detection).
  void setNetwork(NetworkKind n) {
    if (n == _network) return;
    final was = _network;
    _network = n;
    if (!_opened) return;
    if (was == NetworkKind.offline && n != NetworkKind.offline) {
      // Back online: check in (which also flushes the offline queue).
      unawaited(_checkinLoop());
    }
    _emitSoon(rebuildBlock: true);
    unawaited(_pump());
  }

  /// Tier for new downloads (from the user's download quality).
  void setTier(Tier t) => _tier = t;

  // ---------- queue ----------

  /// Downloads single tracks.
  Future<void> addTracks(List<Track> tracks, {String source = DownloadSource.manual}) async {
    if (tracks.isEmpty) return;
    await _ready();
    await _db.enqueue(tracks, source);
    _prefetch(tracks.map((t) => t.coverId));
    await _refresh();
    unawaited(_pump());
  }

  /// Downloads an album, playlist or mix and remembers it for the Downloads screen.
  Future<void> addCollection(DownloadCollection c, List<Track> tracks) async {
    await _ready();
    await _db.putCollection(c);
    await _db.enqueue(tracks, DownloadSource.collection);
    _prefetch([c.coverId, ...c.coverIds, ...tracks.map((t) => t.coverId)]);
    await _refresh();
    unawaited(_pump());
  }

  /// Forgets a collection and deletes its tracks unless another collection, a manual
  /// download or Liked Songs auto-download still wants them.
  Future<void> removeCollection(DownloadKind kind, String id) async {
    await _ready();
    final all = await _db.collections();
    final c = all.where((x) => x.kind == kind && x.id == id).firstOrNull;
    await _db.deleteCollection(kind, id);
    if (c != null) {
      final keep = {
        for (final o in all)
          if (o != c) ...o.trackIds,
      };
      final drop = <Id>[];
      for (final t in c.trackIds) {
        if (keep.contains(t)) continue;
        if (await _db.source(t) == DownloadSource.collection) drop.add(t);
      }
      await _removeRows(drop);
    }
    await _refresh();
  }

  /// Removes downloads (cancelling running ones) and deletes their files.
  Future<void> remove(Iterable<Id> ids) async {
    await _ready();
    await _removeRows(ids.toList());
    await _refresh();
    unawaited(_pump());
  }

  Future<void> _removeRows(List<Id> ids) async {
    for (final id in ids) {
      _active[id]?.cancel();
    }
    await _deleteFiles(await _db.remove(ids));
  }

  Future<void> retry(Iterable<Id> ids) async {
    await _ready();
    await _db.retry(ids);
    await _refresh();
    unawaited(_pump());
  }

  Future<void> pause(Iterable<Id> ids) async {
    await _ready();
    await _db.pause(ids);
    for (final id in ids) {
      _active[id]?.cancel();
    }
    await _refresh();
  }

  Future<void> resume(Iterable<Id> ids) async {
    await _ready();
    await _db.resume(ids);
    await _refresh();
    unawaited(_pump());
  }

  /// Pauses or resumes everything.
  Future<void> setPaused(bool paused) => setSettings(_settings.copyWith(paused: paused));

  /// Sign-out: every download, the key and the offline queue go.
  Future<void> wipe() async {
    await _ready();
    _cancelAll();
    await _deleteFiles(await _db.files());
    await _db.clear();
    await _keys.delete();
    _key = null;
    _lic = null;
    _revoked = false;
    _settings = const DownloadSettings();
    await _removeOrphans();
    await _refresh();
  }

  void _cancelAll() {
    for (final a in _active.values) {
      a.cancel();
    }
  }

  Future<void> _enforceLimit({Id? keep}) async {
    final limit = _settings.limitMb;
    if (limit <= 0) return;
    final ids = pickEvictions(await _db.doneSizes(), limit * 1024 * 1024, keep: keep);
    if (ids.isNotEmpty) await _deleteFiles(await _db.evict(ids));
  }

  /// Why the queue can't run right now.
  DownloadBlock _block(LockReason? lock) {
    if (_settings.paused) return DownloadBlock.paused;
    if (lock != null) return DownloadBlock.locked;
    if (isOffline) return DownloadBlock.offline;
    if (_settings.wifiOnly && _network == NetworkKind.mobile) return DownloadBlock.waitingForWifi;
    return DownloadBlock.none;
  }

  // ---------- worker ----------

  Future<void> _pump() async {
    if (!_opened || _disposed) return;
    if (_pumping) {
      _pumpAgain = true;
      return;
    }
    _pumping = true;
    try {
      do {
        _pumpAgain = false;
        final block = _block(await lockNow());
        if (block != DownloadBlock.none) {
          // Stop running jobs; they go back to the queue keeping their .part files.
          _cancelAll();
          break;
        }
        final key = _key;
        if (key == null || backend() == null) break;
        while (_active.length < _settings.concurrency) {
          final job = await _db.nextJob(_now(), busy: _active.keys.toSet());
          if (job == null) break;
          final a = _Active();
          _active[job.trackId] = a;
          unawaited(_runJob(job, key, a));
        }
        await _scheduleRetry();
      } while (_pumpAgain && !_disposed);
    } finally {
      _pumping = false;
    }
  }

  Future<void> _scheduleRetry() async {
    _retryTimer?.cancel();
    final t = await _db.nextRetry();
    if (t == null) return;
    final wait = (t - _now()).clamp(1, 3600);
    _retryTimer = Timer(Duration(seconds: wait), () => unawaited(_pump()));
  }

  Future<void> _runJob(DownloadJob job, DownloadKey key, _Active a) async {
    final id = job.trackId;
    try {
      final (name, size, mime) = await _download(job, key, a);
      _online = true;
      if (await _db.finish(id, size, mime, _now())) {
        await _enforceLimit(keep: id);
      } else {
        await _deleteFiles([name]); // removed or paused while finishing
      }
    } on _Cancelled {
      if (await _db.state(id) == null) {
        await _deleteFiles([?a.name, ?job.file]);
      } else {
        await _db.requeue(id);
      }
    } on _Retry catch (e) {
      if (a.cancelled) {
        await _db.requeue(id);
      } else {
        if (e.network) _online = false;
        if (job.attempts + 1 >= maxDownloadAttempts) {
          await _db.fail(id, e.message);
        } else {
          await _db.retryLater(id, _now() + retryDelay(job.attempts).inSeconds, e.message);
        }
      }
    } on _Fatal catch (e) {
      await _db.fail(id, e.message);
    } catch (e) {
      await _db.retryLater(id, _now() + retryDelay(job.attempts).inSeconds, '$e');
    } finally {
      _active.remove(id);
      if (!_disposed) {
        await _refresh();
        if (!_online) _probeSoon();
        unawaited(_pump());
      }
    }
  }

  static _Fail _classify(Object e) {
    if (e is _Fail) return e;
    if (e is ApiException) {
      if (e is ForbiddenException || e is NotFoundException) return _Fatal(e.message);
      return _Retry(e.message, network: e is NetworkException);
    }
    if (isNetworkError(e)) return const _Retry('Connection lost', network: true);
    return _Retry('$e');
  }

  /// Fetches one track (resuming a `.part` with a Range request) and encrypts it as it
  /// arrives. Returns (file name, size on disk, mime).
  Future<(String, int, String)> _download(DownloadJob job, DownloadKey key, _Active a) async {
    final id = job.trackId;
    var tier = _tier;
    final reuse = job.file != null && job.keyFp == key.fingerprint && (job.tier == null || job.tier == tier);
    final name = reuse ? job.file! : '${hexOf(randomBytes(16))}.mcache';
    a.name = name;
    if (!reuse && job.file != null) await _deleteFiles([job.file!]);
    final b = backend() ?? (throw const _Retry('Signed out'));
    await _db.start(id, name, key.fingerprint, tier);
    unawaited(_refresh());
    StreamUrl url;
    try {
      try {
        url = await b.streamUrl(id, tier);
      } on ForbiddenException {
        if (tier != Tier.original) rethrow;
        tier = Tier.high; // the server doesn't allow originals
        await _db.start(id, name, key.fingerprint, tier);
        url = await b.streamUrl(id, tier);
      }
    } catch (e) {
      throw _classify(e);
    }
    final part = _path('$name.part');
    McacheWriter w;
    int have;
    try {
      (w, have) = reuse && File(part).existsSync()
          ? McacheWriter.resume(part, key)
          : (McacheWriter.create(part, key), 0);
    } catch (_) {
      (w, have) = (McacheWriter.create(part, key), 0);
    }
    try {
      // Resume one byte early: a .part that already holds the whole track still gets a 206
      // stating the size (asking from the very end would be answered 416).
      final from = max(0, have - 1);
      var skip = have - from;
      final uri = Uri.parse(url.url);
      FetchResponse resp;
      try {
        resp = await b.fetch(uri, from: from);
        if (from > 0 && resp.status == 416) {
          // Even that is past the end: the .part is not this track's.
          resp.abort();
          w.close();
          (w, have, skip) = (McacheWriter.create(part, key), 0, 0);
          resp = await b.fetch(uri);
        }
      } catch (e) {
        throw _classify(e);
      }
      a.response = resp;
      if (a.cancelled) {
        resp.abort();
        throw const _Cancelled();
      }
      if (resp.status >= 400) {
        resp.abort();
        final msg = 'Server answered ${resp.status}';
        throw const {403, 404, 410}.contains(resp.status) ? _Fatal(msg) : _Retry(msg);
      }
      if (from > 0 && resp.status != 206) {
        // Range ignored (e.g. a first-time transcode streaming as it encodes): start over.
        w.close();
        (w, have, skip) = (McacheWriter.create(part, key), 0, 0);
      }
      final total =
          _totalFrom(resp.contentRange) ?? (resp.contentLength == null ? null : resp.contentLength! + have - skip);
      final mime = (resp.contentType ?? '').startsWith('audio/') ? resp.contentType! : 'audio/mp4';
      var bytes = have;
      a
        ..bytes = bytes
        ..total = total;
      var lastSave = DateTime.now();
      try {
        await for (final chunk in resp.body.timeout(const Duration(seconds: 60))) {
          if (a.cancelled) throw const _Cancelled();
          var data = chunk;
          if (skip > 0) {
            final drop = min(skip, data.length); // the overlapping byte we already have
            skip -= drop;
            data = data.sublist(drop);
          }
          if (data.isEmpty) continue;
          w.add(data);
          bytes += data.length;
          a.bytes = bytes;
          _emitSoon();
          if (DateTime.now().difference(lastSave) > const Duration(seconds: 2)) {
            lastSave = DateTime.now();
            await _db.progress(id, bytes, total);
          }
        }
      } on _Fail {
        rethrow;
      } on TimeoutException {
        throw const _Retry('Download stalled', network: true);
      } catch (e) {
        if (a.cancelled) throw const _Cancelled();
        throw _classify(e);
      }
      if (a.cancelled) throw const _Cancelled();
      if (total != null && total != bytes) {
        await _db.progress(id, bytes, total);
        throw _Retry('Incomplete download ($bytes of $total bytes)', network: true);
      }
      w.finish();
      final fin = File(_path(name));
      await File(part).rename(fin.path);
      return (name, await fin.length(), mime);
    } finally {
      w.close();
      a.response = null;
    }
  }

  static int? _totalFrom(String? contentRange) {
    if (contentRange == null) return null;
    final slash = contentRange.lastIndexOf('/');
    return slash < 0 ? null : int.tryParse(contentRange.substring(slash + 1).trim());
  }

  // ---------- playback ----------

  /// A finished, unlocked download of [id] (null otherwise).
  Future<LocalTrackFile?> localFile(Id id) async {
    if (!_opened) {
      if (_opening == null) return null;
      await _ready();
    }
    if (await lockNow() != null) return null;
    final key = _key;
    final d = await _db.done(id);
    if (key == null || d == null || d.keyFp != key.fingerprint) return null;
    final p = _path(d.file);
    if (!await File(p).exists()) return null;
    return LocalTrackFile(path: p, mime: d.mime, key: key, tier: d.tier);
  }

  // ---------- offline likes / plays ----------

  /// Likes a track; offline, the like is queued and sent later.
  Future<void> setLiked(Id id, bool liked, Future<void> Function() send) async {
    if (_opened && _network == NetworkKind.offline) return _queueLike(id, liked);
    try {
      await send();
      _online = true;
      if (_opened && _settings.autoLiked) unawaited(syncLiked().catchError((_) {}));
    } catch (e) {
      if (!_opened || !isNetworkError(e)) rethrow;
      await _queueLike(id, liked);
    }
  }

  Future<void> _queueLike(Id id, bool liked) async {
    _online = false;
    await _db.pushPending('like', {'id': id, 'liked': liked}, replaceLikeOf: id);
    await _refresh();
    _probeSoon();
  }

  /// Reports a play; offline, the report is queued and sent later.
  Future<void> reportPlay(PlayReport r, Future<void> Function() send) async {
    Future<void> queue() async {
      _online = false;
      await _db.pushPending('play', r.toJson());
      await _refresh();
      _probeSoon();
    }

    if (_opened && _network == NetworkKind.offline) return queue();
    try {
      await send();
    } catch (e) {
      if (!_opened || !isNetworkError(e)) rethrow;
      await queue();
    }
  }

  /// Sends likes and plays recorded offline, oldest first; stops at the first network error.
  Future<void> flush() async {
    if (_flushing) return;
    final b = backend();
    if (b == null || !_opened) return;
    _flushing = true;
    try {
      for (final p in await _db.pending()) {
        try {
          switch (p.kind) {
            case 'like':
              await b.setLiked(_int(p.body['id']), p.body['liked'] == true);
            case 'play':
              await b.reportPlay(
                PlayReport(
                  trackId: _int(p.body['track_id']),
                  listenedMs: _int(p.body['listened_ms']),
                  skipped: p.body['skipped'] == true,
                  playedAt: _int(p.body['played_at']),
                ),
              );
          }
        } catch (e) {
          if (isNetworkError(e)) return;
          debugPrint('Sync: dropping ${p.kind} (${e is ApiException ? e.message : e})');
        }
        await _db.dropPending(p.id);
      }
    } finally {
      _flushing = false;
      await _refresh();
    }
  }

  static int _int(Object? v) => v is num ? v.toInt() : 0;

  /// Auto-download Liked Songs: queue new likes, drop auto-downloads that were unliked.
  Future<void> syncLiked() async {
    if (!_settings.autoLiked) return;
    final b = backend();
    if (b == null) return;
    final liked = await b.liked();
    final ids = {for (final t in liked) t.id};
    final fresh = <Track>[];
    for (final t in liked) {
      if (!await _db.known(t.id)) fresh.add(t);
    }
    final gone = (await _db.likedSourced()).where((id) => !ids.contains(id)).toList();
    if (gone.isNotEmpty) await _removeRows(gone);
    if (fresh.isNotEmpty) await addTracks(fresh, source: DownloadSource.liked);
    await _refresh();
  }

  void _prefetch(Iterable<String?> coverIds) {
    final f = prefetchCover;
    if (f == null) return;
    for (final id in coverIds) {
      if (id == null || !_prefetched.add(id)) continue;
      unawaited(f(id).catchError((_) {}));
    }
  }

  // ---------- snapshot ----------

  Future<int> _usedBytes() async {
    var sum = 0;
    try {
      await for (final e in _dir.list()) {
        if (e is File) sum += await e.length();
      }
    } catch (_) {}
    return sum;
  }

  Future<void>? _refreshing;
  bool _refreshAgain = false;

  /// Rebuilds the snapshot from the database and emits it. Calls during a rebuild join it
  /// (and make it run once more), so awaiting this always sees the latest state.
  Future<void> _refresh() {
    if (!_opened || _disposed) return Future.value();
    if (_refreshing != null) {
      _refreshAgain = true;
      return _refreshing!;
    }
    return _refreshing = () async {
      try {
        do {
          _refreshAgain = false;
          final lock = await lockNow();
          _snap = _snap.copyWith(
            ready: true,
            items: await _db.list(),
            collections: await _db.collections(),
            settings: _settings,
            lock: () => lock,
            licence: licence,
            online: !isOffline,
            usedBytes: await _usedBytes(),
            pendingSync: await _db.pendingCount(),
            block: _block(lock),
            lastCheckinError: () => _checkinError,
          );
        } while (_refreshAgain && !_disposed);
      } finally {
        _refreshing = null;
      }
      _emitNow();
    }();
  }

  /// Emits soon (coalesces fast progress ticks).
  void _emitSoon({bool rebuildBlock = false}) {
    if (rebuildBlock) {
      _snap = _snap.copyWith(online: !isOffline, block: _block(_snap.lock));
    }
    _emitTimer ??= Timer(const Duration(milliseconds: 250), () {
      _emitTimer = null;
      _emitNow();
    });
  }

  void _emitNow() {
    if (_disposed) return;
    if (_active.isNotEmpty) {
      _snap = _snap.copyWith(
        items: [
          for (final i in _snap.items)
            if (_active[i.id] case final a? when i.state == DownloadState.downloading)
              i.withProgress(a.bytes, a.total)
            else
              i,
        ],
      );
    }
    _changes.add(_snap);
  }
}
