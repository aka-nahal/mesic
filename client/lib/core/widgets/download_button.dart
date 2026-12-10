// Download controls shared by album, playlist, mix and track screens:
//
//   DownloadButton(DownloadKind.album, album.id)          round button with a progress ring
//   DownloadButton(DownloadKind.playlist, p.id, tracks: detail.tracks, title: p.name)
//   DownloadProgressRing(progress: 0.4)                   the ring alone
//   DownloadedBadge(trackId)                              small pink arrow on downloaded rows
//   ...downloadMenuActions(context, ref, track)           "Download" / "Remove download"
//
// Tapping the button downloads; while downloading it offers pause / cancel; once done it
// offers removal. Locked downloads (licence check-in due) explain themselves.
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../offline/offline_providers.dart';
import '../router/routes.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import 'context_menu.dart';
import 'pressable.dart';
import 'toast.dart';

export '../offline/download_models.dart' show DownloadKind;

/// A thin circular progress ring (null [progress] spins). Pink by default.
class DownloadProgressRing extends StatelessWidget {
  const DownloadProgressRing({
    super.key,
    required this.progress,
    this.size = 24,
    this.stroke = 2.4,
    this.color,
    this.trackColor,
    this.child,
  });

  final double? progress;
  final double size;
  final double stroke;
  final Color? color;
  final Color? trackColor;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = color ?? c.accent;
    final bg = trackColor ?? c.textPrimary.withValues(alpha: 0.12);
    final p = progress;
    final ring = p == null
        ? _Spinner(size: size, stroke: stroke, color: fg, track: bg)
        : TweenAnimationBuilder<double>(
            tween: Tween(end: p.clamp(0.0, 1.0)),
            duration: Motion.medium,
            curve: Motion.soft,
            builder: (_, v, _) => CustomPaint(size: Size.square(size), painter: _RingPainter(v, stroke, fg, bg)),
          );
    return SizedBox.square(
      dimension: size,
      child: Stack(alignment: Alignment.center, children: [ring, ?child]),
    );
  }
}

class _Spinner extends StatefulWidget {
  const _Spinner({required this.size, required this.stroke, required this.color, required this.track});
  final double size;
  final double stroke;
  final Color color;
  final Color track;

  @override
  State<_Spinner> createState() => _SpinnerState();
}

class _SpinnerState extends State<_Spinner> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))
    ..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _c,
    child: CustomPaint(
      size: Size.square(widget.size),
      painter: _RingPainter(0.28, widget.stroke, widget.color, widget.track),
    ),
  );
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.value, this.stroke, this.color, this.track);
  final double value;
  final double stroke;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(stroke / 2);
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = track;
    canvas.drawArc(rect, 0, math.pi * 2, false, base);
    if (value <= 0) return;
    final fg = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas.drawArc(rect, -math.pi / 2, math.pi * 2 * value, false, fg);
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.value != value || old.color != color || old.track != track || old.stroke != stroke;
}

/// The download control for a track, album, playlist or mix.
///
/// Pass [tracks] / [title] / [subtitle] / [coverId] when the screen already has them (saves a
/// request); otherwise they're fetched when the user taps. [id] is the album/playlist/track id
/// (int) or the mix id (String).
class DownloadButton extends ConsumerStatefulWidget {
  const DownloadButton(
    this.kind,
    this.id, {
    super.key,
    this.tracks,
    this.title,
    this.subtitle,
    this.coverId,
    this.size = 40,
    this.color,
  });

  final DownloadKind kind;
  final Object id;
  final List<Track>? tracks;
  final String? title;
  final String? subtitle;
  final String? coverId;
  final double size;

  /// Icon colour when idle (default: primary text).
  final Color? color;

  @override
  ConsumerState<DownloadButton> createState() => _DownloadButtonState();
}

class _DownloadButtonState extends ConsumerState<DownloadButton> {
  bool _busy = false;

  (DownloadKind, String) get _key => (widget.kind, '${widget.id}');

