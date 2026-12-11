// OS media integration through audio_service: Android media notification, lock screen,
// headset/Bluetooth buttons and background playback; MPRIS on Linux (audio_service_mpris);
// System Media Transport Controls on Windows (audio_service_win: media keys, the volume
// flyout and lock screen); Now Playing on macOS.
import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' show Color;

import '../models/models.dart';
import 'media_art.dart';
import 'player_controller.dart';
import 'queue.dart';

/// Likes as the media controls see them (wired to the app's like state in main.dart).
class MediaLikes {
  const MediaLikes({required this.available, required this.isLiked, required this.toggle, required this.changes});

  /// Whether server songs can be liked right now (signed in, not a guest).
  final bool Function() available;
  final bool Function(Track t) isLiked;
  final Future<void> Function(Track t) toggle;

  /// Fires whenever any like changes (in the app or from the controls).
  final Stream<void> changes;
}

/// Whether [t] is liked; null when it can't be liked at all (no song; a server song while
/// signed out or as a guest). Songs on this device are liked on the device, always.
/// Shared by the media controls and the home-screen widgets.
bool? likedState(Track? t, MediaLikes? likes) {
  if (t == null || likes == null) return null;
  if (!isLocalId(t.id) && !likes.available()) return null;
  return likes.isLiked(t);
}

/// Names of the custom actions (Android 13+ media card and lock screen).
abstract final class MediaActions {
  static const like = 'like';
  static const shuffle = 'shuffle';
  static const repeat = 'repeat';
}

class MesicAudioHandler extends BaseAudioHandler with SeekHandler {
  MesicAudioHandler(this._c, {required this.art, this.likes}) {
    _sub = _c.states.listen(_publish);
    _posSub = _c.positions.listen(_onPosition);
    _likeSub = likes?.changes.listen((_) => _publish(_c.state));
    _publish(_c.state);
  }

  final PlayerController _c;

  /// Cover files the OS can read.
  final MediaArtCache art;
  final MediaLikes? likes;
  late final StreamSubscription<PlayerSnapshot> _sub;
  late final StreamSubscription<PositionState> _posSub;
  StreamSubscription<void>? _likeSub;
  int? _lastTrackKey;

  /// Duration published for the current item; corrected once the engine knows better
  /// (songs on this device, servers that guessed the length).
  Duration? _publishedDuration;

  void _publish(PlayerSnapshot s) {
    final entry = s.currentEntry;
    if (entry?.key != _lastTrackKey) {
      _lastTrackKey = entry?.key;
      _publishItem(entry?.track, key: entry?.key, position: s.index + 1, count: s.queue.length);
    }
    playbackState.add(
      buildPlaybackState(
        s,
        position: _c.position,
        buffered: _c.positionState.buffered,
        liked: _likedState(entry?.track),
      ),
    );
  }

  bool? _likedState(Track? t) => likedState(t, likes);

  void _publishItem(Track? t, {int? key, int position = 0, int count = 0}) {
    if (t == null) {
      _publishedDuration = null;
      mediaItem.add(null);
      return;
    }
    final known = _c.positionState.duration;
    final duration = known > Duration.zero ? known : (t.durationMs > 0 ? t.duration : null);
    _publishedDuration = duration;
    final cover = t.coverId;
    final ready = cover == null ? null : art.cached(cover);
    mediaItem.add(mediaItemFor(t, duration: duration, artPath: ready, position: position, count: count));
    if (cover != null && ready == null) {
      // Show the words now, the picture as soon as it is on disk (if still the same song).
      unawaited(
        art.resolve(cover).then((path) {
          if (path == null || _lastTrackKey != key) return;
          final current = mediaItem.valueOrNull;
          if (current == null) return;
          mediaItem.add(current.copyWith(artUri: Uri.file(path)));
        }),
      );
    }
  }

