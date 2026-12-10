// Group play ("Jam" and "Listen together"): session state from the server, member actions,
// and keeping the local player in sync with the session timeline. Port of the old client's
// app/src/lib/group.svelte.ts.
//
// Sync: the server sends the timeline as (position_ms at server_time_ms) and schedules starts
// ~500 ms ahead. The local player loads the track paused and starts at the local time of T
// minus this device's output latency; every 2 s the drift loop compares the engine position
// with the expected one (clock_sync.dart driftStep): rate nudges for small drift, seeks for
// big drift. Everyone plays in Listen together; only the host plays in a Jam.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/mesic_api.dart';
import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';
import '../../../core/player/player_controller.dart';
import '../../../core/player/player_providers.dart';
import '../../../core/realtime/connect.dart';
import '../../../core/realtime/realtime_providers.dart';
import '../../../core/realtime/sync_settings.dart';
import '../../../core/router/routes.dart';
import '../../../core/shell/sidebar.dart' show sidebarPlaylistsProvider;
import '../../../core/storage/prefs.dart';
import 'group_api.dart';
import 'group_rules.dart';

/// Quick reactions offered in a session.
const groupReactions = ['🔥', '❤️', '😂', '🙌', '💃', '🤯'];

@immutable
class ChatLine {
  const ChatLine({
    required this.id,
    required this.memberId,
    required this.name,
    required this.text,
    required this.at,
    required this.mine,
  });
  final int id;
  final String memberId;
  final String name;
  final String text;

  /// Unix ms (server).
  final int at;
  final bool mine;
}

@immutable
class FloatingReaction {
  const FloatingReaction({
    required this.id,
    required this.emoji,
    required this.memberId,
    required this.name,
    required this.x,
  });
  final int id;
  final String emoji;
  final String memberId;
  final String name;

  /// Horizontal jitter (0..1) for reactions that don't come from a visible avatar.
  final double x;
}

@immutable
class GroupVote {
  const GroupVote({required this.action, required this.votes, required this.needed});
  final String action;
  final int votes;
  final int needed;
}

@immutable
class GroupSession {
  const GroupSession({
    this.code,
    this.st,
    this.memberId,
    this.shareUrl = '',
    this.chat = const [],
    this.unread = 0,
    this.reactions = const [],
    this.vote,
    this.recap,
    this.ended,
    this.tracks = const {},
    this.drift,
    this.localPaused = false,
    this.joining = false,
  });

  final String? code;
  final GroupState? st;
  final String? memberId;
  final String shareUrl;
  final List<ChatLine> chat;
  final int unread;
  final List<FloatingReaction> reactions;
  final GroupVote? vote;
  final GroupRecap? recap;

  /// End reason once the session is over for this device (the recap screen shows).
  final String? ended;
  final Map<Id, Track> tracks;

  /// Last measured drift (ms) of the local player against the group.
  final int? drift;

  /// The sleep timer silenced this device; the session goes on (Play rejoins).
  final bool localPaused;

  /// Creating or joining right now.
  final bool joining;

  bool get active => code != null && ended == null;
  bool get inSession => code != null;
  GroupMember? get me => st?.members.where((m) => m.id == memberId).firstOrNull;
  bool get isHost => me?.isHost ?? false;
  GroupMember? get host => st?.members.where((m) => m.isHost).firstOrNull;

  /// This device plays audio: everyone in Listen together, only the host in a Jam.
  bool get audible => st != null && !localPaused && (st!.mode == GroupMode.listenTogether || isHost);

  Track trackOf(GroupQueueItem i) => tracks[i.trackId] ?? stubTrack(i.trackId, i.durationMs);
  Track? get nowTrack => st?.nowPlaying == null ? null : trackOf(st!.nowPlaying!);

