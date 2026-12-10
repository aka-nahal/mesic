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

/// One queue slot. [key] is unique per slot, so the same track can be queued twice.
@immutable
class QueueEntry {
  const QueueEntry(this.key, this.track);
  final int key;
  final Track track;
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

  static List<QueueEntry> _wrap(Iterable<Track> tracks) => [for (final t in tracks) QueueEntry(++_seq, t)];

  void setTracks(List<Track> tracks, {int start = 0, bool shuffle = false, double Function()? random}) {
    _items = _wrap(tracks);
    _index = tracks.isEmpty ? -1 : start.clamp(0, tracks.length - 1);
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

  void playNext(List<Track> tracks) {
    final added = _wrap(tracks);
    final orig = _orig;
    if (orig != null) {
      // Shuffled: also place them after the current track in the original order, so they
      // still come next once shuffle is turned off.
      final cur = currentEntry;
      final at = cur == null ? -1 : orig.indexWhere((e) => e.key == cur.key);
      if (at >= 0) orig.insertAll(at + 1, added);
    }
    _items.insertAll(_index + 1, added);
    if (_index < 0) _index = 0;
  }

  void enqueue(List<Track> tracks) {
    final added = _wrap(tracks);
    _items.addAll(added);
    _orig?.addAll(added);
    if (_index < 0 && _items.isNotEmpty) _index = 0;
  }

  void move(int from, int to) {
    if (from < 0 || from >= _items.length) return;
    final key = currentEntry?.key;
    final it = _items.removeAt(from);
    _items.insert(to.clamp(0, _items.length), it);
    _index = key == null ? -1 : _items.indexWhere((x) => x.key == key);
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
      final rest = _items.where((e) => e.key != cur?.key).toList();
      for (var i = rest.length - 1; i > 0; i--) {
        final j = (rand() * (i + 1)).floor().clamp(0, i);
        final tmp = rest[i];
        rest[i] = rest[j];
        rest[j] = tmp;
      }
      _items = [?cur, ...rest];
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
    q._items = _wrap(tracks);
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
