// Wrapped data (GET me/wrapped?year&month) and the period picker state.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';

@immutable
class WrappedPeriod {
  const WrappedPeriod(this.year, [this.month]);
  final int year;

  /// 1-12, or null for the whole year.
  final int? month;

  @override
  bool operator ==(Object other) => other is WrappedPeriod && other.year == year && other.month == month;
  @override
  int get hashCode => Object.hash(year, month);

  String get label => month == null ? '$year' : '${monthNames[month! - 1]} $year';
}

const monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

final wrappedPeriodProvider = NotifierProvider<WrappedPeriodNotifier, WrappedPeriod>(WrappedPeriodNotifier.new);

class WrappedPeriodNotifier extends Notifier<WrappedPeriod> {
  @override
  WrappedPeriod build() => WrappedPeriod(DateTime.now().toUtc().year);

  void set(WrappedPeriod p) => state = p;
}

final wrappedProvider = FutureProvider.autoDispose.family<Wrapped, WrappedPeriod>(
  (ref, p) => ref.watch(apiProvider).wrapped(year: p.year, month: p.month, limit: 10),
);

/// "14 minutes", "3 hours", "52 hours" (whole hours from 2 h up).
({String value, String unit}) listeningTime(int minutes) {
  if (minutes < 120) return (value: '$minutes', unit: minutes == 1 ? 'minute' : 'minutes');
  final h = (minutes / 60).round();
  return (value: '$h', unit: 'hours');
}

/// A playful comparison for the minutes card.
String minutesQuip(int minutes) {
  if (minutes <= 0) return 'Every journey starts with one song.';
  if (minutes < 60) return 'A warm-up. The best is yet to come.';
  if (minutes < 600) return 'That’s ${(minutes / 45).round()} albums’ worth, back to back.';
  if (minutes < 6000) return 'That’s ${(minutes / 60 / 24).toStringAsFixed(1)} days of non-stop music.';
  return 'That’s ${(minutes / 60 / 24).round()} full days. Legendary.';
}

/// Story cards worth showing for [w] (cards without data are skipped).
enum WrappedCard { intro, minutes, topArtist, topSongs, genres, discovery, summary }

List<WrappedCard> wrappedCards(Wrapped w) => [
  WrappedCard.intro,
  WrappedCard.minutes,
  if (w.topArtists.isNotEmpty) WrappedCard.topArtist,
  if (w.topTracks.isNotEmpty) WrappedCard.topSongs,
  if (w.topGenres.isNotEmpty) WrappedCard.genres,
  if (w.distinctTracks > 0) WrappedCard.discovery,
  WrappedCard.summary,
];

bool wrappedIsEmpty(Wrapped w) => w.totalPlays == 0 && w.minutesListened == 0;
