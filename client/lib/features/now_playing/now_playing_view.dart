// The full now-playing view over the song's own colours.
//  * Phone: the expanded sheet (drag down to close, handled by the shell). Song / Lyrics /
//    Up next tabs share the top; title, seek bar and transport stay put below.
//  * Desktop: an immersive stage above the content (the player bar keeps the transport):
//    big swipeable cover, title, actions and the live quality chip, with Up next / Lyrics in
//    a side panel when there is room.
// Both: a soft Halo follows the music around the cover (Settings > Appearance), and full screen
// is one button (or a double-click on the cover on desktop) away.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/visualizer/visualizer_providers.dart';
import '../../core/visualizer/visualizer_settings.dart';
import '../../core/visualizer/visualizer_view.dart';
import '../../core/widgets/widgets.dart';
import '../ambient/ambient_prefs.dart';
import '../fullscreen/fullscreen_controller.dart';
import 'audio_panels.dart';
import 'lyrics_view.dart';
import 'np_artwork.dart';
import 'np_common.dart';
import 'np_rating.dart';
import 'quality_sheet.dart';
import 'queue_list.dart';

class NowPlayingView extends ConsumerWidget {
  const NowPlayingView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(currentTrackProvider);
    final desktop = Breakpoints.isDesktop(context);
    return ArtworkBackdrop(
      coverId: track?.coverId,
      child: track == null
          ? const SizedBox.expand()
          : desktop
          ? _DesktopLayout(track: track)
          : _PhoneLayout(track: track),
    );
  }
}

void _collapse(WidgetRef ref) => ref.read(nowPlayingPanelProvider.notifier).collapse();

void _fullscreen(WidgetRef ref, {bool lyrics = false}) => ref.read(fullscreenProvider.notifier).enter(lyrics: lyrics);

/// The swipeable cover, with the music's soft halo behind it when that's on (not in calm mode
/// or battery saver). The halo only exists while Now Playing is open.
class _AccentArtwork extends ConsumerWidget {
  const _AccentArtwork({required this.size, this.onDoubleTap});
  final double size;
  final VoidCallback? onDoubleTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(visualizerSettingsProvider);
    final show = s.on && s.accent && !calmOf(context, s) && !ref.watch(powerSaveProvider);
    final art = SwipeArtwork(size: size, onDoubleTap: onDoubleTap);
    if (!show) return art;
    final edge = size * 0.25;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: -edge,
            top: -edge,
            width: size + edge * 2,
            height: size + edge * 2,
            child: IgnorePointer(
              child: VisualizerView(
                style: VisualizerStyle.halo,
                accent: true,
                intensity: 0.45,
                focus: Rect.fromLTWH(edge, edge, size, size),
              ),
            ),
          ),
          art,
        ],
      ),
    );
  }
}

enum _Tab { song, lyrics, queue }

/// Actions for the "more" menu on both layouts.
List<MenuAction> _moreActions(BuildContext context, WidgetRef ref, Track track, {bool phone = false}) =>
    trackMenuActions(
      context,
      ref,
      track,
      extra: [
        MenuAction(label: 'Share', icon: Icons.ios_share_rounded, onSelected: () => shareTrack(context, ref, track)),
        if (phone)
          MenuAction(
            label: 'Rate this song',
            icon: Icons.star_outline_rounded,
            onSelected: () => showRatingSheet(context, track),
          ),
        if (ambientSupported)
          MenuAction(
            label: 'Ambient display',
            icon: Icons.dark_mode_rounded,
            onSelected: () => context.open(AppRoutes.ambient),
          ),
        MenuAction(label: 'Sleep timer', icon: Icons.bedtime_outlined, onSelected: () => showSleepTimerSheet(context)),
        MenuAction(
          label: 'Speed, crossfade and loudness',
          icon: Icons.tune_rounded,
          onSelected: () => showPlaybackSheet(context),
        ),
        MenuAction(
          label: 'Sound quality',
          icon: Icons.high_quality_rounded,
          onSelected: () => showQualitySheet(context),
        ),
      ],
    );

// ---------------------------------------------------------------------------------------------
// Phone

class _PhoneLayout extends ConsumerStatefulWidget {
  const _PhoneLayout({required this.track});
  final Track track;

  @override
  ConsumerState<_PhoneLayout> createState() => _PhoneLayoutState();
}

