import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/offline/offline_providers.dart';
import 'package:mesic/features/offline/offline_format.dart';

import '../../helpers.dart';

void main() {
  final t = track(1);
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000);
  int secs(DateTime t) => t.millisecondsSinceEpoch ~/ 1000;

  test('formatBytes', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(1023), '1023 B');
    expect(formatBytes(820 * 1024), '820 KB');
    expect(formatBytes(84 * 1024 * 1024), '84 MB');
    expect(formatBytes(1288490189), '1.2 GB');
    expect(formatBytes(2 * 1024 * 1024 * 1024), '2 GB');
  });

  test('download status lines', () {
    DownloadItem item(DownloadState s, {int bytes = 0, int? total, int? retryAt, String? error}) => DownloadItem(
      track: t,
      state: s,
      bytes: bytes,
      total: total,
      retryAt: retryAt,
      attempts: retryAt == null ? 0 : 1,
      error: error,
    );
    expect(downloadStatusLine(item(DownloadState.queued)), 'Queued');
    expect(downloadStatusLine(item(DownloadState.downloading)), 'Starting…');
    expect(
      downloadStatusLine(item(DownloadState.downloading, bytes: 512 * 1024, total: 2 * 1024 * 1024)),
      'Downloading 25% · 512 KB of 2 MB',
    );
    expect(
      downloadStatusLine(item(DownloadState.paused, bytes: 1024 * 1024, total: 4 * 1024 * 1024)),
      'Paused · 1 MB of 4 MB',
    );
    expect(downloadStatusLine(item(DownloadState.failed, error: 'Gone')), 'Failed: Gone');
    expect(
      downloadStatusLine(item(DownloadState.queued, retryAt: secs(now) + 300), now: now),
      'Waiting to retry in 5 min',
    );
    expect(downloadStatusLine(item(DownloadState.evicted)), 'Removed to save space');
  });

  test('licence lines', () {
    expect(checkedInLine(const Licence(hasKey: false)), 'Never checked in');
    final l = Licence(hasKey: true, lastOk: secs(now.subtract(const Duration(days: 2))), days: 30);
    expect(checkedInLine(l, now: now), contains('2 days ago'));
    expect(renewLine(l, now: now), 'Plays offline for 28 more days');
    expect(renewLine(l, now: now.add(const Duration(days: 40))), 'Check-in overdue');
  });
}
