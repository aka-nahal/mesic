// Full-screen lyrics over the song's colours: synced lines follow the music, tap one to jump.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import '../ambient/ambient_prefs.dart';
import 'lyrics_match.dart';
import 'lyrics_view.dart';

class LyricsScreen extends ConsumerWidget {
  const LyricsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(currentTrackProvider);
    final desktop = Breakpoints.isDesktop(context);
    final c = context.colors;
    final t = context.text;
    final gutter = Space.gutter(context);
    return ArtworkBackdrop(
      coverId: track?.coverId,
      intensity: 0.85,
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(gutter - Space.xs, Space.md, gutter, Space.sm),
              child: Row(
                children: [
                  CircleIconButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: 'Back',
                    onPressed: () => context.canPop() ? context.pop() : context.goTo(AppRoutes.home),
                  ),
                  const SizedBox(width: Space.sm),
                  if (track != null) ...[
                    Artwork(coverId: track.coverId, size: 44, radius: Radii.artSmall, seed: track.album),
                    const SizedBox(width: Space.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
                          Text(
                            track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodySmall.copyWith(color: c.textPrimary.withValues(alpha: 0.7)),
                          ),
                        ],
                      ),
                    ),
                  ] else
                    const Spacer(),
                  if (track != null)
                    CircleIconButton(
                      icon: Icons.manage_search_rounded,
                      tooltip: 'Choose lyrics',
                      onPressed: () => showLyricsMatches(
                        context,
                        ref,
                        track,
                        current: ref.read(lyricsProvider(track.id)).value?.source,
                      ),
                    ),
                  if (track != null && ambientSupported)
                    CircleIconButton(
                      icon: Icons.dark_mode_rounded,
                      tooltip: 'Ambient display',
                      onPressed: () => context.open(AppRoutes.ambient),
                    ),
                ],
              ),
            ),
            Expanded(
              child: track == null
                  ? const EmptyState(
                      title: 'Nothing is playing',
                      message: 'Play a song and its lyrics show up here, following along as it plays.',
                      icon: Icons.lyrics_rounded,
                    )
                  : Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 900),
                        child: LyricsView(
                          track: track,
                          fontSize: desktop ? 38 : 28,
                          padding: EdgeInsets.fromLTRB(gutter, Space.x4, gutter, Space.x4 + context.shellBottomInset),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
