// First-run setup after a new sign-in on this device ("Make it yours"): streaming and download
// quality (QualitySettingsPanel), downloads on Wi-Fi only, sharing what you play, then "You're all set". Shown once; Skip
// counts as done. Everything here is in Settings too.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_error.dart';
import '../../core/auth/session.dart';
import '../../core/offline/offline_providers.dart';
import '../../core/router/routes.dart';
import '../../core/storage/prefs.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import '../now_playing/quality_settings_panel.dart';
import '../settings/settings_state.dart';
import '../settings/settings_widgets.dart';
import 'onboarding_shell.dart';

class SetupScreen extends ConsumerStatefulWidget {
  const SetupScreen({super.key});

  @override
  ConsumerState<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends ConsumerState<SetupScreen> {
  bool _done = false;

  String get _next {
    final from = GoRouterState.of(context).uri.queryParameters['from'];
    return from != null && from.startsWith('/') && !from.startsWith(AppRoutes.setup) ? from : AppRoutes.home;
  }

  Future<void> _finish() async {
    await markOnboarded(ref.read(sharedPreferencesProvider));
    if (mounted) setState(() => _done = true);
  }

  Future<void> _start() async {
    final next = _next;
    await markOnboarded(ref.read(sharedPreferencesProvider));
    if (mounted) context.go(next);
  }

  @override
  Widget build(BuildContext context) {
    return OnboardingScaffold(
      aside: const _SetupAside(),
      child: OnboardingCard(
        maxWidth: 500,
        child: AnimatedSwitcher(
          duration: Motion.medium,
          switchInCurve: Motion.emphasized,
          switchOutCurve: Curves.easeIn,
          transitionBuilder: (child, a) => FadeTransition(
            opacity: a,
            child: SlideTransition(
              position: Tween(begin: const Offset(0.06, 0), end: Offset.zero).animate(a),
              child: child,
            ),
          ),
          child: _done
              ? _DoneStep(key: const ValueKey('done'), onBack: () => setState(() => _done = false), onStart: _start)
              : _ChoicesStep(key: const ValueKey('setup'), onContinue: _finish, onSkip: _start),
        ),
      ),
    );
  }
}

class _ChoicesStep extends ConsumerWidget {
  const _ChoicesStep({super.key, required this.onContinue, required this.onSkip});
  final VoidCallback onContinue;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final privacy = ref.watch(privacyProvider);
    final share = privacy.value?.shareActivity;
    final downloads = ref.watch(downloadsProvider);
    final canDownload = ref.watch(downloadManagerProvider) != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const StepHeader(step: 3),
        const SizedBox(height: Space.xxl),
        Text('QUICK SETUP', style: t.overline.copyWith(color: c.accentStrong)),
        const SizedBox(height: Space.xs),
        Text('Make it yours', style: t.headline),
        const SizedBox(height: Space.sm),
        Text(
          'Pick how Mesic sounds and what it shares. Everything here is in Settings too.',
          style: t.body.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: Space.xxl),
        // Streaming tier per network, download tier and data saver: the same panel as Settings.
        const QualitySettingsPanel(),
        const SizedBox(height: Space.xl),
        Container(
          decoration: BoxDecoration(
            color: c.textPrimary.withValues(alpha: 0.05),
            borderRadius: Radii.circular(Radii.md),
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              children: [
                if (canDownload) ...[
                  SettingsSwitch(
                    icon: Icons.wifi_rounded,
                    title: 'Download on Wi-Fi only',
                    subtitle: 'Downloads wait for Wi-Fi instead of using mobile data',
                    value: downloads.settings.wifiOnly,
                    onChanged: (on) =>
                        ref.read(downloadActionsProvider).setSettings(downloads.settings.copyWith(wifiOnly: on)),
                  ),
                  Divider(indent: Space.lg, endIndent: Space.lg, color: c.outline),
                ],
                SettingsSwitch(
                  icon: Icons.podcasts_rounded,
                  title: "Share what I'm playing with friends",
                  subtitle: 'People on this server who share too see it in Friends',
                  value: share ?? false,
                  onChanged: share == null
                      ? null
                      : (on) async {
                          try {
                            await ref.read(privacyProvider.notifier).setShare(on);
                          } catch (e) {
                            if (context.mounted) showToast(context, ApiException.from(e).message, error: true);
                          }
                        },
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: Space.x3),
        Row(
          children: [
            Expanded(
              child: MesicButton.primary(
                label: 'Continue',
                icon: Icons.arrow_forward_rounded,
                size: ButtonSize.large,
                expand: true,
                onPressed: onContinue,
              ),
            ),
            const SizedBox(width: Space.sm),
            MesicButton.ghost(label: 'Skip', size: ButtonSize.large, onPressed: onSkip),
          ],
        ),
      ],
    );
  }
}

class _DoneStep extends ConsumerWidget {
  const _DoneStep({super.key, required this.onBack, required this.onStart});
  final VoidCallback onBack;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final name = ref.watch(currentUserProvider)?.username ?? '';
    final desktop = Breakpoints.isDesktop(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StepHeader(step: 4, onBack: onBack),
        const SizedBox(height: Space.x3),
        Align(
          alignment: Alignment.centerLeft,
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0.4, end: 1),
            duration: Motion.slow,
            curve: Curves.elasticOut,
            builder: (context, s, child) => Transform.scale(scale: s, child: child),
            child: Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: Brand.signature,
                boxShadow: [BoxShadow(color: c.accent.withValues(alpha: 0.45), blurRadius: 32)],
              ),
              child: const Icon(Icons.check_rounded, color: Colors.white, size: 44),
            ),
          ),
        ),
        const SizedBox(height: Space.xxl),
        Text("You're all set${name.isEmpty ? '' : ', $name'}!", style: t.headlineLarge),
        const SizedBox(height: Space.md),
        Text(
          'Your library is ready. Like songs to build your mixes, and start a group session to listen with friends.',
          style: t.body.copyWith(color: c.textSecondary, height: 1.45),
        ),
        if (desktop) ...[
          const SizedBox(height: Space.xxl),
          Container(
            padding: const EdgeInsets.all(Space.lg),
            decoration: BoxDecoration(
              color: c.textPrimary.withValues(alpha: 0.05),
              borderRadius: Radii.circular(Radii.md),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.keyboard_rounded, size: 18, color: c.accentStrong),
                    const SizedBox(width: Space.sm),
                    Text('Keyboard shortcuts', style: t.label),
                  ],
                ),
                const SizedBox(height: Space.md),
                for (final (k, v) in const [
                  ('Space', 'Play or pause'),
                  ('← →', 'Seek 5 seconds'),
                  ('Ctrl ← →', 'Previous / next song'),
                  ('Ctrl F', 'Search'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(bottom: Space.xs),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 96,
                          child: Text(k, style: t.label.copyWith(color: c.textPrimary)),
                        ),
                        Text(v, style: t.bodySmall.copyWith(color: c.textSecondary)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: Space.x3),
        MesicButton.primary(
          label: 'Start listening',
          icon: Icons.play_arrow_rounded,
          size: ButtonSize.large,
          expand: true,
          onPressed: onStart,
        ),
      ],
    );
  }
}

class _SetupAside extends StatelessWidget {
  const _SetupAside();

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.x6, Space.x4, Space.x4, Space.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const MesicLogo(size: 40),
          const Spacer(),
          Text(
            'A few choices now.\nChange them\nany time.',
            style: t.display.copyWith(fontSize: 64, height: 1, color: Colors.white),
          ),
          const SizedBox(height: Space.xl),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Text(
              'Lossless at home, data-friendly on the go: Mesic picks the stream for the network you are on.',
              style: t.body.copyWith(color: Colors.white.withValues(alpha: 0.75), fontSize: 17),
            ),
          ),
          const Spacer(),
        ],
      ),
    );
  }
}