class _PhoneLayoutState extends ConsumerState<_PhoneLayout> {
  _Tab _tab = _Tab.song;

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    final size = MediaQuery.sizeOf(context);
    final queue = ref.watch(playerProvider.select((s) => s.queue));
    final source = queueSource(queue);
    final art = (size.width - Space.xxl * 2).clamp(140.0, size.height * 0.42);
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.md, Space.xs, Space.md, 0),
            child: Row(
              children: [
                CircleIconButton(
                  icon: Icons.keyboard_arrow_down_rounded,
                  size: 44,
                  iconSize: 30,
                  tooltip: 'Close',
                  onPressed: () => _collapse(ref),
                ),
                const SizedBox(width: 44),
                Expanded(child: _SourceLabel(source: source, centered: true)),
                CircleIconButton(
                  icon: Icons.fullscreen_rounded,
                  size: 44,
                  iconSize: 28,
                  tooltip: 'Full screen',
                  onPressed: () => _fullscreen(ref),
                ),
                CircleIconButton(
                  icon: Icons.more_horiz_rounded,
                  size: 44,
                  tooltip: 'More',
                  onPressed: () => showContextMenu(context, actions: _moreActions(context, ref, track, phone: true)),
                ),
              ],
            ),
          ),
          const SizedBox(height: Space.sm),
          _Tabs(selected: _tab, onChanged: (t) => setState(() => _tab = t)),
          Expanded(
            child: AnimatedSwitcher(
              duration: Motion.medium,
              switchInCurve: Motion.emphasized,
              transitionBuilder: (child, a) => FadeTransition(
                opacity: a,
                child: ScaleTransition(scale: Tween(begin: 0.97, end: 1.0).animate(a), child: child),
              ),
              child: switch (_tab) {
                _Tab.song => Center(
                  key: const ValueKey('song'),
                  child: _AccentArtwork(size: art),
                ),
                _Tab.lyrics => LyricsView(
                  key: ValueKey('lyrics${track.id}'),
                  track: track,
                  fontSize: 24,
                  showSource: false,
                  padding: const EdgeInsets.fromLTRB(Space.xxl, Space.xl, Space.xxl, Space.lg),
                ),
                _Tab.queue => const CustomScrollView(
                  key: ValueKey('queue'),
                  slivers: [
                    QueueSliver(compact: true, horizontalPadding: Space.sm),
                    SliverToBoxAdapter(child: SizedBox(height: Space.xl)),
                  ],
                ),
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.xxl),
            child: Column(
              children: [
                const SizedBox(height: Space.md),
                _TitleRow(track: track, thumbnail: _tab != _Tab.song),
                const SizedBox(height: Space.md),
                const SeekBar(),
                const SizedBox(height: Space.xs),
                const _Transport(),
                const SizedBox(height: Space.sm),
                _BottomRow(track: track),
                const SizedBox(height: Space.sm),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SourceLabel extends StatelessWidget {
  const _SourceLabel({required this.source, this.centered = false});
  final ({String overline, String name}) source;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    return Column(
      crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(source.overline, style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.7), fontSize: 10)),
        const SizedBox(height: 2),
        Text(source.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.label),
      ],
    );
  }
}

/// Song · Lyrics · Up next, as a small glassy segmented control.
class _Tabs extends StatelessWidget {
  const _Tabs({required this.selected, required this.onChanged, this.tabs = _Tab.values});
  final _Tab selected;
  final ValueChanged<_Tab> onChanged;
  final List<_Tab> tabs;

