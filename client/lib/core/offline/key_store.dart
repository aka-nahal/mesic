// Where the per-device download key lives (port of app/src-tauri/src/keystore.rs).
//
// The OS keystore first (Android Keystore-backed EncryptedSharedPreferences, Keychain, Secret
// Service, DPAPI) through flutter_secure_storage. Without one (Linux with no keyring daemon),
// the key is AES-GCM-wrapped with a random device secret kept in the app's private folder:
// that only keeps it out of plain files, anyone who can read the folder can unwrap it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart' show Mac, SecretBox, SecretKeyData;
import 'package:cryptography/dart.dart' show DartAesGcm;
import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'mcache.dart';

abstract interface class DeviceKeyStore {
  /// Every stored key, the OS keystore's first. Normally one; a stale keystore entry can sit
  /// next to a newer wrapped-file key, so the caller picks the one the server issued last.
  Future<List<String>> candidates();
  Future<void> set(String key);
  Future<void> delete();
}

/// In memory (tests).
class MemoryKeyStore implements DeviceKeyStore {
  MemoryKeyStore([this.value]);
  String? value;
  @override
  Future<List<String>> candidates() async => [?value];
  @override
  Future<void> set(String key) async => value = key;
  @override
  Future<void> delete() async => value = null;
}

/// Of the stored keys, the one with fingerprint [want] (the key the server issued last);
/// otherwise the first.
String? pickKey(List<String> candidates, String? want, String Function(String) fingerprint) {
  if (candidates.isEmpty) return null;
  final i = want == null ? -1 : candidates.indexWhere((k) => fingerprint(k) == want);
  return candidates[i < 0 ? 0 : i];
}

/// The OS keystore with the wrapped-file fallback in [dir] (the app-private data folder).
class SecureKeyStore implements DeviceKeyStore {
  SecureKeyStore(this.dir, {FlutterSecureStorage? storage, this.useOs = true})
    : _secure = storage ?? const FlutterSecureStorage();

  final Directory dir;
  final bool useOs;
  final FlutterSecureStorage _secure;
  static const _account = 'mesic.download-key';
  bool _broken = false;
  Future<bool>? _usable;

  File get _secretFile => File('${dir.path}${Platform.pathSeparator}device.secret');
  File get _wrappedFile => File('${dir.path}${Platform.pathSeparator}dlkey.bin');

  /// On Linux the keyring plugin aborts the process when no Secret Service runs, so only touch
  /// it after D-Bus confirms one exists.
  Future<bool> _osUsable() => _usable ??= () async {
    if (!useOs || _broken) return false;
    if (!Platform.isLinux) return true;
    if (Platform.environment['DBUS_SESSION_BUS_ADDRESS'] == null) return false;
    DBusClient? client;
    try {
      client = DBusClient.session();
      const svc = 'org.freedesktop.secrets';
      if ((await client.listNames().timeout(const Duration(seconds: 2))).contains(svc)) return true;
      return (await client.listActivatableNames().timeout(const Duration(seconds: 2))).contains(svc);
    } catch (_) {
      return false;
    } finally {
      unawaited(client?.close());
    }
  }();

  @override
  Future<List<String>> candidates() async {
    final out = <String>[];
    if (await _osUsable()) {
      try {
        final k = await _secure.read(key: _account);
        if (k != null && k.isNotEmpty) out.add(k);
      } catch (e) {
        _broken = true;
        debugPrint('Download key: secure storage unavailable ($e)');
      }
    }
    final f = await _fileKey();
    if (f != null && !out.contains(f)) out.add(f);
    return out;
  }

  Future<String?> _fileKey() async {
    try {
      if (!await _secretFile.exists() || !await _wrappedFile.exists()) return null;
      final secret = await _secretFile.readAsBytes();
      final blob = await _wrappedFile.readAsBytes();
      if (blob.length < 12 + 16 || secret.length != 32) return null;
      final plain = DartAesGcm.with256bits().decryptSync(
        SecretBox(
          Uint8List.sublistView(blob, 12, blob.length - 16),
          nonce: Uint8List.sublistView(blob, 0, 12),
          mac: Mac(Uint8List.sublistView(blob, blob.length - 16)),
        ),
        secretKeyData: SecretKeyData(secret),
      );
      return utf8.decode(plain);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> set(String key) async {
    if (await _osUsable()) {
      try {
        await _secure.write(key: _account, value: key);
        await _deleteFile(_wrappedFile);
        return;
      } catch (e) {
        _broken = true;
        debugPrint('Download key: secure storage unavailable ($e); using the wrapped-file fallback');
        try {
          await _secure.delete(key: _account); // an older key left there would shadow the new one
        } catch (_) {}
      }
    }
    await dir.create(recursive: true);
    var secret = await _secretFile.exists() ? await _secretFile.readAsBytes() : Uint8List(0);
    if (secret.length != 32) {
      secret = randomBytes(32);
      await _writePrivate(_secretFile, secret);
    }
    final nonce = randomBytes(12);
    final box = DartAesGcm.with256bits().encryptSync(
      utf8.encode(key),
      secretKeyData: SecretKeyData(secret),
      nonce: nonce,
    );
    await _writePrivate(_wrappedFile, [...nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  @override
  Future<void> delete() async {
    if (await _osUsable()) {
      try {
        await _secure.delete(key: _account);
      } catch (_) {}
    }
    await _deleteFile(_wrappedFile);
  }

  static Future<void> _deleteFile(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// Writes a file only this user can read (0600 on Unix).
  static Future<void> _writePrivate(File f, List<int> data) async {
    if (!Platform.isWindows && !await f.exists()) {
      await f.create(recursive: true);
      try {
        await Process.run('chmod', ['600', f.path]);
      } catch (_) {}
    }
    await f.writeAsBytes(data, flush: true);
  }
}
