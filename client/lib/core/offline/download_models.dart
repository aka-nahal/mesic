// Value types of the offline feature: download rows, downloaded collections, settings and the
// status the UI shows. Pure Dart.
import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'licence.dart';

/// What a [DownloadButton] downloads.
enum DownloadKind {
  track,
  album,
  playlist,
  mix;

  String get label => switch (this) {
    DownloadKind.track => 'Song',
    DownloadKind.album => 'Album',
    DownloadKind.playlist => 'Playlist',
    DownloadKind.mix => 'Mix',
  };

  static DownloadKind? tryParse(Object? v) {
    for (final k in DownloadKind.values) {
      if (k.name == v) return k;
    }
    return null;
  }
}

/// Lifecycle of one track download.
///
///   queued --start--> downloading --ok--> done
///     ^  ^               |  |  \--network/5xx--> queued (retry_at, attempts+1) ... failed after 8
///     |  |               |  \--403/404/410----> failed
///     |  \---requeue-----/ (app quit, paused globally, Wi-Fi lost: the .part file is kept)
///     \-----resume------ paused <--pause-- queued|downloading
///   failed --retry--> queued;   any --remove--> (gone);   done --over the storage limit--> evicted
enum DownloadState {
  queued,
  downloading,
  paused,
  done,
  failed,
  evicted;

  static DownloadState parse(Object? v) => DownloadState.values.firstWhere((s) => s.name == v, orElse: () => queued);
}

/// Why a track is in the downloads table (a manual add outranks a collection, which
/// outranks an automatic Liked Songs download, which outranks keeping a recent play).
abstract final class DownloadSource {
  static const manual = 'manual';
  static const collection = 'collection';
  static const liked = 'liked';

  /// Kept because it was played lately (DownloadSettings.autoRecent); the first to go.
  static const recent = 'recent';
}

@immutable
class DownloadItem {
  const DownloadItem({
    required this.track,
    required this.state,
    this.source = DownloadSource.manual,
    this.bytes = 0,
    this.total,
    this.error,
    this.doneAt,
    this.tier,
    this.attempts = 0,
    this.retryAt,
    this.seq = 0,
  });

  final Track track;
  final DownloadState state;
  final String source;

  /// Plaintext bytes fetched so far (in progress) or bytes on disk (done).
  final int bytes;
  final int? total;
  final String? error;

  /// Unix seconds.
  final int? doneAt;
  final Tier? tier;
  final int attempts;

  /// Unix seconds of the next attempt while waiting out a backoff.
  final int? retryAt;
  final int seq;

  Id get id => track.id;
  bool get isDone => state == DownloadState.done;
  bool get isActive => state == DownloadState.queued || state == DownloadState.downloading;
  bool get waitingToRetry => state == DownloadState.queued && retryAt != null && attempts > 0;

  /// 0..1 when the size is known.
  double? get progress => isDone
      ? 1
      : total == null || total! <= 0
      ? null
      : (bytes / total!).clamp(0.0, 1.0);

  DownloadItem withProgress(int bytes, int? total) => DownloadItem(
    track: track,
    state: state,
    source: source,
    bytes: bytes,
    total: total ?? this.total,
    error: error,
    doneAt: doneAt,
    tier: tier,
    attempts: attempts,
    retryAt: retryAt,
    seq: seq,
  );
}

/// An album, playlist or mix downloaded as a whole (kept so Downloads can group by it and
/// browse it offline).
@immutable
class DownloadCollection {
  const DownloadCollection({
    required this.kind,
    required this.id,
    required this.title,
    this.subtitle = '',
    this.coverId,
    this.coverIds = const [],
    this.trackIds = const [],
    this.addedAt = 0,
  });

  final DownloadKind kind;

  /// Album/playlist id as text, or the mix id ("daily-1").
  final String id;
  final String title;

  /// "Artist · 2021", "by alice", ...
  final String subtitle;
  final String? coverId;

  /// Mosaic covers (playlists, mixes).
  final List<String> coverIds;
  final List<Id> trackIds;
  final int addedAt;

  String get key => '${kind.name}:$id';
}

/// User settings for downloads (stored in the offline database).
@immutable
class DownloadSettings {
  const DownloadSettings({
    this.wifiOnly = true,
    this.autoLiked = false,
    this.limitMb = 0,
    this.concurrency = 2,
    this.paused = false,
    this.autoRecent = false,
    this.recentMb = 2048,
  });

  /// Download only on Wi-Fi / Ethernet (never on mobile data).
  final bool wifiOnly;