  static String label(_Tab t) => switch (t) {
    _Tab.song => 'Song',
    _Tab.lyrics => 'Lyrics',
    _Tab.queue => 'Up next',
  };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.18), borderRadius: Radii.circular(Radii.pill)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final tab in tabs)
            Semantics(
              selected: tab == selected,
              button: true,
              child: Pressable(
                onTap: () => onChanged(tab),
                borderRadius: Radii.circular(Radii.pill),
                child: AnimatedContainer(
                  duration: Motion.medium,
                  curve: Motion.emphasized,
                  padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: 7),
                  decoration: BoxDecoration(
                    color: tab == selected ? c.textPrimary.withValues(alpha: 0.92) : Colors.transparent,
                    borderRadius: Radii.circular(Radii.pill),
                  ),
                  child: Text(
                    label(tab),
                    style: t.label.copyWith(
                      color: tab == selected ? c.background : c.textPrimary.withValues(alpha: 0.8),
                      fontWeight: FontWeight.w700,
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

class _TitleRow extends ConsumerWidget {
  const _TitleRow({required this.track, this.thumbnail = false});
  final Track track;
  final bool thumbnail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.text;
    final c = context.colors;
    final liked = watchLiked(ref, track);
    return Row(
      children: [
        AnimatedSize(
          duration: Motion.medium,
          curve: Motion.emphasized,
          child: thumbnail
              ? Padding(
                  padding: const EdgeInsets.only(right: Space.md),
                  child: Artwork(coverId: track.coverId, size: 48, radius: Radii.artSmall, seed: track.album),
                )
              : const SizedBox.shrink(),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AnimatedSwitcher(
                duration: Motion.medium,
                layoutBuilder: (cur, prev) => Stack(alignment: Alignment.centerLeft, children: [...prev, ?cur]),
                child: Text(
                  track.title,
                  key: ValueKey(track.id),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.titleLarge.copyWith(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.3),
                ),
              ),
              const SizedBox(height: 2),
              Pressable(
                onTap: () => context.openArtist(track.artistId),
                child: Text(
                  track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.72)),
                ),
              ),
            ],
          ),
        ),
        CircleIconButton(
          icon: Icons.playlist_add_rounded,
          size: 44,
          tooltip: 'Add to playlist',
          onPressed: () => showAddToPlaylist(context, [track]),
        ),
        CircleIconButton(
          icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          iconColor: liked ? c.accentStrong : c.textPrimary,
          size: 44,
          tooltip: liked ? 'Remove from Liked Songs' : 'Add to Liked Songs',
          onPressed: () => toggleLike(context, ref, track),
        ),
      ],
    );
  }
}

/// Shuffle · previous · play · next · repeat.
class _Transport extends ConsumerWidget {
  const _Transport();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(playerProvider);
    final p = ref.read(playerProvider.notifier);
    final c = context.colors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        CircleIconButton(
          icon: Icons.shuffle_rounded,
          active: s.shuffle,
          tooltip: s.shuffle ? 'Shuffle: on' : 'Shuffle: off',
          size: 48,
          onPressed: p.toggleShuffle,
        ),
        CircleIconButton(
          icon: Icons.skip_previous_rounded,
          size: 56,
          iconSize: 38,
          tooltip: 'Previous',
          onPressed: p.previous,
        ),
        PlayButton(
          playing: s.playing,
          buffering: s.buffering,
          size: 72,
          color: c.textPrimary,
          iconColor: c.background,
          onPressed: p.toggle,
        ),
        CircleIconButton(icon: Icons.skip_next_rounded, size: 56, iconSize: 38, tooltip: 'Next', onPressed: p.next),
        CircleIconButton(
          icon: s.repeat == QueueRepeat.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
          active: s.repeat != QueueRepeat.off,
          tooltip: switch (s.repeat) {
            QueueRepeat.off => 'Repeat: off',
            QueueRepeat.all => 'Repeat: all',
            QueueRepeat.one => 'Repeat: this song',
          },
          size: 48,
          onPressed: p.cycleRepeat,
        ),
      ],
    );
  }
}

class _BottomRow extends ConsumerWidget {
  const _BottomRow({required this.track});
  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final error = ref.watch(playerProvider.select((s) => s.error));
    final c = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.sm),
            child: Text(
              error,
              style: context.text.caption.copyWith(color: c.danger),
              textAlign: TextAlign.center,
            ),
          ),
        Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: LiveQualityChip(detail: true, foreground: c.textPrimary.withValues(alpha: 0.85)),
              ),
            ),
            const SizedBox(width: Space.sm),
            const _SleepButton(),
            CircleIconButton(
              icon: Icons.ios_share_rounded,
              tooltip: 'Share',
              onPressed: () => shareTrack(context, ref, track),
            ),
          ],
        ),
      ],
    );
  }
}

/// Moon button; lit (with the minutes left) while the sleep timer runs.
class _SleepButton extends ConsumerStatefulWidget {
  const _SleepButton();

  @override
  ConsumerState<_SleepButton> createState() => _SleepButtonState();
}

