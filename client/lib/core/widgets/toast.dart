// Toasts: a floating pill above the player chrome. One at a time; a new one replaces the old.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../shell/shell_state.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';

OverlayEntry? _current;
Timer? _timer;

/// Shows [message] for [duration]. [actionLabel] + [onAction] add a button ("Undo", "View").
void showToast(
  BuildContext context,
  String message, {
  IconData? icon,
  String? actionLabel,
  VoidCallback? onAction,
  bool error = false,
  Duration duration = const Duration(milliseconds: 3200),
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  // Inside the content area the shell's insets apply; anywhere, stay above the player bar.
  final bottom = context.shellBottomInset + ChromeInsets.of(context);
  _dismiss();
  final key = GlobalKey<_ToastState>();
  final entry = OverlayEntry(
    builder: (_) => _Toast(
      key: key,
      message: message,
      icon: icon ?? (error ? Icons.error_outline_rounded : null),
      error: error,
      actionLabel: actionLabel,
      onAction: onAction == null
          ? null
          : () {
              onAction();
              _dismiss();
            },
      bottom: bottom + Space.md,
    ),
  );
  _current = entry;
  overlay.insert(entry);
  _timer = Timer(
    duration,
    () => key.currentState?.hide().then((_) {
      if (_current == entry) _dismiss();
    }),
  );
}

void _dismiss() {
  _timer?.cancel();
  _current?.remove();
  _current = null;
}

class _Toast extends StatefulWidget {
  const _Toast({
    super.key,
    required this.message,
    this.icon,
    this.actionLabel,
    this.onAction,
    required this.bottom,
    this.error = false,
  });
  final String message;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final double bottom;
  final bool error;

  @override
  State<_Toast> createState() => _ToastState();
}

class _ToastState extends State<_Toast> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: Motion.medium)..forward();

  Future<void> hide() => _a.reverse();

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final anim = CurvedAnimation(parent: _a, curve: Motion.emphasized, reverseCurve: Curves.easeIn);
    return Positioned(
      left: Space.lg,
      right: Space.lg,
      bottom: widget.bottom,
      child: SafeArea(
        top: false,
        child: Center(
          child: FadeTransition(
            opacity: anim,
            child: SlideTransition(
              position: Tween(begin: const Offset(0, 0.6), end: Offset.zero).animate(anim),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Material(
                  color: widget.error ? Color.lerp(c.surfaceHigh, c.danger, 0.25) : c.surfaceHigh,
                  elevation: 0,
                  borderRadius: Radii.circular(Radii.md),
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: Radii.circular(Radii.md),
                      boxShadow: Elevation.floating,
                      border: Border.all(color: c.outline),
                    ),
                    padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.sm, Space.md),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.icon != null) ...[
                          Icon(widget.icon, size: 20, color: widget.error ? c.danger : c.accentStrong),
                          const SizedBox(width: Space.md),
                        ],
                        Flexible(
                          child: Semantics(
                            container: true,
                            liveRegion: true,
                            child: Text(widget.message, style: context.text.bodyStrong),
                          ),
                        ),
                        const SizedBox(width: Space.sm),
                        if (widget.actionLabel != null)
                          TextButton(
                            onPressed: widget.onAction,
                            child: Text(widget.actionLabel!, style: context.text.label.copyWith(color: c.accentStrong)),
                          )
                        else
                          const SizedBox(width: Space.sm),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
