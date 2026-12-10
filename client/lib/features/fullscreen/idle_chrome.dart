// The stage's controls fade away while music plays and nobody touches anything, and come back
// on the first real movement, key, scroll or tap. Paused, they stay.
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/tokens.dart';

class IdleChrome extends StatefulWidget {
  const IdleChrome({
    super.key,
    required this.child,
    required this.active,
    this.hold = false,
    this.touch = false,
    this.hideAfter = const Duration(seconds: 3),
  });

  final Widget child;

  /// Hiding is allowed (playing).
  final bool active;

  /// Keep the chrome up (a popover is open).
  final bool hold;

  /// Phone: a tap on the stage toggles the chrome, and a tap while hidden only reveals it.
  final bool touch;
  final Duration hideAfter;

  static final _pokes = ValueNotifier<int>(0);

  /// Any key on the stage: show the chrome (and restart the timer).
  static void poke() => _pokes.value++;

  /// Whether the chrome is showing (true outside an [IdleChrome]).
  static bool visibleOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_IdleScope>()?.notifier?.value ?? true;

  static _IdleChromeState? _of(BuildContext context) => context.getInheritedWidgetOfExactType<_IdleScope>()?.state;

  /// Hides or shows the chrome (the stage background's tap on phones).
  static void toggle(BuildContext context) => _of(context)?._toggle();

  @override
  State<IdleChrome> createState() => _IdleChromeState();
}

class _IdleChromeState extends State<IdleChrome> {
  final _visible = ValueNotifier<bool>(true);
  Timer? _timer;
  int _holds = 0;
  Offset? _pointer;

  @override
  void initState() {
    super.initState();
    IdleChrome._pokes.addListener(_show);
    _restart();
  }

  @override
  void didUpdateWidget(IdleChrome old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active || old.hold != widget.hold) {
      if (!widget.active || widget.hold) _visible.value = true;
      _restart();
    }
  }

  @override
  void dispose() {
    IdleChrome._pokes.removeListener(_show);
    _timer?.cancel();
    _visible.dispose();
    super.dispose();
  }

  void _restart() {
    _timer?.cancel();
    _timer = null;
    if (widget.active && !widget.hold && _holds == 0) {
      _timer = Timer(widget.hideAfter, () {
        if (mounted) _visible.value = false;
      });
    }
  }

  void _show() {
    if (!mounted) return;
    _visible.value = true;
    _restart();
  }

  void _toggle() {
    if (_visible.value && widget.active && !widget.hold) {
      _timer?.cancel();
      _visible.value = false;
    } else {
      _show();
    }
  }

  void _hold(bool on) {
    _holds = (_holds + (on ? 1 : -1)).clamp(0, 99);
    if (on) _visible.value = true;
    _restart();
  }

  void _moved(Offset at) {
    final last = _pointer;
    _pointer = at;
    if (_visible.value) {
      _restart();
    } else if (last == null || (at - last).distance > 4) {
      _show();
    } else {
      _pointer = last; // jitter: measure from where it rested
    }
  }

  @override
  Widget build(BuildContext context) {
    return _IdleScope(
      notifier: _visible,
      state: this,
      child: ValueListenableBuilder<bool>(
        valueListenable: _visible,
        builder: (context, visible, child) => MouseRegion(
          cursor: visible ? MouseCursor.defer : SystemMouseCursors.none,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerHover: (e) => _moved(e.position),
            onPointerMove: (e) => _moved(e.position),
            onPointerDown: (e) {
              _pointer = e.position;
              if (!widget.touch || e.kind == PointerDeviceKind.mouse) _show();
            },
            onPointerSignal: (_) => _show(),
            child: Stack(
              fit: StackFit.expand,
              children: [
                child!,
                // Phones: while hidden, a tap only brings the controls back.
                if (widget.touch && !visible)
                  Positioned.fill(
                    child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _show),
                  ),
              ],
            ),
          ),
        ),
        child: widget.child,
      ),
    );
  }
}

class _IdleScope extends InheritedNotifier<ValueNotifier<bool>> {
  const _IdleScope({required super.notifier, required this.state, required super.child});
  final _IdleChromeState state;
}

/// Wraps a piece of chrome (dock, top bar): it fades with the idle state, can't be hit while
/// hidden, and holds the chrome up while hovered or focused.
class ChromeFade extends StatefulWidget {
  const ChromeFade({super.key, required this.child});
  final Widget child;

  @override
  State<ChromeFade> createState() => _ChromeFadeState();
}

class _ChromeFadeState extends State<ChromeFade> {
  bool _hover = false;
  bool _focus = false;

  void _set({bool? hover, bool? focus}) {
    final before = _hover || _focus;
    _hover = hover ?? _hover;
    _focus = focus ?? _focus;
    final now = _hover || _focus;
    if (before != now) IdleChrome._of(context)?._hold(now);
  }

  @override
  void deactivate() {
    if (_hover || _focus) IdleChrome._of(context)?._hold(false);
    _hover = _focus = false;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    final visible = IdleChrome.visibleOf(context);
    return AnimatedOpacity(
      opacity: visible ? 1 : 0,
      duration: visible ? Motion.fast : Motion.slow,
      curve: visible ? Motion.emphasized : Curves.easeOut,
      child: IgnorePointer(
        ignoring: !visible,
        child: MouseRegion(
          onEnter: (_) => _set(hover: true),
          onExit: (_) => _set(hover: false),
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: (f) => _set(focus: f),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