  void _onPosition(PositionState p) {
    // The OS moves the seek bar on its own from (position, speed, time); re-send only when
    // the real position left that line (a seek in the app, a stall).
    final st = playbackState.valueOrNull;
    if (st != null && (st.position - p.position).abs() > const Duration(seconds: 2)) {
      _publish(_c.state);
    }
    _checkDuration(p);
  }

  void _checkDuration(PositionState p) {
    final item = mediaItem.valueOrNull;
    if (item == null || p.duration <= Duration.zero) return;
    final was = _publishedDuration;
    if (was != null && (was - p.duration).abs() < const Duration(milliseconds: 1500)) return;
    _publishedDuration = p.duration;
    mediaItem.add(item.copyWith(duration: p.duration));
  }

  @override
  Future<void> play() => _c.play();
  @override
  Future<void> pause() => _c.pause();
  @override
  Future<void> stop() => _c.pause();
  @override
  Future<void> seek(Duration position) async {
    await _c.seek(position);
    _publish(_c.state);
  }

  @override
  Future<void> setSpeed(double speed) => _c.setSpeed(speed);
  @override
  Future<void> skipToNext() => _c.next();
  @override
  Future<void> skipToPrevious() => _c.previous();
  @override
  Future<void> skipToQueueItem(int index) => _c.jump(index);
  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) => _c.setRepeat(switch (repeatMode) {
    AudioServiceRepeatMode.none => QueueRepeat.off,
    AudioServiceRepeatMode.one => QueueRepeat.one,
    AudioServiceRepeatMode.all || AudioServiceRepeatMode.group => QueueRepeat.all,
  });
  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async =>
      _c.setShuffle(shuffleMode != AudioServiceShuffleMode.none);

  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) async {
    switch (name) {
      case MediaActions.like:
        final t = _c.state.currentEntry?.track;
        if (t == null || _likedState(t) == null) return;
        try {
          await likes!.toggle(t);
        } catch (e) {
          debugPrint('Like from media controls: $e');
        }
        _publish(_c.state);
      case MediaActions.shuffle:
        _c.setShuffle(!_c.state.shuffle);
      case MediaActions.repeat:
        await _c.cycleRepeat();
    }
  }

  Future<void> close() async {
    await _sub.cancel();
    await _posSub.cancel();
    await _likeSub?.cancel();
  }
}

/// What the OS shows for [t]: title, artist and album for the notification, lock screen and
/// Bluetooth (AVRCP), the length for the seek bar and the cover file.
/// [position] / [count]: where the song is in the queue (1-based), shown by car stereos and
/// other Bluetooth (AVRCP) displays as "3 / 12"; 0 when unknown.
@visibleForTesting
MediaItem mediaItemFor(Track t, {Duration? duration, String? artPath, int position = 0, int count = 0}) => MediaItem(
  id: '${t.id}',
  title: t.title,
  artist: t.artist,
  album: t.album,
  duration: duration ?? (t.durationMs > 0 ? t.duration : null),
  artUri: artPath == null ? null : Uri.file(artPath),
  // audio_service copies integer extras into the Android session metadata under these keys.
  extras: position > 0 && count > 0
      ? {'android.media.metadata.TRACK_NUMBER': position, 'android.media.metadata.NUM_TRACKS': count}
      : null,
);

