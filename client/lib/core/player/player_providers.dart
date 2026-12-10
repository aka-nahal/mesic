// Riverpod surface of the player. UI reads state with `ref.watch(playerProvider)` and acts
// with `ref.read(playerProvider.notifier).<action>()`; the position ticks separately in
// `playerPositionProvider` so only progress bars rebuild 5x per second.
import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/session.dart';
import '../models/models.dart';
import '../storage/prefs.dart';
import 'engine.dart';
import 'player_controller.dart';
import 'quality.dart';
import 'queue.dart';

export 'player_controller.dart' show PlayerSnapshot, PositionState;
export 'quality.dart';
export 'queue.dart' show QueueEntry, QueueRepeat;

// ---------- quality & network ----------

/// The persisted quality preferences (Wi-Fi / mobile data / downloads).
final qualityPrefsProvider = NotifierProvider<QualityPrefsNotifier, QualityPrefs>(QualityPrefsNotifier.new);

class QualityPrefsNotifier extends Notifier<QualityPrefs> {
  @override
  QualityPrefs build() => QualityPrefs.fromJson(ref.read(sharedPreferencesProvider).getJson(PrefKeys.quality));

  void set(QualityPrefs prefs) {
    state = prefs;
    unawaited(ref.read(sharedPreferencesProvider).setJson(PrefKeys.quality, prefs.toJson()));
  }

  void setWifi(TierChoice c) => set(state.copyWith(wifi: c));
  void setMobile(TierChoice c) => set(state.copyWith(mobile: c));
  void setDownload(TierChoice c) => set(state.copyWith(download: c));

  /// Sets the preference of the network type in use right now.
  void setForCurrentNetwork(TierChoice c) =>
      ref.read(networkKindProvider) == NetworkKind.mobile ? setMobile(c) : setWifi(c);
}

/// Current connection type (Wi-Fi/Ethernet → [NetworkKind.wifi], cellular → mobile).
/// Desktop platforms without a network manager report Wi-Fi.
final networkKindProvider = NotifierProvider<NetworkKindNotifier, NetworkKind>(NetworkKindNotifier.new);

class NetworkKindNotifier extends Notifier<NetworkKind> {
  @override
  NetworkKind build() {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return NetworkKind.wifi;
    // connectivity_plus talks to NetworkManager over the system bus on Linux and throws
    // uncaught async errors when there is none (containers, minimal desktops).
    if (Platform.isLinux &&
        !Platform.environment.containsKey('DBUS_SYSTEM_BUS_ADDRESS') &&
        !File('/var/run/dbus/system_bus_socket').existsSync()) {
      return NetworkKind.wifi;
    }
    final c = Connectivity();
    StreamSubscription<List<ConnectivityResult>>? sub;
    try {
      sub = c.onConnectivityChanged.listen((r) => state = classify(r), onError: (_) {});
      unawaited(c.checkConnectivity().then((r) => state = classify(r)).catchError((_) => state));
    } catch (_) {}
    ref.onDispose(() => sub?.cancel());
    return NetworkKind.wifi;
  }

  /// For tests and the developer settings: pretend to be on [kind].
  void debugSet(NetworkKind kind) => state = kind;

  static NetworkKind classify(List<ConnectivityResult> r) {
    if (r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet)) return NetworkKind.wifi;
    if (r.contains(ConnectivityResult.mobile)) return NetworkKind.mobile;
    if (r.isEmpty || r.every((x) => x == ConnectivityResult.none)) return NetworkKind.offline;
    return NetworkKind.wifi; // vpn, bluetooth, other
  }
}

// ---------- engine & controller ----------

final audioEngineProvider = Provider<AudioEngine>((ref) {
  final e = JustAudioEngine();
  ref.onDispose(e.dispose);
  return e;
});

final queueStoreProvider = Provider<QueueStore>((ref) => PrefsQueueStore(ref.read(sharedPreferencesProvider)));

/// The single PlayerController. Prefer [playerProvider]; this is for the media session and
/// for features that need the raw streams.
final playerControllerProvider = Provider<PlayerController>((ref) {
  final c = PlayerController(
    engine: ref.read(audioEngineProvider),
    resolveStreamUrl: (t, tier) => ref.read(apiProvider).streamUrl(t.id, tier),
    reportPlay: (r) => ref.read(apiProvider).reportPlay(r),
    autoplayResolver: (recent) => ref.read(apiProvider).autoplay(recent, limit: 20),
    probe: probeStream,
    store: ref.read(queueStoreProvider),
    quality: ref.read(qualityPrefsProvider),
    network: ref.read(networkKindProvider),
  );
  c.autoplay = ref.read(sharedPreferencesProvider).getBool(PrefKeys.autoplay) ?? true;
  ref.listen(qualityPrefsProvider, (_, next) => c.setQualityPrefs(next));
  ref.listen(networkKindProvider, (_, next) => c.setNetwork(next));
  ref.listen(sessionProvider.select((s) => s.isSignedIn), (was, now) {
    if (was == true && !now) unawaited(c.reset());
  });
  ref.onDispose(c.dispose);
  return c;
});

