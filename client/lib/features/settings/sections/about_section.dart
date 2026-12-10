// About & updates: version and platform, update check (manual + automatic), links,
// keyboard shortcuts on desktop, licences.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/platform/update_ui.dart';
import '../../../core/platform/updates.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import '../settings_widgets.dart';

final _source = Uri.parse('https://github.com/$releasesRepo');

class AboutSection extends ConsumerWidget {
  const AboutSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final info = ref.watch(appInfoProvider).value;
    final update = ref.watch(updateControllerProvider);
    final ctl = ref.read(updateControllerProvider.notifier);
    final desktop = Breakpoints.isDesktop(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(Space.xxl),
          margin: const EdgeInsets.only(bottom: Space.xxl),
          decoration: BoxDecoration(
            borderRadius: Radii.circular(Radii.lg),
            border: Border.all(color: c.outline),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [c.accent.withValues(alpha: 0.2), Brand.violet.withValues(alpha: 0.14), c.surface],
              stops: const [0, 0.5, 1],
            ),
          ),
          child: Row(
            children: [
              const MesicLogo(size: 44, wordmark: false),
              const SizedBox(width: Space.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Mesic', style: t.headline),
                    const SizedBox(height: 2),
                    Text(
                      info == null
                          ? 'Version …'
                          : 'Version ${info.version}${info.buildNumber.isEmpty ? '' : ' (${info.buildNumber})'} · ${info.platform}',
                      style: t.bodySmall.copyWith(color: c.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (ctl.supported)
          SettingsGroup(
            title: 'Updates',
            footer: update.prefs.lastCheck == null ? null : 'Last checked ${_ago(update.prefs.lastCheck!)}',
            children: [
              if (update.available != null)
                SettingsTile(
                  icon: Icons.rocket_launch_rounded,
                  title: 'Mesic ${update.available!.version} is available',
                  subtitle: ctl.installKind == InstallKind.android
                      ? 'Download and install over this version'
                      : 'Download the new version for this computer',
                  trailing: MesicButton.primary(
                    label: 'Update',
                    size: ButtonSize.small,
                    onPressed: () => showUpdateSheet(context),
                  ),
                  onTap: () => showUpdateSheet(context),
                )
              else
                SettingsTile(
                  icon: Icons.system_update_alt_rounded,
                  title: update.checking ? 'Checking…' : 'Check for updates',
                  subtitle:
                      update.error ??
                      (update.checked ? 'Mesic is up to date' : 'New versions come from GitHub releases'),
                  trailing: update.checking
                      ? SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2.4, color: c.accent),
                        )
                      : null,
                  onTap: update.checking
                      ? null
                      : () async {
                          final found = await ctl.check();
                          if (!context.mounted) return;
                          final s = ref.read(updateControllerProvider);
                          if (found == null && s.error == null) showToast(context, 'Mesic is up to date');
                        },
                ),
              SettingsSwitch(
                icon: Icons.update_rounded,
                title: 'Check automatically',
                subtitle: 'At launch and once a day',
                value: update.prefs.auto,
                onChanged: ctl.setAuto,
              ),
            ],
          ),
        SettingsGroup(
          title: 'Mesic',
          children: [
            SettingsTile(
              icon: Icons.new_releases_rounded,
              title: "What's new",
              subtitle: 'Release notes on GitHub',
              chevron: true,
              onTap: () => launchUrl(releasesPage, mode: LaunchMode.externalApplication),
            ),
            SettingsTile(
              icon: Icons.code_rounded,
              title: 'Source code',
              subtitle: 'Mesic is open source',
              chevron: true,
              onTap: () => launchUrl(_source, mode: LaunchMode.externalApplication),
            ),
            SettingsTile(
              icon: Icons.description_rounded,
              title: 'Open-source licences',
              chevron: true,
              onTap: () => showLicensePage(
                context: context,
                applicationName: 'Mesic',
                applicationVersion: info?.version,
                useRootNavigator: true,
              ),
            ),
          ],
        ),
        if (desktop) const SettingsGroup(title: 'Keyboard shortcuts', children: [_Shortcuts()]),
      ],
    );
  }
}

String _ago(DateTime at) {
  final d = DateTime.now().difference(at);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  return d.inDays == 1 ? 'yesterday' : '${d.inDays} days ago';
}

class _Shortcuts extends StatelessWidget {
  const _Shortcuts();

  static const _keys = [
    ('Space', 'Play or pause'),
    ('← →', 'Seek 5 seconds'),
    ('Ctrl ← →', 'Previous / next song'),
    ('Ctrl ↑ ↓', 'Volume'),
    ('Ctrl F  or  /', 'Search'),
    ('Ctrl L', 'Like the current song'),
    ('Esc', 'Close now playing'),
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Padding(
      padding: const EdgeInsets.all(Space.lg),
      child: Column(
        children: [
          for (final (k, v) in _keys)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.xs),
              child: Row(
                children: [
                  SizedBox(
                    width: 130,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 3),
                        decoration: BoxDecoration(
                          color: c.surfaceHigh,
                          borderRadius: Radii.circular(Radii.xs),
                          border: Border.all(color: c.outline),
                        ),
                        child: Text(k, style: t.label.copyWith(color: c.accentStrong)),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(v, style: t.bodySmall.copyWith(color: c.textSecondary)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
