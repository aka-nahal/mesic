// Shared onboarding chrome: the brand backdrop, the form card, "Step N of M" dots and a back
// button. Sign-in is steps 1-2, first-run setup 3-4.
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';

const onboardingSteps = 4;

class StepDots extends StatelessWidget {
  const StepDots({super.key, required this.step, this.total = onboardingSteps});

  /// 1-based.
  final int step;
  final int total;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      label: 'Step $step of $total',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 1; i <= total; i++)
            AnimatedContainer(
              duration: Motion.medium,
              curve: Motion.emphasized,
              margin: const EdgeInsets.only(right: 6),
              width: i == step ? 22 : 7,
              height: 7,
              decoration: BoxDecoration(
                color: i <= step ? c.accent : c.textPrimary.withValues(alpha: 0.18),
                borderRadius: Radii.circular(Radii.pill),
              ),
            ),
        ],
      ),
    );
  }
}

/// Dots plus "STEP N OF M", with an optional back button on the left.
class StepHeader extends StatelessWidget {
  const StepHeader({super.key, required this.step, this.onBack});
  final int step;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    return Row(
      children: [
        if (onBack != null) ...[
          CircleIconButton(icon: Icons.arrow_back_rounded, tooltip: 'Back', size: 36, onPressed: onBack),
          const SizedBox(width: Space.sm),
        ],
        StepDots(step: step),
        const Spacer(),
        Text('STEP $step OF $onboardingSteps', style: t.overline.copyWith(color: c.textTertiary)),
      ],
    );
  }
}

/// The frosted card the onboarding forms sit in.
class OnboardingCard extends StatelessWidget {
  const OnboardingCard({super.key, required this.child, this.maxWidth = 440});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Container(
        padding: const EdgeInsets.all(Space.x3),
        decoration: BoxDecoration(
          color: c.surfaceRaised.withValues(alpha: c.isDark ? 0.82 : 0.92),
          borderRadius: Radii.circular(Radii.xl),
          border: Border.all(color: c.outline),
          boxShadow: Elevation.floating,
        ),
        child: child,
      ),
    );
  }
}

/// Full-screen onboarding page: always dark, brand backdrop, centred card.
class OnboardingScaffold extends StatelessWidget {
  const OnboardingScaffold({super.key, required this.child, this.aside});
  final Widget child;

  /// Left column on wide screens (hero copy).
  final Widget? aside;

  @override
  Widget build(BuildContext context) => Theme(
    data: MesicTheme.dark(),
    child: Builder(
      builder: (context) {
        final wide = MediaQuery.sizeOf(context).width >= 980 && aside != null;
        return Scaffold(
          body: PaletteBackdrop(
            palette: ArtworkPalette.brand,
            intensity: 0.85,
            child: SafeArea(
              child: wide
                  ? Row(
                      children: [
                        // Scrolls when the window is too short for it.
                        Expanded(
                          flex: 6,
                          child: LayoutBuilder(
                            builder: (context, box) => SingleChildScrollView(
                              child: ConstrainedBox(
                                constraints: BoxConstraints(minHeight: box.maxHeight),
                                child: IntrinsicHeight(child: aside),
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 5,
                          child: Center(
                            child: SingleChildScrollView(padding: const EdgeInsets.all(Space.x4), child: child),
                          ),
                        ),
                      ],
                    )
                  : Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(Space.lg, Space.xxl, Space.lg, Space.xxl),
                        child: child,
                      ),
                    ),
            ),
          ),
        );
      },
    ),
  );
}
