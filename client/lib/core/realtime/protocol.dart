// The `/api/v1/ws` protocol (crates/core/src/lib.rs, "WebSocket"): JSON text frames tagged by
// `type` (snake_case). [ClientMsg] is what this app sends, [ServerMsg] what it receives.
// Unknown server messages decode to [UnknownServerMsg] so a newer server never breaks the
// socket loop. Group state DTOs live in core/models/group.dart.
import 'package:flutter/foundation.dart';

import '../models/json.dart';
import '../models/models.dart';

/// `mesic_core::WS_PROTOCOL_VERSION`.
const int wsProtocolVersion = 1;

// ---------------------------------------------------------------------------------------------
// Shared payloads

/// Connect: one playback state per user; the device named in [deviceId] is the one playing.
@immutable
class PlaybackState {
  const PlaybackState({
    this.trackId,
    required this.state,
    required this.positionMs,
    required this.serverTimeMs,
    this.queue = const [],
    this.deviceId,
    this.volume = 1.0,
  });

  final Id? trackId;
  final PlayState state;

  /// Position at [serverTimeMs].
  final int positionMs;
  final int serverTimeMs;
  final List<Id> queue;
  final String? deviceId;
  final double volume;

  bool get playing => state == PlayState.playing;

  factory PlaybackState.fromJson(Json j) => PlaybackState(
    trackId: asIntOrNull(j['track_id']),
    state: PlayState.parse(j['state']),
    positionMs: asInt(j['position_ms']),
    serverTimeMs: asInt(j['server_time_ms']),
    queue: asIntList(j['queue']),
    deviceId: asStringOrNull(j['device_id']),
    volume: asDoubleOrNull(j['volume']) ?? 1.0,
  );

  Json toJson() => {
    'track_id': trackId,
    'state': state.name,
    'position_ms': positionMs,
    'server_time_ms': serverTimeMs,
    'queue': queue,
    'device_id': deviceId,
    'volume': volume,
  };

  PlaybackState copyWith({PlayState? state, int? positionMs, int? serverTimeMs, double? volume, String? deviceId}) =>
      PlaybackState(
        trackId: trackId,
        state: state ?? this.state,
        positionMs: positionMs ?? this.positionMs,
        serverTimeMs: serverTimeMs ?? this.serverTimeMs,
        queue: queue,
        deviceId: deviceId ?? this.deviceId,
        volume: volume ?? this.volume,
      );
}

/// A Connect command for another device of the same user.
sealed class RemoteCommand {
  const RemoteCommand();

  Json toJson();

  static RemoteCommand? fromJson(Json j) => switch (j['type']) {
    'play' => RemotePlay(trackId: asIntOrNull(j['track_id']), positionMs: asIntOrNull(j['position_ms'])),
    'pause' => const RemotePause(),
    'next' => const RemoteNext(),
    'previous' => const RemotePrevious(),
    'seek' => RemoteSeek(asInt(j['position_ms'])),
    'volume' => RemoteVolume(asDoubleOrNull(j['volume']) ?? 1.0),
    _ => null,
  };
}

class RemotePlay extends RemoteCommand {
  const RemotePlay({this.trackId, this.positionMs});
  final Id? trackId;
  final int? positionMs;
  @override
  Json toJson() => {'type': 'play', 'track_id': trackId, 'position_ms': positionMs};
}

class RemotePause extends RemoteCommand {
  const RemotePause();
  @override
  Json toJson() => {'type': 'pause'};
}

class RemoteNext extends RemoteCommand {
  const RemoteNext();
  @override
  Json toJson() => {'type': 'next'};
}

class RemotePrevious extends RemoteCommand {
  const RemotePrevious();
  @override
  Json toJson() => {'type': 'previous'};
}

class RemoteSeek extends RemoteCommand {
  const RemoteSeek(this.positionMs);
  final int positionMs;
  @override
  Json toJson() => {'type': 'seek', 'position_ms': positionMs};
}

