// Licence lock rules, eviction order and backoff (pure functions).
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/offline/licence.dart';

const day = 86400;

Licence lic(
  int? lastOk, {
  int days = 30,
  int? highWater,
  bool hasKey = true,
  bool allowed = true,
  bool revoked = false,
}) => Licence(
  hasKey: hasKey,
  lastOk: lastOk,
  days: days,
  highWater: highWater ?? lastOk,
  allowed: allowed,
  revoked: revoked,
);

void main() {
  const now = 1000 * day;

  test('expiry after the server interval', () {
    expect(lockReason(lic(now - day), now), isNull);
    expect(lockReason(lic(now - 30 * day), now), isNull);
    expect(lockReason(lic(now - 30 * day - 1), now), LockReason.checkin);
    expect(lockReason(lic(now - 8 * day, days: 7), now), LockReason.checkin);
    expect(lockReason(lic(now - 6 * day, days: 7), now), isNull);
    // A zero interval from the server still allows a day.
    expect(lockReason(lic(now - 3600, days: 0), now), isNull);
  });

  test('no key or never checked in is locked', () {
    expect(lockReason(lic(null), now), LockReason.checkin);
    expect(lockReason(lic(now, hasKey: false), now), LockReason.checkin);
  });

  test('revoked and disabled', () {
    expect(lockReason(lic(now, allowed: false), now), LockReason.disabled);
    expect(lockReason(lic(now, revoked: true), now), LockReason.revoked);
    expect(lockReason(lic(null, revoked: true), now), LockReason.revoked, reason: 'revoked wins');
  });

  test('a clock set back locks, saying so', () {
    // Clock moved to before the last check-in.
    expect(lockReason(lic(now + 2 * day), now), LockReason.clock);
    // Checked in at `now`, used until now + 31 days (high-water mark), clock set back to `now`.
    expect(lockReason(lic(now, highWater: now + 31 * day), now), LockReason.clock);
    // ...or set back to inside the window: still locked.
    expect(lockReason(lic(now, highWater: now + 31 * day), now + 10 * day), LockReason.clock);
    expect(LockReason.clock.message, contains('date'));
    // A day of slack for time zone / NTP corrections.
    expect(lockReason(lic(now, highWater: now + day), now), isNull);
    expect(lockReason(lic(now + day - 1), now), isNull);
  });

  test('seconds until check-in', () {
    expect(secondsUntilCheckin(lic(now - day), now), 29 * day);
    expect(secondsUntilCheckin(lic(now - 31 * day), now), -day);
    expect(secondsUntilCheckin(lic(null), now), -1);
  });

  test('licence state survives encode/decode and rejects junk', () {
    const s = LicenceState(lastOk: 5, allowed: true, days: 30, highWater: 9);
    final d = LicenceState.decode(s.encode())!;
    expect((d.lastOk, d.allowed, d.days, d.highWater), (5, true, 30, 9));
    expect(LicenceState.decode('{"last_ok":"5"}'), isNull);
    expect(LicenceState.decode('nope'), isNull);
  });

  test('evicts oldest first until under the limit, never the kept one', () {
    const done = [(1, 300, 40), (2, 100, 40), (3, 200, 40), (4, 400, 40)];
    expect(pickEvictions(done, 160), isEmpty);
    expect(pickEvictions(done, 100), [2, 3]);
    expect(pickEvictions(done, 50, keep: 2), [3, 1, 4]);
    expect(pickEvictions(const [], 0), isEmpty);
  });

  test('backoff doubles from 30 s and caps at an hour', () {
    expect(retryDelay(0), const Duration(seconds: 30));
    expect(retryDelay(1), const Duration(seconds: 60));
    expect(retryDelay(3), const Duration(seconds: 240));
    expect(retryDelay(7), const Duration(hours: 1));
    expect(retryDelay(20), const Duration(hours: 1));
  });
}
