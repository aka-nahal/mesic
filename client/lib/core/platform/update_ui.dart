// Update prompt: a floating "Mesic X is available" banner over the whole app (View / dismiss)
// and the details sheet (notes, Download and install on Android with progress, Download on
// desktop). Also used by Settings > About.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../router/router.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import '../widgets/widgets.dart';
import 'updates.dart';

/// Wraps the app (MaterialApp.builder) and floats the banner on top when an update is found.
class UpdateBannerHost extends ConsumerWidget {
  const UpdateBannerHost({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final update = ref.watch(updateControllerProvider);
    final release = update.available;
    final show = update.showBanner;
    final desktop = Breakpoints.isDesktop(context);
    final top = MediaQuery.paddingOf(context).top;
    return Stack(
      children: [
        child,
        AnimatedPositioned(
          duration: Motion.slow,
          curve: Motion.emphasized,
          top: show ? top + (desktop ? Space.lg : Space.sm) : -140,
          right: desktop ? Space.xxl : Space.md,
          left: desktop ? null : Space.md,
          child: AnimatedOpacity(
            duration: Motion.medium,
            opacity: show ? 1 : 0,
            child: release == null
                ? const SizedBox.shrink()
                : ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: _Banner(release: release),
                  ),
          ),
        ),
      ],
    );
  }
}

class _Banner extends ConsumerWidget {
  const _Banner({required this.release});
  final ReleaseInfo release;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    return Material(
      type: MaterialType.transparency,
      child: Container(
        padding: const EdgeInsets.fromLTRB(Space.md, Space.md, Space.sm, Space.md),
        decoration: BoxDecoration(
          color: c.surfaceRaised,
          borderRadius: Radii.circular(Radii.lg),
          border: Border.all(color: c.outline),
          boxShadow: Elevation.floating,
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: const BoxDecoration(shape: BoxShape.circle, gradient: Brand.signature),
              child: const Icon(Icons.system_update_alt_rounded, color: Colors.white, size: 20),
            ),
            const SizedBox(width: Space.md),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Update available', style: t.overline.copyWith(color: c.accentStrong)),
                  const SizedBox(height: 2),
                  Text('Mesic ${release.version} is ready', style: t.bodyStrong, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
            const SizedBox(width: Space.md),
            MesicButton.tonal(
              label: 'View',
              size: ButtonSize.small,
              onPressed: () {
                final ctx = rootNavigatorKey.currentContext;
                if (ctx != null) showUpdateSheet(ctx);
              },
            ),
            // No tooltip: the banner sits above the navigator, outside any Overlay.
            Semantics(
              label: 'Dismiss',
              button: true,
              child: CircleIconButton(
                icon: Icons.close_rounded,
                size: 36,
                onPressed: () => ref.read(updateControllerProvider.notifier).dismiss(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Details of the available update with the platform's install action.
Future<void> showUpdateSheet(BuildContext context) =>
    showMesicSheet<void>(context, builder: (_) => const UpdateSheetBody());

class UpdateSheetBody extends ConsumerWidget {
  const UpdateSheetBody({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final update = ref.watch(updateControllerProvider);
    final ctl = ref.read(updateControllerProvider.notifier);
    final release = update.available;
    if (release == null) {
      return Padding(
        padding: const EdgeInsets.all(Space.xxl),
        child: Text('Mesic is up to date.', style: t.body.copyWith(color: c.textSecondary)),
      );
    }
    final android = ctl.installKind == InstallKind.android;
    final notes = _plainNotes(release.notes);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.xxl, Space.xl, Space.xxl, Space.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(gradient: Brand.signature, borderRadius: Radii.circular(Radii.md)),
                child: const Icon(Icons.rocket_launch_rounded, color: Colors.white, size: 28),
              ),
              const SizedBox(width: Space.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Mesic ${release.version}', style: t.titleLarge),
                    const SizedBox(height: 2),
                    Text(
                      update.current.isEmpty ? 'A new version is out' : 'You have ${update.current}',
                      style: t.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (notes.isNotEmpty) ...[
            const SizedBox(height: Space.xl),
            Container(
              constraints: const BoxConstraints(maxHeight: 220),
              padding: const EdgeInsets.all(Space.lg),
              decoration: BoxDecoration(color: c.surface, borderRadius: Radii.circular(Radii.md)),
              child: SingleChildScrollView(
                child: Text(notes, style: t.bodySmall.copyWith(color: c.textSecondary, height: 1.5)),
              ),
            ),
          ],
          if (update.error != null) ...[
            const SizedBox(height: Space.md),
            Text(update.error!, style: t.bodySmall.copyWith(color: c.danger)),
          ],
          const SizedBox(height: Space.xl),
          if (update.downloading) ...[
            ClipRRect(
              borderRadius: Radii.circular(Radii.pill),
              child: LinearProgressIndicator(value: update.progress == 0 ? null : update.progress, minHeight: 6),
            ),
            const SizedBox(height: Space.sm),
            Row(
              children: [
                Text('Downloading… ${((update.progress ?? 0) * 100).round()}%', style: t.caption),
                const Spacer(),
                MesicButton.ghost(label: 'Cancel', size: ButtonSize.small, onPressed: ctl.cancelDownload),
              ],
            ),
          ] else
            MesicButton.primary(
              label: android ? 'Download and install' : 'Download',
              icon: android ? Icons.install_mobile_rounded : Icons.download_rounded,
              size: ButtonSize.large,
              expand: true,
              onPressed: ctl.install,
            ),
          const SizedBox(height: Space.sm),
          Row(
            children: [
              Expanded(
                child: MesicButton.ghost(
                  label: 'Release notes',
                  icon: Icons.open_in_new_rounded,
                  onPressed: ctl.openReleasePage,
                ),
              ),
              Expanded(
                child: MesicButton.ghost(
                  label: 'Later',
                  onPressed: () {
                    ctl.dismiss();
                    Navigator.of(context).maybePop();
                  },
                ),
              ),
            ],
          ),
          if (!android) ...[
            const SizedBox(height: Space.sm),
            Text(_desktopHint(ctl.installKind), style: t.caption, textAlign: TextAlign.center),
          ],
        ],
      ),
    );
  }
}

String _desktopHint(InstallKind kind) => switch (kind) {
  InstallKind.linuxPackage => 'Opens the .deb in your browser. Install it over this version.',
  InstallKind.linuxPortable => 'Opens the Linux download. Unpack it over this folder.',
  InstallKind.windows => 'Opens the Windows download. Unzip it over this folder.',
  InstallKind.macos => 'Opens the disk image. Drag Mesic to Applications to replace this version.',
  _ => '',
};

/// GitHub's generated notes are markdown: keep the text, drop the markup noise.
String _plainNotes(String md) {
  final lines = md
      .split('\n')
      .map((l) => l.trimRight())
      .where((l) => !l.startsWith('**Full Changelog**'))
      .map((l) => l.replaceFirst(RegExp(r'^#+\s*'), '').replaceFirst(RegExp(r'^\s*[*-]\s+'), '•  '))
      .map((l) => l.replaceAll('**', '').replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m[1]!))
      .toList();
  return lines.join('\n').trim();
}