  GroupSession copyWith({
    GroupState? st,
    String? memberId,
    List<ChatLine>? chat,
    int? unread,
    List<FloatingReaction>? reactions,
    GroupVote? vote,
    GroupRecap? recap,
    String? ended,
    Map<Id, Track>? tracks,
    int? drift,
    bool? localPaused,
    bool? joining,
    bool clearVote = false,
  }) => GroupSession(
    code: code,
    st: st ?? this.st,
    memberId: memberId ?? this.memberId,
    shareUrl: shareUrl,
    chat: chat ?? this.chat,
    unread: unread ?? this.unread,
    reactions: reactions ?? this.reactions,
    vote: clearVote ? null : (vote ?? this.vote),
    recap: recap ?? this.recap,
    ended: ended ?? this.ended,
    tracks: tracks ?? this.tracks,
    drift: drift ?? this.drift,
    localPaused: localPaused ?? this.localPaused,
    joining: joining ?? this.joining,
  );
}

final groupProvider = NotifierProvider<GroupController, GroupSession>(GroupController.new);

/// What the local player held before the session, put back afterwards (paused).
class _LocalSnapshot {
  const _LocalSnapshot(this.tracks, this.index, this.position);
  final List<Track> tracks;
  final int index;
  final Duration position;
}

class GroupController extends Notifier<GroupSession> {
  RealtimeClient? _client;
  final _notices = StreamController<String>.broadcast();
  late final _GroupRemote _remote = _GroupRemote(this);
  String? _loadedItem;
  String _anchor = '';
  DriftState _drift = DriftState();
  Future<void> _chain = Future.value();
  Timer? _correctTimer;
  Timer? _startTimer;
  int _seq = 0;
  bool _chatOpen = false;
  String? _endedSentFor;
  StreamResolver? _savedResolver;
  bool? _savedAutoplay;
  _LocalSnapshot? _savedLocal;

  /// Short user-facing notices ("Added … to the group queue"); the social host shows toasts.
  Stream<String> get notices => _notices.stream;

  PlayerController get _player => ref.read(playerControllerProvider);

  /// The current state (for helpers outside the notifier).
  GroupSession get session => state;
  MesicApi get _api => ref.read(apiProvider);

  @override
  GroupSession build() {
    final client = ref.watch(realtimeClientProvider);
    _client = client;
    final subs = <StreamSubscription<Object?>>[
      if (client != null) client.messages.listen(_onMessage),
      _player.states.listen(_onPlayerState),
    ];
    ref.onDispose(() {
      for (final s in subs) {
        unawaited(s.cancel());
      }
      _correctTimer?.cancel();
      _startTimer?.cancel();
    });
    final saved = ref.read(sharedPreferencesProvider).getJson(PrefKeys.groupSession)?['code'];
    if (saved is String && saved.isNotEmpty && client != null) {
      Future.microtask(() => join(saved, quiet: true).catchError((Object _) => _forgetSaved()));
    }
    return const GroupSession();
  }

  // ---------- server clock helpers ----------

  int _serverNow() => _client?.serverNow() ?? DateTime.now().millisecondsSinceEpoch;
  int _localNow() => DateTime.now().millisecondsSinceEpoch;
  int _toLocal(int serverMs) => _client?.localFor(serverMs) ?? serverMs;

  /// Group position now (without this device's latency), for display.
  int positionNow() {
    final s = state.st;
    if (s == null) return 0;
    final p = expectedPosition(s.state, s.positionMs, s.serverTimeMs, _serverNow());
    final d = s.nowPlaying?.durationMs ?? 0;
    return d > 0 && p > d ? d : p;
  }

  // ---------- joining ----------

  Future<void> create({
    required GroupMode mode,
    List<Track> tracks = const [],
    PermissionPreset preset = PermissionPreset.democratic,
  }) async {
    state = state.copyWith(joining: true);
    try {
      ref.read(trackLookupProvider).remember(tracks);
      final r = await _api.createGroup(mode: mode, trackIds: [for (final t in tracks) t.id], preset: preset);
      await _enter(r);
    } finally {
      if (state.joining) state = state.copyWith(joining: false);
    }
  }

  /// Joins [code] with this account. Throws ApiException (see [groupErrorText]).
  Future<void> join(String code, {bool quiet = false}) async {
    final c = code.trim().toUpperCase();
    if (state.active && state.code == c) return;
    if (state.active) await leave();
    state = state.copyWith(joining: true);
    try {
      final r = await _api.joinGroup(c);
      await _enter(r);
    } catch (e) {
      if (!quiet) rethrow;
    } finally {
      if (state.joining) state = state.copyWith(joining: false);
    }
  }

