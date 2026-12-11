// Android home-screen widgets (Now playing, Mini player) and the Quick Settings tile: the app
// tells them what plays. They draw natively (android/.../widgets: RemoteViews, Material You
// colors) from the last state sent here, so they keep showing it while the app is closed;
// their buttons go to the media session like a headset's would.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../player/media_art.dart';
import '../player/media_session.dart';
import '../player/player_controller.dart';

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
    final next = widgetStateFor(_c.state, artPath: _artPath, liked: likedState(track, likes));
    if (mapEquals(next, _sent)) return;
    _sent = next;
    _channel.invokeMethod<void>('update', next).catchError((Object e) {
      // No widget channel yet (a cold start from a media button, before the activity
      // exists): send again on the next change.
      _sent = null;
      if (e is! MissingPluginException) debugPrint('Widgets: $e');
    });
  }

  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
  }
}

/// What the widgets and the tile show for [s].
@visibleForTesting
Map<String, Object?> widgetStateFor(PlayerSnapshot s, {String? artPath, bool? liked}) {
  final t = s.currentEntry?.track;
  return {
    'hasTrack': t != null,
    'title': t?.title ?? '',
    'artist': t?.artist ?? '',
    'artPath': t == null ? null : artPath,
    'playing': t != null && s.playing,
    'liked': t == null ? null : liked,
  };
}
