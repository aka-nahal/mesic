// Close matches: when no lyrics were found for a song, the song on LRCLIB with the closest
// name (a typo, another spelling, another artist credit) is offered with a preview, and the
// user says whether it is the same song. A yes keeps those lyrics for the song for good: on
// the server for everyone (PUT /tracks/{id}/lyrics/match), on this device for local songs.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/local/local_library.dart';
import '../../core/models/models.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'lyrics_view.dart' show lyricsProvider;

/// Songs on LRCLIB with a name close to [Id]'s, best first; empty when there are none or the
/// server doesn't look lyrics up online.
final lyricsMatchesProvider = FutureProvider.autoDispose.family<List<LyricsMatch>, Id>((ref, id) async {
  if (isLocalId(id)) return ref.read(localLibraryProvider.notifier).lyricsMatches(id);
  return ref.read(apiProvider).lyricsMatches(id);
});

/// Keeps [m]'s lyrics for [t] (the user confirmed the match). True when they were saved.
Future<bool> attachLyricsMatch(BuildContext context, WidgetRef ref, Track t, LyricsMatch m) async {
  try {
    if (isLocalId(t.id)) {
      final l = await ref.read(localLibraryProvider.notifier).attachLyricsMatch(t.id, m);
      if (l == null) throw StateError('no lyrics');
    } else {
      await ref.read(apiProvider).attachLyricsMatch(t.id, m.lrclibId);
    }
    ref.invalidate(lyricsProvider(t.id));
    ref.invalidate(lyricsMatchesProvider(t.id));
    if (context.mounted) {
      showToast(context, 'Lyrics saved for “${t.title}”', icon: Icons.lyrics_rounded);
    }
    return true;
  } catch (e) {
    debugPrint('Attaching lyrics failed: $e');
    if (context.mounted) showToast(context, "Couldn't save those lyrics", error: true);
    return false;
  }
}

/// Forgets lyrics matched by hand to server song [t]; they are looked up as usual again.
Future<void> detachLyricsMatch(BuildContext context, WidgetRef ref, Track t) async {
  try {
    if (isLocalId(t.id)) {
      await ref.read(localLibraryProvider.notifier).clearImportedLyrics(t.id);
    } else {
      await ref.read(apiProvider).detachLyricsMatch(t.id);
    }
    ref.invalidate(lyricsProvider(t.id));
    ref.invalidate(lyricsMatchesProvider(t.id));
    if (context.mounted) showToast(context, 'Forgot the matched lyrics', icon: Icons.link_off_rounded);
  } catch (e) {
    debugPrint('Detaching lyrics failed: $e');
    if (context.mounted) showToast(context, "Couldn't change the lyrics right now", error: true);
  }
}

/// All close matches of [t] in a sheet; picking one keeps its lyrics. [current]: the source of
/// the lyrics shown now ("matched" adds a way to forget them).
Future<void> showLyricsMatches(BuildContext context, WidgetRef ref, Track t, {String? current}) => showMesicSheet<void>(
  context,
  title: 'Pick the lyrics for “${t.title}”',
  builder: (ctx) => _MatchesSheet(track: t, current: current),
);

/// "3:41", "Artist · Album · 3:41".
String _details(LyricsMatch m) => [
  if (m.artist.isNotEmpty) m.artist,
  if (m.album.isNotEmpty) m.album,
  if (m.durationMs != null) formatMs(m.durationMs!),
].join(' · ');

/// Under "no lyrics": the closest match, with a preview, and "is this it?". "Not it" moves to
/// the next one; nothing shows while looking or when there is no close match.
class LyricsMatchPrompt extends ConsumerStatefulWidget {
  const LyricsMatchPrompt({super.key, required this.track});
  final Track track;

  @override
  ConsumerState<LyricsMatchPrompt> createState() => _LyricsMatchPromptState();
}

class _LyricsMatchPromptState extends ConsumerState<LyricsMatchPrompt> {
  int _index = 0;
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final value = ref.watch(lyricsMatchesProvider(widget.track.id));
    final Widget child = value.when(
      skipLoadingOnRefresh: false,
      loading: () => Row(
        key: const ValueKey('looking'),
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.textTertiary)),
          const SizedBox(width: Space.sm),
          Flexible(child: Text('Looking for a song with a close name…', style: t.caption)),
        ],
      ),
      error: (_, _) => const SizedBox.shrink(key: ValueKey('error')),
      data: (all) {
        if (all.isEmpty) return const SizedBox.shrink(key: ValueKey('none'));
        if (_index >= all.length) {
          return Column(
            key: const ValueKey('done'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('No other close matches.', style: t.caption),
              TextButton(onPressed: () => setState(() => _index = 0), child: const Text('Start over')),
            ],
          );
        }
        final m = all[_index];
        return _MatchCard(
          key: ValueKey('match${m.lrclibId}'),
          match: m,
          busy: _busy,
          others: all.length - 1,
          onYes: () async {
            setState(() => _busy = true);
            await attachLyricsMatch(context, ref, widget.track, m);
            if (mounted) setState(() => _busy = false);
          },
          onNo: () => setState(() => _index++),
          onSeeAll: all.length > 1 ? () => showLyricsMatches(context, ref, widget.track) : null,
        );
      },
    );
    return AnimatedSize(
      duration: Motion.medium,
      curve: Motion.emphasized,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(duration: Motion.medium, child: child),
    );
  }
}

