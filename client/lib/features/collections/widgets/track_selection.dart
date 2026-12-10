// Multi-select for track lists: Ctrl/Cmd-click toggles, Shift-click selects a range (desktop);
// on touch, "Select" from a row's menu starts selection and taps then toggle. A floating bar
// offers bulk actions; Esc clears, Ctrl/Cmd+A selects everything.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/models.dart';
import '../../../core/player/player_providers.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/util/format.dart';
import '../../../core/widgets/widgets.dart';

/// Which rows of a list are selected (by index). Pure logic, no widgets.
class TrackSelection extends ChangeNotifier {
  final Set<int> _selected = {};
  int? _anchor;

  /// Touch selection mode (entered from a row menu); taps toggle while it lasts.
  bool _touchMode = false;

  Set<int> get selected => Set.unmodifiable(_selected);
  int get count => _selected.length;
  bool get isActive => _selected.isNotEmpty;
  bool get touchMode => _touchMode && _selected.isNotEmpty;
  bool contains(int i) => _selected.contains(i);

  /// A click on row [i]. Returns true when it changed the selection (so the caller must not
  /// also play the row): [toggle] = Ctrl/Cmd held, [range] = Shift held.
  bool click(int i, {bool toggle = false, bool range = false}) {
    if (range) {
      final from = _anchor ?? i;
      if (!toggle) _selected.clear();
      final (lo, hi) = from <= i ? (from, i) : (i, from);
      for (var k = lo; k <= hi; k++) {
        _selected.add(k);
      }
      _anchor ??= i;
      notifyListeners();
      return true;
    }
    if (toggle || touchMode) {
      _flip(i);
      notifyListeners();
      return true;
    }
    return false;
  }

  /// Starts touch selection with [i] selected.
  void begin(int i) {
    _touchMode = true;
    _selected
      ..clear()
      ..add(i);
    _anchor = i;
    notifyListeners();
  }

  void _flip(int i) {
    if (!_selected.remove(i)) _selected.add(i);
    _anchor = i;
  }

  void selectAll(int length) {
    _selected
      ..clear()
      ..addAll([for (var i = 0; i < length; i++) i]);
    notifyListeners();
  }

  void clear() {
    if (_selected.isEmpty && !_touchMode) return;
    _selected.clear();
    _anchor = null;
    _touchMode = false;
    notifyListeners();
  }

  /// Keeps the selection valid after the list changed length.
  void clamp(int length) {
    final before = _selected.length;
    _selected.removeWhere((i) => i >= length);
    if (_anchor != null && _anchor! >= length) _anchor = null;
    if (before != _selected.length) notifyListeners();
  }

  /// Selected items of [items] in list order.
  List<T> pick<T>(List<T> items) => [
    for (var i = 0; i < items.length; i++)
      if (_selected.contains(i)) items[i],
  ];

  /// Selected indexes, ascending.
  List<int> get sorted => _selected.toList()..sort();
}

/// Whether the platform's "add to selection" modifier is held (Ctrl, or Cmd on macOS).
bool get selectionToggleHeld {
  final k = HardwareKeyboard.instance;
  return k.isControlPressed || k.isMetaPressed;
}

bool get selectionRangeHeld => HardwareKeyboard.instance.isShiftPressed;

/// A bulk action for the selection bar.
class BulkAction {
  const BulkAction({required this.label, required this.icon, required this.onSelected, this.destructive = false});
  final String label;
  final IconData icon;
  final void Function(List<int> indexes) onSelected;
  final bool destructive;
}

