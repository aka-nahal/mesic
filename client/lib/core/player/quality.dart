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

/// The user's quality preferences: one choice for Wi-Fi, one for mobile data, one for downloads,
/// plus the data saver (caps mobile data at Low).
@immutable
class QualityPrefs {
  const QualityPrefs({
    this.wifi = TierChoice.auto,
    this.mobile = TierChoice.auto,
    this.download = TierChoice.normal, // as the old app (parity: download quality `normal`)
    this.dataSaver = false,
  });

  final TierChoice wifi;
  final TierChoice mobile;
  final TierChoice download;

  /// Mobile data streams at Low whatever [mobile] says.
  final bool dataSaver;

  TierChoice forNetwork(NetworkKind n) => n == NetworkKind.mobile ? mobile : wifi;

  QualityPrefs copyWith({TierChoice? wifi, TierChoice? mobile, TierChoice? download, bool? dataSaver}) => QualityPrefs(
    wifi: wifi ?? this.wifi,
    mobile: mobile ?? this.mobile,
    download: download ?? this.download,
    dataSaver: dataSaver ?? this.dataSaver,
  );

  /// Copy with [choice] for [network] (offline counts as Wi-Fi: the next connection is unknown).
  QualityPrefs withChoice(NetworkKind network, TierChoice choice) =>
      network == NetworkKind.mobile ? copyWith(mobile: choice) : copyWith(wifi: choice);

  Map<String, dynamic> toJson() => {
    'wifi': wifi.name,
    'mobile': mobile.name,
    'download': download.name,
    'data_saver': dataSaver,
  };

  factory QualityPrefs.fromJson(Map<String, dynamic>? j) => j == null
      ? const QualityPrefs()
      : QualityPrefs(
          wifi: TierChoice.parse(j['wifi']),
          mobile: TierChoice.parse(j['mobile']),
          download: TierChoice.parse(j['download'], TierChoice.normal),
          dataSaver: j['data_saver'] == true,
        );

  @override
  bool operator ==(Object other) =>
      other is QualityPrefs &&
      other.wifi == wifi &&
      other.mobile == mobile &&
      other.download == download &&
      other.dataSaver == dataSaver;

  @override
  int get hashCode => Object.hash(wifi, mobile, download, dataSaver);
}

/// What `Auto` means on each network.
Tier autoTier(NetworkKind network) => network == NetworkKind.mobile ? Tier.normal : Tier.high;

/// The tier to stream with [choice] on [network]. [originalAllowed] is false when the server
/// doesn't allow `original` (admin setting): it then falls back to [Tier.high]. [dataSaver]
/// caps mobile data at Low. [autoCap] is Auto's own limit after the stream stalled (only
/// applies to [TierChoice.auto]).
Tier resolveTier(
  TierChoice choice,
  NetworkKind network, {
  bool originalAllowed = true,
  bool dataSaver = false,
  Tier? autoCap,
}) {
  var t = choice.tier ?? autoTier(network);
  if (t == Tier.original && !originalAllowed) t = Tier.high;
  if (choice == TierChoice.auto && autoCap != null && autoCap.index < t.index) t = autoCap;
  if (dataSaver && network == NetworkKind.mobile) t = Tier.low;
  return t;
}

/// The tier to stream right now under [prefs].
Tier resolveStreamTier(QualityPrefs prefs, NetworkKind network, {bool originalAllowed = true, Tier? autoCap}) =>
    resolveTier(
      prefs.forNetwork(network),
      network,
      originalAllowed: originalAllowed,
      dataSaver: prefs.dataSaver,
      autoCap: autoCap,
    );

/// One tier lower (Auto's step down after buffering); null below Low.
Tier? lowerTier(Tier t) => switch (t) {
  Tier.original => Tier.high,
  Tier.high => Tier.normal,
  Tier.normal => Tier.low,
  Tier.low => null,
};

/// Megabytes per hour of listening at [kbps].
int megabytesPerHour(int kbps) => (kbps * 3600 / 8 / 1000).round();

/// "≈ 115 MB per hour"; originals without a known bitrate get the typical lossless range.
String dataPerHourLabel(Tier tier, {int? kbps}) {
  final k = kbps ?? tier.kbps;
  if (k == null) return '≈ 250–700 MB per hour';
  final mb = megabytesPerHour(k);
  return mb >= 1000 ? '≈ ${(mb / 1000).toStringAsFixed(1)} GB per hour' : '≈ $mb MB per hour';
}

/// Plain-language description of a choice for selectors.
String choiceDescription(TierChoice c) => switch (c) {
  TierChoice.auto => 'Picks for the connection: High on Wi-Fi, Normal on mobile data. Steps down if the stream stalls.',
  TierChoice.low => 'Saves data. Fine for speech, earbuds and noisy places.',
  TierChoice.normal => 'Good everyday quality at a modest data cost.',
  TierChoice.high => 'Near-transparent AAC for good headphones and speakers.',
  TierChoice.original => 'The untouched source file. Lossless when your library is.',
};

/// "96 kbps", "160 kbps", "256 kbps", "Source" (selector subtitles).
String choiceBitrateLabel(TierChoice c) => switch (c) {
  TierChoice.auto => 'Adaptive',
  TierChoice.original => 'Source',
  _ => '${c.tier!.kbps} kbps',
};

