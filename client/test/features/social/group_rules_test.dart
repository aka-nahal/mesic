// Group play rules (mirrors of the server) and invite parsing; cases from the old client's
// sync.test.ts and invite.test.ts.
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/realtime/protocol.dart';
import 'package:mesic/features/social/group/group_api.dart';
import 'package:mesic/features/social/group/group_rules.dart';
import 'package:mesic/features/social/social_host.dart';

GroupMember m(String id, {bool host = false, bool guest = false}) =>
    GroupMember(id: id, name: id.toUpperCase(), userId: guest ? null : 1, isHost: host, isGuest: guest, joinedAt: 0);

GroupQueueItem item(String by, int n) =>
    GroupQueueItem(itemId: '$by$n', trackId: n, addedBy: by, addedByName: by.toUpperCase(), durationMs: 1000);

void main() {
  group('group queue', () {
    test('fair index matches the server round robin', () {
      final q = <GroupQueueItem>[];
      for (final (by, n) in [('a', 0), ('a', 1), ('a', 2), ('b', 0), ('c', 0), ('b', 1)]) {
        q.insert(fairIndex(q, by), item(by, n));
      }
      expect(q.map((i) => i.itemId), ['a0', 'b0', 'c0', 'a1', 'b1', 'a2']);
    });

    test('fair display: rounds, dividers, ownership and rights', () {
      final q = [
        for (final id in ['a0', 'b0', 'c0', 'a1', 'b1', 'a2']) item(id[0], int.parse(id[1])),
      ];
      final perms = presetPermissions(PermissionPreset.democratic);
      final rows = displayQueue(q, m('b'), perms);
      expect(rows.map((r) => r.round), [1, 1, 1, 2, 2, 3]);
      expect(rows.map((r) => r.newRound), [false, false, false, true, false, true]);
      expect(rows.map((r) => r.mine), [false, true, false, false, true, false]);
      expect(rows.map((r) => r.remove), [Allow.vote, Allow.direct, Allow.vote, Allow.vote, Allow.direct, Allow.vote]);
      final host = displayQueue(q, m('a', host: true), presetPermissions(PermissionPreset.hostControls));
      expect(host.every((r) => r.move == Allow.direct), isTrue);
      final guest = displayQueue(q, m('g', guest: true), presetPermissions(PermissionPreset.democratic));
      expect(guest.every((r) => r.move == null && r.remove == null), isTrue);
      final party = displayQueue(q, m('g', guest: true), presetPermissions(PermissionPreset.party));
      expect(party.every((r) => r.move == Allow.direct), isTrue);
      expect(displayQueue(q, m('b'), perms.copyWith(fairQueue: false)).any((r) => r.newRound), isFalse);
      expect(displayQueue([item(autoplayMemberId, 1)], m('b'), perms).single.autoplay, isTrue);
    });

    test('permission helpers', () {
      final p = presetPermissions(PermissionPreset.hostControls);
      expect(presetOf(p), PermissionPreset.hostControls);
      expect(presetOf(p.copyWith(maxQueuedPerMember: 7)), isNull);
      for (final preset in PermissionPreset.values) {
        expect(presetOf(presetPermissions(preset)), preset);
      }
      expect(skipMode(m('x'), p), isNull);
      expect(skipMode(m('x'), presetPermissions(PermissionPreset.democratic)), Allow.vote);
      expect(skipMode(m('x', host: true), p), Allow.direct);
      expect(allow(m('g', guest: true), GroupPermission.everyone, p, guestOk: true), Allow.direct);
      expect(allow(m('g', guest: true), GroupPermission.everyone, p), isNull);
      expect(playPauseMode(m('x'), presetPermissions(PermissionPreset.party)), Allow.direct);
      expect(votesNeeded(1), 1);
      expect(votesNeeded(4), 3);
      expect(votesNeeded(5), 3);
      final q = [item('x', 1), item('x', 2)];
      expect(queueRoom(q, m('x'), p), 3);
      expect(queueRoom(q, m('x', host: true), p), isNull);
      expect(queueRoom(q, m('x'), presetPermissions(PermissionPreset.party)), isNull);
    });

    test('end reasons read naturally', () {
      expect(endedText('ended_by_host'), 'The host ended the session');
      expect(endedText('kicked'), 'You were removed from the session');
      expect(endedText('whatever'), 'The session ended');
    });
  });

  group('invites', () {
    test('parses codes, deep links and share links', () {
      expect(parseInvite(' abc123 '), const Invite('ABC123'));
      expect(parseInvite('mesic://join/k7m2pq'), const Invite('K7M2PQ'));
      expect(parseInvite('https://music.example.com/join/K7M2PQ'), const Invite('K7M2PQ', 'https://music.example.com'));
      expect(
        parseInvite('http://10.0.0.2:8080/mesic/join/K7M2PQ/'),
        const Invite('K7M2PQ', 'http://10.0.0.2:8080/mesic'),
      );
      expect(parseInvite('https://x/join/TOOLONG1'), isNull);
      expect(parseInvite('ftp://x/join/K7M2PQ'), isNull);
      expect(parseInvite('hello'), isNull);
      expect(parseInvite('mesic://join/K7M2PQ?server=https%3A%2F%2Fh%2Fm%2F'), const Invite('K7M2PQ', 'https://h/m'));
      expect(parseInvite('mesic://join/K7M2PQ?server=javascript%3Ax'), const Invite('K7M2PQ'));
      expect(appLink('K7M2PQ', 'https://h/m/join/K7M2PQ'), 'mesic://join/K7M2PQ?server=https%3A%2F%2Fh%2Fm');
    });

    test('avatar initials', () {
      expect(initials('Sam Lee'), 'SL');
      expect(initials('nahal'), 'N');
      expect(initials('Ana (guest)'), 'A');
      expect(initials('  '), '?');
      expect(avatarHue('admin'), avatarHue('admin'));
    });
  });

  test('sync status: real states, not "In sync" whatever the drift', () {
    expect(syncPhase(online: true, drift: null), SyncPhase.syncing);
    expect(syncPhase(online: true, drift: 12), SyncPhase.inSync);
    expect(syncPhase(online: true, drift: -79), SyncPhase.inSync);
    expect(syncPhase(online: true, drift: 150), SyncPhase.catchingUp);
    expect(syncPhase(online: true, drift: -7000), SyncPhase.catchingUp);
    expect(syncPhase(online: false, drift: 5), SyncPhase.reconnecting);
  });

  test('end texts: the host who ended it reads "You ended…"', () {
    expect(endedText('ended_by_you'), 'You ended the session');
    expect(endedText('ended_by_host'), 'The host ended the session');
  });

  test('an unauthorized socket error is not toasted (the socket recovers by itself)', () {
    expect(showsServerError(const ServerErrorMsg(code: 'unauthorized', message: 'Unauthorized')), isFalse);
    expect(showsServerError(const ServerErrorMsg(code: 'forbidden', message: 'Not allowed')), isTrue);
    expect(showsServerError(const ServerErrorMsg(code: 'x', message: '')), isFalse);
  });
}
