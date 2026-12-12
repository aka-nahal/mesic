// Discord Rich Presence: the activity sent for a song, the cover rule, the IPC frames and the
// client against a fake Discord app, and the status following the player.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/platform/discord_presence.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../features/app_smoke_test.dart' show fakeServer;
import '../helpers.dart';

/// Plays the Discord app's side: answers the handshake, each command, and can ping first.
class _FakeDiscord implements DiscordConnection {
  _FakeDiscord({this.refuse = false, this.pingFirst = false});
  final bool refuse;
  bool pingFirst;
  final _out = BytesBuilder();
  Completer<void>? _more;
  final sent = <(int, Map<String, dynamic>)>[];
  bool closed = false;

  void _reply(int op, Map<String, Object?> body) {
    _out.add(encodeDiscordFrame(op, body));
    _more?.complete();
    _more = null;
  }

  @override
  Future<void> write(Uint8List bytes) async {
    final head = ByteData.sublistView(bytes);
    final op = head.getUint32(0, Endian.little);
    final body = jsonDecode(utf8.decode(bytes.sublist(8))) as Map<String, dynamic>;
    sent.add((op, body));
    if (op == DiscordOp.handshake) {
      refuse
          ? _reply(DiscordOp.close, {'code': 4000, 'message': 'Invalid Client ID'})
          : _reply(DiscordOp.frame, {'cmd': 'DISPATCH', 'evt': 'READY'});
    } else if (op == DiscordOp.frame) {
      if (pingFirst) {
        pingFirst = false;
        _reply(DiscordOp.ping, {'n': 1});
      }
      _reply(DiscordOp.frame, {'cmd': body['cmd'], 'evt': null, 'nonce': body['nonce']});
    }
  }

  @override
  Future<Uint8List> read(int n) async {
    while (_out.length < n) {
      await (_more ??= Completer<void>()).future;
    }
    final all = _out.takeBytes();
    if (all.length > n) _out.add(Uint8List.sublistView(all, n));
    return Uint8List.sublistView(all, 0, n);
  }

  @override
  Future<void> close() async => closed = true;

  List<Map<String, dynamic>> get commands => [
    for (final (op, b) in sent)
      if (op == DiscordOp.frame) b,
  ];
}