/// The standard bulk actions for [tracks] (play, queue, add to playlist, like).
List<BulkAction> standardBulkActions(BuildContext context, WidgetRef ref, List<Track> tracks) {
  List<Track> pick(List<int> idx) => [for (final i in idx) tracks[i]];
  final player = ref.read(playerProvider.notifier);
  return [
    BulkAction(label: 'Play', icon: Icons.play_arrow_rounded, onSelected: (i) => player.playTracks(pick(i))),
    BulkAction(
      label: 'Play next',
      icon: Icons.playlist_play_rounded,
      onSelected: (i) {
        player.playNext(pick(i));
        showToast(context, '${plural(i.length, 'song')} playing next', icon: Icons.playlist_play_rounded);
      },
    ),
    BulkAction(
      label: 'Add to queue',
      icon: Icons.queue_music_rounded,
      onSelected: (i) {
        player.enqueue(pick(i));
        showToast(context, '${plural(i.length, 'song')} added to queue', icon: Icons.queue_music_rounded);
      },
    ),
    BulkAction(
      label: 'Add to playlist',
      icon: Icons.playlist_add_rounded,
      onSelected: (i) => showAddToPlaylist(context, pick(i)),
    ),
    BulkAction(label: 'Like', icon: Icons.favorite_border_rounded, onSelected: (i) => likeAll(context, ref, pick(i))),
  ];
}

/// Likes every track in [tracks] that isn't liked yet (optimistic, one toast).
Future<void> likeAll(BuildContext context, WidgetRef ref, List<Track> tracks) async {
  final likes = ref.read(likeOverridesProvider.notifier);
  final todo = tracks.where((t) => !likes.isLiked(t)).toList();
  if (todo.isEmpty) {
    showToast(context, 'Already in Liked Songs', icon: Icons.favorite_rounded);
    return;
  }
  var failed = 0;
  await Future.wait(
    todo.map((t) async {
      try {
        await likes.toggle(t);
      } catch (_) {
        failed++;
      }
    }),
  );
  if (!context.mounted) return;
  failed == 0
      ? showToast(context, 'Added ${plural(todo.length, 'song')} to Liked Songs', icon: Icons.favorite_rounded)
      : showToast(context, "Couldn't like ${plural(failed, 'song')}", error: true);
}

/// Hosts a selectable list: listens for Esc / Ctrl+A and floats the [SelectionBar] over
/// [child] while something is selected.
class SelectionScope extends StatefulWidget {
  const SelectionScope({
    super.key,
    required this.selection,
    required this.length,
    required this.actions,
    required this.child,
  });
  final TrackSelection selection;
  final int length;
  final List<BulkAction> Function() actions;
  final Widget child;

  @override
  State<SelectionScope> createState() => _SelectionScopeState();
}

