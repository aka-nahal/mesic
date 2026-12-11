// Connect: play on one of your devices, control it from the others (port of the old client's
// app/src/lib/connect.svelte.ts). The server keeps one playback state per user; the device
// named in `state.device_id` plays, the others show it and send commands. This device
// publishes its own changes (throttled) while it is the one playing, follows commands sent
// to it, takes over when playback is transferred here, and offers to resume what another
// (now offline) device was playing.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../models/models.dart';
import '../player/player_controller.dart';
import '../player/player_providers.dart';
import 'realtime_providers.dart';

/// Minimum gap between two UpdatePlayback messages.
const connectUpdateThrottle = Duration(milliseconds: 500);

/// After a command or a transfer away, wait this long before publishing: the server's next
/// Playback (e.g. naming the transfer target) must land first, or this device's update would
/// mark it active again.
const connectCommandHold = Duration(milliseconds: 900);

/// Queue ids sent with each update (the server accepts up to 10 000).
const _queueSent = 500;

@immutable
class ResumeOffer {
  const ResumeOffer({required this.state, required this.track});
  final PlaybackState state;
  final Track track;
}

@immutable
class ConnectState {
  const ConnectState({
    this.devices = const [],
    this.playback,
    this.remoteTrack,
    this.myDeviceId,
    this.resumeOffer,
    this.suspended = false,
  });

  /// The user's online devices (this one included).
  final List<DeviceInfo> devices;

  /// Latest playback state from the server (any device).
  final PlaybackState? playback;
  final Track? remoteTrack;
  final String? myDeviceId;

  /// Offered after connecting when another (offline) device was playing last.
  final ResumeOffer? resumeOffer;

  /// A group session drives playback: Connect stays out of the way.
  final bool suspended;

  String? get activeId => playback?.deviceId;
  DeviceInfo? get activeDevice => devices.where((d) => d.id == activeId).firstOrNull;

  /// Another online device is the one playing.
  bool get isRemote => !suspended && activeDevice != null && activeId != myDeviceId;

  /// Online devices other than this one.
  List<DeviceInfo> get others => [
    for (final d in devices)
      if (d.id != myDeviceId) d,
  ];

  ConnectState copyWith({
    List<DeviceInfo>? devices,
    PlaybackState? playback,
    Track? remoteTrack,
    String? myDeviceId,
    ResumeOffer? resumeOffer,
    bool? suspended,
    bool clearResume = false,
    bool clearRemoteTrack = false,
  }) => ConnectState(
    devices: devices ?? this.devices,
    playback: playback ?? this.playback,
    remoteTrack: clearRemoteTrack ? null : (remoteTrack ?? this.remoteTrack),
    myDeviceId: myDeviceId ?? this.myDeviceId,
    resumeOffer: clearResume ? null : (resumeOffer ?? this.resumeOffer),
    suspended: suspended ?? this.suspended,
  );
}

final connectProvider = NotifierProvider<ConnectController, ConnectState>(ConnectController.new);

class ConnectController extends Notifier<ConnectState> {
  RealtimeClient? _client;
  bool _helloPending = false;
  Timer? _helloTimer;
  Timer? _throttle;
  DateTime _lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _holdUntil = DateTime.fromMillisecondsSinceEpoch(0);
  bool _loading = false;
  String _lastKey = '';
  PlaybackState? _sent;
  late final _ConnectRemote _remote = _ConnectRemote(this);

  PlayerController get _player => ref.read(playerControllerProvider);

  /// The current state (for helpers outside the notifier).
  ConnectState get current => state;

  @override
  ConnectState build() {
    final client = ref.watch(realtimeClientProvider);
    _client = client;
    // A new signed-in session starts clean (nothing published or held from the last one).
    _sent = null;
    _loading = false;
    _helloPending = false;
    _holdUntil = DateTime.fromMillisecondsSinceEpoch(0);
    // Guests have no devices: Connect is for accounts only.
    if (client == null || ref.watch(sessionProvider.select((s) => s.isGuest))) return const ConnectState();
    final subs = <StreamSubscription<Object?>>[
      client.messages.listen(_onMessage),
      client.states.listen((s) {
        if (s.deviceId != null && s.deviceId != state.myDeviceId) state = state.copyWith(myDeviceId: s.deviceId);
      }),
    ];
    final player = _player;
    _lastKey = _key(player.state);
    subs.add(player.states.listen(_onLocalState));
    subs.add(player.positions.listen(_onLocalPosition));
    final remotes = ref.read(playbackRemoteProvider.notifier);
    final view = ref.read(remoteNowPlayingProvider.notifier);
    listenSelf((_, _) => _scheduleView());
    ref.onDispose(() {
      for (final s in subs) {
        unawaited(s.cancel());
      }
      _helloTimer?.cancel();
      _throttle?.cancel();
      // Providers can't be touched while disposing: hand the player back right after.
      scheduleMicrotask(() {
        try {
          remotes.clear(_remote);
          view.set(null);
        } on Object {
          // The whole container went away.
        }
      });
    });
    unawaited(
      ref
          .read(apiProvider)
          .devices()
          .then((d) {
            if (state.devices.isEmpty) state = state.copyWith(devices: d);
          })
          .catchError((_) {}),
    );
    return ConnectState(myDeviceId: client.deviceId);
  }

