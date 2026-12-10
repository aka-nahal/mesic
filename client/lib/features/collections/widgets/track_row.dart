// The track row used by collection lists: the shared TrackTile plus selection, a tappable
// like heart, optional tags, and (in edit mode) remove and drag handles.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/util/format.dart';
import '../../../core/widgets/widgets.dart';
import 'track_selection.dart';

class CollectionTrackRow extends ConsumerWidget {
  const CollectionTrackRow({
    super.key,
    required this.track,
    required this.index,
    required this.selection,
    required this.onPlay,
    this.number,
    this.showArtwork = true,
    this.showArtist = true,
    this.showAlbum = false,
    this.extraActions = const [],
    this.tag,
    this.editing = false,
    this.onRemove,
    this.onLikeTap,
  });

  final Track track;
  final int index;
  final TrackSelection selection;

  /// Plays the list from this row.
  final VoidCallback onPlay;
  final int? number;
  final bool showArtwork;
  final bool showArtist;
  final bool showAlbum;
  final List<MenuAction> extraActions;

  /// A small label before the heart (e.g. "REC" for smart shuffle picks).
  final String? tag;

  /// Edit mode: remove button + drag handle instead of heart/duration/menu.
  final bool editing;
  final VoidCallback? onRemove;

  /// Overrides the heart's toggle (Liked Songs uses it for undo).
  final VoidCallback? onLikeTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ListenableBuilder(listenable: selection, builder: (context, _) => _build(context, ref));

  Widget _build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final liked = watchLiked(ref, track);
    final selected = selection.contains(index);
    List<MenuAction> actions() => trackMenuActions(
      context,
      ref,
      track,
      extra: [
        ...extraActions,
        MenuAction(label: 'Select', icon: Icons.check_circle_outline_rounded, onSelected: () => selection.begin(index)),
      ],
    );

    final Widget trailing;
    if (editing) {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onRemove != null)
            CircleIconButton(
              icon: Icons.remove_circle_outline_rounded,
              tooltip: 'Remove from playlist',
              size: 40,
              iconColor: c.danger,
              onPressed: onRemove,
            ),
          ReorderableDragStartListener(
            index: index,
            child: MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: Padding(
                padding: const EdgeInsets.all(Space.sm),
                child: Icon(Icons.drag_indicator_rounded, color: c.textSecondary, semanticLabel: 'Drag to reorder'),
              ),
            ),
          ),
        ],
      );
    } else {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (tag != null)
            Padding(
              padding: const EdgeInsets.only(right: Space.xs),
              child: Tag(tag!, color: c.accentStrong),
            ),
          CircleIconButton(
            icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            tooltip: liked ? 'Remove from Liked Songs' : 'Add to Liked Songs',
            size: 36,
            iconSize: 18,
            iconColor: liked ? c.accentStrong : c.textTertiary,
            onPressed: onLikeTap ?? () => toggleLike(context, ref, track),
          ),
          if (desktop || track.durationMs > 0)
            SizedBox(
              width: 48,
              child: Text(formatMs(track.durationMs), textAlign: TextAlign.right, style: t.numeric),
            ),
          Builder(
            builder: (ctx) => CircleIconButton(
              icon: Icons.more_horiz_rounded,
              size: 36,
              tooltip: 'More',
              iconColor: c.textSecondary,
              onPressed: () {
                final box = ctx.findRenderObject() as RenderBox?;
                final pos = desktop && box != null ? box.localToGlobal(box.size.bottomLeft(Offset.zero)) : null;
                showContextMenu(context, actions: actions(), position: pos);
              },
            ),
          ),
        ],
      );
    }

    return SelectableRow(
      selected: selected,
      child: Row(
        children: [
          if (selection.touchMode)
            Padding(
              padding: const EdgeInsets.only(left: Space.xs),
              child: Icon(
                selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                size: 22,
                color: selected ? c.accent : c.textTertiary,
              ),
            ),
          Expanded(
            child: TrackTile(
              track: track,
              number: number,
              showArtwork: showArtwork,
              showArtist: showArtist,
              showAlbum: showAlbum,
              extraActions: [
                ...extraActions,
                MenuAction(
                  label: 'Select',
                  icon: Icons.check_circle_outline_rounded,
                  onSelected: () => selection.begin(index),
                ),
              ],
              trailing: trailing,
              onTap: editing
                  ? null
                  : () {
                      if (selection.click(index, toggle: selectionToggleHeld, range: selectionRangeHeld)) return;
                      selection.clear();
                      onPlay();
                    },
            ),
          ),
        ],
      ),
    );
  }
}