class _MatchCard extends StatelessWidget {
  const _MatchCard({
    super.key,
    required this.match,
    required this.busy,
    required this.others,
    required this.onYes,
    required this.onNo,
    this.onSeeAll,
  });
  final LyricsMatch match;
  final bool busy;
  final int others;
  final VoidCallback onYes;
  final VoidCallback onNo;
  final VoidCallback? onSeeAll;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final m = match;
    return Container(
      padding: const EdgeInsets.all(Space.lg),
      decoration: BoxDecoration(
        color: c.surfaceRaised.withValues(alpha: 0.72),
        borderRadius: Radii.circular(Radii.lg),
        border: Border.all(color: c.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('IS THIS THE SONG?', style: t.overline.copyWith(color: c.accentStrong)),
          const SizedBox(height: Space.sm),
          _MatchHeading(match: m),
          if (m.preview.isNotEmpty) ...[
            const SizedBox(height: Space.md),
            Container(
              padding: const EdgeInsets.only(left: Space.md),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: c.accent.withValues(alpha: 0.5), width: 2)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final line in m.preview)
                    Text(
                      line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodySmall.copyWith(color: c.textSecondary, height: 1.45),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: Space.lg),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              MesicButton.primary(
                label: 'Yes, use these',
                icon: Icons.check_rounded,
                size: ButtonSize.small,
                loading: busy,
                onPressed: busy ? null : onYes,
              ),
              MesicButton.ghost(
                label: others > 0 ? 'Not it' : 'No',
                icon: Icons.close_rounded,
                size: ButtonSize.small,
                onPressed: busy ? null : onNo,
              ),
              if (onSeeAll != null) TextButton(onPressed: busy ? null : onSeeAll, child: Text('See all ${others + 1}')),
            ],
          ),
          const SizedBox(height: Space.sm),
          Text('Your answer is remembered for this song.', style: t.caption.copyWith(color: c.textTertiary)),
        ],
      ),
    );
  }
}

/// Title, "artist · album · length" and a synced / text-only tag.
class _MatchHeading extends StatelessWidget {
  const _MatchHeading({required this.match});
  final LyricsMatch match;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final details = _details(match);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(match.title, style: t.bodyStrong, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (details.isNotEmpty) Text(details, style: t.caption, maxLines: 1, overflow: TextOverflow.ellipsis),
            ],
          ),
        ),
        const SizedBox(width: Space.sm),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 3),
          decoration: BoxDecoration(
            color: match.synced ? c.accentSoft : c.surfaceHigh,
            borderRadius: Radii.circular(Radii.pill),
          ),
          child: Text(
            match.synced ? 'Synced' : 'Text only',
            style: t.caption.copyWith(color: match.synced ? c.accentStrong : c.textSecondary),
          ),
        ),
      ],
    );
  }
}

class _MatchesSheet extends ConsumerWidget {
  const _MatchesSheet({required this.track, this.current});
  final Track track;
  final String? current;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.text;
    final value = ref.watch(lyricsMatchesProvider(track.id));
    final forget = current == 'matched' || (isLocalId(track.id) && current == 'lrclib');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.sm),
          child: Text('Songs on LRCLIB with a name close to this one. Pick the right one.', style: t.bodySmall),
        ),
        ...value.when(
          loading: () => const [
            Padding(
              padding: EdgeInsets.all(Space.xxl),
              child: Center(child: CircularProgressIndicator()),
            ),
          ],
          error: (e, _) => [
            Padding(
              padding: const EdgeInsets.all(Space.xxl),
              child: ErrorState(
                error: e,
                compact: true,
                onRetry: () => ref.invalidate(lyricsMatchesProvider(track.id)),
              ),
            ),
          ],
          data: (all) => all.isEmpty
              ? [
                  Padding(
                    padding: const EdgeInsets.all(Space.xxl),
                    child: Text('No songs with a close name.', style: t.bodySmall, textAlign: TextAlign.center),
                  ),
                ]
              : [
                  for (final m in all)
                    InkWell(
                      onTap: () async {
                        final ok = await attachLyricsMatch(context, ref, track, m);
                        if (ok && context.mounted) Navigator.of(context).maybePop();
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Space.xxl, vertical: Space.md),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _MatchHeading(match: m),
                            if (m.preview.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: Space.xs),
                                child: Text(
                                  m.preview.take(2).join(' / '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.caption.copyWith(fontStyle: FontStyle.italic),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
        ),
        if (forget)
          SheetTile(
            icon: Icons.link_off_rounded,
            label: 'Forget the lyrics I picked',
            destructive: true,
            onTap: () {
              Navigator.of(context).maybePop();
              detachLyricsMatch(context, ref, track);
            },
          ),
      ],
    );
  }
}

/// The lyrics' source under them; for lyrics found online, "Wrong lyrics?" opens the close
/// matches to pick the right ones.
class LyricsSourceLine extends ConsumerWidget {
  const LyricsSourceLine({super.key, required this.track, required this.label, required this.source});
  final Track track;
  final String label;
  final String source;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final style = t.caption.copyWith(color: c.textTertiary);
    if (source != 'lrclib' && source != 'matched') return Text(label, style: style);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: Space.sm,
      children: [
        Text(label, style: style),
        GestureDetector(
          onTap: () => showLyricsMatches(context, ref, track, current: source),
          child: Text(
            'Wrong lyrics?',
            style: style.copyWith(decoration: TextDecoration.underline, decorationColor: c.textTertiary),
          ),
        ),
      ],
    );
  }
}
