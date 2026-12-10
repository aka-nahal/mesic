// Quality model: per-network tier preferences, the tier resolution policy, and what is
// actually playing (tier, codec, bitrate). Pure Dart; the selector UI builds on this.
import 'package:flutter/foundation.dart';

import '../models/models.dart';

/// The connection type that decides which preference applies.
enum NetworkKind {
  /// Wi-Fi, Ethernet, VPN over those, or unknown (desktop): unmetered.
  wifi,

  /// Cellular data (metered).
  mobile,

  /// No connection at all.
  offline;

  String get label => switch (this) {
    NetworkKind.wifi => 'Wi-Fi',
    NetworkKind.mobile => 'Mobile data',
    NetworkKind.offline => 'Offline',
  };
}

/// The user's quality preferences: one choice for Wi-Fi, one for mobile data, one for downloads.
@immutable
class QualityPrefs {
  const QualityPrefs({this.wifi = TierChoice.auto, this.mobile = TierChoice.auto, this.download = TierChoice.high});

  final TierChoice wifi;
  final TierChoice mobile;
  final TierChoice download;

  TierChoice forNetwork(NetworkKind n) => n == NetworkKind.mobile ? mobile : wifi;

  QualityPrefs copyWith({TierChoice? wifi, TierChoice? mobile, TierChoice? download}) =>
      QualityPrefs(wifi: wifi ?? this.wifi, mobile: mobile ?? this.mobile, download: download ?? this.download);

  Map<String, dynamic> toJson() => {'wifi': wifi.name, 'mobile': mobile.name, 'download': download.name};

  factory QualityPrefs.fromJson(Map<String, dynamic>? j) => j == null
      ? const QualityPrefs()
      : QualityPrefs(
          wifi: TierChoice.parse(j['wifi']),
          mobile: TierChoice.parse(j['mobile']),
          download: TierChoice.parse(j['download'], TierChoice.high),
        );

  @override
  bool operator ==(Object other) =>
      other is QualityPrefs && other.wifi == wifi && other.mobile == mobile && other.download == download;

  @override
  int get hashCode => Object.hash(wifi, mobile, download);
}

/// What `Auto` means on each network.
Tier autoTier(NetworkKind network) => network == NetworkKind.mobile ? Tier.normal : Tier.high;

/// The tier to stream with [choice] on [network]. [originalAllowed] is false once the server
/// refused `original` (admin setting): it then falls back to [Tier.high].
Tier resolveTier(TierChoice choice, NetworkKind network, {bool originalAllowed = true}) {
  final t = choice.tier ?? autoTier(network);
  return t == Tier.original && !originalAllowed ? Tier.high : t;
}

/// The tier to stream right now under [prefs].
Tier resolveStreamTier(QualityPrefs prefs, NetworkKind network, {bool originalAllowed = true}) =>
    resolveTier(prefs.forNetwork(network), network, originalAllowed: originalAllowed);

/// The tier downloads are stored in (`Auto` = High).
Tier resolveDownloadTier(QualityPrefs prefs, {bool originalAllowed = true}) =>
    resolveTier(prefs.download, NetworkKind.wifi, originalAllowed: originalAllowed);

/// What is actually playing: shown by the quality chip and the selector.
@immutable
class StreamQuality {
  const StreamQuality({
    required this.tier,
    required this.choice,
    required this.network,
    required this.codec,
    this.kbps,
    this.estimated = false,
    this.fellBack = false,
  });

  /// The tier of the stream that plays.
  final Tier tier;

  /// The preference that produced it (Auto or a fixed tier).
  final TierChoice choice;
  final NetworkKind network;

  /// "AAC", "FLAC", "MP3", "Opus", "ALAC", "WAV", ... ("…" while probing an original).
  final String codec;

  /// Bitrate; for originals estimated from file size and duration ([estimated]).
  final int? kbps;
  final bool estimated;

  /// True when the chosen tier wasn't available (original refused) and a lower one plays.
  final bool fellBack;

  bool get isLossless => const {'FLAC', 'ALAC', 'WAV', 'AIFF', 'APE', 'WavPack'}.contains(codec);

  /// e.g. "AAC 256 kbps", "FLAC ~ 910 kbps".
  String get summary {
    if (kbps == null) return codec;
    return '$codec ${estimated ? '~ ' : ''}$kbps kbps';
  }

  /// Short chip text: "HIGH", "LOSSLESS", "AUTO · HIGH".
  String get badge {
    final t = isLossless ? 'LOSSLESS' : tier.label.toUpperCase();
    return choice == TierChoice.auto ? 'AUTO · $t' : t;
  }

  StreamQuality copyWith({String? codec, int? kbps, bool? estimated}) => StreamQuality(
    tier: tier,
    choice: choice,
    network: network,
    codec: codec ?? this.codec,
    kbps: kbps ?? this.kbps,
    estimated: estimated ?? this.estimated,
    fellBack: fellBack,
  );

  /// Quality of a transcoded tier (always AAC at the tier's bitrate).
  factory StreamQuality.forTier(Tier tier, TierChoice choice, NetworkKind network, {bool fellBack = false}) =>
      StreamQuality(
        tier: tier,
        choice: choice,
        network: network,
        codec: tier == Tier.original ? '…' : 'AAC',
        kbps: tier.kbps,
        fellBack: fellBack,
      );

  @override
  bool operator ==(Object other) =>
      other is StreamQuality &&
      other.tier == tier &&
      other.choice == choice &&
      other.network == network &&
      other.codec == codec &&
      other.kbps == kbps &&
      other.estimated == estimated &&
      other.fellBack == fellBack;

  @override
  int get hashCode => Object.hash(tier, choice, network, codec, kbps, estimated, fellBack);
}

/// Codec name from a stream's Content-Type (originals are served as-is).
String codecFromMime(String? mime, {String? fallback}) {
  final m = (mime ?? '').toLowerCase().split(';').first.trim();
  return switch (m) {
    'audio/flac' || 'audio/x-flac' => 'FLAC',
    'audio/mpeg' || 'audio/mp3' => 'MP3',
    'audio/ogg' || 'application/ogg' || 'audio/vorbis' => 'Vorbis',
    'audio/opus' => 'Opus',
    'audio/wav' || 'audio/x-wav' || 'audio/wave' => 'WAV',
    'audio/aiff' || 'audio/x-aiff' => 'AIFF',
    'audio/mp4' || 'audio/m4a' || 'audio/x-m4a' || 'audio/aac' => 'AAC',
    'audio/x-ape' || 'audio/ape' => 'APE',
    'audio/x-wavpack' || 'audio/wavpack' => 'WavPack',
    _ => fallback ?? 'Original',
  };
}

/// Average bitrate in kbps from a file size and duration.
int? estimateKbps(int? bytes, Duration duration) {
  if (bytes == null || bytes <= 0 || duration.inMilliseconds <= 0) return null;
  return (bytes * 8 / duration.inMilliseconds).round();
}
