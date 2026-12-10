// The live quality chip: what is ACTUALLY streaming (tier, codec, bitrate, sample rate), with
// a spinner while a mid-track switch is under way. One tap opens the quality sheet.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'quality_sheet.dart';

/// Icon for a stream: lossless waveform, data saver, stepped down, or the HQ mark.
IconData qualityIcon(StreamQuality? q) {
  if (q == null) return Icons.high_quality_rounded;
  if (q.isLossless) return Icons.graphic_eq_rounded;
  if (q.dataSaver) return Icons.data_saver_on_rounded;
  if (q.lowered) return Icons.trending_down_rounded;
  if (q.tier == Tier.original) return Icons.album_rounded;
  return Icons.high_quality_rounded;
}

/// Codec details after the badge: "FLAC · 96 kHz", "AAC 256 kbps".
String qualityChipDetail(StreamQuality q) {
  if (q.probing) return 'checking…';
  final rate = q.sampleRate == null ? null : sampleRateLabel(q.sampleRate!);
  if (q.tier == Tier.original) return [q.codec, ?rate].join(' · ');
  return q.summary;
}

/// The chip for the player bar and now playing. [detail] adds the codec part
/// ("AUTO · HIGH | AAC 256 kbps"). Reads the player itself; [onTap] defaults to the sheet.
class LiveQualityChip extends ConsumerWidget {
  const LiveQualityChip({super.key, this.dense = false, this.detail = false, this.foreground, this.onTap});
  final bool dense;
  final bool detail;

  /// Text colour on artwork backdrops.
  final Color? foreground;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = ref.watch(currentQualityProvider);
    final switching = ref.watch(playerProvider.select((s) => s.switching));
    final c = context.colors;
    final t = context.text;
    final lossless = q?.isLossless == true;
    final fg = lossless ? c.accentStrong : (foreground ?? c.textSecondary);
    final label = q == null ? 'QUALITY' : (switching ? 'SWITCHING' : q.badge);
    final fontSize = dense ? 9.5 : 10.5;
    return Tooltip(
      message: q == null ? 'Streaming quality' : [q.detail, ?q.reason].join('\n'),
      child: Semantics(
        button: true,
        label: q == null ? 'Streaming quality' : 'Streaming quality: ${q.detail}',
        child: Pressable(
          onTap: onTap ?? () => showQualitySheet(context),
          borderRadius: Radii.circular(Radii.pill),
          builder: (context, hovered, child) => AnimatedContainer(
            duration: Motion.fast,
            padding: EdgeInsets.symmetric(horizontal: dense ? 8 : 11, vertical: dense ? 3 : 6),
            decoration: BoxDecoration(
              borderRadius: Radii.circular(Radii.pill),
              border: Border.all(color: fg.withValues(alpha: hovered || switching ? 0.85 : 0.4)),
              color: lossless || switching
                  ? c.accent.withValues(alpha: hovered ? 0.2 : 0.12)
                  : (hovered ? fg.withValues(alpha: 0.08) : Colors.transparent),
            ),
            child: child,
          ),
          child: AnimatedSize(
            duration: Motion.medium,
            curve: Motion.emphasized,
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox.square(
                  dimension: dense ? 13 : 15,
                  child: AnimatedSwitcher(
                    duration: Motion.fast,
                    child: switching
                        ? Padding(
                            key: const ValueKey('spin'),
                            padding: const EdgeInsets.all(1.5),
                            child: CircularProgressIndicator(strokeWidth: 1.6, color: fg),
                          )
                        : Icon(qualityIcon(q), key: ValueKey(qualityIcon(q)), size: dense ? 13 : 15, color: fg),
                  ),
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: AnimatedSwitcher(
                    duration: Motion.medium,
                    transitionBuilder: (child, a) => FadeTransition(
                      opacity: a,
                      child: SlideTransition(
                        position: Tween(begin: const Offset(0, 0.4), end: Offset.zero).animate(a),
                        child: child,
                      ),
                    ),
                    child: Text(
                      label,
                      key: ValueKey(label),
                      maxLines: 1,
                      overflow: TextOverflow.fade,
                      softWrap: false,
                      style: t.overline.copyWith(color: fg, fontSize: fontSize, letterSpacing: 0.9),
                    ),
                  ),
                ),
                if (detail && q != null && !switching) ...[
                  Container(
                    width: 1,
                    height: dense ? 9 : 11,
                    margin: const EdgeInsets.symmetric(horizontal: 7),
                    color: fg.withValues(alpha: 0.4),
                  ),
                  Flexible(
                    child: Text(
                      qualityChipDetail(q),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.caption.copyWith(color: fg, fontSize: fontSize + 1.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
