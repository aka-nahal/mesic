/// "3:07", "1:02:45"; "–:––" for unknown.
String formatDuration(Duration? d) {
  if (d == null || d.isNegative) return '–:––';
  final s = d.inSeconds;
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  final ss = sec.toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$ss' : '$m:$ss';
}

String formatMs(int ms) => formatDuration(Duration(milliseconds: ms));

/// "52 min", "1 hr 12 min" (album/playlist totals).
String formatLongDuration(Duration d) {
  final m = (d.inSeconds / 60).round();
  if (m < 60) return '$m min';
  final h = m ~/ 60, rest = m % 60;
  return rest == 0 ? '$h hr' : '$h hr $rest min';
}

/// "1 song", "12 songs".
String plural(int n, String one, [String? many]) => '$n ${n == 1 ? one : (many ?? '${one}s')}';

/// Joins non-empty parts with a middle dot: "Album · 2021 · 12 songs".
String dotJoin(Iterable<String?> parts) => parts.where((p) => p != null && p.isNotEmpty).join(' · ');

/// "Good morning" / "Good afternoon" / "Good evening".
String greeting([DateTime? now]) {
  final h = (now ?? DateTime.now()).hour;
  if (h < 5) return 'Good night';
  if (h < 12) return 'Good morning';
  if (h < 18) return 'Good afternoon';
  return 'Good evening';
}

/// "just now", "5 min ago", "3 h ago", "2 days ago", then a date.
String timeAgo(DateTime t, [DateTime? now]) {
  final d = (now ?? DateTime.now()).difference(t);
  if (d.inSeconds < 60) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  if (d.inDays < 7) return '${plural(d.inDays, 'day')} ago';
  return '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
}