class RemoteVolume extends RemoteCommand {
  const RemoteVolume(this.volume);
  final double volume;
  @override
  Json toJson() => {'type': 'volume', 'volume': volume};
}

@immutable
class GroupContributor {
  const GroupContributor({required this.memberId, required this.name, required this.tracksAdded});
  final String memberId;
  final String name;
  final int tracksAdded;

  factory GroupContributor.fromJson(Json j) => GroupContributor(
    memberId: asString(j['member_id']),
    name: asString(j['name']),
    tracksAdded: asInt(j['tracks_added']),
  );
}

/// Sent when a session ends (also `GET group/{code}/recap`).
@immutable
class GroupRecap {
  const GroupRecap({
    required this.code,
    this.tracksPlayed = const [],
    this.contributors = const [],
    required this.startedAt,
    required this.endedAt,
  });
  final String code;

  /// Track ids in the order they were played.
  final List<Id> tracksPlayed;

  /// Most tracks added first.
  final List<GroupContributor> contributors;
  final int startedAt;
  final int endedAt;

  factory GroupRecap.fromJson(Json j) => GroupRecap(
    code: asString(j['code']),
    tracksPlayed: asIntList(j['tracks_played']),
    contributors: asList(j['contributors'], GroupContributor.fromJson),
    startedAt: asInt(j['started_at']),
    endedAt: asInt(j['ended_at']),
  );
}

// ---------------------------------------------------------------------------------------------
// Client → server

sealed class ClientMsg {
  const ClientMsg(this.type);

  /// The serde tag.
  final String type;

  Json fields() => const {};

  Json toJson() => {'type': type, ...fields()};
}

class HelloMsg extends ClientMsg {
  const HelloMsg({required this.deviceName, required this.platform, this.version = wsProtocolVersion}) : super('hello');
  final int version;
  final String deviceName;
  final String platform;
  @override
  Json fields() => {'version': version, 'device_name': deviceName, 'platform': platform};
}

/// NTP-style clock probe: client time [t0].
class TimeSyncMsg extends ClientMsg {
  const TimeSyncMsg(this.t0) : super('time_sync');
  final int t0;
  @override
  Json fields() => {'t0': t0};
}

class UpdatePlaybackMsg extends ClientMsg {
  const UpdatePlaybackMsg(this.state) : super('update_playback');
  final PlaybackState state;
  @override
  Json fields() => {'state': state.toJson()};
}

class CommandMsg extends ClientMsg {
  const CommandMsg({required this.targetDevice, required this.command}) : super('command');
  final String targetDevice;
  final RemoteCommand command;
  @override
  Json fields() => {'target_device': targetDevice, 'command': command.toJson()};
}

class TransferMsg extends ClientMsg {
  const TransferMsg(this.targetDevice) : super('transfer');
  final String targetDevice;
  @override
  Json fields() => {'target_device': targetDevice};
}

class GroupJoinMsg extends ClientMsg {
  const GroupJoinMsg(this.code) : super('group_join');
  final String code;
  @override
  Json fields() => {'code': code};
}

class GroupLeaveMsg extends ClientMsg {
  const GroupLeaveMsg() : super('group_leave');
}

class GroupAddMsg extends ClientMsg {
  const GroupAddMsg(this.trackId) : super('group_add');
  final Id trackId;
  @override
  Json fields() => {'track_id': trackId};
}

class GroupRemoveMsg extends ClientMsg {
  const GroupRemoveMsg(this.itemId) : super('group_remove');
  final String itemId;
  @override
  Json fields() => {'item_id': itemId};
}

class GroupMoveMsg extends ClientMsg {
  const GroupMoveMsg(this.itemId, this.toIndex) : super('group_move');
  final String itemId;
  final int toIndex;
  @override
  Json fields() => {'item_id': itemId, 'to_index': toIndex};
}

