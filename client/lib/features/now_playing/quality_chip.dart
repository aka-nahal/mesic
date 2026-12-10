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

/// The chip's label: "AUTO · HIGH", or with [short] only the tier ("HIGH"), always whole words.
String qualityChipLabel(StreamQuality? q, {bool switching = false, bool short = false}) {
  if (q == null) return 'QUALITY';
  if (switching) return 'SWITCHING';
  if (!short) return q.badge;
  return q.isLossless ? 'LOSSLESS' : q.tier.label.toUpperCase();
}

TextStyle _labelStyle(BuildContext context, bool dense) =>
    context.text.overline.copyWith(fontSize: dense ? 9.5 : 10.5, letterSpacing: 0.9);

/// How wide [LiveQualityChip] is with [label] (null: the icon alone) and no detail, at the
/// context's text scale. Rows use it to drop their own buttons before the chip has to shorten.
double qualityChipWidth(BuildContext context, String? label, {bool dense = false}) {
  final icon = dense ? 13.0 : 15.0;
  final pad = (dense ? 8.0 : 11.0) * 2 + 2; // padding and border
  if (label == null) return icon + pad;
  final tp = TextPainter(
    text: TextSpan(text: label, style: _labelStyle(context, dense)),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final w = tp.width;
  tp.dispose();
  return (icon + 5 + w + pad).ceilToDouble() + 1;
}

/// The chip for the player bar and now playing. [detail] adds the codec part
/// ("AUTO · HIGH | AAC 256 kbps"). Reads the player itself; [onTap] defaults to the sheet.
///
/// The label is never cut: in a narrow spot the chip says only the tier ("HIGH"), then shows
/// its icon alone (the tooltip and the sheet keep the details).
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
    return LayoutBuilder(
      builder: (context, box) {
        final full = qualityChipLabel(q, switching: switching);
        String? label = full;
        var room = double.infinity;
        if (box.maxWidth.isFinite) {
          final width = qualityChipWidth(context, full, dense: dense);
          room = box.maxWidth - width;
          if (room < 0) {
            final short = qualityChipLabel(q, switching: switching, short: true);
            label = qualityChipWidth(context, short, dense: dense) <= box.maxWidth ? short : null;
          }
        }
        // The codec part only where it has room for a few characters.
        final showDetail = detail && q != null && !switching && label == full && room >= 56;
        return _chip(context, q, switching, label, showDetail);
      },
    );
  }

  Widget _chip(BuildContext context, StreamQuality? q, bool switching, String? label, bool showDetail) {
    final c = context.colors;
    final t = context.text;
    final lossless = q?.isLossless == true;
    final fg = lossless ? c.accentStrong : (foreground ?? c.textSecondary);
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
                if (label != null) ...[
                  const SizedBox(width: 5),
                  AnimatedSwitcher(
                    duration: Motion.medium,
                    // Only the current label sizes the chip (its room was measured for that one);
                    // the outgoing one fades out over it, clipped.
                    layoutBuilder: (current, previous) => Stack(
                      alignment: Alignment.centerLeft,
                      clipBehavior: Clip.hardEdge,
                      children: [
                        for (final p in previous) Positioned(left: 0, top: 0, bottom: 0, child: Center(child: p)),
                        ?current,
                      ],
                    ),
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
                      softWrap: false,
                      style: _labelStyle(context, dense).copyWith(color: fg),
                    ),
                  ),
                ],
                if (showDetail) ...[
                  Container(
                    width: 1,
                    height: dense ? 9 : 11,
                    margin: const EdgeInsets.symmetric(horizontal: 7),
                    color: fg.withValues(alpha: 0.4),
                  ),
                  Flexible(
                    child: Text(
                      qualityChipDetail(q!),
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
