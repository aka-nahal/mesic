// The desktop mini player: the whole window becomes one small card (cover, song, seek bar,
// previous / play / next, like, keep on top, back to the full window). The rest of the app
// stays alive behind it (offstage, tickers paused), so leaving it is instant.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/desktop_window.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';

/// Shows [child] (the app), or the mini player in its place while it is on.
class MiniPlayerHost extends ConsumerStatefulWidget {
  const MiniPlayerHost({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<MiniPlayerHost> createState() => _MiniPlayerHostState();
}

class _MiniPlayerHostState extends ConsumerState<MiniPlayerHost> {
  /// The window's size before the mini player: the hidden app keeps that layout (offstage
  /// widgets are still laid out, and at the mini size its pages would overflow).
  Size _full = const Size(1280, 800);

  @override
  Widget build(BuildContext context) {
    final mini = ref.watch(miniPlayerProvider);
    return LayoutBuilder(
      builder: (context, box) {
        if (!mini) _full = box.biggest;
        final size = mini ? _full : box.biggest;
        return Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: mini,
              child: TickerMode(
                enabled: !mini,
                // Always the same widgets (so the app's state survives the switch); only the
                // size changes.
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: size.width,
                  maxWidth: size.width,
                  minHeight: size.height,
                  maxHeight: size.height,
                  child: widget.child,
                ),
              ),
            ),
            // Its own overlay: it sits above the app's navigator (tooltips, toasts).
            if (mini) Overlay(initialEntries: [OverlayEntry(builder: (_) => const MiniPlayerWindow())]),
          ],
        );
      },
    );
  }
}

class MiniPlayerWindow extends ConsumerWidget {
  const MiniPlayerWindow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final track = ref.watch(currentTrackProvider);
    final s = ref.watch(playerProvider);
    final p = ref.read(playerProvider.notifier);
    final remote = ref.watch(remoteNowPlayingProvider);
    final has = track != null;
    final playing = remote?.playing ?? s.playing;
    final onTop = ref.watch(desktopWindowPrefsProvider.select((x) => x.miniOnTop));
    final liked = track == null ? false : watchLiked(ref, track);
    return Material(
      color: c.background,
      child: LayoutBuilder(
        builder: (context, box) {
          final art = (box.maxHeight - Space.md * 2).clamp(48.0, 160.0);
          return Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Row(
              children: [
                if (box.maxWidth >= 300)
                  Padding(
                    padding: const EdgeInsets.only(right: Space.md),
                    child: track == null
                        ? Container(
                            width: art,
                            height: art,
                            decoration: BoxDecoration(color: c.surface, borderRadius: Radii.circular(Radii.artSmall)),
                            child: Icon(Icons.music_note_rounded, color: c.textTertiary),
                          )
                        : Artwork(coverId: track.coverId, size: art, radius: Radii.artSmall, seed: track.album),
                  ),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              track?.title ?? 'Nothing playing',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.bodyStrong.copyWith(fontSize: 14),
                            ),
                          ),
                          CircleIconButton(
                            icon: onTop ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                            size: 28,
                            iconSize: 15,
                            active: onTop,
                            iconColor: onTop ? null : c.textSecondary,
                            tooltip: onTop ? 'Stop keeping on top' : 'Keep on top',
                            onPressed: () => ref
                                .read(desktopWindowPrefsProvider.notifier)
                                .set(ref.read(desktopWindowPrefsProvider).copyWith(miniOnTop: !onTop)),
                          ),
                          CircleIconButton(
                            icon: Icons.open_in_full_rounded,
                            size: 28,
                            iconSize: 15,
                            iconColor: c.textSecondary,
                            tooltip: 'Back to the full window',
                            onPressed: () => ref.read(miniPlayerProvider.notifier).exit(),
                          ),
                        ],
                      ),
                      if (track != null)
                        Text(track.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                      if (box.maxHeight >= 120)
                        const SizedBox(height: 18, child: SeekBar(showTimes: false, height: 18)),
                      Row(
                        children: [
                          CircleIconButton(
                            icon: Icons.skip_previous_rounded,
                            size: 32,
                            iconSize: 22,
                            tooltip: 'Previous',
                            onPressed: has ? p.previous : null,
                          ),
                          const SizedBox(width: Space.xs),
                          PlayButton(
                            playing: playing,
                            buffering: remote == null && s.buffering,
                            size: 34,
                            color: c.textPrimary,
                            iconColor: c.background,
                            onPressed: has ? p.toggle : null,
                            tooltip: playing ? 'Pause' : 'Play',
                          ),
                          const SizedBox(width: Space.xs),
                          CircleIconButton(
                            icon: Icons.skip_next_rounded,
                            size: 32,
                            iconSize: 22,
                            tooltip: 'Next',
                            onPressed: has ? p.next : null,
                          ),
                          const Spacer(),
                          if (track != null)
                            CircleIconButton(
                              icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                              iconColor: liked ? c.accentStrong : c.textSecondary,
                              size: 30,
                              iconSize: 17,
                              tooltip: liked ? 'Remove from Liked Songs' : 'Add to Liked Songs',
                              onPressed: () => toggleLike(context, ref, track),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
