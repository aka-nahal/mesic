// `.mcache`: a downloaded track encrypted at rest, byte-compatible with the old desktop client
// (app/src-tauri/src/mcache.rs).
//
//   header  : "MCACHE" | version u8 (=1) | 0u8 | file_id [16]          (24 bytes)
//   chunk i : nonce [12] (random) | ciphertext (<= 64 KiB) | tag [16]
//   AAD     : file_id | i as u64 LE | last-chunk flag u8
//
// AES-256-GCM. Every chunk but the last holds exactly 64 KiB of plaintext; the last holds
// 0..64 KiB and is sealed with the last flag, so truncating, reordering or swapping chunks
// between files fails authentication. Any byte range decrypts by reading only its chunks.
//
// The AES key is SHA-256("mesic-mcache-v1\0" + download key), where the download key is the
// per-device secret the server hands out at check-in (kept in the OS keystore).
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart' show Mac, SecretBox, SecretBoxAuthenticationError, SecretKeyData;
import 'package:cryptography/dart.dart' show DartAesGcm;

const int mcacheChunk = 64 * 1024;
const int mcacheHeader = 24;
const int _nonceLen = 12;
const int _tagLen = 16;
const int _sealed = mcacheChunk + _nonceLen + _tagLen;
const List<int> _magic = [0x4d, 0x43, 0x41, 0x43, 0x48, 0x45]; // "MCACHE"
const int _version = 1;

final Random _rng = Random.secure();

Uint8List randomBytes(int n) => Uint8List.fromList(List<int>.generate(n, (_) => _rng.nextInt(256)));

