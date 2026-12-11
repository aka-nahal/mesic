// The shared page transition for every routed screen.
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';

/// Share of the transition the outgoing page spends fading out before the incoming one
/// starts to fade in (Material's "fade through").
const double kFadeThroughSplit = 0.35;

/// A page with [fadeThrough]. Keyed by go_router's per-match page key, which stays unique
/// when the same location is pushed more than once (a location-based key made the navigator
/// assert on duplicate keys).
Page<void> fadeThroughPage(GoRouterState state, Widget child) => CustomTransitionPage<void>(
  key: state.pageKey,
  name: state.name,
  child: child,
  transitionDuration: Motion.medium,
  reverseTransitionDuration: Motion.medium,
  transitionsBuilder: fadeThrough,
);

final Animatable<double> _exitOpacity = Tween<double>(
  begin: 1,
  end: 0,
).chain(CurveTween(curve: const Interval(0, kFadeThroughSplit, curve: Curves.easeOut)));
final Animatable<double> _enterAfterExit = CurveTween(
  curve: const Interval(kFadeThroughSplit, 1, curve: Motion.emphasized),
);
final Animatable<Offset> _rise = Tween<Offset>(begin: const Offset(0, 0.015), end: Offset.zero);

/// Fade through with a slight rise. Pages are transparent (the shell paints the surface),
/// so a plain cross-fade draws both pages' text and artwork on top of each other. Instead
/// the page underneath fades out first (via [secondaryAnimation]) and this one fades in
/// after it; popping runs the same thing backwards. Tab switches (`go`, which replaces the
/// stack) behave the same: the navigator keeps the old page on stage, driving its
/// secondary animation, until the new page has finished coming in.
///
/// Uses `drive` rather than `CurvedAnimation`: this runs every frame, and a `CurvedAnimation`
/// with a reverse curve adds a status listener to the route's animation each time.
Widget fadeThrough(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  Widget child,
) {
  final enter = animation.drive(_enterAfterExit);
  return FadeTransition(
    opacity: secondaryAnimation.drive(_exitOpacity),
    child: FadeTransition(
      opacity: enter,
      child: SlideTransition(position: enter.drive(_rise), child: child),
    ),
  );
}
