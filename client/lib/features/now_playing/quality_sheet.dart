// The quality selector. A live card says what is actually streaming; tabs pick the network
// the choice is for (Wi-Fi, mobile data, downloads; the one in use is marked); every tier says
// what it is for, what it costs per hour and whether this server offers it; a data saver caps
// mobile data. Changing the tier for the network in use swaps the stream mid-song.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'quality_chip.dart';

export 'quality_chip.dart' show LiveQualityChip;

Future<void> showQualitySheet(BuildContext context) =>
    showMesicSheet<void>(context, title: 'Sound quality', builder: (_) => const QualitySheet());

/// Asks the server again whether originals are allowed (an admin may have changed it since
/// sign-in), so the choices shown are current. Called when a quality selector opens.
void refreshOriginalAllowed(WidgetRef ref) {
  Future.microtask(() {
    if (ref.context.mounted) ref.invalidate(originalAllowedProvider);
  });
}

/// What a quality choice applies to.
enum QualityTarget {
  wifi('Wi-Fi', Icons.wifi_rounded),
  mobile('Mobile data', Icons.signal_cellular_alt_rounded),
  download('Downloads', Icons.download_rounded);

  const QualityTarget(this.label, this.icon);
  final String label;
  final IconData icon;

  static QualityTarget of(NetworkKind n) => n == NetworkKind.mobile ? QualityTarget.mobile : QualityTarget.wifi;

  TierChoice choiceIn(QualityPrefs p) => switch (this) {
    QualityTarget.wifi => p.wifi,
    QualityTarget.mobile => p.mobile,
    QualityTarget.download => p.download,
  };

  /// The tier a choice gives here (Auto: High on Wi-Fi and for downloads, Normal on mobile).
  Tier resolve(TierChoice c, QualityPrefs p, {required bool originalAllowed}) => switch (this) {
    QualityTarget.wifi => resolveTier(c, NetworkKind.wifi, originalAllowed: originalAllowed),
    QualityTarget.mobile => resolveTier(
      c,
      NetworkKind.mobile,
      originalAllowed: originalAllowed,
      dataSaver: p.dataSaver,
    ),
    QualityTarget.download => resolveTier(c, NetworkKind.wifi, originalAllowed: originalAllowed),
  };
}

void setQualityChoice(WidgetRef ref, QualityTarget target, TierChoice c) {
  final n = ref.read(qualityPrefsProvider.notifier);
  switch (target) {
    case QualityTarget.wifi:
      n.setWifi(c);
    case QualityTarget.mobile:
      n.setMobile(c);
    case QualityTarget.download:
      n.setDownload(c);
  }
}

class QualitySheet extends ConsumerStatefulWidget {
  const QualitySheet({super.key});

  @override
  ConsumerState<QualitySheet> createState() => _QualitySheetState();
}

class _QualitySheetState extends ConsumerState<QualitySheet> {
  late QualityTarget _target = QualityTarget.of(ref.read(networkKindProvider));

  @override
  void initState() {
    super.initState();
    refreshOriginalAllowed(ref);
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(qualityPrefsProvider);
    final network = ref.watch(networkKindProvider);
    final originalAllowed = ref.watch(playerProvider.select((s) => s.originalAllowed));
    final quality = ref.watch(currentQualityProvider);
    final live = QualityTarget.of(network);
    final choice = _target.choiceIn(prefs);
    final capped = _target == QualityTarget.mobile && prefs.dataSaver;
    final playingTier = _target == live && network != NetworkKind.offline ? quality?.tier : null;
    // Mark what is really playing: the choice itself, or the tier it fell back to.
    final playingChoice = playingTier == null
        ? null
        : (choice == TierChoice.auto || choice.tier == playingTier
              ? choice
              : TierChoice.values.firstWhere((x) => x.tier == playingTier, orElse: () => choice));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.xxl, Space.xs, Space.xxl, Space.lg),
          child: NowStreamingCard(quality: quality, network: network),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.xxl),
          child: QualityTargetTabs(
            selected: _target,
            live: network == NetworkKind.offline ? null : live,
            onChanged: (t) => setState(() => _target = t),
          ),
        ),
        const SizedBox(height: Space.sm),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.xxl, Space.xs, Space.xxl, Space.sm),
          child: AnimatedSwitcher(
            duration: Motion.fast,
            child: Text(_targetHint(_target, live, network), key: ValueKey(_target), style: context.text.caption),
          ),
        ),
        for (final c in TierChoice.values)
          TierOptionTile(
            choice: c,
            selected: c == choice,
            dimmed: capped,
            resolved: _target.resolve(c, prefs, originalAllowed: originalAllowed),
            available: c != TierChoice.original || originalAllowed,
            playing: c == playingChoice,
            liveKbps: c == choice && quality?.tier == Tier.original && _target == live ? quality?.kbps : null,
            forDownloads: _target == QualityTarget.download,
            onTap: () => setQualityChoice(ref, _target, c),
          ),
        const SizedBox(height: Space.sm),
        DataSaverTile(on: prefs.dataSaver, onChanged: ref.read(qualityPrefsProvider.notifier).setDataSaver),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.xxl, Space.sm, Space.xxl, Space.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded, size: 15, color: context.colors.textTertiary),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Text(
                  'Changes apply at once: the song keeps playing from where it was. '
                  'Each network remembers its own choice.',
                  style: context.text.caption,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static String _targetHint(QualityTarget t, QualityTarget live, NetworkKind network) => switch (t) {
    QualityTarget.download => 'Songs you download are stored at this quality.',
    _ when network == NetworkKind.offline => "You're offline. This applies when you're back on ${t.label}.",
    _ when t == live => "You're on ${t.label} now: a change applies to this song straight away.",
    _ => 'Used whenever you are on ${t.label.toLowerCase()}.',
  };
}

