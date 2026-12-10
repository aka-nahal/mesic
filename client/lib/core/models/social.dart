// Stats, sharing and social DTOs (crates/core/src/lib.rs, "Library extras, stats and social").
import 'package:flutter/foundation.dart';

import 'json.dart';
import 'library.dart';

@immutable
class HistoryEntry {
  const HistoryEntry({
    required this.id,
    required this.playedAt,
    required this.listenedMs,
    required this.skipped,
    this.deviceId,
    this.deviceName,
    required this.track,
  });
  final Id id;

  /// Unix seconds.
  final int playedAt;
  final int listenedMs;
  final bool skipped;
  final String? deviceId;
  final String? deviceName;
  final Track track;

  factory HistoryEntry.fromJson(Json j) => HistoryEntry(
    id: asInt(j['id']),
    playedAt: asInt(j['played_at']),
    listenedMs: asInt(j['listened_ms']),
    skipped: asBool(j['skipped']),
    deviceId: asStringOrNull(j['device_id']),
    deviceName: asStringOrNull(j['device_name']),
    track: Track.fromJson(asJson(j['track'])),
  );
}

@immutable
class WrappedArtist {
  const WrappedArtist({required this.id, required this.name, this.coverId, required this.plays, required this.minutes});
  final Id id;
  final String name;
  final String? coverId;
  final int plays;
  final int minutes;

  factory WrappedArtist.fromJson(Json j) => WrappedArtist(
    id: asInt(j['id']),
    name: asString(j['name']),
    coverId: asStringOrNull(j['cover_id']),
    plays: asInt(j['plays']),
    minutes: asInt(j['minutes']),
  );
}

@immutable
class WrappedTrack {
  const WrappedTrack({required this.track, required this.plays, required this.minutes});
  final Track track;
  final int plays;
  final int minutes;

  factory WrappedTrack.fromJson(Json j) =>
      WrappedTrack(track: Track.fromJson(asJson(j['track'])), plays: asInt(j['plays']), minutes: asInt(j['minutes']));
}

@immutable
class WrappedGenre {
  const WrappedGenre({required this.genre, required this.plays, required this.minutes});
  final String genre;
  final int plays;
  final int minutes;

  factory WrappedGenre.fromJson(Json j) =>
      WrappedGenre(genre: asString(j['genre']), plays: asInt(j['plays']), minutes: asInt(j['minutes']));
}

/// `GET me/wrapped?year=&month=`: listening summary for a year or month (UTC).
@immutable
class Wrapped {
  const Wrapped({
    required this.year,
    this.month,
    required this.from,
    required this.to,
    required this.minutesListened,
    required this.totalPlays,
    required this.daysActive,
    required this.distinctTracks,
    required this.distinctArtists,
    this.topArtists = const [],
    this.topTracks = const [],
    this.topGenres = const [],
  });
  final int year;
  final int? month;
  final int from;
  final int to;
  final int minutesListened;
  final int totalPlays;
  final int daysActive;
  final int distinctTracks;
  final int distinctArtists;
  final List<WrappedArtist> topArtists;
  final List<WrappedTrack> topTracks;
  final List<WrappedGenre> topGenres;

  factory Wrapped.fromJson(Json j) => Wrapped(
    year: asInt(j['year']),
    month: asIntOrNull(j['month']),
    from: asInt(j['from']),
    to: asInt(j['to']),
    minutesListened: asInt(j['minutes_listened']),
    totalPlays: asInt(j['total_plays']),
    daysActive: asInt(j['days_active']),
    distinctTracks: asInt(j['distinct_tracks']),
    distinctArtists: asInt(j['distinct_artists']),
    topArtists: asList(j['top_artists'], WrappedArtist.fromJson),
    topTracks: asList(j['top_tracks'], WrappedTrack.fromJson),
    topGenres: asList(j['top_genres'], WrappedGenre.fromJson),
  );
}

