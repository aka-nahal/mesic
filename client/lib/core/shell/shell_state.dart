// Shell-level UI state shared across features.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// Whether the full now-playing view is open (phone: expanded sheet; desktop: overlay).
final nowPlayingPanelProvider = NotifierProvider<NowPlayingPanel, bool>(NowPlayingPanel.new);

class NowPlayingPanel extends Notifier<bool> {
  @override
  bool build() => false;
  void expand() => state = true;
  void collapse() => state = false;
  void toggle() => state = !state;
}

/// Space the shell's floating chrome (mini player, bottom nav, player bar) takes at the bottom
/// of the content area. Scrollables add it as bottom padding: `context.shellInsets.bottom`.
class ShellInsets extends InheritedWidget {
  const ShellInsets({
    super.key,
    required this.bottom,
    required this.isDesktop,
    required this.pageColor,
    required super.child,
  });

  final double bottom;
  final bool isDesktop;

  /// The colour pages sit on (desktop content panel vs. phone background). Backdrops fade into it.
  final Color pageColor;

  static ShellInsets? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ShellInsets>();

  @override
  bool updateShouldNotify(ShellInsets old) =>
      old.bottom != bottom || old.isDesktop != isDesktop || old.pageColor != pageColor;
}

extension ShellInsetsContext on BuildContext {
  /// Bottom padding every scrollable page should end with (0 outside the shell).
  double get shellBottomInset => ShellInsets.maybeOf(this)?.bottom ?? MediaQuery.paddingOf(this).bottom;

  /// Colour behind pages; header gradients and top bars should blend into this.
  Color get pageColor => ShellInsets.maybeOf(this)?.pageColor ?? Theme.of(this).extension<MesicColors>()!.background;
}

/// Height of the shell's fixed chrome at the bottom of the window (the desktop player bar).
/// Window-level overlays such as toasts sit above it rather than over its buttons.
class ChromeInsets extends InheritedWidget {
  const ChromeInsets({super.key, required this.bottom, required super.child});

  final double bottom;

  static double of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ChromeInsets>()?.bottom ?? 0;

  @override
  bool updateShouldNotify(ChromeInsets old) => old.bottom != bottom;
}
