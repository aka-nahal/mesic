// Discord Rich Presence: "Listening to <song> by <artist>" on your Discord profile while
// Mesic plays on this computer. Talks to the Discord desktop app over its local IPC socket
// (a Unix socket on Linux and macOS, a named pipe on Windows); nothing goes through
// Discord's servers from here, and nothing is sent while the setting is off.
//
// Discord shows the name of a "Discord application" next to the status. The release builds
// carry one (`--dart-define=DISCORD_CLIENT_ID=...`); without it, paste the Application ID
// of one you made at discord.com/developers/applications (named "Mesic", with an art asset
// called "mesic") in Settings.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../models/models.dart';
import '../player/player_providers.dart';
import '../storage/prefs.dart';
import 'desktop_window.dart';

/// The application id built in (empty when the build has none).
const discordBuiltInAppId = String.fromEnvironment('DISCORD_CLIENT_ID');

@immutable
class DiscordPrefs {
  const DiscordPrefs({this.enabled = false, this.appId = '', this.covers = false});

  /// Show what's playing on Discord.
  final bool enabled;

  /// A pasted Application ID; empty uses [discordBuiltInAppId].
  final String appId;

  /// Send the cover's link so Discord can show it (the server must be reachable over HTTPS).
  final bool covers;

  /// The id to connect with ('' when there is none).
  String get effectiveAppId => appId.trim().isNotEmpty ? appId.trim() : discordBuiltInAppId;

  DiscordPrefs copyWith({bool? enabled, String? appId, bool? covers}) =>
      DiscordPrefs(enabled: enabled ?? this.enabled, appId: appId ?? this.appId, covers: covers ?? this.covers);

  Map<String, dynamic> toJson() => {'enabled': enabled, 'app_id': appId, 'covers': covers};

  factory DiscordPrefs.fromJson(Map<String, dynamic>? j) => DiscordPrefs(
    enabled: j?['enabled'] == true,
    appId: j?['app_id'] is String ? j!['app_id'] as String : '',
    covers: j?['covers'] == true,
  );

  @override
  bool operator ==(Object other) =>
      other is DiscordPrefs && other.enabled == enabled && other.appId == appId && other.covers == covers;

  @override
  int get hashCode => Object.hash(enabled, appId, covers);
}

final discordPrefsProvider = NotifierProvider<DiscordPrefsNotifier, DiscordPrefs>(DiscordPrefsNotifier.new);

class DiscordPrefsNotifier extends Notifier<DiscordPrefs> {
  @override
  DiscordPrefs build() => DiscordPrefs.fromJson(ref.read(sharedPreferencesProvider).getJson(PrefKeys.discord));

  void set(DiscordPrefs next) {
    state = next;
    unawaited(ref.read(sharedPreferencesProvider).setJson(PrefKeys.discord, next.toJson()));
  }
}

// ---- What Discord is told ----

/// Discord wants 2–128 characters in each text line.
String _line(String s) {
  final t = s.trim();
  if (t.length > 128) return '${t.substring(0, 127)}…';
  return t.length < 2 ? t.padRight(2, ' ') : t;
}

/// The activity for [track] (null clears the status: nothing playing, or paused).
Map<String, Object?>? discordActivityFor(
  Track? track, {
  required bool playing,
  required Duration position,
  required DateTime now,
  Uri? cover,
}) {
  if (track == null || !playing) return null;
  final start = now.millisecondsSinceEpoch - position.inMilliseconds;
  return {
    'type': 2, // "Listening to"
    'details': _line(track.title),
    'state': _line(track.artist.isEmpty ? 'Unknown artist' : track.artist),
    if (track.durationMs > 0) 'timestamps': {'start': start, 'end': start + track.durationMs},
    'assets': {
      'large_image': cover?.toString() ?? 'mesic',
      if (track.album.isNotEmpty) 'large_text': _line(track.album),
      if (cover != null) ...{'small_image': 'mesic', 'small_text': 'Mesic'},
    },
  };
}

