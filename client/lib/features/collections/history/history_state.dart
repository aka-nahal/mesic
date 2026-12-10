// Listening history: pages of 50 plays (newest first) and grouping by day.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';

const historyPageSize = 50;

@immutable
class HistoryState {
  const HistoryState({this.entries = const [], this.loading = false, this.done = false, this.error});
  final List<HistoryEntry> entries;
  final bool loading;

  /// The last page came back short: nothing older.
  final bool done;
  final Object? error;

  bool get initialLoading => loading && entries.isEmpty;

  HistoryState copyWith({List<HistoryEntry>? entries, bool? loading, bool? done, Object? error, bool clearError = false}) =>
      HistoryState(
        entries: entries ?? this.entries,
        loading: loading ?? this.loading,
        done: done ?? this.done,
        error: clearError ? null : (error ?? this.error),
      );
}

final historyProvider = NotifierProvider.autoDispose<HistoryPager, HistoryState>(HistoryPager.new);

class HistoryPager extends Notifier<HistoryState> {
  @override
  HistoryState build() {
    ref.watch(apiProvider);
    Future.microtask(more);
    return const HistoryState(loading: true);
  }

  bool _busy = false;

  /// Loads the next (older) page.
  Future<void> more() async {
    if (_busy || state.done) return;
    _busy = true;
    state = state.copyWith(loading: true, clearError: true);
    try {
      final before = state.entries.lastOrNull?.playedAt;
      final page = await ref.read(apiProvider).history(before: before, limit: historyPageSize);
      if (!ref.mounted) return;
      state = state.copyWith(
        entries: mergePages(state.entries, page),
        loading: false,
        done: page.length < historyPageSize,
      );
    } catch (e) {
      if (ref.mounted) state = state.copyWith(loading: false, error: e);
    } finally {
      _busy = false;
    }
  }

  /// Starts over from the newest play.
  Future<void> refresh() async {
    state = const HistoryState(loading: true);
    _busy = false;
    await more();
  }
}

/// [older] appended to [current], skipping entries already present.
List<HistoryEntry> mergePages(List<HistoryEntry> current, List<HistoryEntry> older) {
  final seen = {for (final e in current) e.id};
  return [
    ...current,
    for (final e in older)
      if (seen.add(e.id)) e,
  ];
}

@immutable
class HistoryDay {
  const HistoryDay({required this.day, required this.label, required this.entries, required this.start});

  /// Local midnight of the day.
  final DateTime day;
  final String label;
  final List<HistoryEntry> entries;

  /// Index of the first entry in the flat list.
  final int start;

  int get listenedMs => entries.fold(0, (a, e) => a + e.listenedMs);
  int get plays => entries.where((e) => !e.skipped).length;
}

const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

DateTime localTime(int unixSeconds) => DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000);

/// "Today", "Yesterday", "Monday" (this week), "Sunday, Nov 30", "Mon, Dec 9, 2024" (other years).
String dayLabel(DateTime day, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final d = DateTime(day.year, day.month, day.day);
  final diff = (today.difference(d).inHours / 24).round();
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  final wd = _weekdays[d.weekday - 1];
  if (diff > 1 && diff < 7) return wd;
  final md = '${_months[d.month - 1]} ${d.day}';
  return d.year == now.year ? '$wd, $md' : '${wd.substring(0, 3)}, $md, ${d.year}';
}

/// "14:05".
String clockTime(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Groups newest-first [entries] by local day.
List<HistoryDay> groupByDay(List<HistoryEntry> entries, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final out = <HistoryDay>[];
  var bucket = <HistoryEntry>[];
  DateTime? current;
  var start = 0;
  for (var i = 0; i < entries.length; i++) {
    final t = localTime(entries[i].playedAt);
    final d = DateTime(t.year, t.month, t.day);
    if (current != null && d != current) {
      out.add(HistoryDay(day: current, label: dayLabel(current, n), entries: bucket, start: start));
      bucket = [];
      start = i;
    }
    current = d;
    bucket.add(entries[i]);
  }
  if (current != null) out.add(HistoryDay(day: current, label: dayLabel(current, n), entries: bucket, start: start));
  return out;
}
