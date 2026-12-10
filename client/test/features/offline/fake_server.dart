// A scriptable Mesic server for the download engine tests: stream URLs, Range-capable audio,
// check-in, likes and plays, with knobs for failures and stalls.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:mesic/core/api/api_error.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/offline/download_manager.dart';

import '../../helpers.dart';

/// [n] bytes shaped like a whole MP4 (ftyp, moov, then mdat to the end) so the engine's
/// container check accepts it; the payload is a pattern seeded by [seed].
Uint8List sample(int n, [int seed = 0]) {
  final b = Uint8List.fromList(List<int>.generate(n, (i) => (i * 31 + seed) % 251));
  if (n < 48) return b;
  void box(int at, int size, String type) {
    ByteData.sublistView(b).setUint32(at, size);
    b.setRange(at + 4, at + 8, type.codeUnits);
  }

  box(0, 16, 'ftyp');
  box(16, 16, 'moov');
  box(32, n - 32, 'mdat');
  return b;
}

/// A fragmented MP4 as a live transcode streams it (ftyp, moov, then moof/mdat pairs): a
/// different byte layout of the same track than [sample].
Uint8List liveSample(int n, [int seed = 0]) {
  final b = Uint8List.fromList(List<int>.generate(n, (i) => (i * 17 + seed) % 241));
  void box(int at, int size, String type) {
    ByteData.sublistView(b).setUint32(at, size);
    b.setRange(at + 4, at + 8, type.codeUnits);
  }

  box(0, 16, 'ftyp');
  box(16, 16, 'moov');
  var at = 32;
  while (at < n) {
    final rest = n - at;
    final frag = rest < 80000 ? rest : 40000;
    box(at, 16, 'moof');
    box(at + 16, frag - 16, 'mdat');
    at += frag;
  }
  return b;
}

class FakeServer implements OfflineBackend {
  final Map<int, Uint8List> audio = {};

  /// Tracks still being transcoded for the first time: they stream [live] bytes as they are
  /// encoded (200, no length, no ETag, no ranges) until [finishTranscode].
  final Map<int, Uint8List> live = {};

  /// Per-track representation version (the ETag changes when the file is rebuilt).
  final Map<int, int> version = {};

  /// A server that answers Range with 206 whatever If-Range says.
  bool ignoreIfRange = false;
  final List<String?> ifRanges = [];
  String contentType = 'audio/mp4';

  // check-in
  String downloadKey = 'KEY';
  bool allowed = true;
  int days = 30;
  Object? checkinError;
  int checkins = 0;

  // streaming
  bool networkDown = false;
  int? failStatus;
  bool ignoreRange = false;

  /// The first fetch of each track errors with a dropped connection after this many bytes.
  int? dropAt;
  final Set<int> _dropped = {};

  /// While set, every fetch stalls after its first chunk until completed.
  Completer<void>? gate;
  int chunk = 16 * 1024;
  final List<int> ranges = [];
  final List<String> tiers = [];
  int _open = 0;
  int maxConcurrent = 0;

  // likes / plays
  final List<String> received = [];
  Object? actionError;
  List<Track> likedTracks = [];

  void _down() {
    if (networkDown) throw const NetworkException("Can't reach the server.");
  }

  @override
  Future<DeviceCheckin> checkin() async {
    _down();
    if (checkinError != null) throw checkinError!;
    checkins++;
    return DeviceCheckin(
      deviceId: 'dev',
      downloadKey: downloadKey,
      downloadsAllowed: allowed,
      checkinIntervalDays: days,
      serverTime: 0,
    );
  }

  @override
  Future<StreamUrl> streamUrl(Id trackId, Tier tier) async {
    _down();
    tiers.add(tier.wire);
    if (!audio.containsKey(trackId)) throw const NotFoundException();
    return StreamUrl(url: 'http://fake/stream/$trackId?tier=${tier.wire}', expiresAt: 1 << 40);
  }

  String etagOf(int id) => '"${audio[id]!.length.toRadixString(16)}-v${version[id] ?? 1}"';

  /// The first-time transcode of [id] finished: from now on the cached file is served.
  void finishTranscode(int id) => live.remove(id);

  @override
  Future<FetchResponse> fetch(Uri url, {int from = 0, String? ifRange}) async {
    if (networkDown) throw const SocketException('Connection refused');
    final id = int.parse(url.pathSegments.last);
    final transcoding = live.containsKey(id);
    final data = transcoding ? live[id]! : audio[id]!;
    ranges.add(from);
    ifRanges.add(ifRange);
    if (failStatus != null) {
      return FetchResponse(status: failStatus!, body: const Stream.empty());
    }
    final stale = ifRange != null && !ignoreIfRange && !transcoding && ifRange != etagOf(id);
    final ranged = from > 0 && !ignoreRange && !transcoding && !stale;
    if (ranged && from >= data.length) {
      return FetchResponse(status: 416, body: const Stream.empty(), contentRange: 'bytes */${data.length}');
    }
    final start = ranged ? from : 0;
    final ctl = StreamController<List<int>>();
    var aborted = false;
    final drop = dropAt != null && _dropped.add(id) ? dropAt : null;
    Future<void> produce() async {
      _open++;
      maxConcurrent = max(maxConcurrent, _open);
      try {
        for (var i = start; i < data.length; i += chunk) {
          if (aborted || ctl.isClosed) return;
          final end = min(data.length, i + chunk);
          if (drop != null && end >= drop) {
            ctl.add(data.sublist(i, max(i, drop)));
            ctl.addError(const SocketException('Connection reset by peer'));
            return;
          }
          ctl.add(data.sublist(i, end));
          await Future<void>.delayed(Duration.zero);
          final g = gate;
          if (g != null && i == start) await g.future;
        }
      } finally {
        _open--;
        if (!ctl.isClosed) await ctl.close();
      }
    }

    unawaited(produce());
    return FetchResponse(
      status: ranged ? 206 : 200,
      body: ctl.stream,
      contentType: contentType,
      contentLength: transcoding ? null : data.length - start,
      contentRange: ranged ? 'bytes $start-${data.length - 1}/${data.length}' : null,
      etag: transcoding ? null : etagOf(id),
      acceptRanges: transcoding ? 'none' : 'bytes',
      abort: () {
        aborted = true;
        if (!ctl.isClosed) {
          ctl.addError(const SocketException('aborted'));
          unawaited(ctl.close());
        }
      },
    );
  }

  @override
  Future<void> setLiked(Id trackId, bool liked) async {
    _down();
    if (actionError != null) throw actionError!;
    received.add('like $trackId $liked');
  }

  @override
  Future<void> reportPlay(PlayReport report) async {
    _down();
    if (actionError != null) throw actionError!;
    received.add('play ${report.trackId} ${report.listenedMs}');
  }

  @override
  Future<List<Track>> liked() async {
    _down();
    return likedTracks;
  }

  /// Adds track [id] with [size] bytes of audio and returns its metadata.
  Track add(int id, int size, {int albumId = 1}) {
    audio[id] = sample(size, id);
    return Track.fromJson(trackJson(id, albumId: albumId));
  }
}