class GroupUpvoteMsg extends ClientMsg {
  const GroupUpvoteMsg(this.itemId) : super('group_upvote');
  final String itemId;
  @override
  Json fields() => {'item_id': itemId};
}

class GroupVoteSkipMsg extends ClientMsg {
  const GroupVoteSkipMsg() : super('group_vote_skip');
}

class GroupPlayMsg extends ClientMsg {
  const GroupPlayMsg() : super('group_play');
}

class GroupPauseMsg extends ClientMsg {
  const GroupPauseMsg() : super('group_pause');
}

class GroupSeekMsg extends ClientMsg {
  const GroupSeekMsg(this.positionMs) : super('group_seek');
  final int positionMs;
  @override
  Json fields() => {'position_ms': positionMs};
}

class GroupNextMsg extends ClientMsg {
  const GroupNextMsg() : super('group_next');
}

class GroupReactMsg extends ClientMsg {
  const GroupReactMsg(this.emoji) : super('group_react');
  final String emoji;
  @override
  Json fields() => {'emoji': emoji};
}

class GroupChatMsg extends ClientMsg {
  const GroupChatMsg(this.text) : super('group_chat');
  final String text;
  @override
  Json fields() => {'text': text};
}

class GroupKickMsg extends ClientMsg {
  const GroupKickMsg(this.memberId) : super('group_kick');
  final String memberId;
  @override
  Json fields() => {'member_id': memberId};
}

class GroupLockMsg extends ClientMsg {
  const GroupLockMsg(this.locked) : super('group_lock');
  final bool locked;
  @override
  Json fields() => {'locked': locked};
}

class GroupSetPermissionsMsg extends ClientMsg {
  const GroupSetPermissionsMsg(this.permissions) : super('group_set_permissions');
  final GroupPermissions permissions;
  @override
  Json fields() => {'permissions': permissions.toJson()};
}

class GroupPassHostMsg extends ClientMsg {
  const GroupPassHostMsg(this.memberId) : super('group_pass_host');
  final String memberId;
  @override
  Json fields() => {'member_id': memberId};
}

class GroupEndMsg extends ClientMsg {
  const GroupEndMsg() : super('group_end');
}

/// The current item finished on this client (only needed when its duration is unknown).
class GroupTrackEndedMsg extends ClientMsg {
  const GroupTrackEndedMsg(this.itemId) : super('group_track_ended');
  final String itemId;
  @override
  Json fields() => {'item_id': itemId};
}

// ---------------------------------------------------------------------------------------------
// Server → client

sealed class ServerMsg {
  const ServerMsg();

  /// Decodes one frame; never throws for a well-formed object (unknown types are kept).
  static ServerMsg fromJson(Json j) {
    final type = asString(j['type']);
    return switch (type) {
      'welcome' => WelcomeMsg(
        version: asInt(j['version']),
        deviceId: asString(j['device_id']),
        serverTimeMs: asInt(j['server_time_ms']),
      ),
      'time_sync' => TimeSyncReply(t0: asInt(j['t0']), t1: asInt(j['t1'])),
      'devices' => DevicesMsg(asList(j['devices'], DeviceInfo.fromJson)),
      'playback' => PlaybackMsg(PlaybackState.fromJson(asJson(j['state']))),
      'command' => switch (RemoteCommand.fromJson(asJson(j['command']))) {
        final c? => RemoteCommandMsg(fromDevice: asString(j['from_device']), command: c),
        null => UnknownServerMsg(type, j),
      },
      'group' => GroupStateMsg(GroupState.fromJson(asJson(j['state']))),
      'group_scheduled' => GroupScheduledMsg(
        trackId: asInt(j['track_id']),
        positionMs: asInt(j['position_ms']),
        atServerMs: asInt(j['at_server_ms']),
      ),
      'group_reaction' => GroupReactionMsg(memberId: asString(j['member_id']), emoji: asString(j['emoji'])),
      'group_chat' => GroupChatLineMsg(
        memberId: asString(j['member_id']),
        name: asString(j['name']),
        text: asString(j['text']),
        at: asInt(j['at']),
      ),
      'group_ended' => GroupEndedMsg(asString(j['reason'])),
      'group_joined' => GroupJoinedMsg(asString(j['member_id'])),
      'group_vote' => GroupVoteMsg(action: asString(j['action']), votes: asInt(j['votes']), needed: asInt(j['needed'])),
      'group_recap' => GroupRecapMsg(GroupRecap.fromJson(asJson(j['recap']))),
      'error' => ServerErrorMsg(code: asString(j['code']), message: asString(j['message'])),
      'friend_update' => FriendUpdateMsg(
        event: asString(j['event']),
        userId: asInt(j['user_id']),
        username: asString(j['username']),
      ),
      _ => UnknownServerMsg(type, j),
    };
  }
}