  Future<void> _enter(GroupJoined r) async {
    _loadedItem = null;
    _anchor = '';
    _endedSentFor = null;
    _drift = DriftState();
    _chatOpen = false;
    state = GroupSession(code: r.code, memberId: r.memberId, shareUrl: r.shareUrl, st: r.state);
    unawaited(ref.read(sharedPreferencesProvider).setJson(PrefKeys.groupSession, {'code': r.code}));
    ref.read(connectProvider.notifier).setSuspended(true);

    final p = _player;
    if (_savedResolver == null) {
      final s = p.state;
      if (s.queue.isNotEmpty) {
        _savedLocal = _LocalSnapshot([for (final e in s.queue) e.track], s.index, p.position);
      }
      _savedResolver = p.resolveStreamUrl;
      _savedAutoplay = p.autoplay;
    }
    final code = r.code;
    final fallback = _savedResolver!;
    // Session URLs work for tracks other members queued; members fall back to their own access.
    p.resolveStreamUrl = (t, tier) => _api.groupStreamUrl(code, t.id, tier).catchError((Object _) => fallback(t, tier));
    p.autoplay = false;
    await p.pause();
    ref.read(playbackRemoteProvider.notifier).set(_remote);

    _correctTimer?.cancel();
    _correctTimer = Timer.periodic(const Duration(milliseconds: correctionIntervalMs), (_) => unawaited(_correct()));
    _onState(r.state);
    _client?.send(GroupJoinMsg(code));
  }

  void _forgetSaved() => unawaited(ref.read(sharedPreferencesProvider).remove(PrefKeys.groupSession));

  // ---------- incoming ----------

  void _onMessage(ServerMsg m) {
    switch (m) {
      case WelcomeMsg():
        // Back online: rejoin; the fresh state re-anchors playback.
        _anchor = '';
        if (state.active) _client?.send(GroupJoinMsg(state.code!));
      case GroupJoinedMsg(:final memberId):
        if (state.active) state = state.copyWith(memberId: memberId);
      case GroupStateMsg(state: final st):
        if (state.active && st.code == state.code) _onState(st);
      case GroupScheduledMsg():
        if (state.active) _reconcile();
      case GroupReactionMsg(:final memberId, :final emoji):
        if (!state.active) return;
        final id = ++_seq;
        final name = state.st?.members.where((x) => x.id == memberId).firstOrNull?.name ?? '';
        final r = FloatingReaction(id: id, emoji: emoji, memberId: memberId, name: name, x: math.Random().nextDouble());
        state = state.copyWith(reactions: [...state.reactions.skip(math.max(0, state.reactions.length - 24)), r]);
        Timer(const Duration(milliseconds: 2800), () {
          if (ref.mounted) state = state.copyWith(reactions: [...state.reactions.where((x) => x.id != id)]);
        });
      case GroupChatLineMsg(:final memberId, :final name, :final text, :final at):
        if (!state.active) return;
        final mine = memberId == state.memberId;
        final line = ChatLine(id: ++_seq, memberId: memberId, name: name, text: text, at: at, mine: mine);
        final chat = [...state.chat, line];
        state = state.copyWith(
          chat: chat.length > 200 ? chat.sublist(chat.length - 200) : chat,
          unread: !_chatOpen && !mine ? state.unread + 1 : state.unread,
        );
      case GroupVoteMsg(:final action, :final votes, :final needed):
        if (!state.active) return;
        final v = GroupVote(action: action, votes: votes, needed: needed);
        state = state.copyWith(vote: v);
        Timer(const Duration(seconds: 10), () {
          if (ref.mounted && identical(state.vote, v)) state = state.copyWith(clearVote: true);
        });
      case GroupRecapMsg(:final recap):
        if (state.inSession) state = state.copyWith(recap: recap);
      case GroupEndedMsg(:final reason):
        unawaited(_onEnded(reason));
      default:
        break;
    }
  }

