// WebSocket message shapes: must match crates/core (serde `tag = "type"`, snake_case).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/realtime/protocol.dart';
import 'package:mesic/features/social/group/group_api.dart';
import 'package:mesic/features/social/group/group_rules.dart';

Json _wire(ClientMsg m) => jsonDecode(jsonEncode(m.toJson())) as Json;

void main() {
  group('client messages encode like crates/core ClientMsg', () {
    test('hello, time sync, transfer', () {
      expect(_wire(const HelloMsg(deviceName: 'Mesic on Linux', platform: 'linux')), {
        'type': 'hello',
        'version': 1,
        'device_name': 'Mesic on Linux',
        'platform': 'linux',
      });
      expect(_wire(const TimeSyncMsg(1234)), {'type': 'time_sync', 't0': 1234});
      expect(_wire(const TransferMsg('d2')), {'type': 'transfer', 'target_device': 'd2'});
    });

    test('update playback carries the full state', () {
      const st = PlaybackState(
        trackId: 5,
        state: PlayState.playing,
        positionMs: 1000,
        serverTimeMs: 99,
        queue: [5, 6],
        deviceId: 'd1',
        volume: 0.5,
      );
      expect(_wire(const UpdatePlaybackMsg(st)), {
        'type': 'update_playback',
        'state': {
          'track_id': 5,
          'state': 'playing',
          'position_ms': 1000,
          'server_time_ms': 99,
          'queue': [5, 6],
          'device_id': 'd1',
          'volume': 0.5,
        },
      });
    });

    test('remote commands', () {
      expect(_wire(const CommandMsg(targetDevice: 'd2', command: RemotePlay(trackId: 3, positionMs: 10))), {
        'type': 'command',
        'target_device': 'd2',
        'command': {'type': 'play', 'track_id': 3, 'position_ms': 10},
      });
      expect(const RemotePlay().toJson(), {'type': 'play', 'track_id': null, 'position_ms': null});
      expect(const RemotePause().toJson(), {'type': 'pause'});
      expect(const RemoteNext().toJson(), {'type': 'next'});
      expect(const RemotePrevious().toJson(), {'type': 'previous'});
      expect(const RemoteSeek(42).toJson(), {'type': 'seek', 'position_ms': 42});
      expect(const RemoteVolume(0.25).toJson(), {'type': 'volume', 'volume': 0.25});
    });

    test('group play', () {
      expect(_wire(const GroupJoinMsg('K7M2PQ')), {'type': 'group_join', 'code': 'K7M2PQ'});
      expect(_wire(const GroupLeaveMsg()), {'type': 'group_leave'});
      expect(_wire(const GroupAddMsg(7)), {'type': 'group_add', 'track_id': 7});
      expect(_wire(const GroupRemoveMsg('i1')), {'type': 'group_remove', 'item_id': 'i1'});
      expect(_wire(const GroupMoveMsg('i1', 2)), {'type': 'group_move', 'item_id': 'i1', 'to_index': 2});
      expect(_wire(const GroupUpvoteMsg('i1')), {'type': 'group_upvote', 'item_id': 'i1'});
      expect(_wire(const GroupVoteSkipMsg()), {'type': 'group_vote_skip'});
      expect(_wire(const GroupPlayMsg()), {'type': 'group_play'});
      expect(_wire(const GroupPauseMsg()), {'type': 'group_pause'});
      expect(_wire(const GroupSeekMsg(500)), {'type': 'group_seek', 'position_ms': 500});
      expect(_wire(const GroupNextMsg()), {'type': 'group_next'});
      expect(_wire(const GroupReactMsg('🔥')), {'type': 'group_react', 'emoji': '🔥'});
      expect(_wire(const GroupChatMsg('hi')), {'type': 'group_chat', 'text': 'hi'});
      expect(_wire(const GroupKickMsg('m2')), {'type': 'group_kick', 'member_id': 'm2'});
      expect(_wire(const GroupLockMsg(true)), {'type': 'group_lock', 'locked': true});
      expect(_wire(const GroupPassHostMsg('m2')), {'type': 'group_pass_host', 'member_id': 'm2'});
      expect(_wire(const GroupEndMsg()), {'type': 'group_end'});
      expect(_wire(const GroupTrackEndedMsg('i9')), {'type': 'group_track_ended', 'item_id': 'i9'});
      expect(_wire(GroupSetPermissionsMsg(presetPermissions(PermissionPreset.hostControls))), {
        'type': 'group_set_permissions',
        'permissions': {
          'add': 'everyone',
          'skip': 'host_only',
          'reorder': 'host_only',
          'play_pause': 'host_only',
          'max_queued_per_member': 5,
          'fair_queue': true,
          'guests_can_control': false,
        },
      });
    });
  });

  group('server messages decode', () {
    ServerMsg decode(String s) => ServerMsg.fromJson(jsonDecode(s) as Json);

    test('welcome, time sync, devices, playback', () {
      final w = decode('{"type":"welcome","version":1,"device_id":"abc","server_time_ms":1700000000000}');
      expect(w, isA<WelcomeMsg>().having((m) => m.deviceId, 'deviceId', 'abc'));
      expect((w as WelcomeMsg).serverTimeMs, 1700000000000);

      final ts = decode('{"type":"time_sync","t0":1,"t1":2}');
      expect(ts, isA<TimeSyncReply>().having((m) => m.t0, 't0', 1).having((m) => m.t1, 't1', 2));

      final d = decode(
        '{"type":"devices","devices":[{"id":"a","name":"Laptop","platform":"linux","active":true},'
        '{"id":"b","name":"Phone","platform":"android","active":false}]}',
      );
      expect((d as DevicesMsg).devices.map((x) => x.name), ['Laptop', 'Phone']);
      expect(d.devices.first.active, isTrue);

      final p = decode(
        '{"type":"playback","state":{"track_id":null,"state":"paused","position_ms":5,'
        '"server_time_ms":6,"queue":[],"device_id":null,"volume":1.0}}',
      );
      final st = (p as PlaybackMsg).state;
      expect(st.trackId, isNull);
      expect(st.state, PlayState.paused);
      expect(st.volume, 1.0);
      expect(st.toJson()['state'], 'paused');
    });

    test('remote command round trip', () {
      for (final c in const <RemoteCommand>[
        RemotePlay(trackId: 1, positionMs: 2),
        RemotePause(),
        RemoteNext(),
        RemotePrevious(),
        RemoteSeek(9),
        RemoteVolume(0.5),
      ]) {
        final m = decode(jsonEncode({'type': 'command', 'from_device': 'x', 'command': c.toJson()}));
        expect(m, isA<RemoteCommandMsg>());
        expect((m as RemoteCommandMsg).command.toJson(), c.toJson());
        expect(m.fromDevice, 'x');
      }
      // An unknown command is kept as an unknown message rather than throwing.
      expect(decode('{"type":"command","from_device":"x","command":{"type":"warp"}}'), isA<UnknownServerMsg>());
    });

    test('group messages', () {
      final g = decode(
        jsonEncode({
          'type': 'group',
          'state': {
            'code': 'K7M2PQ',
            'mode': 'jam',
            'locked': false,
            'members': [
              {
                'id': 'm1',
                'name': 'admin',
                'user_id': 1,
                'is_host': true,
                'is_guest': false,
                'joined_at': 1,
                'connected': true,
              },
            ],
            // Older servers omit guests_can_control.
            'permissions': {
              'add': 'everyone',
              'skip': 'vote',
              'reorder': 'vote',
              'play_pause': 'vote',
              'max_queued_per_member': 10,
              'fair_queue': true,
            },
            'now_playing': null,
            'state': 'stopped',
            'position_ms': 0,
            'server_time_ms': 0,
            'queue': [],
          },
        }),
      );
      final st = (g as GroupStateMsg).state;
      expect(st.code, 'K7M2PQ');
      expect(st.members.single.isHost, isTrue);
      expect(st.permissions.guestsCanControl, isFalse);
      expect(presetOf(st.permissions), PermissionPreset.democratic);

      expect(
        decode('{"type":"group_scheduled","track_id":4,"position_ms":0,"at_server_ms":77}'),
        isA<GroupScheduledMsg>().having((m) => m.atServerMs, 'at', 77).having((m) => m.trackId, 'track', 4),
      );
      expect(
        decode('{"type":"group_reaction","member_id":"m1","emoji":"🎉"}'),
        isA<GroupReactionMsg>().having((m) => m.emoji, 'emoji', '🎉'),
      );
      expect(
        decode('{"type":"group_chat","member_id":"m1","name":"admin","text":"yo","at":5}'),
        isA<GroupChatLineMsg>().having((m) => m.text, 'text', 'yo'),
      );
      expect(decode('{"type":"group_ended","reason":"host_left"}'), isA<GroupEndedMsg>());
      expect(decode('{"type":"group_joined","member_id":"m2"}'), isA<GroupJoinedMsg>());
      expect(
        decode('{"type":"group_vote","action":"skip","votes":1,"needed":2}'),
        isA<GroupVoteMsg>().having((m) => m.needed, 'needed', 2),
      );
      expect(
        decode('{"type":"error","code":"forbidden","message":"Only the host can do that"}'),
        isA<ServerErrorMsg>().having((m) => m.message, 'message', 'Only the host can do that'),
      );
      expect(decode('{"type":"something_new","x":1}'), isA<UnknownServerMsg>());
    });
  });
}
