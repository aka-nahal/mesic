// Pure queue logic (port of app/src/lib/queue.ts): no I/O, fully unit-tested.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/models.dart';

enum QueueRepeat {
  off,
  all,
  one;

  QueueRepeat get next => switch (this) {
    QueueRepeat.off => QueueRepeat.all,
    QueueRepeat.all => QueueRepeat.one,
    QueueRepeat.one => QueueRepeat.off,
  };

  static QueueRepeat parse(Object? v) => QueueRepeat.values.where((m) => m.name == v).firstOrNull ?? QueueRepeat.off;
}

/// Where a queue slot came from: the album/playlist/mix that was played, the user's own
/// "Play next"/"Add to queue", or autoplay's similar songs.
enum QueueOrigin {
  context,
  queued,
  autoplay;

  static QueueOrigin parse(Object? v) =>
      QueueOrigin.values.where((o) => o.name == v).firstOrNull ?? QueueOrigin.context;
}

/// One queue slot. [key] is unique per slot, so the same track can be queued twice.
@immutable
class QueueEntry {
  const QueueEntry(this.key, this.track, [this.origin = QueueOrigin.context]);
  final int key;
  final Track track;
  final QueueOrigin origin;

  bool get isQueued => origin == QueueOrigin.queued;
}

class PlayQueue {
  PlayQueue();

  static int _seq = 0;

  List<QueueEntry> _items = [];
  int _index = -1;
  QueueRepeat repeat = QueueRepeat.off;

  /// The unshuffled order while shuffle is on (null when off).
  List<QueueEntry>? _orig;

  List<QueueEntry> get items => List.unmodifiable(_items);
  int get index => _index;
  int get length => _items.length;
  bool get isEmpty => _items.isEmpty;
  bool get shuffled => _orig != null;

  QueueEntry? get currentEntry => _index >= 0 && _index < _items.length ? _items[_index] : null;
  Track? get current => currentEntry?.track;

  /// Jump to [i] (clamped). Returns false for an empty queue.
  bool jump(int i) {
    if (_items.isEmpty) return false;
    _index = i.clamp(0, _items.length - 1);
    return true;
  }

  static List<QueueEntry> _wrap(Iterable<Track> tracks, [QueueOrigin origin = QueueOrigin.context]) => [
    for (final t in tracks) QueueEntry(++_seq, t, origin),
  ];

  /// Index just after the block of user-queued entries that follows the current track: where
  /// "Add to queue" goes, so queued songs play before the rest of the album or playlist.
  int get _queuedEnd {
    var i = _index + 1;
    while (i < _items.length && _items[i].isQueued) {
      i++;
    }
    return i;
  }

  /// Replaces the queue. Shuffled without a [start], the first track is a random one too.
  void setTracks(List<Track> tracks, {int? start, bool shuffle = false, double Function()? random}) {
    _items = _wrap(tracks);
    final first = start ?? (shuffle ? ((random ?? _defaultRandom)() * tracks.length).floor() : 0);
    _index = tracks.isEmpty ? -1 : first.clamp(0, tracks.length - 1);
    _orig = null;
    if (shuffle) setShuffle(true, random: random);
  }

  void clear() {
    _items = [];
    _index = -1;
    _orig = null;
  }

  /// Index that follows the current one; -1 when playback should stop.
  /// [auto]: the track ended by itself (repeat-one replays it; Next skips it).
  int nextIndex({required bool auto}) {
    if (_index < 0) return -1;
    if (auto && repeat == QueueRepeat.one) return _index;
    if (_index + 1 < _items.length) return _index + 1;
    return repeat == QueueRepeat.off ? -1 : 0;
  }

  bool advance({required bool auto}) {
    final i = nextIndex(auto: auto);
    if (i < 0) return false;
    _index = i;
    return true;
  }

  void back() {
    if (_index > 0) {
      _index--;
    } else if (repeat == QueueRepeat.all && _items.isNotEmpty) {
      _index = _items.length - 1;
    }
  }

  /// The entry that plays after the current one ends by itself.
  QueueEntry? get upcomingEntry {
    final i = nextIndex(auto: true);
    return i >= 0 && i < _items.length ? _items[i] : null;
  }

  Track? get upcoming => upcomingEntry?.track;

  /// Entries after the current one (the "Next up" list).
  List<QueueEntry> get nextUp => _index < 0 ? const [] : List.unmodifiable(_items.sublist(_index + 1));

  /// Inserts right after the current track (as user-queued entries).
  void playNext(List<Track> tracks) {
    final added = _wrap(tracks, _index < 0 ? QueueOrigin.context : QueueOrigin.queued);
    _insertOrig(added, afterQueued: false);
    _items.insertAll(_index + 1, added);
    if (_index < 0) _index = 0;
  }

  /// "Add to queue": after the current track and the songs queued before (ahead of the rest
  /// of the album/playlist). With an empty queue the tracks simply become the queue.
  void enqueue(List<Track> tracks) {
    if (_index < 0) {
      _items.addAll(_wrap(tracks));
      _orig?.addAll(_items);
      if (_items.isNotEmpty) _index = 0;
      return;
    }
    final added = _wrap(tracks, QueueOrigin.queued);
    _insertOrig(added, afterQueued: true);
    _items.insertAll(_queuedEnd, added);
  }

