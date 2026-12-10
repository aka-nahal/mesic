// Search: instant results as you type (debounced; outdated requests cancelled), grouped
// into top result, songs, artists, albums, playlists and lyrics, with sticky filters.
// Empty field: recent searches and genre tiles. Desktop: "/" or Ctrl+K focuses the field,
// arrows move through results, Enter plays or opens, Esc clears.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'search_browse.dart';
import 'search_results.dart';
import 'search_state.dart';

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  late final TextEditingController _text = TextEditingController(text: ref.read(searchProvider).query);
  final _focus = FocusNode(debugLabel: 'search field');
  final _highlight = ValueNotifier<int>(-1);
  final _scroll = ScrollController();
  List<SearchEntry> _entries = const [];
  Map<String, int> _index = const {};

  @override
  void initState() {
    super.initState();
    _notifier = ref.read(searchProvider.notifier);
    _focus.onKeyEvent = _onFieldKey;
    _focus.addListener(_onFocus);
    HardwareKeyboard.instance.addHandler(_onGlobalKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && Breakpoints.isDesktop(context)) _focus.requestFocus();
    });
  }

  // Read in initState: ref can't be used in dispose.
  late final SearchNotifier _notifier;

  @override
  void dispose() {
    // After the tree settles: providers can't change while widgets unmount.
    final notifier = _notifier;
    scheduleMicrotask(notifier.leave);
    HardwareKeyboard.instance.removeHandler(_onGlobalKey);
    _focus.removeListener(_onFocus);
    _focus.dispose();
    _text.dispose();
    _highlight.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (!_focus.hasFocus) _highlight.value = -1;
    setState(() {});
  }

  SearchNotifier get _search => ref.read(searchProvider.notifier);

  void _changed(String v) {
    _search.setQuery(v);
    if (v.trim().isEmpty) ref.invalidate(recentSearchesProvider);
  }

  void _setText(String v) {
    _text.value = TextEditingValue(
      text: v,
      selection: TextSelection.collapsed(offset: v.length),
    );
  }

  void _runRecent(String q) {
    _setText(q);
    _search.submit(q);
  }

  void _clear() {
    _setText('');
    _changed('');
  }

  void _focusField() {
    _focus.requestFocus();
    _text.selection = TextSelection(baseOffset: 0, extentOffset: _text.text.length);
  }

  bool get _typing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// "/", Ctrl+K and Ctrl+F focus the field (the shell routes here from other pages);
  /// Esc closes an open genre.
  bool _onGlobalKey(KeyEvent e) {
    if (e is! KeyDownEvent || !mounted || _typing) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed || kb.isMetaPressed;
    final key = e.logicalKey;
    if ((ctrl && (key == LogicalKeyboardKey.keyK || key == LogicalKeyboardKey.keyF)) ||
        (!ctrl && key == LogicalKeyboardKey.slash)) {
      _focusField();
      return true;
    }
    if (key == LogicalKeyboardKey.escape && ref.read(searchProvider).genre != null) {
      _search.openGenre(null);
      return true;
    }
    return false;
  }

  KeyEventResult _onFieldKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final key = e.logicalKey;
    final n = _entries.length;
    if (key == LogicalKeyboardKey.arrowDown) {
      if (n == 0) return KeyEventResult.ignored;
      _highlight.value = (_highlight.value + 1).clamp(0, n - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_highlight.value < 0) return KeyEventResult.ignored;
      _highlight.value = _highlight.value - 1;
      if (_highlight.value < 0 && _scroll.hasClients) {
        _scroll.animateTo(0, duration: Motion.medium, curve: Motion.emphasized);
      }
      return KeyEventResult.handled;
    }
    if (e is KeyRepeatEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      final s = ref.read(searchProvider);
      if (s.idle) return KeyEventResult.handled;
      final h = _highlight.value;
      if (h >= 0 && h < n) {
        activateEntry(context, ref, _entries[h]);
      } else if (!s.loading && !s.stale && n > 0) {
        activateEntry(context, ref, _entries.first);
      } else {
        _search.submit(_text.text);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (_text.text.isNotEmpty) {
        _clear();
      } else if (ref.read(searchProvider).genre != null) {
        _search.openGenre(null);
      } else {
        _focus.unfocus();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(searchProvider);
    ref.listen(searchProvider, (prev, next) {
      if (prev?.resultsFor != next.resultsFor || prev?.filter != next.filter || prev?.genre != next.genre) {
        _highlight.value = -1;
      }
      if ((prev?.filter != next.filter || prev?.genre != next.genre) && _scroll.hasClients) {
        _scroll.jumpTo(0);
      }
      if (next.query.isEmpty && _text.text.trim().isNotEmpty) _setText('');
    });
    final desktop = Breakpoints.isDesktop(context);
    if (s.results != null && !s.idle) {
      _entries = searchEntries(s.results!, s.lyrics, s.filter, desktop: desktop);
      _index = {for (final (i, e) in _entries.indexed) e.key: i};
    } else {
      _entries = const [];
      _index = const {};
    }

    final List<Widget> body;
    if (s.idle) {
      body = searchIdleSlivers(context, ref, onRecent: _runRecent);
    } else if (s.error != null && !s.loading) {
      body = [
        SliverFillRemaining(
          hasScrollBody: false,
          child: ErrorState(error: s.error!, onRetry: _search.retry),
        ),
      ];
    } else if (s.results == null) {
      body = const [SliverToBoxAdapter(child: SearchSkeleton())];
    } else if (s.noResults) {
      body = [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _NoResults(query: s.query, onClear: _clear),
        ),
      ];
    } else {
      body = [
        SliverAnimatedOpacity(
          opacity: s.stale ? 0.5 : 1,
          duration: Motion.fast,
          sliver: SliverMainAxisGroup(slivers: searchResultSlivers(context, s)),
        ),
      ];
    }

    final filters = s.idle || s.stale ? const <SearchFilter>[] : s.availableFilters;
    // With a single result type the pills add nothing, unless a filter is on: then they are
    // the way back to All.
    final showPills = filters.length > 2 || (filters.length > 1 && s.filter != SearchFilter.all);
    final top = MediaQuery.paddingOf(context).top;
    return PopScope(
      canPop: s.genre == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && s.genre != null) _search.openGenre(null);
      },
      child: SearchNav(
        highlight: _highlight,
        index: _index,
        child: CustomScrollView(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverPersistentHeader(
              pinned: true,
              delegate: _HeaderDelegate(
                top: top,
                desktop: desktop,
                color: context.pageColor,
                outline: context.colors.outline,
                pillsHeight: showPills ? 48 : 0,
                field: _SearchField(
                  controller: _text,
                  focusNode: _focus,
                  loading: s.loading && !s.idle,
                  onChanged: _changed,
                  onClear: _clear,
                ),
                pills: showPills
                    ? _FilterPills(filters: filters, selected: s.filter, onSelect: _search.setFilter)
                    : null,
              ),
            ),
            ...body,
            SliverToBoxAdapter(child: SizedBox(height: context.shellBottomInset + Space.x3)),
          ],
        ),
      ),
    );
  }
}

