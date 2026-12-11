// Local SQLite (sqflite; FFI on Linux/Windows): track metadata for downloads (never inside the
// encrypted files), download state, downloaded collections, the licence/check-in state and the
// offline sync queue (likes and plays made without a connection). Port of
// the old client's store.rs plus collections and per-row tiers.
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/models.dart';
import 'download_models.dart';

/// A download row as the worker sees it.
class DownloadJob {
  const DownloadJob({
    required this.trackId,
    this.file,
    this.keyFp,
    this.tier,
    this.attempts = 0,
    this.validator,
    this.total,
  });
  final Id trackId;
  final String? file;
  final String? keyFp;
  final Tier? tier;
  final int attempts;

  /// ETag of the response the `.part` file came from (null: not resumable, start over).
  final String? validator;

  /// Size that response announced.
  final int? total;
}

/// A finished download.
class DoneFile {
  const DoneFile({required this.file, required this.mime, required this.keyFp, this.tier, this.format});
  final String file;
  final String mime;
  final String keyFp;
  final Tier? tier;
  final DownloadFormat? format;
}

/// One queued offline action.
class PendingAction {
  const PendingAction(this.id, this.kind, this.body);
  final int id;

  /// "like" or "play".
  final String kind;
  final Map<String, dynamic> body;
}

class OfflineDb {
  OfflineDb._(this._db);

  final Database _db;

  static const _schema = [
    'CREATE TABLE IF NOT EXISTS kv(k TEXT PRIMARY KEY, v TEXT NOT NULL)',
    'CREATE TABLE IF NOT EXISTS tracks(id INTEGER PRIMARY KEY, json TEXT NOT NULL)',
    '''CREATE TABLE IF NOT EXISTS downloads(
         track_id INTEGER PRIMARY KEY, seq INTEGER NOT NULL, state TEXT NOT NULL,
         source TEXT NOT NULL DEFAULT 'manual', file TEXT, mime TEXT, key_fp TEXT, tier TEXT,
         progress INTEGER NOT NULL DEFAULT 0, total INTEGER, size INTEGER NOT NULL DEFAULT 0,
         attempts INTEGER NOT NULL DEFAULT 0, retry_at INTEGER, error TEXT, done_at INTEGER,
         validator TEXT, format TEXT)''',
    '''CREATE TABLE IF NOT EXISTS collections(
         kind TEXT NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL, subtitle TEXT NOT NULL DEFAULT '',
         cover_id TEXT, cover_ids TEXT NOT NULL DEFAULT '[]', track_ids TEXT NOT NULL DEFAULT '[]',
         added_at INTEGER NOT NULL, PRIMARY KEY(kind, id))''',
    '''CREATE TABLE IF NOT EXISTS pending(
         id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, ref_id INTEGER, body TEXT NOT NULL)''',
  ];