  /// Keep Liked Songs downloaded automatically.
  final bool autoLiked;

  /// Storage limit in MiB; 0 = no limit. Over it, the oldest downloads are removed.
  final int limitMb;

  /// Parallel downloads (1-4).
  final int concurrency;

  /// All downloads paused by the user.
  final bool paused;

  /// Keep songs played lately on this device automatically, within [recentMb].
  final bool autoRecent;

  /// Space for songs kept because they were played lately, in MiB; the least recently played
  /// go first. Within [limitMb] too, when that is set.
  final int recentMb;

  DownloadSettings copyWith({
    bool? wifiOnly,
    bool? autoLiked,
    int? limitMb,
    int? concurrency,
    bool? paused,
    bool? autoRecent,
    int? recentMb,
  }) => DownloadSettings(
    wifiOnly: wifiOnly ?? this.wifiOnly,
    autoLiked: autoLiked ?? this.autoLiked,
    limitMb: limitMb ?? this.limitMb,
    concurrency: concurrency ?? this.concurrency,
    paused: paused ?? this.paused,
    autoRecent: autoRecent ?? this.autoRecent,
    recentMb: recentMb ?? this.recentMb,
  );

  Map<String, Object?> toJson() => {
    'wifi_only': wifiOnly,
    'auto_liked': autoLiked,
    'limit_mb': limitMb,
    'concurrency': concurrency,
    'paused': paused,
    'auto_recent': autoRecent,
    'recent_mb': recentMb,
  };

