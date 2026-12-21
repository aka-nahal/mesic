// Lights that follow the music: the phone's camera flash (Android), every RGB device OpenRGB
// controls (keyboards, mice, fans, strips, DIY builds) and WLED strips. All off by default, set
// in Settings > Appearance > Lights, and driven from one LightSignal (light_signal.dart) while
// any is on. Not on the web: it has no sockets.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/models.dart';
import '../player/player_providers.dart';
import '../realtime/sync_settings.dart';
import '../storage/prefs.dart';
import '../theme/palette.dart';
import '../visualizer/spectrum.dart';
import '../visualizer/visualizer_providers.dart';
import '../visualizer/visualizer_settings.dart';
import '../visualizer/visualizer_view.dart' show visualPlayingProvider;
import 'flash_pulse.dart';
import 'light_signal.dart';
import 'openrgb.dart';
import 'wled.dart';

export 'openrgb.dart' show OpenRgbStatus;
export 'wled.dart' show WledStatus;

const _torch = MethodChannel('mesic/torch');

/// The default OpenRGB SDK server port.
const openRgbDefaultPort = 6742;

@immutable
class LightsSettings {
  const LightsSettings({
    this.flash = false,
    this.openRgb = false,
    this.openRgbHost = '127.0.0.1',
    this.openRgbPort = openRgbDefaultPort,
    this.wled = false,
    this.wledAddresses = const [],
  });

  /// Android: the camera flash pulses on the beat.
  final bool flash;

  /// OpenRGB's SDK server: every device it controls.
  final bool openRgb;
  final String openRgbHost;
  final int openRgbPort;

  /// WLED strips, by address ("192.168.1.40", "wled-desk.local").
  final bool wled;
  final List<String> wledAddresses;

  bool get any => flash || openRgb || (wled && wledAddresses.isNotEmpty);

  LightsSettings copyWith({
    bool? flash,
    bool? openRgb,
    String? openRgbHost,
    int? openRgbPort,
    bool? wled,
    List<String>? wledAddresses,
  }) => LightsSettings(
    flash: flash ?? this.flash,
    openRgb: openRgb ?? this.openRgb,
    openRgbHost: openRgbHost ?? this.openRgbHost,
    openRgbPort: openRgbPort ?? this.openRgbPort,
    wled: wled ?? this.wled,
    wledAddresses: wledAddresses ?? this.wledAddresses,
  );

  Map<String, dynamic> toJson() => {
    'flash': flash,
    'openRgb': openRgb,
    'openRgbHost': openRgbHost,
    'openRgbPort': openRgbPort,
    'wled': wled,
    'wledAddresses': wledAddresses,
  };

  factory LightsSettings.fromJson(Map<String, dynamic>? j) => j == null
      ? const LightsSettings()
      : LightsSettings(
          flash: j['flash'] == true,
          openRgb: j['openRgb'] == true,
          openRgbHost: (j['openRgbHost'] as String?)?.trim().isNotEmpty == true
              ? (j['openRgbHost'] as String).trim()
              : '127.0.0.1',
          openRgbPort: (j['openRgbPort'] as num?)?.toInt() ?? openRgbDefaultPort,
          wled: j['wled'] == true,
          wledAddresses: [
            for (final a in (j['wledAddresses'] as List?) ?? const [])
              if (a is String && a.trim().isNotEmpty) a.trim(),
          ],
        );

  @override
  bool operator ==(Object other) =>
      other is LightsSettings &&
      other.flash == flash &&
      other.openRgb == openRgb &&
      other.openRgbHost == openRgbHost &&
      other.openRgbPort == openRgbPort &&
      other.wled == wled &&
      listEquals(other.wledAddresses, wledAddresses);

  @override
  int get hashCode => Object.hash(flash, openRgb, openRgbHost, openRgbPort, wled, Object.hashAll(wledAddresses));
}

final lightsSettingsProvider = NotifierProvider<LightsSettingsNotifier, LightsSettings>(LightsSettingsNotifier.new);

class LightsSettingsNotifier extends Notifier<LightsSettings> {
  @override
  LightsSettings build() => LightsSettings.fromJson(ref.read(sharedPreferencesProvider).getJson(PrefKeys.lights));

  void _set(LightsSettings s) {
    if (s == state) return;
    state = s;
    unawaited(ref.read(sharedPreferencesProvider).setJson(PrefKeys.lights, s.toJson()));
  }

  void setFlash(bool on) => _set(state.copyWith(flash: on));
  void setOpenRgb(bool on) => _set(state.copyWith(openRgb: on));
  void setOpenRgbServer(String host, int port) =>
      _set(state.copyWith(openRgbHost: host.trim().isEmpty ? '127.0.0.1' : host.trim(), openRgbPort: port));
  void setWled(bool on) => _set(state.copyWith(wled: on));