class WelcomeMsg extends ServerMsg {
  const WelcomeMsg({required this.version, required this.deviceId, required this.serverTimeMs});
  final int version;
  final String deviceId;
  final int serverTimeMs;
}

/// Clock probe reply: [t0] echoed, [t1] = server time.
class TimeSyncReply extends ServerMsg {
  const TimeSyncReply({required this.t0, required this.t1});
  final int t0;
  final int t1;
}

class DevicesMsg extends ServerMsg {
  const DevicesMsg(this.devices);
  final List<DeviceInfo> devices;
}

class PlaybackMsg extends ServerMsg {
  const PlaybackMsg(this.state);
  final PlaybackState state;
}

class RemoteCommandMsg extends ServerMsg {
  const RemoteCommandMsg({required this.fromDevice, required this.command});
  final String fromDevice;
  final RemoteCommand command;
}

class GroupStateMsg extends ServerMsg {
  const GroupStateMsg(this.state);
  final GroupState state;
}

/// Start [trackId] at [positionMs] when the server clock reads [atServerMs].
class GroupScheduledMsg extends ServerMsg {
  const GroupScheduledMsg({required this.trackId, required this.positionMs, required this.atServerMs});
  final Id trackId;
  final int positionMs;
  final int atServerMs;
}

class GroupReactionMsg extends ServerMsg {
  const GroupReactionMsg({required this.memberId, required this.emoji});
  final String memberId;
  final String emoji;
}

class GroupChatLineMsg extends ServerMsg {
  const GroupChatLineMsg({required this.memberId, required this.name, required this.text, required this.at});
  final String memberId;
  final String name;
  final String text;
  final int at;
}

class GroupEndedMsg extends ServerMsg {
  const GroupEndedMsg(this.reason);
  final String reason;
}

/// This connection's own member id after joining.
class GroupJoinedMsg extends ServerMsg {
  const GroupJoinedMsg(this.memberId);
  final String memberId;
}

class GroupVoteMsg extends ServerMsg {
  const GroupVoteMsg({required this.action, required this.votes, required this.needed});
  final String action;
  final int votes;
  final int needed;
}

class GroupRecapMsg extends ServerMsg {
  const GroupRecapMsg(this.recap);
  final GroupRecap recap;
}

/// A refusal (`session_full`, `forbidden`, `rate_limited`, ...). [message] is user-facing.
class ServerErrorMsg extends ServerMsg {
  const ServerErrorMsg({required this.code, required this.message});
  final String code;
  final String message;
}

/// Friend requests or friendships changed: [event] is `request` ([username] asked to be
/// friends), `accepted` ([username] accepted) or `changed` (anything else; refresh the lists).
class FriendUpdateMsg extends ServerMsg {
  const FriendUpdateMsg({required this.event, required this.userId, required this.username});
  final String event;
  final Id userId;
  final String username;
}

class UnknownServerMsg extends ServerMsg {
  const UnknownServerMsg(this.type, this.json);
  final String type;
  final Json json;
}
