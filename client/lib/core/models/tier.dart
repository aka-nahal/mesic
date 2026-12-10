/// Streaming tiers the server transcodes to (crates/core `Tier`): AAC in MP4 at a fixed
/// bitrate, or the untouched original file (only when the server admin allows it).
enum Tier {
  low,
  normal,
  high,
  original;

  /// Value used in `?tier=` and JSON.
  String get wire => name;

  /// Nominal AAC bitrate; null for [original] (whatever the source file is).
  int? get kbps => switch (this) {
    Tier.low => 96,
    Tier.normal => 160,
    Tier.high => 256,
    Tier.original => null,
  };

  String get label => switch (this) {
    Tier.low => 'Low',
    Tier.normal => 'Normal',
    Tier.high => 'High',
    Tier.original => 'Original',
  };

  /// One-line description for selectors.
  String get description => switch (this) {
    Tier.low => '96 kbps AAC · saves data',
    Tier.normal => '160 kbps AAC',
    Tier.high => '256 kbps AAC',
    Tier.original => 'Source file, untouched (lossless when the source is)',
  };

  static Tier? tryParse(Object? v) {
    for (final t in Tier.values) {
      if (t.name == v) return t;
    }
    return null;
  }
}

/// What the user picked in a quality selector: a fixed [Tier] or `auto` (decided per network).
enum TierChoice {
  auto,
  low,
  normal,
  high,
  original;

  Tier? get tier => switch (this) {
    TierChoice.auto => null,
    TierChoice.low => Tier.low,
    TierChoice.normal => Tier.normal,
    TierChoice.high => Tier.high,
    TierChoice.original => Tier.original,
  };

  String get label => this == TierChoice.auto ? 'Auto' : tier!.label;

  static TierChoice fromTier(Tier t) => TierChoice.values.firstWhere((c) => c.tier == t);

  static TierChoice parse(Object? v, [TierChoice fallback = TierChoice.auto]) {
    for (final c in TierChoice.values) {
      if (c.name == v) return c;
    }
    return fallback;
  }
}