class _SleepButtonState extends ConsumerState<_SleepButton> {
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(playerProvider);
    final on = s.sleepTimerOn;
    if (on && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 20), (_) => mounted ? setState(() {}) : null);
    } else if (!on && _tick != null) {
      _tick!.cancel();
      _tick = null;
    }
    final c = context.colors;
    final label = sleepLabel(s, DateTime.now());
    final at = s.sleepAt;
    final short = s.sleepAtEndOfTrack
        ? 'END'
        : at == null
        ? null
        : '${(at.difference(DateTime.now()).inSeconds / 60).ceil().clamp(0, 999)}′';
    return Tooltip(
      message: label ?? 'Sleep timer',
      child: Pressable(
        onTap: () => showSleepTimerSheet(context),
        borderRadius: Radii.circular(Radii.pill),
        child: AnimatedContainer(
          duration: Motion.medium,
          height: 40,
          padding: EdgeInsets.symmetric(horizontal: on ? Space.md : Space.sm),
          decoration: BoxDecoration(
            color: on ? c.accent.withValues(alpha: 0.18) : Colors.transparent,
            borderRadius: Radii.circular(Radii.pill),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(on ? Icons.bedtime_rounded : Icons.bedtime_outlined, size: 22, color: on ? c.accentStrong : null),
              if (short != null) ...[
                const SizedBox(width: Space.xs),
                Text(short, style: context.text.label.copyWith(color: c.accentStrong)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Desktop

class _DesktopLayout extends ConsumerStatefulWidget {
  const _DesktopLayout({required this.track});
  final Track track;

  @override
  ConsumerState<_DesktopLayout> createState() => _DesktopLayoutState();
}

class _DesktopLayoutState extends ConsumerState<_DesktopLayout> {
  _Tab _panel = _Tab.queue;

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    final t = context.text;
    final c = context.colors;
    final size = MediaQuery.sizeOf(context);
    final side = size.width >= 1180;
    final queue = ref.watch(playerProvider.select((s) => s.queue));
    final source = queueSource(queue);
    final art = (size.height * 0.5).clamp(220.0, side ? 520.0 : 560.0);
    final textMax = side ? 560.0 : 640.0;
    return Stack(
      children: [
        Row(
          children: [
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  // The halo reaches past the cover.
                  clipBehavior: Clip.none,
                  padding: const EdgeInsets.symmetric(horizontal: Space.x5, vertical: Space.x5),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: textMax),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _AccentArtwork(size: art, onDoubleTap: () => _fullscreen(ref)),
                        const SizedBox(height: Space.x4),
                        AnimatedSwitcher(
                          duration: Motion.medium,
                          child: Text(
                            track.title,
                            key: ValueKey(track.id),
                            maxLines: 2,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: t.display.copyWith(fontSize: 44, height: 1.05, letterSpacing: -1.2),
                          ),
                        ),
                        const SizedBox(height: Space.sm),
                        Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _Link(text: track.artist, onTap: () => context.openArtist(track.artistId), strong: true),
                            Text('  ·  ', style: t.title.copyWith(color: c.textSecondary)),
                            _Link(
                              text: dotJoin([track.album, track.year?.toString()]),
                              onTap: () => context.openAlbum(track.albumId),
                            ),
                          ],
                        ),
                        const SizedBox(height: Space.xl),
                        _DesktopActions(track: track),
                        const SizedBox(height: Space.lg),
                        const LiveQualityChip(detail: true),
                        Consumer(
                          builder: (context, ref, _) {
                            final reason = ref.watch(currentQualityProvider.select((q) => q?.reason));
                            return reason == null
                                ? const SizedBox.shrink()
                                : Padding(
                                    padding: const EdgeInsets.only(top: Space.sm),
                                    child: Text(reason, style: t.caption.copyWith(color: c.warning)),
                                  );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (side)
              Padding(
                padding: const EdgeInsets.fromLTRB(0, Space.lg, Space.lg, Space.lg),
                child: _SidePanel(track: track, tab: _panel, onTab: (t) => setState(() => _panel = t)),
              ),
          ],
        ),
        Positioned(
          top: Space.lg,
          left: Space.lg,
          child: Row(
            children: [
              CircleIconButton(
                icon: Icons.keyboard_arrow_down_rounded,
                filled: true,
                color: Colors.black.withValues(alpha: 0.25),
                size: 44,
                iconSize: 30,
                tooltip: 'Close (Esc)',
                onPressed: () => _collapse(ref),
              ),
              const SizedBox(width: Space.sm),
              CircleIconButton(
                icon: Icons.fullscreen_rounded,
                filled: true,
                color: Colors.black.withValues(alpha: 0.25),
                size: 44,
                iconSize: 26,
                tooltip: 'Full screen (F)',
                onPressed: () => _fullscreen(ref),
              ),
              const SizedBox(width: Space.md),
              _SourceLabel(source: source),
            ],
          ),
        ),
      ],
    );
  }
}

class _Link extends StatelessWidget {
  const _Link({required this.text, required this.onTap, this.strong = false});
  final String text;
  final VoidCallback onTap;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        onTap: onTap,
        child: Text(
          text,
          style: (strong ? t.title.copyWith(fontWeight: FontWeight.w700) : t.title).copyWith(
            color: strong ? c.textPrimary.withValues(alpha: 0.9) : c.textSecondary,
            decoration: hovered ? TextDecoration.underline : null,
            decorationColor: c.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _DesktopActions extends ConsumerWidget {
  const _DesktopActions({required this.track});
  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final liked = watchLiked(ref, track);
    final bg = Colors.black.withValues(alpha: 0.2);
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: Space.sm,
      runSpacing: Space.sm,
      children: [
        CircleIconButton(
          icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          iconColor: liked ? c.accentStrong : c.textPrimary,
          filled: true,
          color: bg,
          size: 44,
          tooltip: liked ? 'Remove from Liked Songs (Ctrl+L)' : 'Add to Liked Songs (Ctrl+L)',
          onPressed: () => toggleLike(context, ref, track),
        ),
        CircleIconButton(
          icon: Icons.playlist_add_rounded,
          filled: true,
          color: bg,
          size: 44,
          tooltip: 'Add to playlist',
          onPressed: () => showAddToPlaylist(context, [track]),
        ),
        CircleIconButton(
          icon: Icons.ios_share_rounded,
          filled: true,
          color: bg,
          size: 44,
          tooltip: 'Copy a share link',
          onPressed: () => shareTrack(context, ref, track),
        ),
        Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: Space.md),
          decoration: BoxDecoration(color: bg, borderRadius: Radii.circular(Radii.pill)),
          child: StarRating(track: track),
        ),
        const _SleepButton(),
        CircleIconButton(
          icon: Icons.more_horiz_rounded,
          filled: true,
          color: bg,
          size: 44,
          tooltip: 'More',
          onPressed: () => showContextMenu(context, actions: _moreActions(context, ref, track)),
        ),
      ],
    );
  }
}

/// Up next / Lyrics on a frosted panel at the right.
class _SidePanel extends ConsumerWidget {
  const _SidePanel({required this.track, required this.tab, required this.onTab});
  final Track track;
  final _Tab tab;
  final ValueChanged<_Tab> onTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    return Container(
      width: 400,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.22),
        borderRadius: Radii.circular(Radii.xl),
        border: Border.all(color: c.textPrimary.withValues(alpha: 0.08)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.md, Space.sm),
            child: Row(
              children: [
                _Tabs(selected: tab, onChanged: onTab, tabs: const [_Tab.queue, _Tab.lyrics]),
                const Spacer(),
                CircleIconButton(
                  icon: tab == _Tab.queue ? Icons.open_in_new_rounded : Icons.fullscreen_rounded,
                  size: 36,
                  iconSize: 18,
                  tooltip: tab == _Tab.queue ? 'Open the queue' : 'Full-screen lyrics',
                  onPressed: () => tab == _Tab.queue ? context.open(AppRoutes.queue) : _fullscreen(ref, lyrics: true),
                ),
              ],
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: Motion.medium,
              child: tab == _Tab.queue
                  ? const CustomScrollView(
                      key: ValueKey('q'),
                      slivers: [
                        QueueSliver(compact: true, horizontalPadding: Space.sm),
                        SliverToBoxAdapter(child: SizedBox(height: Space.xl)),
                      ],
                    )
                  : LyricsView(
                      key: ValueKey('l${track.id}'),
                      track: track,
                      fontSize: 24,
                      padding: const EdgeInsets.fromLTRB(Space.xl, Space.lg, Space.xl, Space.lg),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
