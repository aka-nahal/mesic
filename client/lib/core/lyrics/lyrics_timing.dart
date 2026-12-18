// When lyrics are sung: the active line at a position, when a line ends, and how its words
// are spread over it (word stamps when it has them, else an estimate by syllables). Pure
// functions shared by the lyrics view, the desktop lyrics overlay and the ambient display.
import 'dart:math' as math;

import '../models/models.dart';

/// True when [l] has timestamps to follow.
bool isSynced(Lyrics l) => l.synced && l.lines.any((x) => x.timeMs != null);

/// Index of the line being sung at [position] (-1 before the first line). [lead] lights a
/// line slightly early, which reads as on time.
int activeLineIndex(List<LyricLine> lines, Duration position, {Duration lead = const Duration(milliseconds: 250)}) {
  final at = position.inMilliseconds + lead.inMilliseconds;
  var lo = 0;
  var hi = lines.length - 1;
  var found = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final t = lines[mid].timeMs;
    if (t == null || t <= at) {
      found = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  // Lines without a time before the first timed one don't count as "being sung".
  while (found >= 0 && lines[found].timeMs == null) {
    found--;
  }
  return found;
}

/// When synced line [i] ends: where the next one starts (the last line holds for 6 s).
int lineEndMs(List<LyricLine> lines, int i) {
  for (var j = i + 1; j < lines.length; j++) {
    final t = lines[j].timeMs;
    if (t != null) return t;
  }
  return (lines[i].timeMs ?? 0) + 6000;
}

/// How far (0..1) [position] ms is through the span from [start] to [end] ms.
double spanProgress(double position, int start, int end) =>
    end <= start ? (position >= start ? 1 : 0) : ((position - start) / (end - start)).clamp(0.0, 1.0);

/// A synced view's lines: a gap of more than [introGap] before the first line gets a leading
/// instrumental line (shown as dots filling up to the first words).
List<LyricLine> displayLines(List<LyricLine> lines, {int introGap = 4000}) {
  final first = lines.where((l) => l.timeMs != null).firstOrNull?.timeMs;
  if (first == null || first < introGap) return lines;
  return [const LyricLine(timeMs: 0, text: ''), ...lines];
}

/// One stretch of a line's text and when it is sung: characters [start, end) of the shown
/// text, from [startMs] to [endMs].
typedef SweepSpan = ({int start, int end, int startMs, int endMs});

final _wordRun = RegExp(r'\S+');
final _vowels = RegExp(r'[aeiouyàáâãäåèéêëìíîïòóôõöùúûüýÿæœ]+', caseSensitive: false);
final _nonLetters = RegExp(r'[^\p{L}\p{N}]', unicode: true);
final _latin = RegExp(r'^[\x00-\u024f]+$');

/// Rough syllables in [word]: vowel groups for Latin script, one per character elsewhere
/// (CJK, kana, Hangul and the like are sung about a character a beat).
int _syllables(String word) {
  final letters = word.replaceAll(_nonLetters, '');
  if (letters.isEmpty) return 1;
  if (_latin.hasMatch(letters)) {
    return math.max(1, _vowels.allMatches(letters).length);
  }
  return math.max(1, letters.runes.length);
}

/// When each word of [line] is sung, as character spans of its text. Word-synced lines use
/// their own timings; others spread the line over its words by syllables, sung at a natural
/// pace (not stretched over a long pause before the next line). Empty for unsynced lines.
List<SweepSpan> sweepSpans(LyricLine line, int endMs) {
  final start = line.timeMs;
  if (start == null) return const [];
  final text = line.text;
  final runs = _wordRun.allMatches(text).toList();
  if (runs.isEmpty) return const [];
  final lineEnd = math.max(start + 1, endMs);
  if (line.wordSynced) {
    final out = <SweepSpan>[];
    var cursor = 0;
    final words = line.words;
    for (var i = 0; i < words.length; i++) {
      final w = words[i].text.trim();
      if (w.isEmpty) continue;
      final at = text.indexOf(w, cursor);
      if (at < 0) continue;
      cursor = at + w.length;
      final next = i + 1 < words.length ? words[i + 1].timeMs : lineEnd;
      // A held last word fills over at most 1.5 s.
      final end = i + 1 < words.length ? next : math.min(next, words[i].timeMs + 1500);
      out.add((start: at, end: cursor, startMs: words[i].timeMs, endMs: math.max(words[i].timeMs + 1, end)));
    }
    if (out.isNotEmpty) return out;
  }
  final weights = [for (final r in runs) _syllables(r.group(0)!)];
  final total = weights.fold(0, (a, b) => a + b);
  // About 0.28 s a syllable plus a little air, never past 92 % of the gap to the next line.
  final natural = total * 280 + 300;
  final span = math.max(500, math.min(natural, ((lineEnd - start) * 0.92).round()));
  final out = <SweepSpan>[];
  var acc = 0;
  for (var i = 0; i < runs.length; i++) {
    final s0 = start + (span * acc / total).round();
    acc += weights[i];
    final s1 = start + (span * acc / total).round();
    out.add((start: runs[i].start, end: runs[i].end, startMs: s0, endMs: math.max(s0 + 1, s1)));
  }
  return out;
}

/// How far the fill has got at [ms]: a character position (fractional within a character)
/// into the text, 0 before the first word, the text's length after the last.
double sweepPosition(List<SweepSpan> spans, double ms, int length) {
  if (spans.isEmpty) return length.toDouble();
  if (ms <= spans.first.startMs) return spans.first.start.toDouble();
  for (final s in spans) {
    if (ms < s.startMs) return s.start.toDouble(); // between words: wait at the next one
    if (ms < s.endMs) {
      final t = (ms - s.startMs) / (s.endMs - s.startMs);
      return s.start + (s.end - s.start) * t;
    }
  }
  return length.toDouble();
}
