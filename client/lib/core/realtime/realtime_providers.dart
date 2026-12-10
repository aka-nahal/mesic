// Riverpod surface of the realtime socket: one [RealtimeClient] per signed-in session, its
// connection state (status, device id, clock offset) and a typed message stream.
//
//   ref.watch(realtimeStateProvider)            // RealtimeState (status, clockKnown, ...)
//   ref.read(realtimeClientProvider)?.send(...)  // ClientMsg
//   ref.listen(realtimeMessagesProvider, ...)    // AsyncValue<ServerMsg>
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../models/models.dart';
import 'protocol.dart';
import 'realtime_client.dart';

export 'clock_sync.dart';
export 'protocol.dart';
export 'realtime_client.dart' show RealtimeClient, RealtimeState, RealtimeStatus, WsConnector, WsSocket;

/// Whether the app opens the socket at all (off in widget tests unless overridden).
final realtimeEnabledProvider = Provider<bool>(
  (ref) => kIsWeb ? false : !Platform.environment.containsKey('FLUTTER_TEST'),
);

/// How sockets are opened; tests override it with a scripted server.
final wsConnectorProvider = Provider<WsConnector>((ref) => ioWsConnector);

/// "linux", "android", ... sent in Hello and shown in other devices' pickers.
String realtimePlatform() => kIsWeb ? 'web' : Platform.operatingSystem;

/// The socket of the signed-in session, or of a guest's pass (null while signed out or
/// disabled). Started on first read; the app shell keeps it alive.
final realtimeClientProvider = Provider<RealtimeClient?>((ref) {
  final api = ref.watch(sessionProvider.select((s) => s.api));
  if (api == null || !ref.watch(realtimeEnabledProvider)) return null;
  final guest = ref.read(sessionProvider).isGuest;
  final client = RealtimeClient(
    // `me` first: refreshes an expired access token before it goes into the URL. A guest
    // pass can't be refreshed (and has no `me`): it is valid until its session ends.
    url: () async {
      if (!guest) await api.me();
      return api.wsUrl();
    },
    connector: ref.read(wsConnectorProvider),
    deviceName: SessionController.deviceName(),
    platform: realtimePlatform(),
  );
  client.start();
  ref.onDispose(client.dispose);
  return client;
});

/// Connection status, this device's id and the clock offset.
final realtimeStateProvider = NotifierProvider<RealtimeStateNotifier, RealtimeState>(RealtimeStateNotifier.new);

class RealtimeStateNotifier extends Notifier<RealtimeState> {
  @override
  RealtimeState build() {
    final client = ref.watch(realtimeClientProvider);
    if (client == null) return const RealtimeState();
    final sub = client.states.listen((s) => state = s);
    ref.onDispose(sub.cancel);
    return client.state;
  }
}

/// Every server message (as a stream: listen, don't watch, in widgets).
final realtimeMessagesProvider = StreamProvider<ServerMsg>((ref) {
  final client = ref.watch(realtimeClientProvider);
  return client?.messages ?? const Stream.empty();
});

/// Track metadata by id, cached for the session (Connect queues, group queues, recaps).
final trackLookupProvider = Provider<TrackLookup>((ref) {
  ref.watch(sessionProvider.select((s) => s.api));
  return TrackLookup((id) => ref.read(apiProvider).track(id));
});

class TrackLookup {
  TrackLookup(this._fetch);
  final Future<Track> Function(Id id) _fetch;
  final Map<Id, Track> _known = {};
  final Map<Id, Future<Track?>> _pending = {};

  Track? peek(Id id) => _known[id];

  void remember(Iterable<Track> tracks) {
    for (final t in tracks) {
      _known[t.id] = t;
    }
  }

  /// The track, or null when it can't be loaded. [via] overrides the fetch (group sessions).
  Future<Track?> get(Id id, {Future<Track> Function(Id id)? via}) {
    final k = _known[id];
    if (k != null) return SynchronousFuture(k);
    return _pending[id] ??= (via ?? _fetch)(id)
        .then<Track?>((t) {
          _known[id] = t;
          return t;
        })
        .catchError((Object _) => null)
        // A block body: `=> _pending.remove(id)` would return this very future, and whenComplete
        // waits for a returned future, so the lookup would never finish.
        .whenComplete(() {
          _pending.remove(id);
        });
  }

  /// Many tracks, six requests at a time, in order (missing ones dropped).
  Future<List<Track>> many(List<Id> ids, {Future<Track> Function(Id id)? via}) async {
    final out = List<Track?>.filled(ids.length, null);
    var next = 0;
    Future<void> worker() async {
      while (next < ids.length) {
        final i = next++;
        out[i] = await get(ids[i], via: via);
      }
    }

    await Future.wait([for (var i = 0; i < 6 && i < ids.length; i++) worker()]);
    return [for (final t in out) ?t];
  }
}

/// Placeholder while metadata loads.
Track stubTrack(Id id, [int durationMs = 0]) =>
    Track(id: id, title: 'Loading…', artistId: 0, artist: '', albumId: 0, album: '', durationMs: durationMs);
