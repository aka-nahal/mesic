// The adaptive app shell.
//
//  * Phone (< 900 px): content + floating mini player + blurred bottom navigation. The mini
//    player expands into the full now-playing sheet (tap or drag up; drag down to close).
//  * Desktop (>= 900 px): sidebar + rounded content panel + persistent player bar. The
//    now-playing view opens over sidebar and content; the player bar stays.
//  * Full screen (features/fullscreen): a stage over everything, from the player bar, Now
//    Playing, F/F11, or turning an Android phone sideways in Now Playing. Once it covers the
//    shell, the shell stops animating underneath; Back and Esc leave it first.
//
// Keyboard shortcuts (desktop and hardware keyboards): see [_ShellShortcuts].
import 'dart:ui' show ImageFilter;

import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/fullscreen/fullscreen_controller.dart';
import '../../features/fullscreen/fullscreen_player.dart';
import '../../features/fullscreen/idle_chrome.dart';
import '../../features/fullscreen/stage_content.dart' show stageLyricsLoaded;
import '../../features/fullscreen/style_picker.dart';
import '../../features/now_playing/now_playing_view.dart';
import '../../features/social/friends/friend_requests.dart' show incomingFriendRequestsProvider;
import '../../features/social/social_host.dart';
import '../auth/session.dart';
import '../player/player_providers.dart';
import '../router/routes.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import '../visualizer/visualizer_settings.dart';
import '../widgets/widgets.dart';
import 'destinations.dart';
import 'mini_player.dart';
import 'player_bar.dart';
import 'sidebar.dart';