/// "44.1 kHz", "48 kHz", "96 kHz".
String sampleRateLabel(int hz) {
  final k = hz / 1000;
  return k == k.roundToDouble() ? '${k.round()} kHz' : '${k.toStringAsFixed(1)} kHz';
}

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
    this.sampleRate,
    this.lowered = false,
    this.dataSaver = false,
    this.downloaded = false,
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

  /// Sample rate in Hz when the server said (newer servers).
  final int? sampleRate;

  /// Auto stepped below its usual tier because the stream kept stalling.
  final bool lowered;

  /// The data saver capped this stream at Low.
  final bool dataSaver;

  /// Plays a download on this device (tier and codec are the downloaded copy's).
  final bool downloaded;

  static const _lossless = {'FLAC', 'ALAC', 'WAV', 'AIFF', 'APE', 'WavPack', 'DSD'};

  bool get isLossless => _lossless.contains(codec);

  /// Still finding out what an original is ("…").
  bool get probing => codec == '…';

  /// e.g. "AAC 256 kbps", "FLAC ~ 910 kbps".
  String get summary {
    if (kbps == null) return codec;
    return '$codec ${estimated ? '~ ' : ''}$kbps kbps';
  }

  /// Everything known, for the selector header and tooltips:
  /// "Original · FLAC 96 kHz · 2116 kbps", "High · AAC 256 kbps · 44.1 kHz".
  String get detail {
    final rate = sampleRate == null ? null : sampleRateLabel(sampleRate!);
    final local = downloaded ? 'Downloaded · ' : '';
    if (tier == Tier.original) {
      if (probing) return '${local}Original · checking the file…';
      final head = rate == null ? '${local}Original · $codec' : '${local}Original · $codec $rate';
      return kbps == null ? head : '$head · ${estimated ? '~ ' : ''}$kbps kbps';
    }
    return [if (downloaded) 'Downloaded', tier.label, summary, ?rate].join(' · ');
  }

  /// Why this tier plays when it isn't what the choice usually gives (null when it is).
  String? get reason {
    if (fellBack) return "Original isn't allowed on this server, so High plays instead.";
    if (dataSaver) return 'Data saver keeps mobile data at Low.';
    if (lowered) return 'Auto stepped down because the stream was stalling.';
    return null;
  }

  /// Short chip text: "HIGH", "LOSSLESS", "AUTO · HIGH".
  String get badge {
    final t = isLossless ? 'LOSSLESS' : tier.label.toUpperCase();
    return choice == TierChoice.auto ? 'AUTO · $t' : t;
  }

  StreamQuality copyWith({
    String? codec,
    int? kbps,
    bool? estimated,
    int? sampleRate,
    TierChoice? choice,
    NetworkKind? network,
    bool? lowered,
    bool? dataSaver,
    bool? fellBack,
    bool? downloaded,
  }) => StreamQuality(
    tier: tier,
    choice: choice ?? this.choice,
    network: network ?? this.network,
    codec: codec ?? this.codec,
    kbps: kbps ?? this.kbps,
    estimated: estimated ?? this.estimated,
    fellBack: fellBack ?? this.fellBack,
    sampleRate: sampleRate ?? this.sampleRate,
    lowered: lowered ?? this.lowered,
    dataSaver: dataSaver ?? this.dataSaver,
    downloaded: downloaded ?? this.downloaded,
  );

  /// Quality of a transcoded tier (always AAC at the tier's bitrate).
  factory StreamQuality.forTier(
    Tier tier,
    TierChoice choice,
    NetworkKind network, {
    bool fellBack = false,
    bool lowered = false,
    bool dataSaver = false,
  }) => StreamQuality(
    tier: tier,
    choice: choice,
    network: network,
    codec: tier == Tier.original ? '…' : 'AAC',
    kbps: tier.kbps,
    fellBack: fellBack,
    lowered: lowered,
    dataSaver: dataSaver,
  );

  /// What the server said a stream URL serves; falls back to [StreamQuality.forTier] for
  /// fields an older server left out.
  factory StreamQuality.fromStream(
    StreamUrl url,
    Tier tier,
    TierChoice choice,
    NetworkKind network, {
    bool fellBack = false,
    bool lowered = false,
    bool dataSaver = false,
  }) {
    // A downloaded copy reports its own tier (it may differ from the one asked for).
    tier = url.tier ?? tier;
    final base = StreamQuality.forTier(
      tier,
      choice,
      network,
      fellBack: fellBack,
      lowered: lowered,
      dataSaver: dataSaver,
    );
    final codec = url.codec;
    if (codec == null || codec.isEmpty) return base.copyWith(downloaded: url.downloaded);
    return StreamQuality(
      tier: tier,
      choice: choice,
      network: network,
      codec: codec,
      kbps: url.bitrateKbps ?? base.kbps,
      sampleRate: url.sampleRate,
      fellBack: fellBack,
      lowered: lowered,
      dataSaver: dataSaver,
      downloaded: url.downloaded,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is StreamQuality &&
      other.tier == tier &&
      other.choice == choice &&
      other.network == network &&
      other.codec == codec &&
      other.kbps == kbps &&
      other.estimated == estimated &&
      other.fellBack == fellBack &&
      other.sampleRate == sampleRate &&
      other.lowered == lowered &&
      other.dataSaver == dataSaver &&
      other.downloaded == downloaded;

  @override
  int get hashCode =>
      Object.hash(tier, choice, network, codec, kbps, estimated, fellBack, sampleRate, lowered, dataSaver, downloaded);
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
