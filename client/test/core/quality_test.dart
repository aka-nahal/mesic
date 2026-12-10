import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/quality.dart';

void main() {
  test('auto picks High on Wi-Fi and Normal on mobile data', () {
    expect(resolveTier(TierChoice.auto, NetworkKind.wifi), Tier.high);
    expect(resolveTier(TierChoice.auto, NetworkKind.mobile), Tier.normal);
  });

  test('explicit choices win; original falls back to High when not allowed', () {
    expect(resolveTier(TierChoice.low, NetworkKind.wifi), Tier.low);
    expect(resolveTier(TierChoice.original, NetworkKind.mobile), Tier.original);
    expect(resolveTier(TierChoice.original, NetworkKind.wifi, originalAllowed: false), Tier.high);
  });

  test('separate preferences per network and for downloads', () {
    const prefs = QualityPrefs(wifi: TierChoice.original, mobile: TierChoice.low, download: TierChoice.normal);
    expect(resolveStreamTier(prefs, NetworkKind.wifi), Tier.original);
    expect(resolveStreamTier(prefs, NetworkKind.mobile), Tier.low);
    expect(resolveDownloadTier(prefs), Tier.normal);
    expect(QualityPrefs.fromJson(prefs.toJson()), prefs);
    expect(QualityPrefs.fromJson(null), const QualityPrefs());
  });

  test('stream quality labels', () {
    final q = StreamQuality.forTier(Tier.normal, TierChoice.auto, NetworkKind.mobile);
    expect(q.kbps, 160);
    expect(q.codec, 'AAC');
    expect(q.isLossless, isFalse);
    expect(q.badge, contains('NORMAL'));
    expect(codecFromMime('audio/flac'), 'FLAC');
  });
}