  void _onState(GroupState st) {
    state = state.copyWith(st: st);
    final ids = {
      for (final i in [?st.nowPlaying, ...st.queue]) i.trackId,
    };
    final missing = ids.where((id) => !state.tracks.containsKey(id)).toList();
    if (missing.isNotEmpty) unawaited(_loadTracks(missing));
    _reconcile();
  }

  Future<void> _loadTracks(List<Id> ids) async {
    final code = state.code;
    if (code == null) return;
    final lookup = ref.read(trackLookupProvider);
    final got = await lookup.many(ids, via: (id) => _api.groupTrack(code, id));
    if (!ref.mounted || state.code != code || got.isEmpty) return;
    state = state.copyWith(tracks: {...state.tracks, for (final t in got) t.id: t});
  }

  /// The local track ended: tell the server (it only needs this when the duration is unknown).
  void _onPlayerState(PlayerSnapshot s) {
    final np = state.st?.nowPlaying;
    if (!state.active || !s.ended || np == null || _loadedItem != np.itemId || _endedSentFor == np.itemId) return;
    _endedSentFor = np.itemId;
    _client?.send(GroupTrackEndedMsg(np.itemId));
  }

  Future<void> _onEnded(String reason) async {
    if (state.code == null || state.ended != null) return;
    final code = state.code!;
    state = state.copyWith(ended: reason);
    _notices.add(endedText(reason));
    await _teardown();
    if (state.recap == null && reason != 'left') {
      try {
        final r = await _api.groupRecap(code);
        if (ref.mounted && state.code == code) state = state.copyWith(recap: r);
      } catch (_) {}
    }
    final recap = state.recap;
    if (recap != null) {
      final missing = recap.tracksPlayed.where((id) => !state.tracks.containsKey(id)).toSet().toList();
      final got = await ref.read(trackLookupProvider).many(missing);
      if (ref.mounted && state.code == code) {
        state = state.copyWith(tracks: {...state.tracks, for (final t in got) t.id: t});
      }
    }
  }

  Future<void> _teardown() async {
    _correctTimer?.cancel();
    _startTimer?.cancel();
    _correctTimer = null;
    _loadedItem = null;
    _anchor = '';
    _forgetSaved();
    ref.read(connectProvider.notifier).setSuspended(false);
    ref.read(playbackRemoteProvider.notifier).clear(_remote);
    final p = _player;
    if (_savedResolver != null) p.resolveStreamUrl = _savedResolver!;
    if (_savedAutoplay != null) p.autoplay = _savedAutoplay!;
    _savedResolver = null;
    _savedAutoplay = null;
    unawaited(ref.read(audioEngineProvider).setSpeed(1).catchError((Object _) {}));
    final local = _savedLocal;
    _savedLocal = null;
    if (local != null) {
      await p.playTracksAt(local.tracks, start: local.index, position: local.position, play: false);
    } else {
      await p.pause();
    }
  }

  /// Leaves (the session goes on for the others; a leaving host hands it over).
  Future<void> leave() async {
    final code = state.code;
    if (code == null) return;
    if (state.ended != null) return dismiss();
    try {
      await _api.leaveGroup(code);
    } catch (_) {}
    await _onEnded('left');
  }

  /// Host: ends the session for everyone.
  Future<void> endForEveryone() async {
    final code = state.code;
    if (code == null || !state.isHost) return;
    try {
      final recap = await _api.endGroup(code);
      if (ref.mounted) state = state.copyWith(recap: recap);
    } catch (_) {
      _send(const GroupEndMsg());
    }
    await _onEnded('ended_by_host');
  }

  /// Closes the recap screen.
  void dismiss() {
    if (state.active) return;
    state = const GroupSession();
  }

  /// Saves what was played as a playlist; returns its id.
  Future<Id> saveRecap(String name) async {
    final recap = state.recap ?? (throw StateError('no recap'));
    final r = await _api.saveGroupPlaylist(recap.code, name);
    ref.invalidate(sidebarPlaylistsProvider);
    _notices.add('Saved ${r.trackCount} songs as a playlist');
    return r.playlistId;
  }

  // ---------- actions (the server checks every one) ----------

