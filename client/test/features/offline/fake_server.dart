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

Uint8List sample(int n, [int seed = 0]) => Uint8List.fromList(List<int>.generate(n, (i) => (i * 31 + seed) % 251));

class FakeServer implements OfflineBackend {
  final Map<int, Uint8List> audio = {};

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

  @override
  Future<FetchResponse> fetch(Uri url, {int from = 0}) async {
    if (networkDown) throw const SocketException('Connection refused');
    final id = int.parse(url.pathSegments.last);
    final data = audio[id]!;
    ranges.add(from);
    if (failStatus != null) {
      return FetchResponse(status: failStatus!, body: const Stream.empty());
    }
    final ranged = from > 0 && !ignoreRange;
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
      contentType: 'audio/mp4',
      contentLength: data.length - start,
      contentRange: ranged ? 'bytes $start-${data.length - 1}/${data.length}' : null,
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