void main() {
  final now = DateTime.utc(2026, 12, 12, 10);
  final song = Track.fromJson({...trackJson(3), 'title': 'Glass Rivers', 'artist': 'Low Lanterns', 'album': 'Tides'});

  group('activity', () {
    test('listening to the song, with its times', () {
      final a = discordActivityFor(song, playing: true, position: const Duration(seconds: 30), now: now)!;
      expect(a['type'], 2);
      expect(a['details'], 'Glass Rivers');
      expect(a['state'], 'Low Lanterns');
      final start = now.millisecondsSinceEpoch - 30000;
      expect(a['timestamps'], {'start': start, 'end': start + song.durationMs});
      expect(a['assets'], {'large_image': 'mesic', 'large_text': 'Tides'});
    });

    test('paused or nothing playing clears it', () {
      expect(discordActivityFor(song, playing: false, position: Duration.zero, now: now), isNull);
      expect(discordActivityFor(null, playing: true, position: Duration.zero, now: now), isNull);
    });

    test('text fits Discord: at least 2 and at most 128 characters', () {
      final t = Track.fromJson({...trackJson(4), 'title': 'X', 'artist': 'A' * 200});
      final a = discordActivityFor(t, playing: true, position: Duration.zero, now: now)!;
      expect((a['details']! as String).length, 2);
      expect((a['state']! as String).length, 128);
    });

    test('covers only from a public HTTPS server, never for songs on this device', () {
      Uri url(String id) => Uri.parse('https://music.example.com/api/v1/covers/$id?size=512');
      final cover = discordCoverFor(song, server: Uri.parse('https://music.example.com/'), coverUrl: url);
      expect(cover, isNotNull);
      final a = discordActivityFor(song, playing: true, position: Duration.zero, now: now, cover: cover)!;
      expect((a['assets']! as Map)['large_image'], cover.toString());
      expect(discordCoverFor(song, server: Uri.parse('http://music.example.com/'), coverUrl: url), isNull);
      expect(discordCoverFor(song, server: Uri.parse('https://192.168.1.5/'), coverUrl: url), isNull);
      expect(discordCoverFor(song, server: Uri.parse('https://nas.local/'), coverUrl: url), isNull);
      final local = Track.fromJson({...trackJson(-5), 'cover_id': 'local:/music/a.flac'});
      expect(discordCoverFor(local, server: Uri.parse('https://music.example.com/'), coverUrl: url), isNull);
    });
  });

  test('frames: op and length, little endian, then JSON', () {
    final f = encodeDiscordFrame(DiscordOp.handshake, {'v': 1});
    final h = ByteData.sublistView(f);
    expect(h.getUint32(0, Endian.little), 0);
    expect(h.getUint32(4, Endian.little), f.length - 8);
    expect(utf8.decode(f.sublist(8)), '{"v":1}');
  });

  test('socket paths: runtime dir first, Flatpak and Snap too; numbered pipes on Windows', () {
    final unix = discordIpcPaths(windows: false, env: {'XDG_RUNTIME_DIR': '/run/user/1000/'});
    expect(unix.first, '/run/user/1000/discord-ipc-0');
    expect(unix, contains('/run/user/1000/app/com.discordapp.Discord/discord-ipc-0'));
    expect(unix, contains('/tmp/snap.discord/discord-ipc-3'));
    expect(discordIpcPaths(windows: true, env: {}).first, r'\\.\pipe\discord-ipc-0');
  });

  group('client', () {
    test('handshakes once, sets and clears the status, answers pings', () async {
      final d = _FakeDiscord(pingFirst: true);
      var opened = 0;
      final rpc = DiscordRpc(
        '123',
        processId: 42,
        connect: () async {
          opened++;
          return d;
        },
      );
      expect(await rpc.setActivity({'type': 2, 'details': 'Hi'}), isTrue);
      expect(await rpc.setActivity(null), isTrue);
      expect(opened, 1);
      expect(d.sent.first.$1, DiscordOp.handshake);
      expect(d.sent.first.$2, {'v': 1, 'client_id': '123'});
      expect(d.sent.where((s) => s.$1 == DiscordOp.pong), hasLength(1));
      expect(d.commands.map((c) => (c['args'] as Map)['activity']), [
        {'type': 2, 'details': 'Hi'},
        null,
      ]);
      expect((d.commands.first['args'] as Map)['pid'], 42);
      await rpc.close();
      expect(d.closed, isTrue);
    });

    test('no Discord running, or a refused id: false, and it tries again next time', () async {
      final rpc = DiscordRpc('1', connect: () async => null);
      expect(await rpc.setActivity({'type': 2}), isFalse);
      final refused = _FakeDiscord(refuse: true);
      final rpc2 = DiscordRpc('bad', connect: () async => refused);
      expect(await rpc2.setActivity({'type': 2}), isFalse);
      expect(rpc2.connected, isFalse);
      expect(refused.closed, isTrue);
    });
  });

  testWidgets('the status follows the player while the setting is on', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setJson(PrefKeys.discord, const DiscordPrefs(enabled: true, appId: '99').toJson());
    final d = _FakeDiscord();
    const channel = MethodChannel('mesic/window');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async => null);
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
        initialSessionProvider.overrideWithValue(
          StoredSession(server: Uri.parse('http://music.test/'), tokens: TokenPair.fromJson(tokensJson())),
        ),
        apiFactoryProvider.overrideWithValue(
          ({required server, tokens, onTokens, onSessionExpired}) => MesicApi(
            server: server,
            tokens: tokens,
            onTokens: onTokens,
            onSessionExpired: onSessionExpired,
            adapter: fakeServer(),
          ),
        ),
        audioEngineProvider.overrideWithValue(FakeEngine()),
        discordConnectorProvider.overrideWithValue(() async => d),
      ],
      retry: (_, _) => null,
    );
    addTearDown(c.dispose);
    c.listen(discordPresenceProvider, (_, _) {});

    Future<void> wait([int seconds = 6]) async {
      for (var i = 0; i < seconds * 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
    }

    await wait(1);
    expect(d.sent, isEmpty, reason: 'nothing playing: Discord is not even contacted');

    unawaited(c.read(playerProvider.notifier).playTracks([track(1), track(2)]));
    await wait();
    final shown = d.commands.last['args'] as Map;
    expect((shown['activity'] as Map)['details'], 'Track 1');

    unawaited(c.read(playerProvider.notifier).pause());
    await wait();
    expect((d.commands.last['args'] as Map)['activity'], isNull, reason: 'paused clears the status');

    c.read(discordPrefsProvider.notifier).set(const DiscordPrefs(appId: '99'));
    await wait(1);
    expect(d.closed, isTrue, reason: 'turning it off disconnects');
  });
}