  Iterable<Id> _trackIds(DownloadsSnapshot snap) {
    if (widget.kind == DownloadKind.track) return [widget.id as int];
    return snap.collection(widget.kind, '${widget.id}')?.trackIds ?? const [];
  }

  Future<void> _download() async {
    final actions = ref.read(downloadActionsProvider);
    if (!actions.available) {
      showToast(context, const DownloadsUnavailable().message, error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final n = await actions.download(
        widget.kind,
        widget.id,
        tracks: widget.tracks,
        title: widget.title,
        subtitle: widget.subtitle,
        coverId: widget.coverId,
      );
      if (!mounted) return;
      final snap = ref.read(downloadsProvider);
      final note = snap.lock != null
          ? ' · unlocks after check-in'
          : snap.block == DownloadBlock.waitingForWifi
          ? ' · waiting for Wi-Fi'
          : '';
      showToast(
        context,
        widget.kind == DownloadKind.track ? 'Downloading$note' : 'Downloading ${n == 1 ? '1 song' : '$n songs'}$note',
        icon: Icons.download_rounded,
        actionLabel: 'View',
        onAction: () => context.open(AppRoutes.downloads),
      );
    } catch (e) {
      if (mounted) showToast(context, "Couldn't start the download", error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _menu(CollectionProgress p) {
    final actions = ref.read(downloadActionsProvider);
    final ids = _trackIds(ref.read(downloadsProvider)).toList();
    final noun = widget.kind == DownloadKind.track ? 'download' : '${widget.kind.label.toLowerCase()} download';
    showContextMenu(
      context,
      actions: [
        if (p.status == CollectionStatus.downloading || p.status == CollectionStatus.queued)
          MenuAction(label: 'Pause', icon: Icons.pause_rounded, onSelected: () => actions.pause(ids)),
        if (p.status == CollectionStatus.paused)
          MenuAction(label: 'Resume', icon: Icons.play_arrow_rounded, onSelected: () => actions.resume(ids)),
        if (p.status == CollectionStatus.failed)
          MenuAction(label: 'Try again', icon: Icons.refresh_rounded, onSelected: () => actions.retry(ids)),
        if (p.isDownloaded && widget.kind != DownloadKind.track && p.done < p.total)
          MenuAction(label: 'Download the rest', icon: Icons.download_rounded, onSelected: _download),
        MenuAction(
          label: 'Open Downloads',
          icon: Icons.download_done_rounded,
          onSelected: () => context.open(AppRoutes.downloads),
        ),
        MenuAction(
          label: p.isDownloaded ? 'Remove $noun' : 'Cancel $noun',
          icon: p.isDownloaded ? Icons.delete_outline_rounded : Icons.close_rounded,
          destructive: true,
          onSelected: () async {
            await actions.remove(widget.kind, widget.id);
            if (mounted) showToast(context, p.isDownloaded ? 'Removed from this device' : 'Download cancelled');
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final p = ref.watch(collectionDownloadProvider(_key));
    final locked = ref.watch(downloadsProvider.select((s) => s.lock != null && s.ready));
    final size = widget.size;
    final icon = size * 0.52;
    final idle = widget.color ?? c.textPrimary;

    final (Widget child, String tip) = switch (p.status) {
      _ when _busy => (DownloadProgressRing(progress: null, size: size * 0.62), 'Preparing download'),
      CollectionStatus.none => (Icon(Icons.download_for_offline_outlined, size: icon * 1.1, color: idle), 'Download'),
      CollectionStatus.done => (
        Container(
          width: size * 0.62,
          height: size * 0.62,
          decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
          child: Icon(locked ? Icons.lock_rounded : Icons.arrow_downward_rounded, size: icon * 0.72, color: c.onAccent),
        ),
        locked ? 'Downloaded · locked until check-in' : 'Downloaded',
      ),
      CollectionStatus.queued => (
        DownloadProgressRing(
          progress: p.fraction > 0 ? p.fraction : null,
          size: size * 0.62,
          child: Icon(Icons.stop_rounded, size: icon * 0.5, color: c.accent),
        ),
        'Waiting to download',
      ),
      CollectionStatus.downloading => (
        DownloadProgressRing(
          progress: p.fraction,
          size: size * 0.62,
          child: Icon(Icons.stop_rounded, size: icon * 0.5, color: c.accent),
        ),
        'Downloading ${(p.fraction * 100).round()}%',
      ),
      CollectionStatus.paused => (
        DownloadProgressRing(
          progress: p.fraction,
          size: size * 0.62,
          color: c.textSecondary,
          child: Icon(Icons.pause_rounded, size: icon * 0.55, color: c.textSecondary),
        ),
        'Paused',
      ),
      CollectionStatus.failed => (Icon(Icons.error_outline_rounded, size: icon, color: c.danger), 'Download failed'),
    };

    return Tooltip(
      message: tip,
      child: Semantics(
        button: true,
        label: tip,
        child: Pressable(
          onTap: _busy ? null : (p.status == CollectionStatus.none ? _download : () => _menu(p)),
          scale: 0.9,
          borderRadius: Radii.circular(size),
          builder: (context, hovered, child) => AnimatedContainer(
            duration: Motion.fast,
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: hovered ? c.textPrimary.withValues(alpha: 0.08) : Colors.transparent,
            ),
            child: child,
          ),
          child: Center(
            child: AnimatedSwitcher(
              duration: Motion.medium,
              switchInCurve: Motion.soft,
              transitionBuilder: (w, a) => ScaleTransition(
                scale: Tween(begin: 0.6, end: 1.0).animate(a),
                child: FadeTransition(opacity: a, child: w),
              ),
              child: KeyedSubtree(
                key: ValueKey(p.status == CollectionStatus.none && !_busy ? 'idle' : p.status),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Small pink "downloaded" mark for track rows (shrinks to nothing otherwise); a ring while
/// the track is downloading.
class DownloadedBadge extends ConsumerWidget {
  const DownloadedBadge(this.trackId, {super.key, this.size = 14});
  final Id trackId;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final item = ref.watch(trackDownloadProvider(trackId));
    if (item == null || item.state == DownloadState.failed || item.state == DownloadState.evicted) {
      return const SizedBox.shrink();
    }
    final Widget w = item.isDone
        ? Container(
            width: size,
            height: size,
            decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
            child: Icon(Icons.arrow_downward_rounded, size: size * 0.72, color: c.onAccent),
          )
        : DownloadProgressRing(progress: item.progress, size: size, stroke: 1.8);
    return Tooltip(message: item.isDone ? 'Downloaded' : 'Downloading', child: w);
  }
}

/// "Download" or "Remove download" for a track menu (empty where downloads aren't available).
List<MenuAction> downloadMenuActions(BuildContext context, WidgetRef ref, Track t) {
  final actions = ref.read(downloadActionsProvider);
  if (!actions.available) return const [];
  final item = ref.read(downloadsProvider).item(t.id);
  final present = item != null && item.state != DownloadState.evicted;
  if (!present || item.state == DownloadState.failed) {
    return [
      MenuAction(
        label: item?.state == DownloadState.failed ? 'Retry download' : 'Download',
        icon: Icons.download_for_offline_outlined,
        onSelected: () async {
          try {
            await actions.download(DownloadKind.track, t.id, tracks: [t]);
            if (context.mounted) {
              showToast(
                context,
                'Downloading "${t.title}"',
                icon: Icons.download_rounded,
                actionLabel: 'View',
                onAction: () => context.open(AppRoutes.downloads),
              );
            }
          } catch (_) {
            if (context.mounted) showToast(context, "Couldn't start the download", error: true);
          }
        },
      ),
    ];
  }
  return [
    MenuAction(
      label: item.isDone ? 'Remove download' : 'Cancel download',
      icon: item.isDone ? Icons.delete_outline_rounded : Icons.close_rounded,
      onSelected: () async {
        await actions.removeTracks([t.id]);
        if (context.mounted) showToast(context, item.isDone ? 'Removed from this device' : 'Download cancelled');
      },
    ),
  ];
}