  /// Opens (creating) the database at [path] with [factory].
  static Future<OfflineDb> open(DatabaseFactory factory, String path) async {
    final db = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, _) async {
          for (final s in _schema) {
            await db.execute(s);
          }
        },
        onUpgrade: (db, from, _) async {
          if (from < 2) {
            // v2: resume validators and the format of each download. Partial files from v1
            // carry no validator, so they start over (they may be a spliced transcode).
            await db.execute('ALTER TABLE downloads ADD COLUMN validator TEXT');
            await db.execute('ALTER TABLE downloads ADD COLUMN format TEXT');
          }
        },
      ),
    );
    // A download interrupted by quitting resumes from its .part file.
    await db.update('downloads', {'state': DownloadState.queued.name}, where: "state = 'downloading'");
    return OfflineDb._(db);
  }

  Future<void> close() => _db.close();

  // ---------- kv ----------

  Future<String?> get(String k) async {
    final r = await _db.query('kv', columns: ['v'], where: 'k = ?', whereArgs: [k]);
    return r.isEmpty ? null : r.first['v'] as String?;
  }

  Future<void> set(String k, Object v) =>
      _db.insert('kv', {'k': k, 'v': v.toString()}, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> del(String k) => _db.delete('kv', where: 'k = ?', whereArgs: [k]);

  // ---------- tracks ----------

  Future<Track?> track(Id id) async {
    final r = await _db.query('tracks', columns: ['json'], where: 'id = ?', whereArgs: [id]);
    if (r.isEmpty) return null;
    return _decodeTrack(r.first['json'] as String);
  }

  static Object? _decode(String? s) {
    if (s == null) return null;
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  static Track? _decodeTrack(String s) {
    try {
      final j = jsonDecode(s);
      return j is Map ? Track.fromJson(j.cast<String, dynamic>()) : null;
    } catch (_) {
      return null;
    }
  }

  // ---------- downloads ----------

  static int _rank(String source) => switch (source) {
    DownloadSource.manual => 3,
    DownloadSource.collection => 2,
    DownloadSource.liked => 1,
    _ => 0,
  };

  /// Queues tracks. Finished ones stay; failed/evicted ones are queued again; the source only
  /// ever moves up (manual > collection > liked > recent).
  Future<void> enqueue(List<Track> tracks, String source) => _db.transaction((tx) async {
    for (final t in tracks) {
      await tx.insert('tracks', {
        'id': t.id,
        'json': jsonEncode(t.toJson()),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      final r = await tx.query('downloads', columns: ['state', 'source'], where: 'track_id = ?', whereArgs: [t.id]);
      if (r.isEmpty) {
        await tx.rawInsert(
          "INSERT INTO downloads(track_id, seq, state, source) VALUES (?, (SELECT IFNULL(MAX(seq), 0) + 1 FROM downloads), 'queued', ?)",
          [t.id, source],
        );
        continue;
      }
      final state = DownloadState.parse(r.first['state']);
      final old = r.first['source'] as String;
      final requeue = state == DownloadState.failed || state == DownloadState.evicted;
      await tx.update(
        'downloads',
        {
          'source': _rank(source) > _rank(old) ? source : old,
          if (requeue) ...{'state': DownloadState.queued.name, 'attempts': 0, 'error': null},
          'retry_at': null,
        },
        where: 'track_id = ?',
        whereArgs: [t.id],
      );
    }
  });

  Future<List<DownloadItem>> list() async {
    final rows = await _db.rawQuery(
      '''SELECT t.json, d.state, d.source, CASE WHEN d.state = 'done' THEN d.size ELSE d.progress END AS bytes,
                d.total, d.error, d.done_at, d.tier, d.attempts, d.retry_at, d.seq
         FROM downloads d JOIN tracks t ON t.id = d.track_id WHERE d.state != 'evicted' ORDER BY d.seq''',
    );
    final out = <DownloadItem>[];
    for (final r in rows) {
      final t = _decodeTrack(r['json'] as String);
      if (t == null) continue;
      out.add(
        DownloadItem(
          track: t,
          state: DownloadState.parse(r['state']),
          source: r['source'] as String,
          bytes: (r['bytes'] as int?) ?? 0,
          total: r['total'] as int?,
          error: r['error'] as String?,
          doneAt: r['done_at'] as int?,
          tier: Tier.tryParse(r['tier']),
          attempts: (r['attempts'] as int?) ?? 0,
          retryAt: r['retry_at'] as int?,
          seq: (r['seq'] as int?) ?? 0,
        ),
      );
    }
    return out;
  }

  /// The next queued job whose backoff is over, skipping [busy] (already running).
  Future<DownloadJob?> nextJob(int now, {Set<Id> busy = const {}}) async {
    final r = await _db.rawQuery(
      "SELECT track_id, file, key_fp, tier, attempts, validator, total FROM downloads WHERE state = 'queued' "
      'AND (retry_at IS NULL OR retry_at <= ?) '
      '${busy.isEmpty ? '' : 'AND track_id NOT IN (${busy.join(',')}) '}'
      'ORDER BY seq LIMIT 1',
      [now],
    );
    if (r.isEmpty) return null;
    final j = r.first;
    return DownloadJob(
      trackId: j['track_id'] as int,
      file: j['file'] as String?,
      keyFp: j['key_fp'] as String?,
      tier: Tier.tryParse(j['tier']),
      attempts: (j['attempts'] as int?) ?? 0,
      validator: j['validator'] as String?,
      total: j['total'] as int?,
    );
  }

  /// Soonest retry time of a queued job waiting out a backoff.
  Future<int?> nextRetry() async {
    final r = await _db.rawQuery("SELECT MIN(retry_at) AS t FROM downloads WHERE state = 'queued'");
    return r.first['t'] as int?;
  }

  Future<DownloadState?> state(Id id) async {
    final r = await _db.query('downloads', columns: ['state'], where: 'track_id = ?', whereArgs: [id]);
    return r.isEmpty ? null : DownloadState.parse(r.first['state']);
  }

  Future<void> start(Id id, String file, String keyFp, Tier tier) => _db.update(
    'downloads',
    {'state': DownloadState.downloading.name, 'file': file, 'key_fp': keyFp, 'tier': tier.wire, 'error': null},
    where: 'track_id = ?',
    whereArgs: [id],
  );

  /// Remembers which representation the `.part` file holds (null validator: never resume it).
  Future<void> setValidator(Id id, String? validator, int? total) => _db.update(
    'downloads',
    {'validator': validator, 'total': total, 'progress': 0},
    where: 'track_id = ?',
    whereArgs: [id],
  );

  Future<void> progress(Id id, int bytes, int? total) =>
      _db.update('downloads', {'progress': bytes, 'total': total}, where: 'track_id = ?', whereArgs: [id]);

  Future<void> retryLater(Id id, int at, String err) => _db.rawUpdate(
    "UPDATE downloads SET state = 'queued', attempts = attempts + 1, retry_at = ?, error = ? "
    "WHERE track_id = ? AND state = 'downloading'",
    [at, err, id],
  );

  Future<void> fail(Id id, String err) => _db.rawUpdate(
    "UPDATE downloads SET state = 'failed', error = ? WHERE track_id = ? AND state = 'downloading'",
    [err, id],
  );

  /// Back to the queue (interrupted); keeps the .part file and attempts.
  Future<void> requeue(Id id) =>
      _db.rawUpdate("UPDATE downloads SET state = 'queued' WHERE track_id = ? AND state = 'downloading'", [id]);

  /// Failed (or waiting) downloads start over now.
  Future<void> retry(Iterable<Id> ids) => _each(
    ids,
    "UPDATE downloads SET state = 'queued', attempts = 0, retry_at = NULL, error = NULL "
    "WHERE track_id = ? AND state IN ('failed', 'queued')",
  );

  Future<void> pause(Iterable<Id> ids) =>
      _each(ids, "UPDATE downloads SET state = 'paused' WHERE track_id = ? AND state IN ('queued', 'downloading')");

  Future<void> resume(Iterable<Id> ids) =>
      _each(ids, "UPDATE downloads SET state = 'queued', retry_at = NULL WHERE track_id = ? AND state = 'paused'");

  Future<void> _each(Iterable<Id> ids, String sql) => _db.transaction((tx) async {
    for (final id in ids) {
      await tx.rawUpdate(sql, [id]);
    }
  });

  /// Marks a download finished; false when the row was removed (or paused) meanwhile.
  Future<bool> finish(Id id, int size, String mime, int now, {DownloadFormat? format, Tier? tier}) async {
    final n = await _db.rawUpdate(
      "UPDATE downloads SET state = 'done', size = ?, mime = ?, done_at = ?, progress = ?, error = NULL, "
      'retry_at = NULL, validator = NULL, format = ?, tier = IFNULL(?, tier) '
      "WHERE track_id = ? AND state = 'downloading'",
      [size, mime, now, size, format == null ? null : jsonEncode(format.toJson()), tier?.wire, id],
    );
    return n == 1;
  }

  /// A finished file failed authentication or its container is broken: forget the file and
  /// mark the row failed so the user can download it again. Returns the file name.
  Future<String?> damaged(Id id, String reason) => _db.transaction((tx) async {
    final r = await tx.query('downloads', columns: ['file'], where: 'track_id = ?', whereArgs: [id]);
    if (r.isEmpty) return null;
    await tx.rawUpdate(
      "UPDATE downloads SET state = 'failed', error = ?, file = NULL, size = 0, progress = 0, validator = NULL, "
      'attempts = 0, retry_at = NULL WHERE track_id = ?',
      [reason, id],
    );
    return r.first['file'] as String?;
  });

  Future<DoneFile?> done(Id id) async {
    final r = await _db.rawQuery(
      "SELECT file, IFNULL(mime, 'audio/mp4') AS mime, key_fp, tier, format FROM downloads "
      "WHERE track_id = ? AND state = 'done' AND file IS NOT NULL AND key_fp IS NOT NULL",
      [id],
    );
    if (r.isEmpty) return null;
    final j = r.first;
    return DoneFile(
      file: j['file'] as String,
      mime: j['mime'] as String,
      keyFp: j['key_fp'] as String,
      tier: Tier.tryParse(j['tier']),
      format: DownloadFormat.fromJson(_decode(j['format'] as String?)),
    );
  }

  /// Deletes rows; returns their file names so the caller can delete the files.
  Future<List<String>> remove(Iterable<Id> ids) => _db.transaction((tx) async {
    final files = <String>[];
    for (final id in ids) {
      final r = await tx.query('downloads', columns: ['file'], where: 'track_id = ?', whereArgs: [id]);
      final f = r.isEmpty ? null : r.first['file'] as String?;
      if (f != null) files.add(f);
      await tx.delete('downloads', where: 'track_id = ?', whereArgs: [id]);
    }
    return files;
  });

  /// Marks rows evicted (kept so auto-download doesn't fetch them again); returns their files.
  Future<List<String>> evict(Iterable<Id> ids) => _db.transaction((tx) async {
    final files = <String>[];
    for (final id in ids) {
      final r = await tx.query('downloads', columns: ['file'], where: 'track_id = ?', whereArgs: [id]);
      final f = r.isEmpty ? null : r.first['file'] as String?;
      if (f != null) files.add(f);
      await tx.rawUpdate(
        "UPDATE downloads SET state = 'evicted', size = 0, progress = 0, file = NULL WHERE track_id = ?",
        [id],
      );
    }
    return files;
  });

  /// Every file name the table knows (done or partial).
  Future<Set<String>> files() async {
    final r = await _db.rawQuery('SELECT file FROM downloads WHERE file IS NOT NULL');
    return {for (final x in r) x['file'] as String};
  }

  Future<void> clear() => _db.transaction((tx) async {
    for (final t in ['downloads', 'pending', 'kv', 'collections', 'tracks']) {
      await tx.delete(t);
    }
  });

  /// Downloads made with another key can't be decrypted: queue them again from scratch.
  Future<List<String>> resetOtherKeys(String keyFp) => _db.transaction((tx) async {
    final r = await tx.rawQuery(
      'SELECT file FROM downloads WHERE key_fp IS NOT NULL AND key_fp != ? AND file IS NOT NULL',
      [keyFp],
    );
    await tx.rawUpdate(
      "UPDATE downloads SET state = CASE WHEN state IN ('evicted', 'paused') THEN state ELSE 'queued' END, "
      'file = NULL, key_fp = NULL, progress = 0, size = 0, attempts = 0, retry_at = NULL, validator = NULL '
      'WHERE key_fp IS NOT NULL AND key_fp != ?',
      [keyFp],
    );
    return [for (final x in r) x['file'] as String];
  });

  /// (trackId, doneAt, size) of finished downloads.
  Future<List<(int, int, int)>> doneSizes() async {
    final r = await _db.rawQuery("SELECT track_id, IFNULL(done_at, 0) AS d, size FROM downloads WHERE state = 'done'");
    return [for (final x in r) (x['track_id'] as int, x['d'] as int, x['size'] as int)];
  }

  /// Finished downloads as (trackId, doneAt, size, source, seq).
  Future<List<(int, int, int, String, int)>> doneRows() async {
    final r = await _db.rawQuery(
      "SELECT track_id, IFNULL(done_at, 0) AS d, size, source, seq FROM downloads WHERE state = 'done'",
    );
    return [
      for (final x in r)
        (x['track_id'] as int, x['d'] as int, x['size'] as int, x['source'] as String, x['seq'] as int),
    ];
  }

  /// Marks a song kept for being played lately as just played (it goes last when making room).
  Future<void> touchRecent(Id id) => _db.rawUpdate(
    "UPDATE downloads SET seq = (SELECT IFNULL(MAX(seq), 0) + 1 FROM downloads) WHERE track_id = ? AND source = 'recent'",
    [id],
  );

  /// Every row kept only for being played lately (any state).
  Future<List<Id>> recentSourced() async {
    final r = await _db.rawQuery("SELECT track_id FROM downloads WHERE source = 'recent'");
    return [for (final x in r) x['track_id'] as int];
  }

  /// Tracks downloaded automatically because they are liked.
  Future<List<Id>> likedSourced() async {
    final r = await _db.rawQuery("SELECT track_id FROM downloads WHERE source = 'liked'");
    return [for (final x in r) x['track_id'] as int];
  }

  Future<bool> known(Id id) async =>
      (await _db.query('downloads', columns: ['track_id'], where: 'track_id = ?', whereArgs: [id])).isNotEmpty;

  /// Source of a row ("manual", "collection", "liked"), null without one.
  Future<String?> source(Id id) async {
    final r = await _db.query('downloads', columns: ['source'], where: 'track_id = ?', whereArgs: [id]);
    return r.isEmpty ? null : r.first['source'] as String?;
  }

  // ---------- collections ----------

  Future<void> putCollection(DownloadCollection c) => _db.insert('collections', {
    'kind': c.kind.name,
    'id': c.id,
    'title': c.title,
    'subtitle': c.subtitle,
    'cover_id': c.coverId,
    'cover_ids': jsonEncode(c.coverIds),
    'track_ids': jsonEncode(c.trackIds),
    'added_at': c.addedAt,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> deleteCollection(DownloadKind kind, String id) =>
      _db.delete('collections', where: 'kind = ? AND id = ?', whereArgs: [kind.name, id]);

  Future<List<DownloadCollection>> collections() async {
    final r = await _db.query('collections', orderBy: 'added_at DESC');
    final out = <DownloadCollection>[];
    for (final x in r) {
      final kind = DownloadKind.tryParse(x['kind']);
      if (kind == null) continue;
      List<T> decode<T>(Object? s) {
        try {
          final v = jsonDecode(s as String);
          return v is List ? v.whereType<T>().toList() : <T>[];
        } catch (_) {
          return <T>[];
        }
      }

      out.add(
        DownloadCollection(
          kind: kind,
          id: x['id'] as String,
          title: x['title'] as String,
          subtitle: (x['subtitle'] as String?) ?? '',
          coverId: x['cover_id'] as String?,
          coverIds: decode<String>(x['cover_ids']),
          trackIds: decode<int>(x['track_ids']),
          addedAt: (x['added_at'] as int?) ?? 0,
        ),
      );
    }
    return out;
  }

  // ---------- offline sync queue ----------

  /// Queues an action. A like replaces any queued like of the same track (only the last one
  /// matters).
  Future<void> pushPending(String kind, Map<String, Object?> body, {Id? replaceLikeOf}) => _db.transaction((tx) async {
    if (replaceLikeOf != null) {
      await tx.delete('pending', where: "kind = 'like' AND ref_id = ?", whereArgs: [replaceLikeOf]);
    }
    await tx.insert('pending', {'kind': kind, 'ref_id': replaceLikeOf, 'body': jsonEncode(body)});
  });

  Future<List<PendingAction>> pending() async {
    final r = await _db.query('pending', orderBy: 'id');
    final out = <PendingAction>[];
    for (final x in r) {
      try {
        final b = jsonDecode(x['body'] as String);
        if (b is Map) out.add(PendingAction(x['id'] as int, x['kind'] as String, b.cast<String, dynamic>()));
      } catch (_) {}
    }
    return out;
  }

  Future<int> pendingCount() async {
    final r = await _db.rawQuery('SELECT COUNT(*) AS n FROM pending');
    return (r.first['n'] as int?) ?? 0;
  }

  Future<void> dropPending(int id) => _db.delete('pending', where: 'id = ?', whereArgs: [id]);
}
