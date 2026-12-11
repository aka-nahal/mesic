// Download licence rules (port of the old client's downloads.rs). Pure functions, no I/O.
//
// Downloads (playback and new downloads) lock when:
//  * there is no download key yet, or the last successful check-in is older than the server's
//    `download_checkin_days` -> [LockReason.checkin];
//  * the clock went back more than a day (before the last check-in or before the latest time
//    this device has seen) -> [LockReason.clock];
//  * the server refused the check-in (device revoked / user removed) -> [LockReason.revoked];
//  * the session ended without signing out (expired) -> [LockReason.signedOut] (the engine
//    decides that one; files stay for the same account);
//  * the server turned downloads off for the account -> [LockReason.disabled].
// The check-in state is stored signed with the download key; edited, it counts as missing.
// Honest limit: this stops casual copying of files, not someone with root on the device.
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

const int _day = 86400;

enum LockReason {
  checkin,
  clock,
  revoked,
  signedOut,
  disabled;

  String get title => switch (this) {
    LockReason.checkin => 'Check-in needed',
    LockReason.clock => "This device's clock went back",
    LockReason.revoked => 'This device was signed out on the server',
    LockReason.signedOut => 'Your session ended',
    LockReason.disabled => 'Downloads are turned off',
  };

  String get message => switch (this) {
    LockReason.checkin => 'Connect to your server so Mesic can renew this device. Your downloads unlock right away.',
    LockReason.clock =>
      "The date on this device is earlier than when downloads were last checked. Fix the device's date and "
          'time, or connect to your server to check in again.',
    LockReason.revoked =>
      'The server ended this device\'s session or removed it. Your downloads are kept but locked: sign in '
          'again to unlock them (if the device was removed they download again).',
    LockReason.signedOut => 'Sign in again to unlock your downloads. They are still on this device.',
    LockReason.disabled => 'Your server admin turned off downloads for this account.',
  };
}

/// What the lock rules look at.
@immutable
class Licence {
  const Licence({
    required this.hasKey,
    this.revoked = false,
    this.allowed = true,
    this.lastOk,
    this.days = 30,
    this.highWater,
  });

  final bool hasKey;
  final bool revoked;
  final bool allowed;

  /// Unix seconds of the last successful check-in.
  final int? lastOk;

  /// The server's check-in interval.
  final int days;

  /// Latest clock value seen since the last check-in (only moves forward).
  final int? highWater;

  Licence copyWith({bool? hasKey, bool? revoked, bool? allowed, int? lastOk, int? days, int? highWater}) => Licence(
    hasKey: hasKey ?? this.hasKey,
    revoked: revoked ?? this.revoked,
    allowed: allowed ?? this.allowed,
    lastOk: lastOk ?? this.lastOk,
    days: days ?? this.days,
    highWater: highWater ?? this.highWater,
  );
}

/// Why downloads are locked at clock value [now] (unix seconds); null = unlocked.
LockReason? lockReason(Licence l, int now) {
  if (l.revoked) return LockReason.revoked;
  final last = l.hasKey ? l.lastOk : null;
  if (last == null) return LockReason.checkin;
  if (!l.allowed) return LockReason.disabled;
  final hw = l.highWater;
  final rolledBack = now < last - _day || (hw != null && now < hw - _day);
  if (rolledBack) return LockReason.clock;
  if (now - last > max(1, l.days) * _day) return LockReason.checkin;
  return null;
}

/// Seconds until the licence needs a check-in (negative when overdue).
int secondsUntilCheckin(Licence l, int now) => l.lastOk == null ? -1 : l.lastOk! + max(1, l.days) * _day - now;

/// The check-in state kept in the local database as signed JSON.
@immutable
class LicenceState {
  const LicenceState({required this.lastOk, required this.allowed, required this.days, required this.highWater});

  final int lastOk;
  final bool allowed;
  final int days;
  final int highWater;

  LicenceState withHighWater(int t) => LicenceState(lastOk: lastOk, allowed: allowed, days: days, highWater: t);

  String encode() => jsonEncode({'last_ok': lastOk, 'allowed': allowed, 'days': days, 'high_water': highWater});

  static LicenceState? decode(String s) {
    try {
      final j = jsonDecode(s);
      if (j is! Map) return null;
      final lastOk = j['last_ok'], allowed = j['allowed'], days = j['days'], hw = j['high_water'];
      if (lastOk is! int || allowed is! bool || days is! int || hw is! int) return null;
      return LicenceState(lastOk: lastOk, allowed: allowed, days: days, highWater: hw);
    } catch (_) {
      return null;
    }
  }
}

/// Oldest-first ids to remove so finished downloads fit in [limit] bytes. [keep] is never
/// picked. Entries are (trackId, doneAt, size).
List<int> pickEvictions(List<(int, int, int)> done, int limit, {int? keep}) {
  var total = done.fold<int>(0, (s, d) => s + d.$3);
  final byAge = done.where((d) => d.$1 != keep).toList()
    ..sort((a, b) => a.$2 != b.$2 ? a.$2.compareTo(b.$2) : a.$1.compareTo(b.$1));
  final out = <int>[];
  for (final d in byAge) {
    if (total <= limit) break;
    total -= d.$3;
    out.add(d.$1);
  }
  return out;
}

/// Songs kept for being played lately to remove so they fit in [budget] bytes: the least
/// recently played first (lowest seq). [keep] is never picked. Entries are (trackId, seq, size).
List<int> pickRecentEvictions(List<(int, int, int)> recent, int budget, {int? keep}) {
  var total = recent.fold<int>(0, (s, d) => s + d.$3);
  final byAge = recent.where((d) => d.$1 != keep).toList()..sort((a, b) => a.$2.compareTo(b.$2));
  final out = <int>[];
  for (final d in byAge) {
    if (total <= budget) break;
    total -= d.$3;
    out.add(d.$1);
  }
  return out;
}

/// Exponential backoff for failed downloads: 30 s, 1 min, 2 min ... capped at an hour.
Duration retryDelay(int attempts) => Duration(seconds: min(30 << min(attempts, 7), 3600));

/// After this many failed attempts a download is marked failed (the user can retry).
const int maxDownloadAttempts = 8;
