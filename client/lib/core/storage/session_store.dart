// Persists the signed-in session (server + token pair). Secure storage first (Keystore,
// Keychain, libsecret, DPAPI); when the platform store is unavailable (e.g. Linux without a
// keyring daemon) it falls back to a private file in the app support directory.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';

@immutable
class StoredSession {
  const StoredSession({required this.server, required this.tokens});
  final Uri server;
  final TokenPair tokens;

  Map<String, dynamic> toJson() => {'server': server.toString(), 'tokens': tokens.toJson()};

  static StoredSession? fromJson(Object? j) {
    if (j is! Map) return null;
    final server = Uri.tryParse(j['server']?.toString() ?? '');
    final tokens = j['tokens'];
    if (server == null || !server.hasScheme || tokens is! Map) return null;
    final t = TokenPair.fromJson(tokens.cast<String, dynamic>());
    if (t.refreshToken.isEmpty) return null;
    return StoredSession(server: server, tokens: t);
  }
}

abstract interface class SessionStore {
  Future<StoredSession?> read();
  Future<void> write(StoredSession session);
  Future<void> clear();
}

/// In-memory store (tests).
class MemorySessionStore implements SessionStore {
  MemorySessionStore([this.value]);
  StoredSession? value;
  @override
  Future<StoredSession?> read() async => value;
  @override
  Future<void> write(StoredSession session) async => value = session;
  @override
  Future<void> clear() async => value = null;
}

class SecureSessionStore implements SessionStore {
  SecureSessionStore({FlutterSecureStorage? storage}) : _secure = storage ?? const FlutterSecureStorage();

  static const _key = 'mesic.session';
  final FlutterSecureStorage _secure;
  bool _secureBroken = false;
  Future<bool>? _usable;

  /// On Linux the keyring plugin aborts the process (an uncaught native exception) when no
  /// Secret Service is running, so only touch it after D-Bus confirms one exists.
  Future<bool> _secureUsable() => _usable ??= () async {
    if (!Platform.isLinux) return true;
    if (Platform.environment['DBUS_SESSION_BUS_ADDRESS'] == null) return false;
    DBusClient? client;
    try {
      client = DBusClient.session();
      final names = await client.listNames().timeout(const Duration(seconds: 2));
      if (names.contains(_secretService)) return true;
      final activatable = await client.listActivatableNames().timeout(const Duration(seconds: 2));
      return activatable.contains(_secretService);
    } catch (_) {
      return false;
    } finally {
      unawaited(client?.close());
    }
  }();

  static const _secretService = 'org.freedesktop.secrets';

  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File('${dir.path}${Platform.pathSeparator}session.json');
  }

  @override
  Future<StoredSession?> read() async {
    String? raw;
    if (!_secureBroken && await _secureUsable()) {
      try {
        raw = await _secure.read(key: _key);
      } catch (e) {
        _secureBroken = true;
        debugPrint('Secure storage unavailable ($e); using the app-private file store.');
      }
    }
    if (raw == null) {
      try {
        final f = await _file();
        if (await f.exists()) raw = await f.readAsString();
      } catch (_) {}
    }
    if (raw == null) return null;
    try {
      return StoredSession.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(StoredSession session) async {
    final raw = jsonEncode(session.toJson());
    if (!_secureBroken && await _secureUsable()) {
      try {
        await _secure.write(key: _key, value: raw);
        await _deleteFile();
        return;
      } catch (e) {
        _secureBroken = true;
        debugPrint('Secure storage unavailable ($e); using the app-private file store.');
      }
    }
    final f = await _file();
    await f.writeAsString(raw, flush: true);
    if (Platform.isLinux || Platform.isMacOS) {
      try {
        await Process.run('chmod', ['600', f.path]);
      } catch (_) {}
    }
  }

  @override
  Future<void> clear() async {
    if (!_secureBroken && await _secureUsable()) {
      try {
        await _secure.delete(key: _key);
      } catch (_) {
        _secureBroken = true;
      }
    }
    await _deleteFile();
  }

  Future<void> _deleteFile() async {
    try {
      final f = await _file();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