/// The cover link to show, only for server songs on an HTTPS server (Discord fetches it from
/// the internet; a LAN address would show nothing and only leak the address).
Uri? discordCoverFor(Track track, {required Uri? server, required Uri Function(String id) coverUrl}) {
  final id = track.coverId;
  if (id == null || isLocalId(track.id) || server == null || server.scheme != 'https') return null;
  final host = server.host;
  if (host == 'localhost' || host.endsWith('.local') || InternetAddress.tryParse(host) != null) return null;
  return coverUrl(id);
}

// ---- The IPC protocol: [op u32 LE][length u32 LE][JSON] ----

abstract final class DiscordOp {
  static const handshake = 0, frame = 1, close = 2, ping = 3, pong = 4;
}

Uint8List encodeDiscordFrame(int op, Map<String, Object?> body) {
  final json = utf8.encode(jsonEncode(body));
  final out = Uint8List(8 + json.length);
  ByteData.sublistView(out)
    ..setUint32(0, op, Endian.little)
    ..setUint32(4, json.length, Endian.little);
  out.setRange(8, out.length, json);
  return out;
}

/// One open connection to the Discord app.
abstract class DiscordConnection {
  Future<void> write(Uint8List bytes);

  /// Exactly [n] bytes (throws when the connection closes first).
  Future<Uint8List> read(int n);
  Future<void> close();
}

/// Opens a connection to the running Discord app, or null when none is running.
typedef DiscordConnector = Future<DiscordConnection?> Function();

/// The places Discord (also Flatpak and Snap Discord) puts its socket.
@visibleForTesting
List<String> discordIpcPaths({required bool windows, required Map<String, String> env}) {
  if (windows) {
    return [for (var i = 0; i < 10; i++) '\\\\.\\pipe\\discord-ipc-$i'];
  }
  final dirs = <String>{
    for (final k in ['XDG_RUNTIME_DIR', 'TMPDIR', 'TMP', 'TEMP'])
      if (env[k] case final v? when v.isNotEmpty) v.endsWith('/') ? v.substring(0, v.length - 1) : v,
    '/tmp',
  };
  return [
    for (final d in dirs)
      for (final sub in ['', 'app/com.discordapp.Discord/', 'snap.discord/', '.flatpak/dev.vencord.Vesktop/xdg-run/'])
        for (var i = 0; i < 10; i++) '$d/${sub}discord-ipc-$i',
  ];
}

Future<DiscordConnection?> connectDiscordApp() async {
  final windows = Platform.isWindows;
  for (final path in discordIpcPaths(windows: windows, env: Platform.environment)) {
    try {
      if (windows) {
        final pipe = _PipeConnection.open(path);
        if (pipe != null) return pipe;
        continue;
      }
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.unixDomainSock) continue;
      final s = await Socket.connect(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
      ).timeout(const Duration(seconds: 2));
      return _SocketConnection(s);
    } catch (_) {
      // Stale socket or no permission: try the next one.
    }
  }
  return null;
}

class _SocketConnection implements DiscordConnection {
  _SocketConnection(this._socket) {
    _sub = _socket.listen(
      (data) {
        _buffer.add(data);
        _wake();
      },
      onError: (Object _) => _done(),
      onDone: _done,
    );
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _sub;
  final _buffer = BytesBuilder();
  Completer<void>? _waiting;
  bool _closed = false;

  void _wake() {
    final w = _waiting;
    _waiting = null;
    w?.complete();
  }

  void _done() {
    _closed = true;
    _wake();
  }

  @override
  Future<void> write(Uint8List bytes) async {
    _socket.add(bytes);
    await _socket.flush();
  }

  @override
  Future<Uint8List> read(int n) async {
    while (_buffer.length < n) {
      if (_closed) throw const SocketException('Discord closed the connection');
      await (_waiting ??= Completer<void>()).future;
    }
    final all = _buffer.takeBytes();
    if (all.length > n) _buffer.add(Uint8List.sublistView(all, n));
    return Uint8List.sublistView(all, 0, n);
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _sub.cancel();
    _socket.destroy();
  }
}

/// Windows: the named pipe through kernel32. Reads poll PeekNamedPipe so a quiet Discord
/// never blocks the UI thread.
class _PipeConnection implements DiscordConnection {
  _PipeConnection._(this._handle);
  final int _handle;
  bool _closed = false;