@immutable
class PrivacySettings {
  const PrivacySettings({required this.shareActivity});
  final bool shareActivity;

  factory PrivacySettings.fromJson(Json j) => PrivacySettings(shareActivity: asBool(j['share_activity']));
  Json toJson() => {'share_activity': shareActivity};
}

/// What another (opted-in) user is playing now, or played in the last 15 minutes.
@immutable
class FriendActivity {
  const FriendActivity({
    required this.userId,
    required this.username,
    required this.track,
    required this.at,
    required this.playingNow,
    this.positionMs,
    this.receivedAtMs = 0,
  });
  final Id userId;
  final String username;
  final Track track;

  /// Unix seconds of the last update.
  final int at;
  final bool playingNow;

  /// Where they were in [track] when the list was fetched (while playing).
  final int? positionMs;

  /// Local clock (ms) when this came in.
  final int receivedAtMs;

  /// Where they are now (assuming they kept playing), for "play along".
  int positionNowMs([int? nowMs]) {
    final p = positionMs;
    if (p == null || !playingNow) return 0;
    final now = p + ((nowMs ?? DateTime.now().millisecondsSinceEpoch) - receivedAtMs).clamp(0, 1 << 31);
    final d = track.durationMs;
    return d > 0 && now > d ? d : now;
  }

  factory FriendActivity.fromJson(Json j) => FriendActivity(
    userId: asInt(j['user_id']),
    username: asString(j['username']),
    track: Track.fromJson(asJson(j['track'])),
    at: asInt(j['at']),
    playingNow: asBool(j['playing_now']),
    positionMs: asIntOrNull(j['position_ms']),
    receivedAtMs: DateTime.now().millisecondsSinceEpoch,
  );
}

enum ShareKind {
  track,
  album,
  playlist;

  static ShareKind? tryParse(Object? v) => ShareKind.values.where((k) => k.name == v).firstOrNull;
}

/// A public share link (`url` opens a small web player page).
@immutable
class ShareLink {
  const ShareLink({
    required this.token,
    required this.url,
    this.kind,
    this.targetId,
    this.title = '',
    this.owner = '',
    this.createdAt,
    this.expiresAt,
    this.views = 0,
  });
  final String token;
  final String url;
  final ShareKind? kind;
  final Id? targetId;
  final String title;
  final String owner;
  final int? createdAt;
  final int? expiresAt;
  final int views;

  factory ShareLink.fromJson(Json j) => ShareLink(
    token: asString(j['token']),
    url: asString(j['url']),
    kind: ShareKind.tryParse(j['kind']),
    targetId: asIntOrNull(j['target_id']),
    title: asString(j['title']),
    owner: asString(j['owner']),
    createdAt: asIntOrNull(j['created_at']),
    expiresAt: asIntOrNull(j['expires_at']),
    views: asInt(j['views']),
  );
}

/// `GET me/scrobble`: which services are linked (tokens are never returned).
@immutable
class ScrobbleStatus {
  const ScrobbleStatus({
    required this.listenbrainz,
    required this.lastfm,
    required this.lastfmAvailable,
    required this.pending,
  });
  final bool listenbrainz;
  final bool lastfm;
  final bool lastfmAvailable;
  final int pending;

  factory ScrobbleStatus.fromJson(Json j) => ScrobbleStatus(
    listenbrainz: asBool(j['listenbrainz']),
    lastfm: asBool(j['lastfm']),
    lastfmAvailable: asBool(j['lastfm_available']),
    pending: asInt(j['pending']),
  );
}

/// A Connect device (`GET devices`).
@immutable
class DeviceInfo {
  const DeviceInfo({required this.id, required this.name, required this.platform, required this.active});
  final String id;
  final String name;
  final String platform;
  final bool active;

  factory DeviceInfo.fromJson(Json j) => DeviceInfo(
    id: asString(j['id']),
    name: asString(j['name']),
    platform: asString(j['platform']),
    active: asBool(j['active']),
  );
}
