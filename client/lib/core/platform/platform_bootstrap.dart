// Launch-time platform work, started once from main(): deep links, update checks, the Linux
// scheme handler, and settings housekeeping (onboarding flags, server autoplay default).
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/settings/settings_state.dart';
import 'deep_links.dart';
import 'desktop_integration.dart';
import 'updates.dart';

final platformBootstrapProvider = Provider<void>((ref) {
  settingsBootstrap(ref);
  if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
  ref.read(deepLinksProvider).start();
  unawaited(registerLinuxDesktopEntry());
  // Let the first frames render before going to the network.
  final t = Timer(const Duration(seconds: 4), () => ref.read(updateControllerProvider.notifier).startAutoChecks());
  ref.onDispose(t.cancel);
});