/// Playback state (queue, current track, playing, quality, ...) and actions.
final playerProvider = NotifierProvider<PlayerNotifier, PlayerSnapshot>(PlayerNotifier.new);

class PlayerNotifier extends Notifier<PlayerSnapshot> {
  PlayerController get _c => ref.read(playerControllerProvider);

  @override
  PlayerSnapshot build() {
    final c = ref.watch(playerControllerProvider);
    final sub = c.states.listen((s) => state = s);
    ref.onDispose(sub.cancel);
    return c.state;
  }

  /// Replaces the queue with [tracks] and plays [start] (or a random track when [shuffle]).
  Future<void> playTracks(List<Track> tracks, {int start = 0, bool shuffle = false}) =>
      _c.playTracks(tracks, start: start, shuffle: shuffle);
  Future<void> playNext(List<Track> tracks) => _c.playNext(tracks);
  Future<void> enqueue(List<Track> tracks) => _c.enqueue(tracks);
  Future<void> jump(int index) => _c.jump(index);
  Future<void> remove(int index) => _c.remove(index);
  void move(int from, int to) => _c.move(from, to);
  void clearUpcoming() => _c.clearUpcoming();

  Future<void> toggle() => _c.toggle();
  Future<void> play() => _c.play();
  Future<void> pause() => _c.pause();
  Future<void> next() => _c.next();
  Future<void> previous() => _c.previous();
  Future<void> seek(Duration position) => _c.seek(position);

  /// Relative seek (keyboard arrows, double-tap gestures).
  Future<void> seekBy(Duration delta) => _c.seek(_c.position + delta);
  Future<void> setVolume(double volume) => _c.setVolume(volume);
  void setShuffle(bool on) => _c.setShuffle(on);
  void toggleShuffle() => _c.toggleShuffle();
  Future<void> setRepeat(QueueRepeat mode) => _c.setRepeat(mode);
  Future<void> cycleRepeat() => _c.cycleRepeat();

  /// Quality for the current network type; swaps the stream mid-track keeping the position.
  void setTier(TierChoice choice) => ref.read(qualityPrefsProvider.notifier).setForCurrentNetwork(choice);

  void setAutoplay(bool on) {
    _c.autoplay = on;
    unawaited(ref.read(sharedPreferencesProvider).setBool(PrefKeys.autoplay, on));
  }

  bool get autoplay => _c.autoplay;
}

/// Position / buffered / duration, ticking while playing.
final playerPositionProvider = NotifierProvider<PlayerPositionNotifier, PositionState>(PlayerPositionNotifier.new);

class PlayerPositionNotifier extends Notifier<PositionState> {
  @override
  PositionState build() {
    final c = ref.watch(playerControllerProvider);
    final sub = c.positions.listen((p) => state = p);
    ref.onDispose(sub.cancel);
    return c.positionState;
  }
}

/// The current track (null when the queue is empty).
final currentTrackProvider = Provider<Track?>((ref) => ref.watch(playerProvider.select((s) => s.track)));

/// What's streaming now: tier, codec, bitrate (null with nothing loaded).
final currentQualityProvider = Provider<StreamQuality?>((ref) => ref.watch(playerProvider.select((s) => s.quality)));

// ---------- helpers ----------

class PrefsQueueStore implements QueueStore {
  PrefsQueueStore(this._prefs);
  final SharedPreferences _prefs;
  @override
  Map<String, dynamic>? load() => _prefs.getJson(PrefKeys.queue);
  @override
  Future<void> save(Map<String, dynamic> data) => _prefs.setJson(PrefKeys.queue, data);
}

final HttpClient _probeClient = HttpClient()..connectionTimeout = const Duration(seconds: 8);

/// HEAD request for an original stream's Content-Type and size.
Future<({String? mime, int? bytes})> probeStream(Uri url) async {
  final req = await _probeClient.openUrl('HEAD', url);
  final res = await req.close();
  await res.drain<void>();
  if (res.statusCode >= 400) throw HttpException('probe ${res.statusCode}', uri: url);
  return (mime: res.headers.contentType?.mimeType, bytes: res.contentLength >= 0 ? res.contentLength : null);
}
