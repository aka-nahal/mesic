// Standard page scaffold: large title in the content, a top bar that fades in (with the
// title) once the header scrolls away, back button when there is history, and bottom
// padding for the shell's player chrome.
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../shell/shell_state.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import 'buttons.dart';

class MesicPage extends StatefulWidget {
  const MesicPage({
    super.key,
    this.title,
    this.slivers = const [],
    this.actions = const [],
    this.header,
    this.revealAt,
    this.barColor,
    this.onRefresh,
    this.controller,
    this.showBack,
  });

  /// Large title (and the compact bar title once scrolled).
  final String? title;
  final List<Widget> slivers;
  final List<Widget> actions;

  /// Replaces the large title (e.g. an album hero). Goes edge to edge, under the bar.
  final Widget? header;

  /// Scroll offset at which the bar turns solid and shows [title] (default: ~header height).
  final double? revealAt;

  /// Solid bar colour once revealed (default: page background). Album pages pass a palette colour.
  final Color? barColor;
  final Future<void> Function()? onRefresh;
  final ScrollController? controller;

  /// Force the back button on/off (default: when the router can pop).
  final bool? showBack;

  @override
  State<MesicPage> createState() => _MesicPageState();
}

class _MesicPageState extends State<MesicPage> {
  late final ScrollController _scroll = widget.controller ?? ScrollController();
  final _reveal = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  void _onScroll() {
    final at = widget.revealAt ?? (widget.header != null ? 280 : 64);
    final off = _scroll.hasClients ? _scroll.offset : 0.0;
    _reveal.value = ((off - at * 0.6) / (at * 0.4)).clamp(0.0, 1.0);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    if (widget.controller == null) _scroll.dispose();
    _reveal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final top = MediaQuery.paddingOf(context).top;
    final desktop = Breakpoints.isDesktop(context);
    final g = Space.gutter(context);
    final barHeight = desktop ? 64.0 : 56.0;
    final canPop = widget.showBack ?? GoRouter.of(context).canPop();

    Widget scroll = CustomScrollView(
      controller: _scroll,
      slivers: [
        if (widget.header != null)
          SliverToBoxAdapter(child: widget.header)
        else ...[
          SliverToBoxAdapter(child: SizedBox(height: top + barHeight)),
          if (widget.title != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(g, 0, g, Space.lg),
                child: Text(widget.title!, style: desktop ? t.headlineLarge : t.headline),
              ),
            ),
        ],
        ...widget.slivers,
        SliverToBoxAdapter(child: SizedBox(height: context.shellBottomInset + Space.x3)),
      ],
    );
    // Always wrapped (disabled without onRefresh) so the tree keeps its shape when the window
    // crosses the phone/desktop breakpoint: otherwise the scroll view is rebuilt and the
    // page jumps back to the top.
    final onRefresh = widget.onRefresh;
    scroll = RefreshIndicator(
      onRefresh: onRefresh ?? () async {},
      notificationPredicate: onRefresh == null ? (_) => false : defaultScrollNotificationPredicate,
      edgeOffset: top + barHeight,
      color: c.accent,
      backgroundColor: c.surfaceRaised,
      child: scroll,
    );
    return Stack(
      children: [
        Positioned.fill(child: scroll),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: ValueListenableBuilder<double>(
            valueListenable: _reveal,
            builder: (context, r, _) => Container(
              height: top + barHeight,
              padding: EdgeInsets.only(top: top, left: desktop ? g - 8 : 4, right: desktop ? g - 8 : 4),
              decoration: BoxDecoration(
                color: (widget.barColor ?? context.pageColor).withValues(alpha: r * 0.97),
                border: Border(
                  bottom: BorderSide(color: c.outline.withValues(alpha: c.outline.a * r)),
                ),
              ),
              child: Row(
                children: [
                  if (canPop)
                    CircleIconButton(
                      icon: Icons.arrow_back_rounded,
                      tooltip: 'Back',
                      filled: desktop,
                      color: desktop ? Colors.black.withValues(alpha: 0.35) : null,
                      size: desktop ? 36 : 44,
                      onPressed: () => context.pop(),
                    )
                  else
                    SizedBox(width: desktop ? 0 : Space.md),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Opacity(
                      opacity: r,
                      child: Text(widget.title ?? '', style: t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  ...widget.actions,
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