  // ---------- incoming ----------

  void _onMessage(ServerMsg m) {
    switch (m) {
      case WelcomeMsg(:final deviceId):
        _helloPending = true;
        _helloTimer?.cancel();
        _helloTimer = Timer(const Duration(seconds: 3), () => _helloPending = false);
        state = state.copyWith(myDeviceId: deviceId);
      case DevicesMsg(:final devices):
        state = state.copyWith(devices: devices);
        _syncRemoteMode();
      case PlaybackMsg(state: final st):
        unawaited(_onPlayback(st));
      case RemoteCommandMsg(:final command):
        unawaited(_onCommand(command));
      default:
        break;
    }
  }

  Future<void> _onPlayback(PlaybackState st) async {
    final hello = _helloPending;
    _helloPending = false;
    state = state.copyWith(playback: st, clearRemoteTrack: st.trackId == null);
    final id = st.trackId;
    final track = id == null ? null : await ref.read(trackLookupProvider).get(id);
    if (!ref.mounted) return;
    if (track != null) state = state.copyWith(remoteTrack: track);
    _syncRemoteMode();
    if (state.suspended) return;
    final mine = st.deviceId == state.myDeviceId;
    if (mine && !hello) return _takeOver(st);
    final online = state.devices.any((d) => d.id == st.deviceId);
    if (hello && !mine && track != null && !online && !_player.state.playing) {
      state = state.copyWith(
        resumeOffer: ResumeOffer(state: st, track: track),
      );
    }
  }

  bool _viewPending = false;

  /// The player bar and mini player show the other device's track, state and position.
  void _scheduleView() {
    if (_viewPending) return;
    _viewPending = true;
    scheduleMicrotask(() {
      _viewPending = false;
      if (!ref.mounted) return;
      final s = state;
      final pb = s.playback;
      ref
          .read(remoteNowPlayingProvider.notifier)
          .set(
            !s.isRemote || pb == null
                ? null
                : RemoteNowPlaying(
                    track: s.remoteTrack,
                    playing: pb.playing,
                    positionMs: pb.positionMs,
                    atMs: _client?.localFor(pb.serverTimeMs) ?? pb.serverTimeMs,
                  ),
          );
    });
  }

  /// Shows the active remote device in the player (or gives local control back).
  void _syncRemoteMode() {
    final remotes = ref.read(playbackRemoteProvider.notifier);
    if (state.isRemote) {
      if (ref.read(playbackRemoteProvider) == null) {
        if (_player.state.playing) unawaited(_player.pause());
        remotes.set(_remote);
      }
    } else {
      remotes.clear(_remote);
    }
  }

  /// Playback was moved to this device: load its queue at the current position.
  Future<void> _takeOver(PlaybackState st) async {
    ref.read(playbackRemoteProvider.notifier).clear(_remote);
    state = state.copyWith(clearResume: true);
    final trackId = st.trackId;
    if (trackId == null) return;
    var ids = st.queue.isEmpty ? [trackId] : st.queue;
    var idx = ids.indexOf(trackId);
    if (idx < 0) idx = 0;
    final from = (idx - 20).clamp(0, ids.length);
    ids = ids.sublist(from, (from + 120).clamp(0, ids.length));
    final lookup = ref.read(trackLookupProvider)..remember(_player.state.queue.map((e) => e.track));
    final tracks = await lookup.many(ids);
    if (!ref.mounted || tracks.isEmpty) return;
    final at = tracks.indexWhere((t) => t.id == trackId).clamp(0, tracks.length - 1);
    final now = _client?.serverNow() ?? DateTime.now().millisecondsSinceEpoch;
    var pos = expectedPosition(st.state, st.positionMs, st.serverTimeMs, now);
    final dur = tracks[at].durationMs;
    if (dur > 0 && pos > dur) pos = dur;
    _lastKey = '';
    // Nothing goes out until the queue is loaded at the right position (no `pos=0` takeover).
    _loading = true;
    try {
      await _player.playTracksAt(
        tracks,
        start: at,
        position: Duration(milliseconds: pos),
        play: st.playing,
      );
      if ((st.volume - _player.state.volume).abs() > 0.001) await _player.setVolume(st.volume.clamp(0.0, 1.0));
    } finally {
      _loading = false;
    }
    if (!ref.mounted) return;
    _lastKey = _key(_player.state);
    _scheduleUpdate();
  }