  /// Inserts [tracks] at queue position [at] (undo of a removal), after the current track at
  /// the earliest.
  void insertAt(int at, List<Track> tracks, {QueueOrigin origin = QueueOrigin.context}) {
    final added = _wrap(tracks, origin);
    final i = at.clamp(_index + 1, _items.length);
    final orig = _orig;
    if (orig != null) {
      final before = i < _items.length ? orig.indexWhere((e) => e.key == _items[i].key) : -1;
      orig.insertAll(before < 0 ? orig.length : before, added);
    }
    _items.insertAll(i, added);
    if (_index < 0) _index = 0;
  }

  /// Autoplay's similar songs go at the very end.
  void append(List<Track> tracks, {QueueOrigin origin = QueueOrigin.autoplay}) {
    final added = _wrap(tracks, origin);
    _items.addAll(added);
    _orig?.addAll(added);
    if (_index < 0 && _items.isNotEmpty) _index = 0;
  }

  /// Shuffled: also place [added] after the current track (and its queued block) in the
  /// original order, so they still come next once shuffle is turned off.
  void _insertOrig(List<QueueEntry> added, {required bool afterQueued}) {
    final orig = _orig;
    final cur = currentEntry;
    if (orig == null || cur == null) return;
    var at = orig.indexWhere((e) => e.key == cur.key);
    if (at < 0) return;
    at++;
    if (afterQueued) {
      while (at < orig.length && orig[at].isQueued) {
        at++;
      }
    }
    orig.insertAll(at, added);
  }

  void move(int from, int to) {
    if (from < 0 || from >= _items.length) return;
    final key = currentEntry?.key;
    final it = _items.removeAt(from);
    _items.insert(to.clamp(0, _items.length), it);
    _index = key == null ? -1 : _items.indexWhere((x) => x.key == key);
  }

  /// Changes where slot [i] counts as coming from (e.g. dragged into "Next up").
  void setOrigin(int i, QueueOrigin origin) {
    if (i < 0 || i >= _items.length || _items[i].origin == origin) return;
    final e = QueueEntry(_items[i].key, _items[i].track, origin);
    _items[i] = e;
    final orig = _orig;
    if (orig != null) {
      final j = orig.indexWhere((x) => x.key == e.key);
      if (j >= 0) orig[j] = e;
    }
  }

  /// Removes every upcoming slot from [origin] (e.g. clear the user's queued songs).
  void removeUpcoming(bool Function(QueueEntry e) test) {
    for (var i = _items.length - 1; i > _index; i--) {
      if (test(_items[i])) remove(i);
    }
  }

  void remove(int i) {
    if (i < 0 || i >= _items.length) return;
    final removed = _items.removeAt(i);
    _orig?.removeWhere((e) => e.key == removed.key);
    if (i < _index || _index >= _items.length) _index--;
    if (_items.isEmpty) _index = -1;
  }

  /// Shuffle keeps the current track first; turning it off restores the original order.
  void setShuffle(bool on, {double Function()? random}) {
    final cur = currentEntry;
    if (on) {
      if (_orig != null) return;
      final rand = random ?? _defaultRandom;
      _orig = [..._items];
      // The user's queued songs stay next, in their order; everything else is shuffled.
      final queued = [for (var i = _index + 1; i < _queuedEnd; i++) _items[i]];
      final keep = {?cur?.key, for (final e in queued) e.key};
      final rest = _items.where((e) => !keep.contains(e.key)).toList();
      for (var i = rest.length - 1; i > 0; i--) {
        final j = (rand() * (i + 1)).floor().clamp(0, i);
        final tmp = rest[i];
        rest[i] = rest[j];
        rest[j] = tmp;
      }
      _items = [?cur, ...queued, ...rest];
      _index = cur == null ? -1 : 0;
    } else if (_orig != null) {
      final keys = {for (final e in _items) e.key};
      final origKeys = {for (final e in _orig!) e.key};
      final kept = _orig!.where((e) => keys.contains(e.key));
      final added = _items.where((e) => !origKeys.contains(e.key));
      _items = [...kept, ...added];
      _index = cur == null ? -1 : _items.indexWhere((e) => e.key == cur.key);
      _orig = null;
    }
  }

  static final _rng = math.Random();
  static double _defaultRandom() => _rng.nextDouble();

  // ---------- persistence ----------

  Map<String, dynamic> toJson() => {
    'tracks': [for (final e in _items) e.track.toJson()],
    'origins': [for (final e in _items) e.origin.name],
    'index': _index,
    'repeat': repeat.name,
    if (_orig != null) 'orig': [for (final e in _orig!) _items.indexWhere((x) => x.key == e.key)],
  };

  static PlayQueue fromJson(Map<String, dynamic> j) {
    final q = PlayQueue();
    final tracks = [
      for (final t in (j['tracks'] as List? ?? const []))
        if (t is Map) Track.fromJson(t.cast()),
    ];
    final origins = j['origins'];
    q._items = [
      for (var k = 0; k < tracks.length; k++)
        QueueEntry(
          ++_seq,
          tracks[k],
          origins is List && k < origins.length ? QueueOrigin.parse(origins[k]) : QueueOrigin.context,
        ),
    ];
    final i = j['index'];
    q._index = tracks.isEmpty ? -1 : (i is int ? i.clamp(0, tracks.length - 1) : 0);
    q.repeat = QueueRepeat.parse(j['repeat']);
    final orig = j['orig'];
    if (orig is List && orig.length == tracks.length) {
      final order = [
        for (final o in orig)
          if (o is int && o >= 0 && o < q._items.length) q._items[o],
      ];
      if (order.length == q._items.length) q._orig = order;
    }
    return q;
  }
}