  bool _send(ClientMsg msg) {
    final ok = _client?.send(msg) ?? false;
    if (!ok) _notices.add("You're offline. Reconnecting…");
    return ok;
  }

  void add(Track t) {
    if (!state.active) return;
    state = state.copyWith(tracks: {...state.tracks, t.id: t});
    _send(GroupAddMsg(t.id));
  }

  void addAll(List<Track> tracks) {
    for (final t in tracks.take(20)) {
      add(t);
    }
    _notices.add(
      tracks.length == 1
          ? 'Added “${tracks.first.title}” to the group queue'
          : 'Added ${math.min(20, tracks.length)} songs to the group queue',
    );
  }

  void remove(GroupQueueItem i) => _send(GroupRemoveMsg(i.itemId));
  void move(GroupQueueItem i, int toIndex) => _send(GroupMoveMsg(i.itemId, toIndex));
  void upvote(GroupQueueItem i) => _send(GroupUpvoteMsg(i.itemId));
  void react(String emoji) => _send(GroupReactMsg(emoji));
  void kick(GroupMember m) => _send(GroupKickMsg(m.id));
  void makeHost(GroupMember m) => _send(GroupPassHostMsg(m.id));
  void setLocked(bool locked) => _send(GroupLockMsg(locked));
  void setPermissions(GroupPermissions p) => _send(GroupSetPermissionsMsg(p));
  void seek(int ms) => _send(GroupSeekMsg(ms < 0 ? 0 : ms));

  void skip() {
    final st = state.st;
    if (st == null) return;
    _send(skipMode(state.me, st.permissions) == Allow.vote ? const GroupVoteSkipMsg() : const GroupNextMsg());
  }

  void togglePlay() {
    if (state.localPaused) return resumeLocal();
    _send(state.st?.state == PlayState.playing ? const GroupPauseMsg() : const GroupPlayMsg());
  }

  void sendChat(String text) {
    final t = text.trim();
    if (t.isEmpty) return;
    _send(GroupChatMsg(t.length > 500 ? t.substring(0, 500) : t));
  }

  void setChatOpen(bool open) {
    _chatOpen = open;
    if (open && state.unread > 0) state = state.copyWith(unread: 0);
  }

  /// Sleep timer: stop this device's audio only.
  void pauseLocal() {
    if (!state.active) return;
    state = state.copyWith(localPaused: true);
    _reconcile();
  }

  /// Back in sync after [pauseLocal].
  void resumeLocal() {
    state = state.copyWith(localPaused: false);
    _anchor = '';
    _reconcile();
  }

  // ---------- sync ----------

  /// Applies the session timeline to the player (serialized: loads take a while).
  void _reconcile() {
    _chain = _chain.then((_) => _apply()).catchError((Object e) {
      debugPrint('group sync: $e');
    });
  }

  int _expected() {
    final s = state.st!;
    return expectedPosition(s.state, s.positionMs, s.serverTimeMs, _serverNow());
  }