  factory DownloadSettings.fromJson(Object? j) {
    if (j is! Map) return const DownloadSettings();
    int asInt(Object? v, int d) => v is num ? v.toInt() : d;
    return DownloadSettings(
      wifiOnly: j['wifi_only'] is bool ? j['wifi_only'] as bool : true,
      autoLiked: j['auto_liked'] == true,
      limitMb: asInt(j['limit_mb'], 0).clamp(0, 1 << 30),
      concurrency: asInt(j['concurrency'], 2).clamp(1, 4),
      paused: j['paused'] == true,
      autoRecent: j['auto_recent'] == true,
      recentMb: asInt(j['recent_mb'], 2048).clamp(64, 1 << 30),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DownloadSettings &&
      other.wifiOnly == wifiOnly &&
      other.autoLiked == autoLiked &&
      other.limitMb == limitMb &&
      other.concurrency == concurrency &&
      other.paused == paused &&
      other.autoRecent == autoRecent &&
      other.recentMb == recentMb;

  @override
  int get hashCode => Object.hash(wifiOnly, autoLiked, limitMb, concurrency, paused, autoRecent, recentMb);
}

/// Why nothing is downloading right now although items are queued.
enum DownloadBlock {
  none,
  paused,
  locked,
  offline,
  waitingForWifi;

  String get label => switch (this) {
    DownloadBlock.none => '',
    DownloadBlock.paused => 'Paused',
    DownloadBlock.locked => 'Locked until check-in',
    DownloadBlock.offline => 'Waiting for a connection',
    DownloadBlock.waitingForWifi => 'Waiting for Wi-Fi',
  };
}

/// Everything the Downloads screen and the download buttons need, in one immutable value.
@immutable
class DownloadsSnapshot {
  const DownloadsSnapshot({
    this.ready = false,
    this.items = const [],
    this.collections = const [],
    this.settings = const DownloadSettings(),
    this.lock = LockReason.checkin,
    this.licence = const Licence(hasKey: false),
    this.online = true,
    this.usedBytes = 0,
    this.pendingSync = 0,
    this.block = DownloadBlock.none,
    this.checkingIn = false,
    this.lastCheckinError,
  });

  /// False until the database has been opened.
  final bool ready;

  /// Every download row (not evicted), in queue order.
  final List<DownloadItem> items;
  final List<DownloadCollection> collections;
  final DownloadSettings settings;

  /// Null when downloads are unlocked.
  final LockReason? lock;
  final Licence licence;

  /// The server answered recently.
  final bool online;

  /// Bytes on disk in the downloads folder.
  final int usedBytes;

  /// Likes and plays made offline, waiting to be sent.
  final int pendingSync;
  final DownloadBlock block;
  final bool checkingIn;
  final String? lastCheckinError;

  DownloadItem? item(Id trackId) {
    for (final i in items) {
      if (i.id == trackId) return i;
    }
    return null;
  }

  DownloadCollection? collection(DownloadKind kind, String id) {
    for (final c in collections) {
      if (c.kind == kind && c.id == id) return c;
    }
    return null;
  }

  Iterable<DownloadItem> get done => items.where((i) => i.isDone);
  Iterable<DownloadItem> get inProgress => items.where((i) => !i.isDone);
  int get doneCount => items.where((i) => i.isDone).length;

  DownloadsSnapshot copyWith({
    bool? ready,
    List<DownloadItem>? items,
    List<DownloadCollection>? collections,
    DownloadSettings? settings,
    LockReason? Function()? lock,
    Licence? licence,
    bool? online,
    int? usedBytes,
    int? pendingSync,
    DownloadBlock? block,
    bool? checkingIn,
    String? Function()? lastCheckinError,
  }) => DownloadsSnapshot(
    ready: ready ?? this.ready,
    items: items ?? this.items,
    collections: collections ?? this.collections,
    settings: settings ?? this.settings,
    lock: lock != null ? lock() : this.lock,
    licence: licence ?? this.licence,
    online: online ?? this.online,
    usedBytes: usedBytes ?? this.usedBytes,
    pendingSync: pendingSync ?? this.pendingSync,
    block: block ?? this.block,
    checkingIn: checkingIn ?? this.checkingIn,
    lastCheckinError: lastCheckinError != null ? lastCheckinError() : this.lastCheckinError,
  );
}

/// Download state of a whole album / playlist / mix / single track, for buttons.
enum CollectionStatus { none, queued, downloading, paused, done, failed }

@immutable
class CollectionProgress {
  const CollectionProgress(this.status, {this.done = 0, this.total = 0, this.fraction = 0});
  static const none = CollectionProgress(CollectionStatus.none);

  final CollectionStatus status;
  final int done;
  final int total;

  /// Overall 0..1 (partial track progress included).
  final double fraction;

  bool get isDownloaded => status == CollectionStatus.done;
  bool get isPresent => status != CollectionStatus.none;
}

/// Summarises the rows of [trackIds] in [snap].
CollectionProgress progressOf(DownloadsSnapshot snap, Iterable<Id> trackIds, {bool present = true}) {
  final ids = trackIds.toList();
  if (!present || ids.isEmpty) return CollectionProgress.none;
  var done = 0, failed = 0, paused = 0, active = 0, missing = 0;
  var sum = 0.0;
  final byId = {for (final i in snap.items) i.id: i};
  for (final id in ids) {
    final i = byId[id];
    if (i == null) {
      missing++;
      continue;
    }
    switch (i.state) {
      case DownloadState.done:
        done++;
        sum += 1;
      case DownloadState.failed:
        failed++;
      case DownloadState.paused:
        paused++;
        sum += i.progress ?? 0;
      case DownloadState.queued || DownloadState.downloading:
        active++;
        sum += i.progress ?? 0;
      case DownloadState.evicted:
        missing++;
    }
  }
  if (missing == ids.length) return CollectionProgress.none;
  final total = ids.length;
  final fraction = sum / total;
  final status = done == total
      ? CollectionStatus.done
      : active > 0
      ? (snap.items.any((i) => ids.contains(i.id) && i.state == DownloadState.downloading)
            ? CollectionStatus.downloading
            : CollectionStatus.queued)
      : paused > 0
      ? CollectionStatus.paused
      : failed > 0
      ? CollectionStatus.failed
      : CollectionStatus.done;
  return CollectionProgress(status, done: done, total: total, fraction: fraction);
}

/// What a downloaded copy holds (from the stream URL the server signed for it), so playback
/// can show the real quality of a local copy.
@immutable
class DownloadFormat {
  const DownloadFormat({this.codec, this.kbps, this.sampleRate, this.lossless = false});

  factory DownloadFormat.of(StreamUrl u) =>
      DownloadFormat(codec: u.codec, kbps: u.bitrateKbps, sampleRate: u.sampleRate, lossless: u.lossless);

  final String? codec;
  final int? kbps;
  final int? sampleRate;
  final bool lossless;

  Map<String, Object?> toJson() => {'codec': ?codec, 'kbps': ?kbps, 'sample_rate': ?sampleRate, 'lossless': lossless};

  static DownloadFormat? fromJson(Object? j) {
    if (j is! Map) return null;
    return DownloadFormat(
      codec: j['codec'] is String ? j['codec'] as String : null,
      kbps: j['kbps'] is num ? (j['kbps'] as num).toInt() : null,
      sampleRate: j['sample_rate'] is num ? (j['sample_rate'] as num).toInt() : null,
      lossless: j['lossless'] == true,
    );
  }
}
