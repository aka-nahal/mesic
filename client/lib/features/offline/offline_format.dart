// Text helpers for the offline screens. Pure functions (unit-tested).
import '../../core/offline/offline_providers.dart';
import '../../core/util/format.dart';

/// "0 B", "820 KB", "84 MB", "1.2 GB".
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = bytes / 1024;
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  final s = v >= 100 || i < 2 ? v.round().toString() : v.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
  return '$s ${units[i]}';
}

/// One line for a download row: "Downloading 42% · 3.1 of 7.4 MB", "Waiting to retry", ...
String downloadStatusLine(DownloadItem i, {DownloadBlock block = DownloadBlock.none, DateTime? now}) {
  switch (i.state) {
    case DownloadState.done:
      return dotJoin([formatBytes(i.bytes), i.tier?.label]);
    case DownloadState.failed:
      return 'Failed${i.error == null ? '' : ': ${i.error}'}';
    case DownloadState.paused:
      return i.bytes > 0 && i.total != null ? 'Paused · ${formatBytes(i.bytes)} of ${formatBytes(i.total!)}' : 'Paused';
    case DownloadState.downloading:
      final p = i.progress;
      if (p == null) return i.bytes > 0 ? 'Downloading · ${formatBytes(i.bytes)}' : 'Starting…';
      return 'Downloading ${(p * 100).floor()}% · ${formatBytes(i.bytes)} of ${formatBytes(i.total!)}';
    case DownloadState.queued:
      if (i.waitingToRetry) {
        final at = DateTime.fromMillisecondsSinceEpoch(i.retryAt! * 1000);
        final secs = at.difference(now ?? DateTime.now()).inSeconds;
        final when = secs <= 60 ? 'in a moment' : 'in ${(secs / 60).ceil()} min';
        return 'Waiting to retry $when';
      }
      if (block != DownloadBlock.none) return block.label;
      return 'Queued';
    case DownloadState.evicted:
      return 'Removed to save space';
  }
}

/// "Checked in 2 days ago" / "Never checked in".
String checkedInLine(Licence l, {DateTime? now}) {
  final last = l.lastOk;
  if (last == null) return 'Never checked in';
  return 'Checked in ${timeAgo(DateTime.fromMillisecondsSinceEpoch(last * 1000), now)}';
}

/// "Renews automatically · next check-in due in 28 days" / "Check-in overdue".
String renewLine(Licence l, {DateTime? now}) {
  final last = l.lastOk;
  if (last == null) return 'Connect to your server to unlock downloads';
  final due = DateTime.fromMillisecondsSinceEpoch((last + l.days * 86400) * 1000);
  final left = due.difference(now ?? DateTime.now());
  if (left.isNegative) return 'Check-in overdue';
  if (left.inDays >= 1) return 'Plays offline for ${plural(left.inDays, 'more day')}';
  return 'Plays offline for ${plural(left.inHours.clamp(1, 24), 'more hour')}';
}
