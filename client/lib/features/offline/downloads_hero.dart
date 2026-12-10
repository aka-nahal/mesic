// Top of the Downloads screen: title over a soft brand glow, the storage meter (split by
// albums / playlists / songs, against the limit when one is set) and the licence card
// ("checked in 2 days ago", or what to do when downloads are locked).
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/offline/offline_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'download_settings_sheet.dart';
import 'offline_format.dart';

class DownloadsHero extends ConsumerWidget {
  const DownloadsHero({super.key, required this.snap});
  final DownloadsSnapshot snap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final g = Space.gutter(context);
    final top = MediaQuery.paddingOf(context).top + (desktop ? 64 : 56);
    final offline = ref.watch(offlineModeProvider);
    final songs = snap.doneCount;
    final subtitle = snap.ready
        ? dotJoin([
            plural(songs, 'song'),
            if (snap.collections.isNotEmpty) plural(snap.collections.length, 'collection'),
            formatBytes(snap.usedBytes),
          ])
        : 'Loading…';

    final cards = [
      Expanded(child: StorageCard(snap: snap)),
      const SizedBox(width: Space.lg, height: Space.md),
      Expanded(child: LicenceCard(snap: snap)),
    ];

    return Stack(
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomCenter,
                colors: [
                  c.accent.withValues(alpha: 0.30),
                  Brand.violet.withValues(alpha: 0.16),
                  context.pageColor.withValues(alpha: 0),
                ],
                stops: const [0, 0.45, 1],
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(g, top + Space.sm, g, Space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('ON THIS DEVICE', style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.8))),
                  const SizedBox(width: Space.md),
                  if (offline) const Tag('OFFLINE', filled: true),
                ],
              ),
              const SizedBox(height: Space.sm),
              Text('Downloads', style: (desktop ? t.display : t.headlineLarge).copyWith(color: c.textPrimary)),
              const SizedBox(height: Space.xs),
              Text(subtitle, style: t.body.copyWith(color: c.textSecondary)),
              const SizedBox(height: Space.xl),
              if (desktop)
                IntrinsicHeight(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: cards),
                )
              else ...[
                StorageCard(snap: snap),
                const SizedBox(height: Space.md),
                LicenceCard(snap: snap),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.tint});
  final Widget child;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(Space.lg),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          (tint ?? c.surfaceRaised).withValues(alpha: tint == null ? 0.9 : 0.12),
          c.surfaceRaised,
        ),
        borderRadius: Radii.circular(Radii.lg),
        border: Border.all(color: tint?.withValues(alpha: 0.35) ?? c.outline),
      ),
      child: child,
    );
  }
}

class _IconBadge extends StatelessWidget {
  const _IconBadge(this.icon, {this.color, this.gradient});
  final IconData icon;
  final Color? color;
  final Gradient? gradient;

  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      color: gradient == null ? (color ?? context.colors.accent).withValues(alpha: 0.18) : null,
      gradient: gradient,
      borderRadius: Radii.circular(Radii.sm),
    ),
    child: Icon(
      icon,
      size: 22,
      color: gradient != null ? context.colors.onAccent : (color ?? context.colors.accentStrong),
    ),
  );
}

/// Storage used, split by kind, against the limit when there is one.
class StorageCard extends StatelessWidget {
  const StorageCard({super.key, required this.snap});
  final DownloadsSnapshot snap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final limit = snap.settings.limitMb * 1024 * 1024;
    final used = snap.usedBytes;

    // Bytes per kind (a track in several collections counts once, for the first).
    final byId = {
      for (final i in snap.items)
        if (i.isDone) i.id: i.bytes,
    };
    final counted = <int>{};
    int sumOf(Iterable<DownloadCollection> cols) {
      var s = 0;
      for (final col in cols) {
        for (final id in col.trackIds) {
          if (counted.add(id)) s += byId[id] ?? 0;
        }
      }
      return s;
    }