  Future<void> _onCommand(RemoteCommand c) async {
    if (state.suspended) return;
    // A transfer away arrives as Pause followed by the new Playback: let that land first.
    _hold();
    ref.read(playbackRemoteProvider.notifier).clear(_remote);
    final p = _player;
    switch (c) {
      case RemotePlay(:final trackId, :final positionMs):
        if (trackId != null && trackId != p.state.track?.id) {
          final i = p.state.queue.indexWhere((e) => e.track.id == trackId);
          if (i >= 0) {
            await p.jump(i);
          } else {
            final t = await ref.read(trackLookupProvider).get(trackId);
            if (t != null) await p.playTracks([t]);
          }
          if (positionMs != null && positionMs > 0) await p.seek(Duration(milliseconds: positionMs));
        } else {
          if (positionMs != null) await p.seek(Duration(milliseconds: positionMs));
          await p.play();
        }
      case RemotePause():
        await p.pause();
      case RemoteNext():
        await p.next();
      case RemotePrevious():
        await p.previous();
      case RemoteSeek(:final positionMs):
        await p.seek(Duration(milliseconds: positionMs));
      case RemoteVolume(:final volume):
        await p.setVolume(volume);
    }
  }

  // ---------- publishing ----------

  static String _key(PlayerSnapshot s) {
    final q = s.queue;
    return '${s.track?.id}|${s.playing}|${s.index}|${q.length}|${q.firstOrNull?.key}|${q.lastOrNull?.key}|${s.volume}';
  }

  void _onLocalState(PlayerSnapshot s) {
    final k = _key(s);
    if (k == _lastKey) return;
    _lastKey = k;
    _scheduleUpdate();
  }

  /// A seek (position jumped away from where the last update said it would be) is a change too.
  void _onLocalPosition(PositionState p) {
    final sent = _sent;
    if (sent == null || state.isRemote || state.suspended) return;
    final client = _client;
    if (client == null) return;
    final expected = expectedPosition(sent.state, sent.positionMs, sent.serverTimeMs, client.serverNow());
    if ((p.position.inMilliseconds - expected).abs() > 2500) _scheduleUpdate();
  }

  void _hold() {
    final until = DateTime.now().add(connectCommandHold);
    if (until.isAfter(_holdUntil)) _holdUntil = until;
  }

  void _scheduleUpdate() {
    if (_throttle?.isActive ?? false) return;
    final now = DateTime.now();
    var wait = connectUpdateThrottle - now.difference(_lastSent);
    final held = _holdUntil.difference(now);
    if (held > wait) wait = held;
    if (wait <= Duration.zero) {
      _sendUpdate();
    } else {
      _throttle = Timer(wait, _sendUpdate);
    }
  }

  PlaybackState? _snapshot() {
    final p = _player;
    final s = p.state;
    final t = s.track;
    final client = _client;
    // Songs from this device's own storage can't play anywhere else: they stay private.
    if (t == null || client == null || isLocalId(t.id)) return null;
    final from = s.index < 0 ? 0 : s.index;
    return PlaybackState(
      trackId: t.id,
      state: s.playing ? PlayState.playing : PlayState.paused,
      positionMs: p.position.inMilliseconds < 0 ? 0 : p.position.inMilliseconds,
      serverTimeMs: client.serverNow(),
      queue: [
        for (final e in s.queue.skip(from > 20 ? from - 20 : 0).take(_queueSent))
          if (!isLocalId(e.track.id)) e.track.id,
      ],
      volume: s.volume.clamp(0.0, 1.0),
    );
  }

  void _sendUpdate() {
    final client = _client;
    if (client == null || !client.connected || state.suspended || state.isRemote || _loading) return;
    if (DateTime.now().isBefore(_holdUntil)) return _scheduleUpdate();
    // Another device holds playback and this one is idle: nothing to claim.
    final owner = state.playback?.deviceId;
    if (owner != null && owner != state.myDeviceId && !_player.state.playing) return;
    final st = _snapshot();
    if (st == null) return;
    if (client.send(UpdatePlaybackMsg(st))) {
      _lastSent = DateTime.now();
      _sent = st;
      state = state.copyWith(playback: st.copyWith(deviceId: state.myDeviceId), clearResume: true);
    }
  }

  // ---------- actions ----------

