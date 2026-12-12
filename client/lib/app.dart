import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/platform/file_drop.dart';
import 'core/platform/system_accent.dart';
import 'core/platform/update_ui.dart';
import 'core/router/router.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_settings.dart';
import 'features/mini_window/mini_player_window.dart';

class MesicApp extends ConsumerWidget {
  const MesicApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final theme = ref.watch(themeSettingsProvider);
    final accent = theme.dynamicColor ? ref.watch(systemAccentProvider).value : null;
    return MaterialApp.router(
      title: 'Mesic',
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      themeMode: theme.mode,
      theme: MesicTheme.light(accent: accent),
      darkTheme: MesicTheme.dark(trueBlack: theme.trueBlack, accent: accent),
      themeAnimationDuration: const Duration(milliseconds: 280),
      scrollBehavior: const MesicScrollBehavior(),
      // "Update available" banner over everything (core/platform/update_ui.dart).
      // The desktop mini player takes the window's place while it is on.
      builder: (context, child) => FileDropHost(
        child: MiniPlayerHost(child: UpdateBannerHost(child: child ?? const SizedBox.shrink())),
      ),
    );
  }
}

/// Mouse and trackpad can drag-scroll (shelves, carousels); scrollbars only on desktop, and
/// no glow overscroll anywhere (stretch on Android, bounce elsewhere is the platform default).
class MesicScrollBehavior extends MaterialScrollBehavior {
  const MesicScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };

  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) {
    switch (getPlatform(context)) {
      case TargetPlatform.linux || TargetPlatform.windows || TargetPlatform.macOS:
        if (details.direction == AxisDirection.left || details.direction == AxisDirection.right) return child;
        return Scrollbar(controller: details.controller, child: child);
      default:
        return child;
    }
  }
}