  Future<void> _apply() async {
    final st = state.st;
    if (st == null || !state.active) return;
    final p = _player;
    if (!state.audible) {
      _startTimer?.cancel();
      if (_loadedItem != null) {
        _loadedItem = null;
        _anchor = '';
        await p.pause();
      }
      return;
    }
    final np = st.nowPlaying;
    if (np == null) {
      _startTimer?.cancel();
      _loadedItem = null;
      _anchor = '';
      await p.pause();
      return;
    }
    final playing = st.state == PlayState.playing;
    // Re-anchoring (position moved to "now") keeps position − time constant: not a change.
    final key = '${np.itemId}|${st.state.name}|${playing ? st.positionMs - st.serverTimeMs : st.positionMs}';
    // Same timeline (a repeated state, or group_scheduled followed by the state): keep any
    // pending scheduled start; cancelling it here left this device silent.
    if (key == _anchor) return;
    _anchor = key;
    _startTimer?.cancel();
    final code = state.code!;
    final track =
        state.tracks[np.trackId] ??
        await ref.read(trackLookupProvider).get(np.trackId, via: (id) => _api.groupTrack(code, id)) ??
        stubTrack(np.trackId, np.durationMs);
    if (!ref.mounted || !state.active) return;
    final latency = ref.read(syncLatencyProvider);
    final fresh = np.itemId != _loadedItem || p.state.track?.id != np.trackId;
    _loadedItem = np.itemId;
    _drift = DriftState();
    await ref.read(audioEngineProvider).setSpeed(1).catchError((Object _) {});
    if (!playing) {
      if (fresh) {
        await p.playTracksAt([track], position: Duration(milliseconds: st.positionMs), play: false);
      } else {
        await p.pause();
        await p.seek(Duration(milliseconds: st.positionMs));
      }
      return;
    }
    // The engine starts `latency` ms early so the sound comes out at the group's time.
    final startLocal = _toLocal(st.serverTimeMs) - latency;
    if (startLocal > _localNow() + 30) {
      if (fresh) {
        await p.playTracksAt([track], position: Duration(milliseconds: st.positionMs), play: false);
      } else {
        await p.pause();
        await p.seek(Duration(milliseconds: st.positionMs));
      }
      final wait = startLocal - _localNow();
      _drift.settleUntil = startLocal + 1000;
      if (wait <= 0) {
        await p.seek(Duration(milliseconds: _expected() + latency));
        await p.play();
      } else {
        _startTimer = Timer(Duration(milliseconds: wait), () => unawaited(p.play()));
      }
    } else {
      // Late (joined mid-track, reconnected): jump to where the group is now.
      if (fresh) {
        await p.playTracksAt([track], position: Duration(milliseconds: _expected() + latency), play: false);
      }
      await p.seek(Duration(milliseconds: _expected() + latency));
      await p.play();
      _drift.settleUntil = _localNow() + 1000;
    }
  }

  /// Drift correction tick (every 2 s).
  Future<void> _correct() async {
    final st = state.st;
    final np = st?.nowPlaying;
    final p = _player;
    if (st == null || np == null || !state.audible || st.state != PlayState.playing) return;
    if (_loadedItem != np.itemId || !p.state.playing || p.state.buffering) return;
    if (_serverNow() < st.serverTimeMs + 300) return;
    final int latency = ref.read(syncLatencyProvider);
    final int expected = _expected() + latency;
    if (np.durationMs > 0 && expected > np.durationMs - 1000) return;
    final local = p.position.inMilliseconds;
    final step = driftStep(_drift, local, expected, _localNow());
    if (step.drift != state.drift) state = state.copyWith(drift: step.drift);
    final rate = step.setRate;
    if (rate != null) await ref.read(audioEngineProvider).setSpeed(rate).catchError((Object _) {});
    final seek = step.seek;
    if (seek != null) await p.seek(Duration(milliseconds: seek < 0 ? 0 : seek));
  }
}

/// Player controls during a session: they become group actions.
class _GroupRemote extends PlaybackRemote {
  _GroupRemote(this.g);
  final GroupController g;

  @override
  String get label => 'Group session ${g.session.code ?? ''}';
  @override
  String? get route => AppRoutes.group;

  @override
  Future<void> toggle() async => g.togglePlay();
  @override
  Future<void> play() async {
    if (g.session.localPaused) return g.resumeLocal();
    if (g.session.st?.state != PlayState.playing) g.togglePlay();
  }

  @override
  Future<void> pause() async {
    if (g.session.st?.state == PlayState.playing) g.togglePlay();
  }

  @override
  Future<void> next() async => g.skip();
  @override
  Future<void> previous() async => g.seek(0);
  @override
  Future<void> seek(Duration position) async => g.seek(position.inMilliseconds);

  @override
  Future<bool> playTracks(List<Track> tracks, {int start = 0, bool shuffle = false}) async {
    if (!g.session.active || start < 0 || start >= tracks.length) return false;
    g.addAll([tracks[start]]);
    return true;
  }

  @override
  Future<bool> enqueue(List<Track> tracks) async {
    if (!g.session.active || tracks.isEmpty) return false;
    g.addAll(tracks);
    return true;
  }

  @override
  void Function()? get sleep => g.pauseLocal;
}