  /// Group sessions switch Connect off while they run.
  void setSuspended(bool on) {
    if (state.suspended == on) return;
    state = state.copyWith(suspended: on);
    _syncRemoteMode();
  }

  /// Sends [command] to the active device (or [target]).
  bool command(RemoteCommand command, {String? target}) {
    final to = target ?? state.activeId;
    final client = _client;
    if (to == null || client == null) return false;
    return client.send(CommandMsg(targetDevice: to, command: command));
  }

  /// Moves playback to [deviceId], keeping the position. False when offline.
  bool transferTo(String deviceId) {
    final client = _client;
    if (client == null || !client.connected) return false;
    if (deviceId != state.myDeviceId && !state.isRemote && _player.state.hasTrack) {
      // Make sure the server has this device's exact position first.
      final st = _snapshot();
      if (st != null) client.send(UpdatePlaybackMsg(st));
      // The pause below must not be published after the transfer (it would take playback back).
      _throttle?.cancel();
      _hold();
      unawaited(_player.pause());
    }
    return client.send(TransferMsg(deviceId));
  }

  /// Starts [tracks] at [start] on [deviceId].
  bool playOn(String deviceId, List<Track> tracks, int start) {
    final client = _client;
    if (client == null || start < 0 || start >= tracks.length) return false;
    ref.read(trackLookupProvider).remember(tracks);
    final st = PlaybackState(
      trackId: tracks[start].id,
      state: PlayState.playing,
      positionMs: 0,
      serverTimeMs: client.serverNow(),
      queue: [for (final t in tracks.take(_queueSent)) t.id],
      volume: state.playback?.volume ?? _player.state.volume,
    );
    return client.send(UpdatePlaybackMsg(st)) && client.send(TransferMsg(deviceId));
  }

  void setRemoteVolume(double v) {
    final pb = state.playback;
    if (pb != null) state = state.copyWith(playback: pb.copyWith(volume: v));
    command(RemoteVolume(v.clamp(0.0, 1.0)));
  }

  /// Remote position now (for the device sheet's progress).
  int remotePositionMs() {
    final s = state.playback;
    if (s == null) return 0;
    final p = expectedPosition(s.state, s.positionMs, s.serverTimeMs, _client?.serverNow() ?? 0);
    final d = state.remoteTrack?.durationMs ?? 0;
    return d > 0 && p > d ? d : p;
  }

  void toggleRemote() {
    final s = state.playback;
    if (s == null) return;
    final playing = s.playing;
    state = state.copyWith(
      playback: s.copyWith(
        state: playing ? PlayState.paused : PlayState.playing,
        positionMs: remotePositionMs(),
        serverTimeMs: _client?.serverNow(),
      ),
    );
    command(playing ? const RemotePause() : const RemotePlay());
  }

  void seekRemote(int ms) {
    final s = state.playback;
    if (s != null) {
      state = state.copyWith(
        playback: s.copyWith(positionMs: ms, serverTimeMs: _client?.serverNow()),
      );
    }
    command(RemoteSeek(ms < 0 ? 0 : ms));
  }

  Future<void> acceptResume() async {
    final o = state.resumeOffer;
    state = state.copyWith(clearResume: true);
    if (o == null) return;
    await _takeOver(o.state.copyWith(state: PlayState.paused));
    await _player.play();
  }

  void dismissResume() => state = state.copyWith(clearResume: true);
}

/// Player controls while another device plays.
class _ConnectRemote extends PlaybackRemote {
  _ConnectRemote(this.c);
  final ConnectController c;

  @override
  String get label => 'Playing on ${c.current.activeDevice?.name ?? 'another device'}';

  @override
  Future<void> toggle() async => c.toggleRemote();
  @override
  Future<void> play() async {
    if (!(c.current.playback?.playing ?? false)) c.toggleRemote();
  }

  @override
  Future<void> pause() async {
    if (c.current.playback?.playing ?? false) c.toggleRemote();
  }

  @override
  Future<void> next() async => c.command(const RemoteNext());
  @override
  Future<void> previous() async => c.command(const RemotePrevious());
  @override
  Future<void> seek(Duration position) async => c.seekRemote(position.inMilliseconds);

  @override
  Future<bool> playTracks(List<Track> tracks, {int start = 0, bool shuffle = false}) async {
    final id = c.current.activeId;
    if (id == null) return false;
    final list = shuffle ? ([...tracks]..shuffle()) : tracks;
    return c.playOn(id, list, shuffle ? 0 : start);
  }

  @override
  Future<bool> enqueue(List<Track> tracks) async => false;

  /// The sleep timer ran out on this device while it controls another: that one stops.
  @override
  void Function()? get sleep => () {
    if (c.current.playback?.playing ?? false) c.toggleRemote();
  };
}