  void addWled(String address) {
    final a = address.trim();
    if (a.isEmpty || state.wledAddresses.contains(a)) return;
    _set(state.copyWith(wled: true, wledAddresses: [...state.wledAddresses, a]));
  }

  void removeWled(String address) =>
      _set(state.copyWith(wledAddresses: [...state.wledAddresses.where((a) => a != address)]));
}

/// The flash's brightness steps: 0 = no flash (or not Android), 1 = on/off only.
final torchLevelsProvider = FutureProvider<int>((ref) async {
  if (kIsWeb || !Platform.isAndroid) return 0;
  try {
    return await _torch.invokeMethod<int>('levels') ?? 0;
  } catch (_) {
    return 0;
  }
});

/// How OpenRGB is doing (null: off or not tried yet).
final openRgbStatusProvider = NotifierProvider<_Status<OpenRgbStatus?>, OpenRgbStatus?>(() => _Status(null));

/// How each WLED strip is doing, by address.
final wledStatusProvider = NotifierProvider<WledStatusNotifier, Map<String, WledStatus>>(WledStatusNotifier.new);

class WledStatusNotifier extends Notifier<Map<String, WledStatus>> {
  @override
  Map<String, WledStatus> build() => const {};

  void put(String address, WledStatus s) => state = {...state, address: s};
}

class _Status<T> extends Notifier<T> {
  _Status(this._initial);
  final T _initial;

  @override
  T build() => _initial;

  void set(T v) => state = v;
}

/// The camera flash: a short pulse per beat (flash_pulse.dart).
class FlashSink implements LightSink {
  FlashSink({required this.levels, required this.send});

  final int levels;
  final Future<void> Function(int level) send;
  final pulse = FlashPulse();
  int _sent = 0;

  @override
  void frame(LightFrame f) {
    pulse.tick(f.dt, beat: f.beat, strength: 0.4 + 0.6 * f.engine.level);
    _out(pulse.output(levels));
  }

  @override
  void rest() {
    pulse.reset();
    _out(0);
  }

  @override
  void dispose() => rest();

  void _out(int level) {
    if (level == _sent) return;
    _sent = level;
    unawaited(send(level).catchError((Object _) {}));
  }
}

/// Listened to from main() for the whole run: drives the lights that are on.
final lightsProvider = Provider<void>((ref) {
  if (kIsWeb) return;
  final s = ref.watch(lightsSettingsProvider);
  if (!s.any) return;
  final levels = s.flash ? (ref.watch(torchLevelsProvider).value ?? 0) : 0;

  final sinks = <LightSink>[
    if (levels > 0) FlashSink(levels: levels, send: (l) => _torch.invokeMethod<void>('set', l)),
    if (s.openRgb)
      OpenRgbSink(
        host: s.openRgbHost,
        port: s.openRgbPort,
        onStatus: (st) => ref.read(openRgbStatusProvider.notifier).set(st),
      ),
    if (s.wled)
      for (final a in s.wledAddresses)
        WledSink(
          a,
          onStatus: (st) {
            final n = ref.read(wledStatusProvider.notifier);
            n.put(a, st);
          },
        ),
  ];
  if (sinks.isEmpty) return;
  final signal = LightSignal(
    sinks: sinks,
    osCalm: () => PlatformDispatcher.instance.accessibilityFeatures.disableAnimations,
  );
  ref.onDispose(signal.dispose);

  ref.listen(visualizerSettingsProvider.select((v) => v.calm), (_, c) => signal.calm = c, fireImmediately: true);
  ref.listen(syncLatencyProvider, (_, ms) => signal.latency = ms / 1000, fireImmediately: true);
  ref.listen(playerProvider.select((p) => p.speed), (_, v) => signal.speed = v, fireImmediately: true);
  ref.listen(visualPlayingProvider, (_, playing) {
    signal.setPlaying(playing, ref.read(playerPositionProvider));
  }, fireImmediately: true);
  ref.listen(playerPositionProvider, (_, p) => signal.position(p), fireImmediately: true);

  ProviderSubscription<AsyncValue<SpectrumData?>>? spectrum;
  ProviderSubscription<AsyncValue<ArtworkPalette>>? palette;
  var first = true;
  ref.listen(currentTrackProvider.select((t) => (t?.id, t?.coverId)), (_, (Id?, String?) t) {
    final (id, cover) = t;
    spectrum?.close();
    spectrum = null;
    signal.setTrack(id);
    if (id != null) {
      spectrum = ref.listen(spectrumProvider(id), (_, v) {
        if (v is AsyncData<SpectrumData?>) signal.setData(id, v.value);
      }, fireImmediately: true);
    }
    palette?.close();
    final immediate = first;
    first = false;
    palette = ref.listen(artworkPaletteProvider(cover), (_, v) {
      if (v.hasValue) signal.setColors(v.value!.visualColors(), immediate: immediate);
    }, fireImmediately: true);
  }, fireImmediately: true);
  ref.onDispose(() {
    spectrum?.close();
    palette?.close();
  });
});
