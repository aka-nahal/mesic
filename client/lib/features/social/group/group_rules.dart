// Group play rules mirrored from the server (crates/server/src/ws/group.rs, via the old
// client's app/src/lib/groupqueue.ts) so the UI only offers what the server will accept.
// The server still checks everything. Also: invite links and end-of-session texts.
import 'package:flutter/foundation.dart';

import '../../../core/models/models.dart';
import 'group_api.dart';

/// `added_by` of tracks the server queued itself when the queue ran dry.
const autoplayMemberId = 'autoplay';

/// Group sessions hold at most this many people unless the admin changed it.
const defaultMaxMembers = 5;

/// `GroupPermissions::preset` from crates/core.
GroupPermissions presetPermissions(PermissionPreset p) {
  final (skip, reorder, playPause, max, guests) = switch (p) {
    PermissionPreset.party => (GroupPermission.everyone, GroupPermission.everyone, GroupPermission.everyone, 0, true),
    PermissionPreset.democratic => (GroupPermission.vote, GroupPermission.vote, GroupPermission.vote, 10, false),
    PermissionPreset.hostControls => (
      GroupPermission.hostOnly,
      GroupPermission.hostOnly,
      GroupPermission.hostOnly,
      5,
      false,
    ),
  };
  return GroupPermissions(
    add: GroupPermission.everyone,
    skip: skip,
    reorder: reorder,
    playPause: playPause,
    maxQueuedPerMember: max,
    fairQueue: true,
    guestsCanControl: guests,
  );
}

bool samePermissions(GroupPermissions a, GroupPermissions b) =>
    a.add == b.add &&
    a.skip == b.skip &&
    a.reorder == b.reorder &&
    a.playPause == b.playPause &&
    a.maxQueuedPerMember == b.maxQueuedPerMember &&
    a.fairQueue == b.fairQueue &&
    a.guestsCanControl == b.guestsCanControl;

/// Which preset (if any) a permission set equals.
PermissionPreset? presetOf(GroupPermissions p) =>
    PermissionPreset.values.where((k) => samePermissions(presetPermissions(k), p)).firstOrNull;

extension GroupPermissionsCopy on GroupPermissions {
  GroupPermissions copyWith({
    GroupPermission? skip,
    GroupPermission? reorder,
    GroupPermission? playPause,
    int? maxQueuedPerMember,
    bool? fairQueue,
    bool? guestsCanControl,
  }) => GroupPermissions(
    add: add,
    skip: skip ?? this.skip,
    reorder: reorder ?? this.reorder,
    playPause: playPause ?? this.playPause,
    maxQueuedPerMember: maxQueuedPerMember ?? this.maxQueuedPerMember,
    fairQueue: fairQueue ?? this.fairQueue,
    guestsCanControl: guestsCanControl ?? this.guestsCanControl,
  );
}

/// What a member may do: directly, by vote, or not at all (null).
enum Allow { direct, vote }

/// Server `allow`: host always; guests only for [guestOk] actions unless guests_can_control.
Allow? allow(GroupMember? m, GroupPermission p, GroupPermissions perms, {bool guestOk = false}) {
  if (m == null) return null;
  if (m.isHost) return Allow.direct;
  if (m.isGuest && !guestOk && !perms.guestsCanControl) return null;
  return switch (p) {
    GroupPermission.hostOnly => null,
    GroupPermission.everyone => Allow.direct,
    GroupPermission.vote => Allow.vote,
  };
}

/// Votes needed for a majority (strictly more than half).
int votesNeeded(int members) => members ~/ 2 + 1;

/// Round-robin insert position for [adder]'s next track (port of the server's `fair_index`).
int fairIndex(List<GroupQueueItem> queue, String adder) {
  final round = queue.where((i) => i.addedBy == adder).length;
  final seen = <String, int>{};
  var pos = 0;
  for (final (idx, it) in queue.indexed) {
    final c = seen[it.addedBy] ?? 0;
    if (c <= round) pos = idx + 1;
    seen[it.addedBy] = c + 1;
  }
  return pos;
}

@immutable
class QueueRow {
  const QueueRow({
    required this.item,
    required this.round,
    required this.newRound,
    required this.mine,
    required this.autoplay,
    required this.remove,
    required this.move,
  });
  final GroupQueueItem item;

  /// 1 = the adder's first track in the queue, 2 = their second... (fair queue rounds).
  final int round;

  /// First row of a new round: the UI draws a divider.
  final bool newRound;
  final bool mine;
  final bool autoplay;
  final Allow? remove;
  final Allow? move;
}

/// The queue as shown: rounds per adder (fair queue) and what [me] may do with each row.
List<QueueRow> displayQueue(List<GroupQueueItem> queue, GroupMember? me, GroupPermissions perms) {
  final seen = <String, int>{};
  var lastRound = 1;
  return [
    for (final (i, item) in queue.indexed)
      () {
        final round = (seen[item.addedBy] ?? 0) + 1;
        seen[item.addedBy] = round;
        final newRound = perms.fairQueue && i > 0 && round > lastRound;
        if (round > lastRound) lastRound = round;
        final mine = me != null && item.addedBy == me.id;
        return QueueRow(
          item: item,
          round: round,
          newRound: newRound,
          mine: mine,
          autoplay: item.addedBy == autoplayMemberId,
          remove: mine ? Allow.direct : allow(me, perms.reorder, perms),
          move: allow(me, perms.reorder, perms),
        );
      }(),
  ];
}