class _SelectionScopeState extends State<SelectionScope> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _typing() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent || !mounted) return false;
    // Only the visible page reacts (pushed pages keep earlier ones mounted).
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    final sel = widget.selection;
    if (e.logicalKey == LogicalKeyboardKey.escape && sel.isActive) {
      sel.clear();
      return true;
    }
    if (e.logicalKey == LogicalKeyboardKey.keyA && selectionToggleHeld && !_typing() && widget.length > 0) {
      sel.selectAll(widget.length);
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        // While the bar floats, pages end that much lower so it never covers the last row.
        child: ListenableBuilder(
          listenable: widget.selection,
          child: widget.child,
          builder: (context, child) {
            final shell = ShellInsets.maybeOf(context);
            if (shell == null || !widget.selection.isActive) return child!;
            return ShellInsets(
              bottom: shell.bottom + SelectionBar.reserved,
              isDesktop: shell.isDesktop,
              pageColor: shell.pageColor,
              child: child!,
            );
          },
        ),
      ),
      ListenableBuilder(
        listenable: widget.selection,
        builder: (context, _) => Positioned(
          left: 0,
          right: 0,
          bottom: context.shellBottomInset + Space.md,
          child: IgnorePointer(
            ignoring: !widget.selection.isActive,
            child: AnimatedSlide(
              offset: widget.selection.isActive ? Offset.zero : const Offset(0, 0.6),
              duration: Motion.medium,
              curve: Motion.emphasized,
              child: AnimatedOpacity(
                opacity: widget.selection.isActive ? 1 : 0,
                duration: Motion.fast,
                child: Center(
                  child: SelectionBar(
                    count: widget.selection.count,
                    actions: widget.selection.isActive ? widget.actions() : const [],
                    onAction: (a) {
                      final idx = widget.selection.sorted;
                      widget.selection.clear();
                      a.onSelected(idx);
                    },
                    onSelectAll: () => widget.selection.selectAll(widget.length),
                    onClose: widget.selection.clear,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

/// Floating pill with the selection count and bulk actions (icons on phones).
class SelectionBar extends StatelessWidget {
  const SelectionBar({
    super.key,
    required this.count,
    required this.actions,
    required this.onAction,
    required this.onClose,
    this.onSelectAll,
  });

  /// Space the floating bar takes above the shell's bottom inset (bar + its margin).
  static const double reserved = 64;

  final int count;
  final List<BulkAction> actions;
  final void Function(BulkAction) onAction;
  final VoidCallback onClose;
  final VoidCallback? onSelectAll;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final width = MediaQuery.sizeOf(context).width;
    // On phones the first actions show as icons; the rest go into "More".
    final inline = desktop ? actions : actions.take(width < 380 ? 2 : 3).toList();
    final overflow = desktop ? const <BulkAction>[] : actions.skip(inline.length).toList();
    return Container(
      margin: EdgeInsets.symmetric(horizontal: Space.gutter(context)),
      padding: const EdgeInsets.fromLTRB(Space.xs, Space.xs, Space.sm, Space.xs),
      decoration: BoxDecoration(
        color: c.surfaceHigh,
        borderRadius: Radii.circular(Radii.pill),
        border: Border.all(color: c.outline),
        boxShadow: Elevation.floating,
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleIconButton(icon: Icons.close_rounded, tooltip: 'Clear selection (Esc)', size: 40, onPressed: onClose),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.sm),
              child: Text('$count selected', style: t.label.copyWith(color: c.textPrimary)),
            ),
            if (desktop && onSelectAll != null)
              Padding(
                padding: const EdgeInsets.only(right: Space.sm),
                child: MesicButton.ghost(label: 'Select all', size: ButtonSize.small, onPressed: onSelectAll),
              ),
            Container(
              width: 1,
              height: 24,
              color: c.outline,
              margin: const EdgeInsets.only(right: Space.xs),
            ),
            for (final a in inline)
              desktop
                  ? Padding(
                      padding: const EdgeInsets.only(left: Space.xs),
                      child: _BarButton(action: a, onTap: () => onAction(a)),
                    )
                  : CircleIconButton(
                      icon: a.icon,
                      tooltip: a.label,
                      size: 44,
                      iconColor: a.destructive ? c.danger : c.textPrimary,
                      onPressed: () => onAction(a),
                    ),
            if (overflow.isNotEmpty)
              CircleIconButton(
                icon: Icons.more_horiz_rounded,
                tooltip: 'More',
                size: 44,
                onPressed: () => showContextMenu(
                  context,
                  actions: [
                    for (final a in overflow)
                      MenuAction(
                        label: a.label,
                        icon: a.icon,
                        destructive: a.destructive,
                        onSelected: () => onAction(a),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BarButton extends StatelessWidget {
  const _BarButton({required this.action, required this.onTap});
  final BulkAction action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = action.destructive ? c.danger : c.textPrimary;
    return Pressable(
      onTap: onTap,
      borderRadius: Radii.circular(Radii.pill),
      hoverColor: c.textPrimary.withValues(alpha: 0.08),
      semanticLabel: action.label,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(action.icon, size: 18, color: fg),
            const SizedBox(width: 6),
            Text(action.label, style: context.text.label.copyWith(color: fg)),
          ],
        ),
      ),
    );
  }
}

/// Wraps a row so it shows as selected (accent wash + edge).
class SelectableRow extends StatelessWidget {
  const SelectableRow({super.key, required this.selected, required this.child});
  final bool selected;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AnimatedContainer(
      duration: Motion.fast,
      decoration: BoxDecoration(
        color: selected ? c.accent.withValues(alpha: 0.16) : c.accent.withValues(alpha: 0),
        borderRadius: Radii.circular(Radii.sm),
      ),
      child: child,
    );
  }
}