  static final _k32 = ffi.DynamicLibrary.open('kernel32.dll');
  static final _createFile = _k32
      .lookupFunction<
        ffi.IntPtr Function(
          ffi.Pointer<Utf16>,
          ffi.Uint32,
          ffi.Uint32,
          ffi.Pointer<ffi.Void>,
          ffi.Uint32,
          ffi.Uint32,
          ffi.IntPtr,
        ),
        int Function(ffi.Pointer<Utf16>, int, int, ffi.Pointer<ffi.Void>, int, int, int)
      >('CreateFileW');
  static final _readFile = _k32
      .lookupFunction<
        ffi.Int32 Function(
          ffi.IntPtr,
          ffi.Pointer<ffi.Uint8>,
          ffi.Uint32,
          ffi.Pointer<ffi.Uint32>,
          ffi.Pointer<ffi.Void>,
        ),
        int Function(int, ffi.Pointer<ffi.Uint8>, int, ffi.Pointer<ffi.Uint32>, ffi.Pointer<ffi.Void>)
      >('ReadFile');
  static final _writeFile = _k32
      .lookupFunction<
        ffi.Int32 Function(
          ffi.IntPtr,
          ffi.Pointer<ffi.Uint8>,
          ffi.Uint32,
          ffi.Pointer<ffi.Uint32>,
          ffi.Pointer<ffi.Void>,
        ),
        int Function(int, ffi.Pointer<ffi.Uint8>, int, ffi.Pointer<ffi.Uint32>, ffi.Pointer<ffi.Void>)
      >('WriteFile');
  static final _peek = _k32
      .lookupFunction<
        ffi.Int32 Function(
          ffi.IntPtr,
          ffi.Pointer<ffi.Void>,
          ffi.Uint32,
          ffi.Pointer<ffi.Uint32>,
          ffi.Pointer<ffi.Uint32>,
          ffi.Pointer<ffi.Uint32>,
        ),
        int Function(
          int,
          ffi.Pointer<ffi.Void>,
          int,
          ffi.Pointer<ffi.Uint32>,
          ffi.Pointer<ffi.Uint32>,
          ffi.Pointer<ffi.Uint32>,
        )
      >('PeekNamedPipe');
  static final _closeHandle = _k32.lookupFunction<ffi.Int32 Function(ffi.IntPtr), int Function(int)>('CloseHandle');

  static const _genericRead = 0x80000000, _genericWrite = 0x40000000, _openExisting = 3;

  /// null when no Discord listens on [path].
  static _PipeConnection? open(String path) {
    final name = path.toNativeUtf16();
    try {
      final h = _createFile(name, _genericRead | _genericWrite, 0, ffi.nullptr, _openExisting, 0, 0);
      return h == -1 || h == 0 ? null : _PipeConnection._(h);
    } finally {
      calloc.free(name);
    }
  }

  @override
  Future<void> write(Uint8List bytes) async {
    if (_closed) throw const FileSystemException('Discord pipe closed');
    final buf = calloc<ffi.Uint8>(bytes.length);
    final done = calloc<ffi.Uint32>();
    try {
      buf.asTypedList(bytes.length).setAll(0, bytes);
      if (_writeFile(_handle, buf, bytes.length, done, ffi.nullptr) == 0 || done.value != bytes.length) {
        throw const FileSystemException('Discord pipe write failed');
      }
    } finally {
      calloc
        ..free(buf)
        ..free(done);
    }
  }