/// How many tracks [me] still may queue (null = unlimited).
int? queueRoom(List<GroupQueueItem> queue, GroupMember? me, GroupPermissions perms) {
  if (me == null || me.isHost || perms.maxQueuedPerMember == 0) return null;
  final left = perms.maxQueuedPerMember - queue.where((i) => i.addedBy == me.id).length;
  return left < 0 ? 0 : left;
}

/// The skip button: a direct skip, a vote, or nothing.
Allow? skipMode(GroupMember? me, GroupPermissions perms) {
  if (me == null) return null;
  if (me.isHost) return Allow.direct;
  if (perms.skip == GroupPermission.hostOnly) return null;
  return allow(me, perms.skip, perms);
}

/// Play/pause: direct, by vote, or not at all.
Allow? playPauseMode(GroupMember? me, GroupPermissions perms) => allow(me, perms.playPause, perms);

const _ended = {
  'ended_by_you': 'You ended the session',
  'ended_by_host': 'The host ended the session',
  'ended_by_admin': 'An admin ended the session',
  'host_left': 'The host left',
  'empty': 'Everyone left',
  'max_length': 'The session reached its maximum length',
  'kicked': 'You were removed from the session',
  'left': 'You left the session',
  'timeout': 'You were disconnected for too long',
};

String endedText(String reason) => _ended[reason] ?? 'The session ended';

// ---------------------------------------------------------------------------------------------
// Sync status

/// Below this the stage says "In sync" (the drift loop keeps nudging down to its 40 ms deadband).
const inSyncMs = 80;

enum SyncPhase { reconnecting, syncing, inSync, catchingUp }

/// What the stage says about this device's playback while the group plays.
SyncPhase syncPhase({required bool online, required int? drift}) => switch (drift) {
  _ when !online => SyncPhase.reconnecting,
  null => SyncPhase.syncing,
  final d when d.abs() < inSyncMs => SyncPhase.inSync,
  _ => SyncPhase.catchingUp,
};

// ---------------------------------------------------------------------------------------------
// Invites

@immutable
class Invite {
  const Invite(this.code, [this.server]);
  final String code;

  /// The server the invite came from (links), null for a bare code.
  final String? server;

  @override
  bool operator ==(Object other) => other is Invite && other.code == code && other.server == server;
  @override
  int get hashCode => Object.hash(code, server);
  @override
  String toString() => 'Invite($code, $server)';
}

final _code = RegExp(r'^[A-Za-z0-9]{6}$');
final _deepLink = RegExp(r'^mesic://join/([A-Za-z0-9]{6})/?(?:\?(.*))?$', caseSensitive: false);
final _joinPath = RegExp(r'^(.*)/join/([A-Za-z0-9]{6})/?$');

/// A bare 6-character code, `mesic://join/<code>[?server=]` or `<server>/join/<code>`.
Invite? parseInvite(String input) {
  final s = input.trim();
  if (_code.hasMatch(s)) return Invite(s.toUpperCase());
  final m = _deepLink.firstMatch(s);
  if (m != null) {
    final q = m.group(2);
    final server = q == null ? null : Uri.splitQueryString(q)['server'];
    final ok = server != null && RegExp(r'^https?://').hasMatch(server);
    return Invite(m.group(1)!.toUpperCase(), ok ? server.replaceFirst(RegExp(r'/+$'), '') : null);
  }
  final u = Uri.tryParse(s);
  if (u == null || (u.scheme != 'http' && u.scheme != 'https') || u.host.isEmpty) return null;
  final j = _joinPath.firstMatch(u.path);
  if (j == null) return null;
  return Invite(j.group(2)!.toUpperCase(), '${u.origin}${j.group(1)}');
}

/// App link for QR codes and shares: opens Mesic directly and carries the server.
String appLink(String code, String shareUrl) {
  final server = parseInvite(shareUrl)?.server;
  return 'mesic://join/$code${server == null ? '' : '?server=${Uri.encodeComponent(server)}'}';
}

/// A stable hue for a person's avatar (pink-to-violet family, never green).
int avatarHue(String name) {
  var h = 0;
  for (final c in name.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return h;
}

/// Initials for an avatar ("Sam Lee" → "SL", "nahal" → "N", "Ana (guest)" → "A").
String initials(String name) {
  final clean = name.replaceAll(RegExp(r'\(guest\)'), '').trim();
  final parts = clean.split(RegExp(r'[\s._-]+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  String first(String p) => String.fromCharCode(p.runes.first);
  if (parts.length == 1) return first(parts.first).toUpperCase();
  return (first(parts[0]) + first(parts[1])).toUpperCase();
}