String hexOf(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// A file isn't an mcache file, is truncated, or failed authentication (tampered / wrong key).
class McacheException implements IOException {
  const McacheException(this.message);
  final String message;
  @override
  String toString() => 'McacheException: $message';
}

/// Keys derived from the server-issued per-device download key.
class DownloadKey {
  DownloadKey._(this._aes, this.fingerprint, this._mac);

  factory DownloadKey.derive(String downloadKey) {
    final k = utf8.encode(downloadKey);
    List<int> derive(String label) => hash.sha256.convert([...utf8.encode(label), 0, ...k]).bytes;
    return DownloadKey._(
      SecretKeyData(derive('mesic-mcache-v1')),
      hexOf(derive('mesic-key-id').sublist(0, 8)),
      derive('mesic-license-mac-v1'),
    );
  }

  final SecretKeyData _aes;

  /// Short id of the key, stored next to each download to notice key changes.
  final String fingerprint;
  final List<int> _mac;

  static final DartAesGcm _gcm = DartAesGcm.with256bits();

  /// HMAC-SHA256 (hex) so local licence state can't be edited without the key.
  String sign(List<int> data) => hexOf(hash.Hmac(hash.sha256, _mac).convert(data).bytes);

  /// Constant-time check of a [sign] tag.
  bool verify(List<int> data, String tag) {
    final want = sign(data);
    if (want.length != tag.length) return false;
    var diff = 0;
    for (var i = 0; i < want.length; i++) {
      diff |= want.codeUnitAt(i) ^ tag.codeUnitAt(i);
    }
    return diff == 0;
  }

  Uint8List _seal(Uint8List nonce, List<int> plain, List<int> aad) {
    final box = _gcm.encryptSync(plain, secretKeyData: _aes, nonce: nonce, aad: aad);
    final out = Uint8List(_nonceLen + box.cipherText.length + _tagLen)
      ..setRange(0, _nonceLen, nonce)
      ..setRange(_nonceLen, _nonceLen + box.cipherText.length, box.cipherText)
      ..setRange(_nonceLen + box.cipherText.length, _nonceLen + box.cipherText.length + _tagLen, box.mac.bytes);
    return out;
  }

  Uint8List _open(Uint8List sealed, List<int> aad) {
    if (sealed.length < _nonceLen + _tagLen) throw const McacheException('truncated chunk');
    final box = SecretBox(
      Uint8List.sublistView(sealed, _nonceLen, sealed.length - _tagLen),
      nonce: Uint8List.sublistView(sealed, 0, _nonceLen),
      mac: Mac(Uint8List.sublistView(sealed, sealed.length - _tagLen)),
    );
    try {
      final out = _gcm.decryptSync(box, secretKeyData: _aes, aad: aad);
      return out is Uint8List ? out : Uint8List.fromList(out);
    } on SecretBoxAuthenticationError {
      throw const McacheException('chunk failed authentication');
    }
  }
}

Uint8List _aad(Uint8List fileId, int index, bool last) {
  final a = Uint8List(25)..setRange(0, 16, fileId);
  ByteData.sublistView(a).setUint64(16, index, Endian.little);
  a[24] = last ? 1 : 0;
  return a;
}

Uint8List _readHeader(RandomAccessFile f) {
  f.setPositionSync(0);
  final h = f.readSync(mcacheHeader);
  if (h.length != mcacheHeader) throw const McacheException('not an mcache file');
  for (var i = 0; i < _magic.length; i++) {
    if (h[i] != _magic[i]) throw const McacheException('not an mcache file');
  }
  if (h[6] != _version) throw const McacheException('unsupported mcache version');
  return Uint8List.fromList(h.sublist(8, 24));
}

/// Appends plaintext and writes sealed chunks as they fill; [finish] seals the tail.
class McacheWriter {
  McacheWriter._(this._file, this._key, this._fileId, this._index);

  /// Starts a new file at [path] (truncating any existing one).
  factory McacheWriter.create(String path, DownloadKey key) {
    final f = File(path).openSync(mode: FileMode.write);
    final id = randomBytes(16);
    f.writeFromSync([..._magic, _version, 0, ...id]);
    return McacheWriter._(f, key, id, 0);
  }

  /// Reopens a partial file, dropping any half-written chunk. Returns the writer and how many
  /// plaintext bytes it already holds (where the download resumes).
  static (McacheWriter, int) resume(String path, DownloadKey key) {
    final f = File(path).openSync(mode: FileMode.append);
    try {
      final id = _readHeader(f);
      final len = f.lengthSync();
      final index = (len - mcacheHeader) ~/ _sealed;
      f.truncateSync(mcacheHeader + index * _sealed);
      f.setPositionSync(mcacheHeader + index * _sealed);
      return (McacheWriter._(f, key, id, index), index * mcacheChunk);
    } catch (_) {
      f.closeSync();
      rethrow;
    }
  }

  final RandomAccessFile _file;
  final DownloadKey _key;
  final Uint8List _fileId;
  int _index;
  final Uint8List _buf = Uint8List(mcacheChunk);
  int _fill = 0;
  bool _closed = false;

  /// Plaintext bytes written so far (sealed + buffered).
  int get length => _index * mcacheChunk + _fill;

  void _sealChunk(Uint8List plain, {required bool last}) {
    _file.writeFromSync(_key._seal(randomBytes(_nonceLen), plain, _aad(_fileId, _index, last)));
    _index++;
  }

  void add(List<int> data) {
    var off = 0;
    while (off < data.length) {
      final n = min(mcacheChunk - _fill, data.length - off);
      _buf.setRange(_fill, _fill + n, data, off);
      _fill += n;
      off += n;
      if (_fill == mcacheChunk) {
        _sealChunk(_buf, last: false);
        _fill = 0;
      }
    }
  }

  /// Seals the final chunk, flushes and closes; returns the plaintext length.
  int finish() {
    final total = length;
    _sealChunk(Uint8List.sublistView(_buf, 0, _fill), last: true);
    _file.flushSync();
    close();
    return total;
  }

  /// Closes without sealing (an interrupted download keeps its full chunks for [resume]).
  void close() {
    if (_closed) return;
    _closed = true;
    _file.closeSync();
  }
}

/// Random-access decryption of a finished file.
class McacheReader {
  McacheReader._(this._file, this._key, this._fileId, this._chunks, this.length);

  factory McacheReader.open(String path, DownloadKey key) {
    final f = File(path).openSync();
    try {
      final id = _readHeader(f);
      final body = f.lengthSync() - mcacheHeader;
      final chunks = (body + _sealed - 1) ~/ _sealed;
      final last = body - max(0, chunks - 1) * _sealed;
      if (chunks == 0 || last < _nonceLen + _tagLen) throw const McacheException('truncated mcache file');
      final len = (chunks - 1) * mcacheChunk + last - _nonceLen - _tagLen;
      return McacheReader._(f, key, id, chunks, len);
    } catch (_) {
      f.closeSync();
      rethrow;
    }
  }

  final RandomAccessFile _file;
  final DownloadKey _key;
  final Uint8List _fileId;
  final int _chunks;

  /// Plaintext length.
  final int length;

  int get chunkCount => _chunks;

  /// Decrypts chunk [i] (plaintext bytes `i * 64 KiB ...`).
  Uint8List chunk(int i) {
    if (i < 0 || i >= _chunks) throw const McacheException('chunk out of range');
    final last = i == _chunks - 1;
    final size = last ? length - i * mcacheChunk + _nonceLen + _tagLen : _sealed;
    _file.setPositionSync(mcacheHeader + i * _sealed);
    final b = _file.readSync(size);
    if (b.length != size) throw const McacheException('truncated mcache file');
    return _key._open(b, _aad(_fileId, i, last));
  }

  /// Plaintext `start..end` (end exclusive, clamped), one decrypted slice per chunk touched.
  Iterable<Uint8List> range(int start, int end) sync* {
    end = min(end, length);
    var pos = max(0, start);
    while (pos < end) {
      final i = pos ~/ mcacheChunk;
      final c = chunk(i);
      final from = pos - i * mcacheChunk;
      final to = min(end - i * mcacheChunk, c.length);
      yield Uint8List.sublistView(c, from, to);
      pos = i * mcacheChunk + to;
    }
  }

  /// The whole plaintext (tests and small files).
  Uint8List readAll() {
    final out = BytesBuilder(copy: false);
    for (final part in range(0, length)) {
      out.add(part);
    }
    return out.takeBytes();
  }

  void close() => _file.closeSync();
}