  @override
  Future<Uint8List> read(int n) async {
    final out = BytesBuilder();
    final avail = calloc<ffi.Uint32>();
    final got = calloc<ffi.Uint32>();
    final buf = calloc<ffi.Uint8>(n == 0 ? 1 : n);
    try {
      final give = DateTime.now().add(const Duration(seconds: 5));
      while (out.length < n) {
        if (_closed) throw const FileSystemException('Discord pipe closed');
        if (_peek(_handle, ffi.nullptr, 0, ffi.nullptr, avail, ffi.nullptr) == 0) {
          throw const FileSystemException('Discord closed the connection');
        }
        if (avail.value == 0) {
          if (DateTime.now().isAfter(give)) throw TimeoutException('Discord did not answer');
          await Future<void>.delayed(const Duration(milliseconds: 20));
          continue;
        }
        final want = math.min(n - out.length, avail.value);
        if (_readFile(_handle, buf, want, got, ffi.nullptr) == 0) {
          throw const FileSystemException('Discord pipe read failed');
        }
        out.add(Uint8List.fromList(buf.asTypedList(got.value)));
      }
      return out.takeBytes();
    } finally {
      calloc
        ..free(avail)
        ..free(got)
        ..free(buf);
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _closeHandle(_handle);
  }
}

/// A Rich Presence client: connects when there is something to say, one message at a time,
/// and drops the connection on any error (the next update tries again).
class DiscordRpc {
  DiscordRpc(this.appId, {DiscordConnector? connect, int? processId})
    : _connect = connect ?? connectDiscordApp,
      _pid = processId ?? pid;

  final String appId;
  final DiscordConnector _connect;
  final int _pid;
  DiscordConnection? _conn;
  Future<void> _turn = Future.value();
  int _nonce = 0;

  bool get connected => _conn != null;

  /// Shows [activity], or clears the status with null. false when Discord isn't running or
  /// refused it.
  Future<bool> setActivity(Map<String, Object?>? activity) {
    final done = Completer<bool>();
    _turn = _turn.then((_) async => done.complete(await _send(activity)));
    return done.future;
  }

  Future<bool> _send(Map<String, Object?>? activity) async {
    try {
      final c = _conn ?? await _open();
      if (c == null) return false;
      await c.write(
        encodeDiscordFrame(DiscordOp.frame, {
          'cmd': 'SET_ACTIVITY',
          'args': {'pid': _pid, 'activity': activity},
          'nonce': '${++_nonce}',
        }),
      );
      final reply = await _readFrame(c);
      if (reply['evt'] == 'ERROR') {
        debugPrint('Discord refused the status: ${reply['data']}');
        return false;
      }
      return true;
    } catch (e) {
      debugPrint('Discord status: $e');
      await _drop();
      return false;
    }
  }

  Future<DiscordConnection?> _open() async {
    final c = await _connect();
    if (c == null) return null;
    _conn = c;
    await c.write(encodeDiscordFrame(DiscordOp.handshake, {'v': 1, 'client_id': appId}));
    final ready = await _readFrame(c); // throws on a refused handshake
    if (ready['evt'] != 'READY') throw StateError('unexpected handshake reply: $ready');
    return c;
  }

  /// The next message, answering pings on the way.
  Future<Map<String, Object?>> _readFrame(DiscordConnection c) async {
    while (true) {
      final head = ByteData.sublistView(await c.read(8));
      final op = head.getUint32(0, Endian.little);
      final len = head.getUint32(4, Endian.little);
      if (len > 1 << 20) throw StateError('oversized message from Discord');
      final body = jsonDecode(utf8.decode(await c.read(len)));
      final map = body is Map<String, Object?> ? body : <String, Object?>{};
      switch (op) {
        case DiscordOp.ping:
          await c.write(encodeDiscordFrame(DiscordOp.pong, map));
        case DiscordOp.close:
          throw StateError('Discord closed: ${map['message'] ?? map}');
        case DiscordOp.frame:
          return map;
        default:
          break; // pong or unknown: ignore
      }
    }
  }

  Future<void> _drop() async {
    final c = _conn;
    _conn = null;
    try {
      await c?.close();
    } catch (_) {}
  }

