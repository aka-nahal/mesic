// OS media integration through audio_service: Android media notification, lock screen,
// headset/Bluetooth buttons and background playback; MPRIS on Linux (audio_service_mpris);
// System Media Transport Controls on Windows (audio_service_win: media keys, the volume
// flyout and lock screen); Now Playing on macOS.
import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' show Color;

import '../models/models.dart';
import 'player_controller.dart';
import 'queue.dart';

class MesicAudioHandler extends BaseAudioHandler with SeekHandler {
  MesicAudioHandler(this._c, {required this.coverUrl}) {
    _sub = _c.states.listen(_publish);
    _publish(_c.state);
  }

  final PlayerController _c;

  /// Cover URL for the notification/lock screen artwork (null while signed out).
  final Uri? Function(String coverId) coverUrl;
  late final StreamSubscription<PlayerSnapshot> _sub;
  int? _lastTrackKey;

  void _publish(PlayerSnapshot s) {
    final entry = s.currentEntry;
    if (entry?.key != _lastTrackKey) {
      _lastTrackKey = entry?.key;
      mediaItem.add(entry == null ? null : _item(entry.track));
    }
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (s.playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek, MediaAction.seekForward, MediaAction.seekBackward},
        androidCompactActionIndices: const [0, 1, 2],
        processingState: entry == null
            ? AudioProcessingState.idle
            : s.buffering
            ? AudioProcessingState.buffering
            : AudioProcessingState.ready,
        playing: s.playing,
        updatePosition: _c.position,
        bufferedPosition: _c.positionState.buffered,
        speed: s.speed,
        queueIndex: s.index < 0 ? null : s.index,
        repeatMode: switch (s.repeat) {
          QueueRepeat.off => AudioServiceRepeatMode.none,
          QueueRepeat.all => AudioServiceRepeatMode.all,
          QueueRepeat.one => AudioServiceRepeatMode.one,
        },
        shuffleMode: s.shuffle ? AudioServiceShuffleMode.all : AudioServiceShuffleMode.none,
        errorMessage: s.error,
      ),
    );
  }

  MediaItem _item(Track t) => MediaItem(
    id: '${t.id}',
    title: t.title,
    artist: t.artist,
    album: t.album,
    duration: t.durationMs > 0 ? t.duration : null,
    artUri: t.coverId == null ? null : coverUrl(t.coverId!),
  );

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

  Future<void> close() => _sub.cancel();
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
      ),
    ).timeout(const Duration(seconds: 6));
    return true;
  } catch (e) {
    debugPrint('Media session unavailable: $e');
    return false;
  }
}
