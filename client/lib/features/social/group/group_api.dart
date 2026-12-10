// Group play REST endpoints (crates/server/src/ws/rest.rs). Everything live (queue, playback,
// chat) goes over the WebSocket; these create, join, look up, leave and end sessions.
import '../../../core/api/api_error.dart';
import '../../../core/api/mesic_api.dart';
import '../../../core/models/models.dart';
import '../../../core/realtime/protocol.dart';

/// `POST group` / `POST group/{code}/join` answer.
class GroupJoined {
  const GroupJoined({required this.code, required this.shareUrl, required this.memberId, required this.state});
  final String code;

  /// `<server>/join/<code>`: a web page that opens the app (or the web player).
  final String shareUrl;
  final String memberId;
  final GroupState state;

  factory GroupJoined.fromJson(Json j) => GroupJoined(
    code: (j['code'] ?? '').toString(),
    shareUrl: (j['share_url'] ?? '').toString(),
    memberId: (j['member_id'] ?? '').toString(),
    state: GroupState.fromJson(j['state'] is Map ? (j['state'] as Map).cast<String, dynamic>() : const {}),
  );
}

/// `POST group/{code}/guest` answer: a guest pass for this one session.
class GuestJoined {
  const GuestJoined({required this.token, required this.expiresAt, required this.memberId, required this.state});

  /// The bearer token for the session's REST endpoints and the socket.
  final String token;

  /// Unix seconds (the session's maximum end).
  final int expiresAt;
  final String memberId;
  final GroupState state;

  factory GuestJoined.fromJson(Json j) => GuestJoined(
    token: (j['token'] ?? '').toString(),
    expiresAt: (j['expires_at'] as num?)?.toInt() ?? 0,
    memberId: (j['member_id'] ?? '').toString(),
    state: GroupState.fromJson(j['state'] is Map ? (j['state'] as Map).cast<String, dynamic>() : const {}),
  );
}

/// Most characters in a guest's name (the server's limit).
const guestNameMax = 32;

/// `GET group/{code}`: what the invite points at (no login needed).
class GroupLookup {
  const GroupLookup({
    required this.code,
    required this.mode,
    this.host,
    required this.memberCount,
    required this.maxMembers,
    required this.locked,
    required this.full,
    required this.guestJoinEnabled,
  });
  final String code;
  final GroupMode mode;
  final String? host;
  final int memberCount;
  final int maxMembers;
  final bool locked;
  final bool full;
  final bool guestJoinEnabled;

  factory GroupLookup.fromJson(Json j) => GroupLookup(
    code: (j['code'] ?? '').toString(),
    mode: GroupMode.parse(j['mode']),
    host: j['host']?.toString(),
    memberCount: (j['member_count'] as num?)?.toInt() ?? 0,
    maxMembers: (j['max_members'] as num?)?.toInt() ?? 5,
    locked: j['locked'] == true,
    full: j['full'] == true,
    guestJoinEnabled: j['guest_join_enabled'] == true,
  );
}

enum PermissionPreset {
  party('party', 'Party', 'Everyone can add, skip, reorder and pause.'),
  democratic('democratic', 'Democratic', 'Everyone adds songs; skips and pauses go to a vote.'),
  hostControls('host_controls', 'Host controls', 'Everyone adds songs; only you skip and pause.');

  const PermissionPreset(this.wire, this.label, this.description);
  final String wire;
  final String label;
  final String description;
}

Json _obj(Object? o) =>
    o is Map ? o.cast<String, dynamic>() : throw const InvalidResponseException('Unexpected answer from the server.');

extension GroupApi on MesicApi {
  /// Starts a session hosted by the caller, seeded with up to 200 tracks.
  Future<GroupJoined> createGroup({
    required GroupMode mode,
    List<Id> trackIds = const [],
    PermissionPreset preset = PermissionPreset.democratic,
  }) => request(
    'POST',
    'group',
    body: {'mode': mode.wire, 'track_ids': trackIds.take(200).toList(), 'preset': preset.wire},
    parse: (o) => GroupJoined.fromJson(_obj(o)),
  );

  Future<GroupJoined> joinGroup(String code) =>
      request('POST', 'group/${Uri.encodeComponent(code)}/join', parse: (o) => GroupJoined.fromJson(_obj(o)));

  Future<GroupLookup> lookupGroup(String code) =>
      request('GET', 'group/${Uri.encodeComponent(code)}', auth: false, parse: (o) => GroupLookup.fromJson(_obj(o)));

  /// A guest pass for [code] under [name] (no account; only when the server allows guests).
  Future<GuestJoined> guestJoinGroup(String code, String name) => request(
    'POST',
    'group/${Uri.encodeComponent(code)}/guest',
    body: {'name': name.trim()},
    auth: false,
    parse: (o) => GuestJoined.fromJson(_obj(o)),
  );

  Future<void> leaveGroup(String code) =>
      request<void>('POST', 'group/${Uri.encodeComponent(code)}/leave', parse: (_) {});

  /// Host only: ends the session for everyone.
  Future<GroupRecap> endGroup(String code) =>
      request('POST', 'group/${Uri.encodeComponent(code)}/end', parse: (o) => GroupRecap.fromJson(_obj(o)));

  Future<GroupRecap> groupRecap(String code) =>
      request('GET', 'group/${Uri.encodeComponent(code)}/recap', parse: (o) => GroupRecap.fromJson(_obj(o)));

  /// The tracks played in the session as a new playlist of the caller.
  Future<({Id playlistId, int trackCount})> saveGroupPlaylist(String code, String name) => request(
    'POST',
    'group/${Uri.encodeComponent(code)}/save-playlist',
    body: {'name': name},
    parse: (o) {
      final j = _obj(o);
      return (
        playlistId: (j['playlist_id'] as num?)?.toInt() ?? 0,
        trackCount: (j['track_count'] as num?)?.toInt() ?? 0,
      );
    },
  );

  /// Metadata of a track playing or queued in the session.
  Future<Track> groupTrack(String code, Id trackId) =>
      request('GET', 'group/${Uri.encodeComponent(code)}/tracks/$trackId', parse: (o) => Track.fromJson(_obj(o)));
}

/// The user-facing message of a group REST failure.
String groupErrorText(Object e) => switch (e) {
  NotFoundException() => "There's no session with that code. Check it and try again.",
  ForbiddenException(serverMessage: 'Guest join is disabled on this server') => "This server doesn't allow guests.",
  ForbiddenException(serverMessage: 'You were removed from this session') => 'You were removed from this session.',
  RateLimitedException() => 'Too many tries. Wait a minute and try again.',
  ConflictException(:final serverMessage) => switch (serverMessage) {
    'Session is locked' => 'This session is locked: the host isn’t letting new people in.',
    'Session is full' => 'This session is full.',
    _ => serverMessage ?? 'This session is full or locked.',
  },
  ApiException(:final serverMessage, :final message) => serverMessage ?? message,
  _ => 'Something went wrong. Try again.',
};