  /// Clears the status and disconnects.
  Future<void> close() async {
    if (_conn != null) await setActivity(null);
    await _turn;
    await _drop();
  }
}

// ---- Keeping it in step with the player ----

/// Overridden in tests.
final discordConnectorProvider = Provider<DiscordConnector>((ref) => connectDiscordApp);

/// Keeps the Discord status in step while the setting is on (desktop only; read once from
/// main.dart). Updates are spaced out: Discord takes about five per 20 seconds.
final discordPresenceProvider = Provider<void>((ref) {
  final prefs = ref.watch(discordPrefsProvider);
  final id = prefs.effectiveAppId;
  if (!prefs.enabled || id.isEmpty) return;
  final p = _Presence(ref, DiscordRpc(id, connect: ref.watch(discordConnectorProvider)), covers: prefs.covers);
  ref.onDispose(p.dispose);
  p.start();
});

class _Presence {
  _Presence(this._ref, this._rpc, {required this.covers});
  final Ref _ref;
  final DiscordRpc _rpc;
  final bool covers;

  static const _gap = Duration(seconds: 4);
  static const _retry = Duration(seconds: 30);

  final _subs = <ProviderSubscription<Object?>>[];
  Timer? _timer;
  DateTime? _lastSent;
  Map<String, Object?>? _sent;
  bool _sentOnce = false;
  bool _disposed = false;

  void start() {
    _subs
      ..add(_ref.listen(playerProvider.select((s) => (s.track, s.playing)), (_, _) => _schedule()))
      ..add(_ref.listen(playerPositionProvider, (_, _) => _checkSeek()));
    _schedule();
  }

  Map<String, Object?>? _wanted() {
    final s = _ref.read(playerProvider);
    final t = s.track;
    final api = _ref.read(sessionProvider).api;
    return discordActivityFor(
      t,
      playing: s.playing,
      position: _ref.read(playerPositionProvider).position,
      now: DateTime.now(),
      cover: t == null || !covers || api == null
          ? null
          : discordCoverFor(t, server: api.server, coverUrl: (id) => api.coverUrl(id, size: 512)),
    );
  }

  /// A seek moves the start time; resend when it is off by more than a few seconds.
  void _checkSeek() {
    final sentStart = (_sent?['timestamps'] as Map?)?['start'] as int?;
    final want = (_wanted()?['timestamps'] as Map?)?['start'] as int?;
    if (sentStart != null && want != null && (sentStart - want).abs() > 3000) _schedule();
  }

  void _schedule([Duration? after]) {
    if (_disposed) return;
    _timer?.cancel();
    final since = _lastSent == null ? _gap : DateTime.now().difference(_lastSent!);
    final wait = after ?? (since >= _gap ? const Duration(milliseconds: 300) : _gap - since);
    _timer = Timer(wait, () => unawaited(_flush()));
  }

  Future<void> _flush() async {
    if (_disposed) return;
    final want = _wanted();
    if (_sentOnce && mapEquals(_stripTime(want), _stripTime(_sent)) && !_movedStart(want)) return;
    // Nothing to clear when Discord was never told anything.
    if (want == null && !_rpc.connected) {
      _sent = null;
      _sentOnce = true;
      return;
    }
    _lastSent = DateTime.now();
    final ok = await _rpc.setActivity(want);
    if (_disposed) return;
    if (ok) {
      _sent = want;
      _sentOnce = true;
    } else {
      _sentOnce = false;
      if (want != null) _schedule(_retry); // Discord not running yet: look again later
    }
  }

  bool _movedStart(Map<String, Object?>? want) {
    final a = (want?['timestamps'] as Map?)?['start'] as int?;
    final b = (_sent?['timestamps'] as Map?)?['start'] as int?;
    return a != null && b != null && (a - b).abs() > 3000;
  }

  static Map<String, Object?>? _stripTime(Map<String, Object?>? a) => a == null ? null : ({...a}..remove('timestamps'));

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    for (final s in _subs) {
      s.close();
    }
    unawaited(_rpc.close());
  }
}

/// Whether the Discord setting is offered (desktop apps; Discord has no IPC on phones).
bool get discordPresenceSupported => isDesktopWindow;