    final albums = sumOf(snap.collections.where((x) => x.kind == DownloadKind.album));
    final lists = sumOf(snap.collections.where((x) => x.kind != DownloadKind.album));
    final songs = byId.entries.where((e) => !counted.contains(e.key)).fold<int>(0, (s, e) => s + e.value);
    final other = (used - albums - lists - songs).clamp(0, used); // partial files, encryption overhead
    final scale = limit > 0 ? limit.toDouble() : (used == 0 ? 1.0 : used.toDouble());
    final segments = [
      (albums, c.accent, 'Albums'),
      (lists, Brand.violet, 'Playlists & mixes'),
      (songs, Brand.peach, 'Songs'),
      (other, c.textTertiary, 'Other'),
    ];
    final shown = [
      for (final seg in segments)
        if (seg.$1 > 0) seg,
    ];
    const gap = 2.0;

    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const _IconBadge(Icons.sd_storage_rounded, gradient: Brand.signature),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: formatBytes(used), style: t.titleLarge),
                          TextSpan(
                            text: limit > 0 ? '  of ${formatBytes(limit)}' : '  used',
                            style: t.body.copyWith(color: c.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    Text(limit > 0 ? 'Oldest downloads make room for new ones' : 'No storage limit', style: t.caption),
                  ],
                ),
              ),
              TextButton(
                onPressed: () => showDownloadSettings(context),
                style: TextButton.styleFrom(foregroundColor: c.accentStrong, textStyle: t.label),
                child: const Text('Manage'),
              ),
            ],
          ),
          const SizedBox(height: Space.lg),
          ClipRRect(
            borderRadius: Radii.circular(Radii.pill),
            child: SizedBox(
              height: 10,
              child: LayoutBuilder(
                builder: (context, box) => Stack(
                  children: [
                    Positioned.fill(child: ColoredBox(color: c.textPrimary.withValues(alpha: 0.08))),
                    Row(
                      children: [
                        for (final (i, (bytes, color, _)) in shown.indexed)
                          TweenAnimationBuilder<double>(
                            // Gaps between segments come out of the bar, so a full bar never overflows.
                            tween: Tween(
                              end:
                                  (bytes / scale).clamp(0.0, 1.0) *
                                  math.max(0, box.maxWidth - gap * (shown.length - 1)),
                            ),
                            duration: Motion.slow,
                            curve: Motion.soft,
                            builder: (_, w, _) => Container(
                              width: w,
                              margin: EdgeInsets.only(right: i < shown.length - 1 ? gap : 0),
                              color: color,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.lg,
            runSpacing: Space.xs,
            children: [
              for (final (bytes, color, label) in segments)
                if (bytes > 0 && label != 'Other')
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 6),
                      Text('$label ${formatBytes(bytes)}', style: t.caption),
                    ],
                  ),
              if (used == 0) Text('Downloads you make appear here', style: t.caption),
            ],
          ),
        ],
      ),
    );
  }
}

/// Licence status: last check-in, how long downloads keep playing, offline changes waiting.
class LicenceCard extends ConsumerWidget {
  const LicenceCard({super.key, required this.snap});
  final DownloadsSnapshot snap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final lock = snap.ready ? snap.lock : null;
    final never = snap.licence.lastOk == null;
    final pending = snap.pendingSync;
    final actions = ref.read(downloadActionsProvider);

    Future<void> checkin() async {
      final ok = await actions.checkin();
      if (!context.mounted) return;
      final s = ref.read(downloadsProvider);
      if (!ok) {
        showToast(context, "Couldn't reach your server", icon: Icons.cloud_off_rounded, error: true);
      } else if (s.lock == null) {
        showToast(context, 'Checked in · downloads unlocked', icon: Icons.verified_rounded);
      } else {
        showToast(context, s.lock!.title, icon: Icons.lock_rounded, error: true);
      }
    }

    final (IconData icon, Color tone, String title, String line) = switch (lock) {
      null => (
        Icons.verified_user_rounded,
        c.accent,
        'Licence active',
        dotJoin([checkedInLine(snap.licence), renewLine(snap.licence)]),
      ),
      LockReason.checkin when never => (
        Icons.lock_clock_rounded,
        c.warning,
        'Waiting for the first check-in',
        'Connect to your server once and this device can play downloads offline.',
      ),
      LockReason.checkin => (
        Icons.lock_clock_rounded,
        c.warning,
        LockReason.checkin.title,
        '${checkedInLine(snap.licence)} · your server asks every ${plural(snap.licence.days, 'day')}. ${LockReason.checkin.message}',
      ),
      LockReason.clock => (
        Icons.history_toggle_off_rounded,
        c.warning,
        LockReason.clock.title,
        LockReason.clock.message,
      ),
      LockReason.signedOut => (Icons.lock_rounded, c.warning, LockReason.signedOut.title, LockReason.signedOut.message),
      final LockReason r => (Icons.block_rounded, c.danger, r.title, r.message),
    };

    return _Card(
      tint: lock == null ? null : tone,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _IconBadge(icon, color: tone),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: t.title),
                    const SizedBox(height: 2),
                    Text(line, style: t.bodySmall.copyWith(color: c.textSecondary)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: Space.md),
          Row(
            children: [
              if (pending > 0) ...[
                Icon(Icons.sync_rounded, size: 16, color: c.textSecondary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${plural(pending, 'offline change')} waiting to sync',
                    style: t.caption.copyWith(color: c.textSecondary),
                  ),
                ),
              ] else
                Expanded(
                  child: Text(
                    snap.online ? 'Likes and plays are in sync' : 'Offline · likes and plays sync when you reconnect',
                    style: t.caption,
                  ),
                ),
              const SizedBox(width: Space.sm),
              if (lock == LockReason.revoked || lock == LockReason.signedOut)
                const SizedBox.shrink()
              else
                MesicButton(
                  label: lock == null ? 'Check in' : 'Connect now',
                  icon: Icons.sync_rounded,
                  size: ButtonSize.small,
                  variant: lock == null ? ButtonVariant.ghost : ButtonVariant.primary,
                  loading: snap.checkingIn,
                  onPressed: snap.checkingIn ? null : checkin,
                ),
            ],
          ),
        ],
      ),
    );
  }
}
