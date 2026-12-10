// Group session ("Jam" / "Listen together") state, as sent in `ServerMsg::Group` over the
// WebSocket (`api/v1/ws`). The WS message envelopes themselves belong to the social feature.
import 'package:flutter/foundation.dart';

import 'json.dart';
import 'library.dart';

enum PlayState {
  playing,
  paused,
  stopped;

  static PlayState parse(Object? v) => PlayState.values.where((s) => s.name == v).firstOrNull ?? PlayState.stopped;
}

enum GroupMode {
  jam('jam'),
  listenTogether('listen_together');

  const GroupMode(this.wire);
  final String wire;

  static GroupMode parse(Object? v) => GroupMode.values.where((m) => m.wire == v).firstOrNull ?? GroupMode.jam;
}

enum GroupPermission {
  hostOnly('host_only'),
  everyone('everyone'),
  vote('vote');

  const GroupPermission(this.wire);
  final String wire;

  static GroupPermission parse(Object? v) =>
      GroupPermission.values.where((m) => m.wire == v).firstOrNull ?? GroupPermission.hostOnly;
}

@immutable
class GroupPermissions {
  const GroupPermissions({
    required this.add,
    required this.skip,
    required this.reorder,
    required this.playPause,
    this.maxQueuedPerMember = 0,
    this.fairQueue = true,
    this.guestsCanControl = false,
  });
  final GroupPermission add;
  final GroupPermission skip;
  final GroupPermission reorder;
  final GroupPermission playPause;

  /// 0 = unlimited. The host is exempt.
  final int maxQueuedPerMember;
  final bool fairQueue;
  final bool guestsCanControl;

  factory GroupPermissions.fromJson(Json j) => GroupPermissions(
    add: GroupPermission.parse(j['add']),
    skip: GroupPermission.parse(j['skip']),
    reorder: GroupPermission.parse(j['reorder']),
    playPause: GroupPermission.parse(j['play_pause']),
    maxQueuedPerMember: asInt(j['max_queued_per_member']),
    fairQueue: asBool(j['fair_queue'], true),
    guestsCanControl: asBool(j['guests_can_control']),
  );

  Json toJson() => {
    'add': add.wire,
    'skip': skip.wire,
    'reorder': reorder.wire,
    'play_pause': playPause.wire,
    'max_queued_per_member': maxQueuedPerMember,
    'fair_queue': fairQueue,
    'guests_can_control': guestsCanControl,
  };
}

@immutable
class GroupMember {
  const GroupMember({
    required this.id,
    required this.name,
    this.userId,
    required this.isHost,
    required this.isGuest,
    required this.joinedAt,
    this.connected = true,
  });
  final String id;
  final String name;
  final Id? userId;
  final bool isHost;
  final bool isGuest;
  final int joinedAt;
  final bool connected;

  factory GroupMember.fromJson(Json j) => GroupMember(
    id: asString(j['id']),
    name: asString(j['name']),
    userId: asIntOrNull(j['user_id']),
    isHost: asBool(j['is_host']),
    isGuest: asBool(j['is_guest']),
    joinedAt: asInt(j['joined_at']),
    connected: asBool(j['connected']),
  );
}

@immutable
class GroupQueueItem {
  const GroupQueueItem({
    required this.itemId,
    required this.trackId,
    required this.addedBy,
    required this.addedByName,
    this.votes = 0,
    this.durationMs = 0,
  });
  final String itemId;
  final Id trackId;
  final String addedBy;
  final String addedByName;
  final int votes;

  /// 0 when unknown.
  final int durationMs;

  factory GroupQueueItem.fromJson(Json j) => GroupQueueItem(
    itemId: asString(j['item_id']),
    trackId: asInt(j['track_id']),
    addedBy: asString(j['added_by']),
    addedByName: asString(j['added_by_name']),
    votes: asInt(j['votes']),
    durationMs: asInt(j['duration_ms']),
  );
}

/// Server-authoritative session state. While playing, the position at server time `t` is
/// `positionMs + max(0, t - serverTimeMs)`.
@immutable
class GroupState {
  const GroupState({
    required this.code,
    required this.mode,
    required this.locked,
    required this.members,
    required this.permissions,
    this.nowPlaying,
    required this.state,
    required this.positionMs,
    required this.serverTimeMs,
    this.queue = const [],
    this.skipVotes = 0,
  });
  final String code;
  final GroupMode mode;
  final bool locked;
  final List<GroupMember> members;
  final GroupPermissions permissions;
  final GroupQueueItem? nowPlaying;
  final PlayState state;
  final int positionMs;
  final int serverTimeMs;
  final List<GroupQueueItem> queue;
  final int skipVotes;

  int positionAt(int serverNowMs) =>
      state == PlayState.playing ? positionMs + (serverNowMs - serverTimeMs).clamp(0, 1 << 62) : positionMs;

  factory GroupState.fromJson(Json j) => GroupState(
    code: asString(j['code']),
    mode: GroupMode.parse(j['mode']),
    locked: asBool(j['locked']),
    members: asList(j['members'], GroupMember.fromJson),
    permissions: GroupPermissions.fromJson(asJson(j['permissions'])),
    nowPlaying: j['now_playing'] is Map ? GroupQueueItem.fromJson(asJson(j['now_playing'])) : null,
    state: PlayState.parse(j['state']),
    positionMs: asInt(j['position_ms']),
    serverTimeMs: asInt(j['server_time_ms']),
    queue: asList(j['queue'], GroupQueueItem.fromJson),
    skipVotes: asInt(j['skip_votes']),
  );
}