/// "Now streaming" card: big badge, full detail, and why (fallback, data saver, stalls).
class NowStreamingCard extends ConsumerWidget {
  const NowStreamingCard({super.key, required this.quality, required this.network, this.compact = false});
  final StreamQuality? quality;
  final NetworkKind network;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final q = quality;
    final switching = ref.watch(playerProvider.select((s) => s.switching));
    final lossless = q?.isLossless == true;
    return AnimatedContainer(
      duration: Motion.medium,
      padding: EdgeInsets.all(compact ? Space.md : Space.lg),
      decoration: BoxDecoration(
        borderRadius: Radii.circular(Radii.lg),
        gradient: lossless
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [c.accent.withValues(alpha: 0.28), Brand.violet.withValues(alpha: 0.16)],
              )
            : null,
        color: lossless ? null : c.textPrimary.withValues(alpha: 0.05),
        border: Border.all(color: (lossless ? c.accent : c.outline).withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Container(
            width: compact ? 40 : 48,
            height: compact ? 40 : 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: lossless ? c.accent : c.textPrimary.withValues(alpha: 0.08),
            ),
            child: switching
                ? Padding(
                    padding: const EdgeInsets.all(Space.md),
                    child: CircularProgressIndicator(strokeWidth: 2, color: lossless ? c.onAccent : c.accentStrong),
                  )
                : Icon(qualityIcon(q), color: lossless ? c.onAccent : c.accentStrong, size: compact ? 20 : 24),
          ),
          SizedBox(width: compact ? Space.md : Space.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  q == null
                      ? 'NOTHING PLAYING'
                      : switching
                      ? 'SWITCHING QUALITY…'
                      : 'NOW STREAMING · ${network == NetworkKind.offline ? 'OFFLINE' : network.label.toUpperCase()}',
                  style: t.overline.copyWith(color: c.textTertiary, fontSize: 10),
                ),
                const SizedBox(height: 3),
                AnimatedSwitcher(
                  duration: Motion.medium,
                  child: Text(
                    q == null ? 'Play something to see its quality' : q.detail,
                    key: ValueKey(q?.detail),
                    style: (compact ? t.bodyStrong : t.title).copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
                if (q?.reason != null) ...[
                  const SizedBox(height: 3),
                  Text(q!.reason!, style: t.caption.copyWith(color: c.warning)),
                ] else if (q != null && !compact) ...[
                  const SizedBox(height: 3),
                  Text(
                    q.isLossless
                        ? 'Bit-perfect copy of your file.'
                        : '${q.choice == TierChoice.auto ? 'Auto picked ${q.tier.label}' : '${q.tier.label} quality'}'
                              ' · ${dataPerHourLabel(q.tier, kbps: q.kbps)}',
                    style: t.caption,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Wi-Fi · Mobile data · Downloads, with a "NOW" dot on the network in use.
class QualityTargetTabs extends StatelessWidget {
  const QualityTargetTabs({super.key, required this.selected, required this.live, required this.onChanged});
  final QualityTarget selected;
  final QualityTarget? live;
  final ValueChanged<QualityTarget> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Container(
      padding: const EdgeInsets.all(Space.xs),
      decoration: BoxDecoration(color: c.textPrimary.withValues(alpha: 0.06), borderRadius: Radii.circular(Radii.pill)),
      child: Row(
        children: [
          for (final target in QualityTarget.values)
            Expanded(
              child: Semantics(
                selected: target == selected,
                button: true,
                label: '${target.label}${target == live ? ', in use now' : ''}',
                child: Pressable(
                  onTap: () => onChanged(target),
                  borderRadius: Radii.circular(Radii.pill),
                  child: AnimatedContainer(
                    duration: Motion.medium,
                    curve: Motion.emphasized,
                    height: 40,
                    decoration: BoxDecoration(
                      color: target == selected ? c.surfaceHigh : Colors.transparent,
                      borderRadius: Radii.circular(Radii.pill),
                      boxShadow: target == selected ? Elevation.card(Colors.black) : null,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(target.icon, size: 16, color: target == selected ? c.accentStrong : c.textSecondary),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            target.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.label.copyWith(color: target == selected ? c.textPrimary : c.textSecondary),
                          ),
                        ),
                        if (target == live) ...[const SizedBox(width: 6), const _LiveDot()],
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A softly pulsing pink dot: "this is the network in use".
class _LiveDot extends StatefulWidget {
  const _LiveDot();

  @override
  State<_LiveDot> createState() => _LiveDotState();
}

class _LiveDotState extends State<_LiveDot> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _a.value = 1;
    } else if (!_a.isAnimating) {
      _a.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Tooltip(
      message: 'In use now',
      child: FadeTransition(
        opacity: Tween(begin: 0.45, end: 1.0).animate(_a),
        child: Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
        ),
      ),
    );
  }
}

/// One tier: radio, name + bitrate, plain description, data per hour, and badges
/// ("PLAYING", "NOT ON THIS SERVER", "= HIGH" for Auto).
class TierOptionTile extends StatelessWidget {
  const TierOptionTile({
    super.key,
    required this.choice,
    required this.selected,
    required this.resolved,
    required this.available,
    required this.onTap,
    this.playing = false,
    this.dimmed = false,
    this.liveKbps,
    this.forDownloads = false,
  });

  final TierChoice choice;
  final bool selected;

  /// What this choice streams at on the target (Auto's pick, or the High fallback).
  final Tier resolved;
  final bool available;
  final bool playing;

  /// The data saver overrides mobile choices.
  final bool dimmed;

  /// Measured bitrate of the original playing now (better data estimate).
  final int? liveKbps;
  final bool forDownloads;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final fg = available ? c.textPrimary : c.textTertiary;
    final data = choice == TierChoice.auto
        ? (forDownloads ? 'Stored as High' : 'Up to ${dataPerHourLabel(resolved).replaceFirst('≈ ', '')}')
        : dataPerHourLabel(choice.tier!, kbps: liveKbps);
    return Opacity(
      opacity: dimmed && !selected ? 0.55 : 1,
      child: Semantics(
        selected: selected,
        enabled: available,
        child: InkWell(
          onTap: available ? onTap : null,
          child: AnimatedContainer(
            duration: Motion.fast,
            margin: const EdgeInsets.symmetric(horizontal: Space.md, vertical: 2),
            padding: const EdgeInsets.fromLTRB(Space.md, Space.md, Space.lg, Space.md),
            decoration: BoxDecoration(
              borderRadius: Radii.circular(Radii.md),
              color: selected ? c.accent.withValues(alpha: 0.1) : Colors.transparent,
              border: Border.all(color: selected ? c.accent.withValues(alpha: 0.55) : Colors.transparent),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: _Radio(selected: selected, enabled: available),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: Space.sm,
                        runSpacing: Space.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(choice.label, style: t.bodyStrong.copyWith(color: fg)),
                          Text(choiceBitrateLabel(choice), style: t.caption.copyWith(color: c.textTertiary)),
                          if (choice == TierChoice.auto)
                            Tag('= ${resolved.label.toUpperCase()}', color: c.textSecondary),
                          if (!available) Tag('NOT ON THIS SERVER', color: c.warning),
                          if (playing) Tag('PLAYING', color: c.accentStrong),
                          if (choice == TierChoice.original && available)
                            Tag('LOSSLESS SOURCES', color: c.accentStrong),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        available
                            ? choiceDescription(choice)
                            : 'The server admin has turned original-quality streaming off.',
                        style: t.bodySmall.copyWith(color: available ? c.textSecondary : c.textTertiary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: Space.md),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 104),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        data.replaceFirst(' per hour', ''),
                        textAlign: TextAlign.right,
                        style: t.caption.copyWith(color: available ? c.textSecondary : c.textTertiary, height: 1.3),
                      ),
                      if (data.endsWith(' per hour'))
                        Text('per hour', style: t.caption.copyWith(color: c.textTertiary, height: 1.3)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Radio extends StatelessWidget {
  const _Radio({required this.selected, required this.enabled});
  final bool selected;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final col = !enabled ? c.textTertiary.withValues(alpha: 0.5) : (selected ? c.accent : c.textTertiary);
    return AnimatedContainer(
      duration: Motion.fast,
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: col, width: 2),
      ),
      alignment: Alignment.center,
      child: AnimatedScale(
        scale: selected ? 1 : 0,
        duration: Motion.fast,
        curve: Motion.emphasized,
        child: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
        ),
      ),
    );
  }
}

class DataSaverTile extends StatelessWidget {
  const DataSaverTile({super.key, required this.on, required this.onChanged, this.dense = false});
  final bool on;
  final ValueChanged<bool> onChanged;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return InkWell(
      onTap: () => onChanged(!on),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: dense ? 0 : Space.xxl, vertical: Space.sm),
        child: Row(
          children: [
            Icon(Icons.data_saver_on_rounded, size: 22, color: on ? c.accentStrong : c.textSecondary),
            const SizedBox(width: Space.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Data saver', style: t.bodyStrong),
                  Text(
                    'Always Low (96 kbps, about 43 MB an hour) on mobile data, whatever is picked above.',
                    style: t.caption,
                  ),
                ],
              ),
            ),
            const SizedBox(width: Space.md),
            Switch(value: on, onChanged: onChanged),
          ],
        ),
      ),
    );
  }
}