class _HeaderDelegate extends SliverPersistentHeaderDelegate {
  _HeaderDelegate({
    required this.top,
    required this.desktop,
    required this.color,
    required this.outline,
    required this.field,
    required this.pills,
    required this.pillsHeight,
  });

  final double top;
  final bool desktop;
  final Color color;
  final Color outline;
  final Widget field;
  final Widget? pills;
  final double pillsHeight;

  static const double _field = 52;
  double get _title => desktop ? 76 : 60;
  double get _lead => desktop ? Space.xxl : Space.sm;

  @override
  double get minExtent => top + Space.sm + _field + Space.md + pillsHeight;

  @override
  double get maxExtent => minExtent + _lead + _title;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final t = context.text;
    final g = Space.gutter(context);
    final range = maxExtent - minExtent;
    final k = range <= 0 ? 1.0 : (shrinkOffset / range).clamp(0.0, 1.0);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        border: Border(
          bottom: BorderSide(color: outline.withValues(alpha: outline.a * k)),
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            left: g,
            right: g,
            top: top + _lead - shrinkOffset,
            height: _title,
            child: Opacity(
              opacity: (1 - k * 1.6).clamp(0.0, 1.0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Search', style: desktop ? t.headlineLarge : t.headline),
              ),
            ),
          ),
          Positioned(
            left: g,
            right: g,
            bottom: pillsHeight + Space.md,
            height: _field,
            child: Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 720), child: field),
            ),
          ),
          if (pills != null)
            Positioned(left: 0, right: 0, bottom: Space.sm, height: pillsHeight - Space.sm, child: pills!),
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(_HeaderDelegate old) => true;
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.loading,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool loading;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final focused = focusNode.hasFocus;
    return AnimatedContainer(
      duration: Motion.fast,
      height: 52,
      padding: const EdgeInsets.only(left: Space.lg, right: Space.xs),
      decoration: BoxDecoration(
        color: focused ? c.surfaceRaised : c.textPrimary.withValues(alpha: 0.08),
        borderRadius: Radii.circular(Radii.pill),
        border: Border.all(color: focused ? c.accent : c.accent.withValues(alpha: 0), width: 1.5),
        boxShadow: focused ? Elevation.card(c.accent) : const [],
      ),
      child: Row(
        children: [
          Icon(Icons.search_rounded, color: focused ? c.accentStrong : c.textSecondary, size: 24),
          const SizedBox(width: Space.md),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              onChanged: onChanged,
              textInputAction: TextInputAction.search,
              style: t.body.copyWith(color: c.textPrimary, fontWeight: FontWeight.w600),
              cursorColor: c.accent,
              decoration: InputDecoration(
                isCollapsed: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: 'Songs, artists, albums, playlists',
                hintStyle: t.body.copyWith(color: c.textTertiary),
              ),
            ),
          ),
          if (loading)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.sm),
              child: SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2, color: c.accentStrong),
              ),
            ),
          ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              if (controller.text.isNotEmpty) {
                return CircleIconButton(
                  icon: Icons.close_rounded,
                  tooltip: 'Clear',
                  size: 40,
                  iconColor: c.textSecondary,
                  onPressed: onClear,
                );
              }
              if (desktop && !focused) {
                return const Padding(
                  padding: EdgeInsets.only(right: Space.md),
                  child: KeyCap('Ctrl K'),
                );
              }
              return const SizedBox(width: Space.sm);
            },
          ),
        ],
      ),
    );
  }
}

class _FilterPills extends StatelessWidget {
  const _FilterPills({required this.filters, required this.selected, required this.onSelect});
  final List<SearchFilter> filters;
  final SearchFilter selected;
  final ValueChanged<SearchFilter> onSelect;

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: g),
      itemCount: filters.length,
      separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
      itemBuilder: (context, i) => Center(
        child: Pill(label: filters[i].label, selected: filters[i] == selected, onTap: () => onSelect(filters[i])),
      ),
    );
  }
}

class _NoResults extends StatelessWidget {
  const _NoResults({required this.query, required this.onClear});
  final String query;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => EmptyState(
    icon: Icons.search_off_rounded,
    title: 'No results for “$query”',
    message: query.length < lyricsMinLength
        ? 'Keep typing: short searches only match the start of names.'
        : 'Check the spelling, try fewer words, or search for an artist or album instead.',
    action: MesicButton.tonal(label: 'Clear search', icon: Icons.close_rounded, onPressed: onClear),
  );
}