/// Custom controls. Android 13+ shows play/pause, previous and next in fixed slots and the
/// first two custom actions next to them; older Android shows only the standard buttons.
const _likeOn = MediaControl(
  androidIcon: 'drawable/ic_media_favorite',
  label: 'Remove from Liked Songs',
  action: MediaAction.custom,
  customAction: CustomMediaAction(name: MediaActions.like),
);
const _likeOff = MediaControl(
  androidIcon: 'drawable/ic_media_favorite_border',
  label: 'Add to Liked Songs',
  action: MediaAction.custom,
  customAction: CustomMediaAction(name: MediaActions.like),
);
const _shuffleOn = MediaControl(
  androidIcon: 'drawable/ic_media_shuffle_on',
  label: 'Shuffle on',
  action: MediaAction.custom,
  customAction: CustomMediaAction(name: MediaActions.shuffle),
);
const _shuffleOff = MediaControl(
  androidIcon: 'drawable/ic_media_shuffle_off',
  label: 'Shuffle off',
  action: MediaAction.custom,
  customAction: CustomMediaAction(name: MediaActions.shuffle),
);
const _repeatOff = MediaControl(
  androidIcon: 'drawable/ic_media_repeat_off',
  label: 'Repeat off',
  action: MediaAction.custom,
  customAction: CustomMediaAction(name: MediaActions.repeat),
);
const _repeatAll = MediaControl(
  androidIcon: 'drawable/ic_media_repeat_on',
  label: 'Repeat all',
  action: MediaAction.custom,
  customAction: CustomMediaAction(name: MediaActions.repeat),
);
const _repeatOne = MediaControl(
  androidIcon: 'drawable/ic_media_repeat_one',
  label: 'Repeat one',
  action: MediaAction.custom,
  customAction: CustomMediaAction(name: MediaActions.repeat),
);

/// The playback state for [s]. [liked] is null when the song can't be liked; then shuffle
/// and repeat take the two custom slots, otherwise like and shuffle do (repeat follows, for
/// the lock screen of systems with more room).
@visibleForTesting
PlaybackState buildPlaybackState(
  PlayerSnapshot s, {
  required Duration position,
  Duration buffered = Duration.zero,
  bool? liked,
}) {
  final entry = s.currentEntry;
  return PlaybackState(
    controls: [
      MediaControl.skipToPrevious,
      if (s.playing) MediaControl.pause else MediaControl.play,
      MediaControl.skipToNext,
      if (entry != null) ...[
        if (liked != null) liked ? _likeOn : _likeOff,
        s.shuffle ? _shuffleOn : _shuffleOff,
        switch (s.repeat) {
          QueueRepeat.off => _repeatOff,
          QueueRepeat.all => _repeatAll,
          QueueRepeat.one => _repeatOne,
        },
      ],
    ],
    systemActions: const {
      MediaAction.seek,
      MediaAction.seekForward,
      MediaAction.seekBackward,
      MediaAction.setShuffleMode,
      MediaAction.setRepeatMode,
      MediaAction.skipToQueueItem,
    },
    // Indices into the standard buttons (custom ones are not notification actions).
    androidCompactActionIndices: const [0, 1, 2],
    processingState: entry == null
        ? AudioProcessingState.idle
        : s.buffering
        ? AudioProcessingState.buffering
        : AudioProcessingState.ready,
    playing: s.playing,
    updatePosition: position,
    bufferedPosition: buffered,
    speed: s.speed,
    queueIndex: s.index < 0 ? null : s.index,
    repeatMode: switch (s.repeat) {
      QueueRepeat.off => AudioServiceRepeatMode.none,
      QueueRepeat.all => AudioServiceRepeatMode.all,
      QueueRepeat.one => AudioServiceRepeatMode.one,
    },
    shuffleMode: s.shuffle ? AudioServiceShuffleMode.all : AudioServiceShuffleMode.none,
    errorMessage: s.error,
  );
}

/// Registers [handler] with the OS. Never throws: playback works without OS integration
/// (e.g. Linux without a D-Bus session bus).
Future<bool> initMediaSession(MesicAudioHandler handler) async {
  if (kIsWeb) return false;
  try {
    await AudioService.init(
      builder: () => handler,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'app.mesic.player.playback',
        androidNotificationChannelName: 'Playback',
        androidNotificationChannelDescription: 'Media controls while music plays',
        androidNotificationIcon: 'drawable/ic_stat_mesic',
        notificationColor: Color(0xFFD42A6C),
        androidStopForegroundOnPause: true,
        // Folder covers of songs on this device can be huge; decode them at card size.
        artDownscaleWidth: mediaArtSize,
        artDownscaleHeight: mediaArtSize,
      ),
    ).timeout(const Duration(seconds: 6));
    return true;
  } catch (e) {
    debugPrint('Media session unavailable: $e');
    return false;
  }
}
