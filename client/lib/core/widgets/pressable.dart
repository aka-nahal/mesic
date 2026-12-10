import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';

/// Rebuilds with `hovered == true` while a mouse is over [builder]'s child.
class HoverBuilder extends StatefulWidget {
  const HoverBuilder({super.key, required this.builder, this.cursor = MouseCursor.defer});
  final Widget Function(BuildContext context, bool hovered) builder;
  final MouseCursor cursor;

  @override
  State<HoverBuilder> createState() => _HoverBuilderState();
}

class _HoverBuilderState extends State<HoverBuilder> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: widget.cursor,
    onEnter: (_) => setState(() => _hover = true),
    onExit: (_) => setState(() => _hover = false),
    child: widget.builder(context, _hover),
  );
}

/// Tappable surface with a gentle scale-down on press, hover state, right-click and
/// keyboard activation. The base of every card and tile.
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTapUp,
    this.onDoubleTap,
    this.scale = Motion.pressScale,
    this.borderRadius,
    this.hoverColor,
    this.semanticLabel,
    this.haptics = true,
    this.builder,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Right-click (desktop). Gets the pointer position for anchoring menus.
  final void Function(TapUpDetails details)? onSecondaryTapUp;
  final VoidCallback? onDoubleTap;
  final double scale;
  final BorderRadius? borderRadius;

  /// Fill shown while hovered (null: none).
  final Color? hoverColor;
  final String? semanticLabel;
  final bool haptics;

  /// Optional builder receiving the hover state (e.g. to reveal a play button).
  final Widget Function(BuildContext context, bool hovered, Widget child)? builder;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;
  bool _hover = false;
  bool _focus = false;

  bool get _enabled => widget.onTap != null || widget.onLongPress != null || widget.onSecondaryTapUp != null;

  void _set(bool down) {
    if (_down != down) setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.builder?.call(context, _hover || _focus, widget.child) ?? widget.child;
    final radius = widget.borderRadius;
    Widget content = AnimatedScale(
      scale: _down ? widget.scale : 1.0,
      duration: _down ? Motion.instant : Motion.fast,
      curve: Motion.soft,
      child: widget.hoverColor == null
          ? child
          : AnimatedContainer(
              duration: Motion.fast,
              decoration: BoxDecoration(
                color: _hover ? widget.hoverColor : widget.hoverColor!.withValues(alpha: 0),
                borderRadius: radius,
              ),
              child: child,
            ),
    );
    if (_focus) {
      content = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: Theme.of(context).colorScheme.primary, width: 2),
        ),
        child: content,
      );
    }
    return Semantics(
      button: widget.onTap != null,
      label: widget.semanticLabel,
      child: FocusableActionDetector(
        enabled: _enabled,
        mouseCursor: _enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        onShowFocusHighlight: (v) => setState(() => _focus = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap?.call();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: widget.onTap == null ? null : (_) => _set(true),
          onTapUp: widget.onTap == null ? null : (_) => _set(false),
          onTapCancel: () => _set(false),
          onTap: widget.onTap,
          onDoubleTap: widget.onDoubleTap,
          onLongPress: widget.onLongPress == null
              ? null
              : () {
                  _set(false);
                  if (widget.haptics) HapticFeedback.mediumImpact();
                  widget.onLongPress!();
                },
          onSecondaryTapUp: widget.onSecondaryTapUp,
          child: content,
        ),
      ),
    );
  }
}