class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.location, required this.child});

  /// Current router path (for highlighting the active destination).
  final String location;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final desktop = Breakpoints.isDesktop(context);
    final expanded = ref.watch(nowPlayingPanelProvider);
    final fullscreen = ref.watch(fullscreenProvider.select((s) => s.on));
    final covered = ref.watch(fullscreenCoversShellProvider);
    return PopScope(
      canPop: !expanded && !fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (ref.read(fullscreenProvider).on) {
          ref.read(fullscreenProvider.notifier).exit();
        } else {
          ref.read(nowPlayingPanelProvider.notifier).collapse();
        }
      },
      // Toasts (window-level overlays, including SocialHost's) keep clear of the desktop player bar.
      child: ChromeInsets(
        bottom: desktop ? PlayerBar.height : 0,
        child: SocialHost(
          child: _ShellShortcuts(
            child: _FullscreenBack(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Under a settled full-screen stage nothing needs to animate or even paint
                  // (Offstage keeps every page's state).
                  Offstage(
                    offstage: covered,
                    child: TickerMode(
                      enabled: !covered,
                      child: ExcludeSemantics(
                        excluding: covered,
                        child: desktop
                            ? _DesktopShell(location: location, child: child)
                            : _PhoneShell(location: location, child: child),
                      ),
                    ),
                  ),
                  const Positioned.fill(child: FullscreenHost()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Desktop

class _DesktopShell extends ConsumerWidget {
  const _DesktopShell({required this.location, required this.child});
  final String location;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final expanded = ref.watch(nowPlayingPanelProvider);
    return Material(
      color: c.background,
      child: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: Row(
                    children: [
                      Sidebar(location: location),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(0, Space.sm, Space.sm, 0),
                          child: ClipRRect(
                            borderRadius: Radii.circular(Radii.md),
                            child: ColoredBox(
                              color: c.surface,
                              child: ShellInsets(bottom: 0, isDesktop: true, pageColor: c.surface, child: child),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !expanded,
                    child: AnimatedSwitcher(
                      duration: Motion.medium,
                      switchInCurve: Motion.emphasized,
                      switchOutCurve: Curves.easeIn,
                      transitionBuilder: (child, anim) => FadeTransition(
                        opacity: anim,
                        child: SlideTransition(
                          position: Tween(begin: const Offset(0, 0.04), end: Offset.zero).animate(anim),
                          child: child,
                        ),
                      ),
                      child: expanded
                          ? Padding(
                              key: const ValueKey('np'),
                              padding: const EdgeInsets.fromLTRB(Space.sm, Space.sm, Space.sm, 0),
                              child: ClipRRect(
                                borderRadius: Radii.circular(Radii.md),
                                child: ColoredBox(color: c.background, child: const NowPlayingView()),
                              ),
                            )
                          : const SizedBox.shrink(key: ValueKey('none')),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const PlayerBar(),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Phone

class _PhoneShell extends ConsumerStatefulWidget {
  const _PhoneShell({required this.location, required this.child});
  final String location;
  final Widget child;

  @override
  ConsumerState<_PhoneShell> createState() => _PhoneShellState();
}

class _PhoneShellState extends ConsumerState<_PhoneShell> with SingleTickerProviderStateMixin {
  /// 0 = collapsed (mini player), 1 = full now-playing sheet.
  late final AnimationController _panel = AnimationController(
    vsync: this,
    duration: Motion.slow,
    value: ref.read(nowPlayingPanelProvider) ? 1 : 0,
  );
  bool _dragging = false;

  @override
  void dispose() {
    _panel.dispose();
    super.dispose();
  }

  double get _height => MediaQuery.sizeOf(context).height;

  void _animateTo(bool open, {double velocity = 0}) {
    final target = open ? 1.0 : 0.0;
    if (velocity != 0) {
      _panel
          .animateWith(
            SpringSimulation(
              const SpringDescription(mass: 1, stiffness: 420, damping: 38),
              _panel.value,
              target,
              velocity,
            ),
          )
          .whenCompleteOrCancel(() => _panel.value = target);
    } else {
      _panel.animateTo(target, curve: Motion.emphasized);
    }
  }

  void _dragUpdate(double dy) {
    _dragging = true;
    _panel.value = (_panel.value - dy / _height).clamp(0.0, 1.0);
  }

  void _dragEnd(double velocityPx) {
    _dragging = false;
    final v = -velocityPx / _height; // panel units per second, positive = opening
    final open = v.abs() > 0.6 ? v > 0 : _panel.value > 0.5;
    final notifier = ref.read(nowPlayingPanelProvider.notifier);
    if (open == ref.read(nowPlayingPanelProvider)) {
      _animateTo(open, velocity: v);
    } else {
      open ? notifier.expand() : notifier.collapse();
      _animateTo(open, velocity: v);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(nowPlayingPanelProvider, (_, open) {
      if (!_dragging) _animateTo(open);
    });
    final c = context.colors;
    final hasTrack = ref.watch(currentTrackProvider) != null;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    const navHeight = 62.0;
    final navTotal = navHeight + safeBottom;
    final miniSpace = hasTrack ? MiniPlayer.heightOf(context) + Space.sm : 0.0;
    final inset = navTotal + miniSpace + Space.sm;

    return Material(
      color: c.background,
      child: AnimatedBuilder(
        animation: _panel,
        builder: (context, _) {
          final v = _panel.value;
          return Stack(
            children: [
              Positioned.fill(
                child: ShellInsets(
                  bottom: inset,
                  isDesktop: false,
                  pageColor: c.background,
                  // Keep the content mounted but stop it from taking pointer events while the sheet is open.
                  child: IgnorePointer(ignoring: v > 0.98, child: widget.child),
                ),
              ),
              // Bottom chrome: mini player above the nav; slides away as the sheet opens.
              Positioned(
                left: 0,
                right: 0,
                bottom: -navTotal * v,
                child: Opacity(
                  opacity: (1 - v * 1.6).clamp(0.0, 1.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (hasTrack)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.sm),
                          child: MiniPlayer(
                            onExpand: () => ref.read(nowPlayingPanelProvider.notifier).expand(),
                            onDragUpdate: _dragUpdate,
                            onDragEnd: _dragEnd,
                          ),
                        ),
                      _BottomNav(location: widget.location, height: navHeight, safeBottom: safeBottom),
                    ],
                  ),
                ),
              ),
              // The full sheet.
              if (v > 0 && hasTrack)
                Positioned(
                  left: 0,
                  right: 0,
                  top: _height * (1 - v),
                  height: _height,
                  child: GestureDetector(
                    onVerticalDragUpdate: (d) => _dragUpdate(d.delta.dy),
                    onVerticalDragEnd: (d) => _dragEnd(d.primaryVelocity ?? 0),
                    child: ClipRRect(
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(Radii.xl * (1 - v).clamp(0.0, 1.0) + 0.01),
                      ),
                      child: ColoredBox(color: c.background, child: const NowPlayingView()),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _BottomNav extends ConsumerWidget {
  const _BottomNav({required this.location, required this.height, required this.safeBottom});
  final String location;
  final double height;
  final double safeBottom;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final badge = ref.watch(incomingFriendRequestsProvider);
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Container(
          height: height + safeBottom,
          padding: EdgeInsets.only(bottom: safeBottom),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [c.background.withValues(alpha: 0.88), c.background.withValues(alpha: 0.98)],
            ),
          ),
          child: Row(
            children: [
              for (final d
                  in ref.watch(sessionProvider.select((s) => s.isDeviceOnly))
                      ? Destinations.deviceOnly
                      : Destinations.primary)
                Expanded(
                  child: Builder(
                    builder: (context) {
                      final selected = d.matches(location);
                      return Semantics(
                        selected: selected,
                        button: true,
                        label: d.label,
                        child: InkResponse(
                          onTap: () => context.goTo(d.route),
                          radius: 40,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              AnimatedContainer(
                                duration: Motion.medium,
                                curve: Motion.emphasized,
                                padding: EdgeInsets.symmetric(horizontal: selected ? 18 : 10, vertical: 3),
                                decoration: BoxDecoration(
                                  color: selected ? c.accent.withValues(alpha: 0.18) : Colors.transparent,
                                  borderRadius: Radii.circular(Radii.pill),
                                ),
                                child: Badge(
                                  // Friend requests waiting: Friends lives under Library on phones.
                                  isLabelVisible: d == Destinations.library && badge > 0,
                                  backgroundColor: c.accent,
                                  textColor: c.onAccent,
                                  label: Text('$badge'),
                                  child: Icon(
                                    selected ? d.selectedIcon : d.icon,
                                    size: 24,
                                    color: selected ? c.accentStrong : c.textTertiary,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                d.label,
                                style: t.caption.copyWith(
                                  color: selected ? c.textPrimary : c.textTertiary,
                                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Keyboard shortcuts

/// Android Back leaves the full-screen stage before anything else: go_router would otherwise
/// hand it to the shell's navigator first, which would pop a page hidden under the stage.
class _FullscreenBack extends ConsumerStatefulWidget {
  const _FullscreenBack({required this.child});
  final Widget child;

  @override
  ConsumerState<_FullscreenBack> createState() => _FullscreenBackState();
}

class _FullscreenBackState extends ConsumerState<_FullscreenBack> {
  // A method tear-off: the same callback on every build, so it stays registered once.
  Future<bool> _onBack() async {
    if (!ref.read(fullscreenProvider).on) return false;
    ref.read(fullscreenProvider.notifier).exit();
    return true;
  }

  @override
  Widget build(BuildContext context) => BackButtonListener(onBackButtonPressed: _onBack, child: widget.child);
}

/// Space play/pause · ←/→ seek 5 s · Ctrl+←/→ previous/next · Ctrl+↑/↓ volume · media keys ·
/// Esc closes the now-playing view · Ctrl+F / Ctrl+K / "/" search · Ctrl+L likes the current track.
/// Full screen: F / F11 toggle it, Esc leaves it, V / Shift+V change the visualizer, L lyrics,
/// Q up next; every key there brings the faded controls back.
/// Ignored while a text field has focus.
class _ShellShortcuts extends ConsumerStatefulWidget {
  const _ShellShortcuts({required this.child});
  final Widget child;

  @override
  ConsumerState<_ShellShortcuts> createState() => _ShellShortcutsState();
}

class _ShellShortcutsState extends ConsumerState<_ShellShortcuts> {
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

  bool get _typing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// A modal route (dialog, sheet, menu) is above the shell.
  bool get _covered => !(ModalRoute.of(context)?.isCurrent ?? true);

  bool _onKey(KeyEvent e) {
    if (e is KeyUpEvent || !mounted) return false;
    final key = e.logicalKey;
    final p = ref.read(playerProvider.notifier);

    // Media keys work everywhere.
    if (e is KeyDownEvent) {
      if (key == LogicalKeyboardKey.mediaPlayPause) return _do(p.toggle);
      if (key == LogicalKeyboardKey.mediaPlay) return _do(p.play);
      if (key == LogicalKeyboardKey.mediaPause) return _do(p.pause);
      if (key == LogicalKeyboardKey.mediaTrackNext) return _do(p.next);
      if (key == LogicalKeyboardKey.mediaTrackPrevious) return _do(p.previous);
    }
    if (_typing || _covered) return false;
    final fullscreen = ref.read(fullscreenProvider).on;
    if (fullscreen) {
      IdleChrome.poke();
      final picker = StylePicker.handleKey;
      if (picker != null && picker(e)) return true;
    }

    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed || kb.isMetaPressed;
    final repeatable = e is KeyRepeatEvent;

    if (key == LogicalKeyboardKey.space && !repeatable && !ctrl) {
      return _do(p.toggle);
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      return _do(ctrl ? (repeatable ? null : p.next) : () => p.seekBy(const Duration(seconds: 5)));
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      return _do(ctrl ? (repeatable ? null : p.previous) : () => p.seekBy(const Duration(seconds: -5)));
    }
    if (ctrl && key == LogicalKeyboardKey.arrowUp) {
      return _do(() => p.setVolume((ref.read(playerProvider).volume + 0.05).clamp(0.0, 1.0)));
    }
    if (ctrl && key == LogicalKeyboardKey.arrowDown) {
      return _do(() => p.setVolume((ref.read(playerProvider).volume - 0.05).clamp(0.0, 1.0)));
    }
    if (repeatable) return false;
    if (!ctrl && (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.f11)) {
      if (!fullscreen && ref.read(currentTrackProvider) == null) return false;
      ref.read(fullscreenProvider.notifier).toggle();
      return true;
    }
    if (fullscreen) {
      final fs = ref.read(fullscreenProvider.notifier);
      if (key == LogicalKeyboardKey.escape) return _do(fs.exit);
      if (!ctrl && key == LogicalKeyboardKey.keyV) {
        return _do(() => ref.read(visualizerSettingsProvider.notifier).cycle(back: kb.isShiftPressed));
      }
      if (!ctrl && key == LogicalKeyboardKey.keyL) {
        // Like the dock's lyrics button: nothing to focus on without lyrics (turning off works).
        if (!ref.read(fullscreenProvider).lyrics && !stageLyricsLoaded(ref)) return true;
        return _do(fs.toggleLyrics);
      }
      if (!ctrl && key == LogicalKeyboardKey.keyQ) return _do(fs.toggleUpNext);
    }
    if (key == LogicalKeyboardKey.escape && ref.read(nowPlayingPanelProvider)) {
      ref.read(nowPlayingPanelProvider.notifier).collapse();
      return true;
    }
    if ((ctrl && (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.keyK)) ||
        (!ctrl && key == LogicalKeyboardKey.slash)) {
      context.goTo(AppRoutes.search);
      return true;
    }
    if (ctrl && key == LogicalKeyboardKey.keyL) {
      final track = ref.read(currentTrackProvider);
      if (track != null) toggleLike(context, ref, track);
      return track != null;
    }
    return false;
  }

  bool _do(Object? Function()? action) {
    if (action == null) return true;
    action();
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
