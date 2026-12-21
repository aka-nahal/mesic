// WLED (kno.wled.ge): the firmware most DIY LED strips run on an ESP8266/ESP32. It takes
// colours over UDP ("realtime", port 21324), so a phone or a computer on the same Wi-Fi drives
// it with nothing else running. Each packet says how long to hold it (2 s): when the music
// stops, the strip goes back to its own effect by itself.
//
// The strip's length comes from its JSON API (/json/info: leds.count). Up to 490 LEDs go in one
// DRGB packet; longer strips are sent in DNRGB pieces of 489.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'light_render.dart';
import 'light_signal.dart';

/// Realtime packets for [rgb] (3 bytes per LED), holding for [timeout] seconds.
@visibleForTesting
List<Uint8List> wledPackets(Uint8List rgb, {int timeout = 2}) {
  final leds = rgb.length ~/ 3;
  if (leds <= 490) {
    return [
      Uint8List(2 + leds * 3)
        ..[0] =
            2 // DRGB
        ..[1] = timeout
        ..setAll(2, rgb.sublist(0, leds * 3)),
    ];
  }
  final out = <Uint8List>[];
  for (var start = 0; start < leds; start += 489) {
    final n = (leds - start).clamp(0, 489);
    out.add(
      Uint8List(4 + n * 3)
        ..[0] =
            4 // DNRGB
        ..[1] = timeout
        ..[2] = start >> 8
        ..[3] = start & 0xff
        ..setAll(4, rgb.sublist(start * 3, (start + n) * 3)),
    );
  }
  return out;
}

/// "192.168.1.40", "wled-kitchen.local:8080" → host and HTTP port.
(String, int) _hostPort(String s) {
  final t = s.trim().replaceFirst(RegExp(r'^https?://'), '').replaceFirst(RegExp(r'/.*$'), '');
  final i = t.lastIndexOf(':');
  if (i > 0 && !t.contains(']')) {
    final p = int.tryParse(t.substring(i + 1));
    if (p != null) return (t.substring(0, i), p);
  }
  return (t, 80);
}

/// Status of one strip for Settings.
class WledStatus {
  const WledStatus({required this.address, this.name, this.leds = 0, this.error});
  final String address;
  final String? name;
  final int leds;
  final String? error;
  bool get ok => error == null && leds > 0;
}

/// One WLED strip following the music.
class WledSink implements LightSink {
  WledSink(this.address, {this.onStatus, this.retryEvery = const Duration(seconds: 15)}) {
    unawaited(_setup());
  }

  final String address;
  final void Function(WledStatus)? onStatus;
  final Duration retryEvery;

  RawDatagramSocket? _socket;
  InternetAddress? _to;
  int _port = 21324;
  Uint8List? _rgb;
  List<LightZone> _zones = const [];
  bool _disposed = false;
  Timer? _retry;

  Future<void> _setup() async {
    if (_disposed) return;
    final (host, httpPort) = _hostPort(address);
    try {
      final http = HttpClient()..connectionTimeout = const Duration(seconds: 3);
      final Map<String, dynamic> info;
      try {
        final req = await http.getUrl(Uri(scheme: 'http', host: host, port: httpPort, path: '/json/info'));
        final res = await req.close().timeout(const Duration(seconds: 4));
        info = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
      } finally {
        http.close(force: true);
      }
      final leds = ((info['leds'] as Map?)?['count'] as num?)?.toInt() ?? 0;
      if (leds <= 0) throw const FormatException('no LEDs');
      _port = (info['udpport'] as num?)?.toInt() ?? 21324;
      final addrs = await InternetAddress.lookup(host);
      _to = addrs.firstWhere((a) => a.type == InternetAddressType.IPv4, orElse: () => addrs.first);
      _socket ??= await RawDatagramSocket.bind(
        _to!.type == InternetAddressType.IPv6 ? InternetAddress.anyIPv6 : InternetAddress.anyIPv4,
        0,
      );
      if (_disposed) {
        _socket?.close();
        return;
      }
      _rgb = Uint8List(leds * 3);
      _zones = [LightZone(kind: LightZoneKind.linear, start: 0, count: leds)];
      onStatus?.call(WledStatus(address: address, name: info['name'] as String?, leds: leds));
    } catch (e) {
      if (_disposed) return;
      onStatus?.call(WledStatus(address: address, error: "Can't reach WLED at $address."));
      _retry = Timer(retryEvery, () => unawaited(_setup()));
    }
  }

  @override
  void frame(LightFrame f) {
    final s = _socket, to = _to, rgb = _rgb;
    if (s == null || to == null || rgb == null) return;
    renderLights(f, _zones, rgb);
    for (final p in wledPackets(rgb)) {
      s.send(p, to, _port);
    }
  }

  /// Nothing to do: WLED returns to its own effect when the packets stop.
  @override
  void rest() {}

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    _socket?.close();
  }
}
