// Android home-screen widgets (Now playing, Mini player, Cover, Strip, Quick actions) and the
// Quick Settings tile: the app tells them what plays and how far it is. They draw natively
// (android/.../widgets: RemoteViews, in colours taken from the cover) from the last state sent
// here, so they keep showing it while the app is closed; their buttons go to the media session
// like a headset's would.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../player/media_art.dart';
import '../player/media_session.dart';
import '../player/player_controller.dart';
import '../player/queue.dart';

class AndroidWidgetSync {
  AndroidWidgetSync(this._c, {required this.art, this.likes, MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('mesic/widgets');

  final PlayerController _c;
  final MediaArtCache art;
  final MediaLikes? likes;
  final MethodChannel _channel;

  final _subs = <StreamSubscription<void>>[];
  Map<String, Object?>? _sent;
  String? _artFor;
  String? _artPath;

  void start() {
    _subs
      ..add(_c.states.listen((_) => _push()))
      ..add(_c.positions.listen(_checkSeek))
      ..addAll([if (likes != null) likes!.changes.listen((_) => _push())]);
    _push();
  }

  void _push() {
    final track = _c.state.currentEntry?.track;
    final cover = track?.coverId;
    if (cover != _artFor) {
      _artFor = cover;
      _artPath = cover == null ? null : art.cached(cover);
      if (cover != null && _artPath == null) {
        unawaited(
          art.resolve(cover).then((path) {
            if (path == null || _artFor != cover) return;
            _artPath = path;
            _push();
          }),
        );
      }
    }
    final next = widgetStateFor(
      _c.state,
      artPath: _artPath,
      liked: likedState(track, likes),
      position: _c.positionState,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    // The position alone moving on is no news: the widgets work it out from the clock.
    if (_sent != null && mapEquals(_withoutClock(next), _withoutClock(_sent!)) && !_jumped(next)) return;
    _sent = next;
    _channel.invokeMethod<void>('update', next).catchError((Object e) {
      // No widget channel yet (a cold start from a media button, before the activity
      // exists): send again on the next change.
      _sent = null;
      if (e is! MissingPluginException) debugPrint('Widgets: $e');
    });
  }

  /// A seek, or the song ending up somewhere else than the widgets reckon: tell them.
  void _checkSeek(PositionState p) {
    final sent = _sent;
    if (sent == null || sent['hasTrack'] != true) return;
    if ((_expectedMs(sent) - p.position.inMilliseconds).abs() > _driftMs) _push();
  }

  static const _driftMs = 2500;

  static int _expectedMs(Map<String, Object?> m, [int? nowMs]) {
    final pos = m['positionMs'] as int? ?? 0;
    final at = m['positionAt'] as int? ?? 0;
    if (m['playing'] != true || at == 0) return pos;
    return pos + (nowMs ?? DateTime.now().millisecondsSinceEpoch) - at;
  }

  bool _jumped(Map<String, Object?> next) =>
      ((next['positionMs'] as int? ?? 0) - _expectedMs(_sent!, next['positionAt'] as int?)).abs() > _driftMs;

  static Map<String, Object?> _withoutClock(Map<String, Object?> m) => Map.of(m)
    ..remove('positionMs')
    ..remove('positionAt');

  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
  }
}

/// What the widgets and the tile show for [s]. [position] was read at [nowMs] (wall clock).
@visibleForTesting
Map<String, Object?> widgetStateFor(
  PlayerSnapshot s, {
  String? artPath,
  bool? liked,
  PositionState? position,
  int nowMs = 0,
}) {
  final t = s.currentEntry?.track;
  final next = t == null ? null : _upNext(s);
  final duration = position != null && position.duration > Duration.zero
      ? position.duration.inMilliseconds
      : (t?.durationMs ?? 0);
  return {
    'hasTrack': t != null,
    'title': t?.title ?? '',
    'artist': t?.artist ?? '',
    'artPath': t == null ? null : artPath,
    'playing': t != null && s.playing,
    'liked': t == null ? null : liked,
    'album': t?.album ?? '',
    'shuffle': s.shuffle,
    'repeat': s.repeat.name,
    'upNext': next == null ? null : (next.artist.isEmpty ? next.title : '${next.title} · ${next.artist}'),
    'positionMs': t == null ? 0 : (position?.position.inMilliseconds ?? 0),
    'positionAt': t == null ? 0 : nowMs,
    'durationMs': t == null ? 0 : duration,
  };
}

/// The song after the current one: the next in the queue, the first again when the queue
/// repeats, the same one on repeat one; null when the queue ends here.
Track? _upNext(PlayerSnapshot s) {
  if (s.index < 0 || s.index >= s.queue.length) return null;
  if (s.repeat == QueueRepeat.one) return s.queue[s.index].track;
  if (s.index + 1 < s.queue.length) return s.queue[s.index + 1].track;
  if (s.repeat == QueueRepeat.all && s.queue.length > 1) return s.queue.first.track;
  return null;
}
