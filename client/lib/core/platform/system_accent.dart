// The operating system's accent colour, for Settings > Appearance > Dynamic colour:
// Android 12+ wallpaper palette, the Windows/macOS accent, the GTK/portal accent on Linux.
import 'dart:io';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// Null when the platform has none (older Android, tests): the brand pink stays.
final systemAccentProvider = FutureProvider<Color?>((ref) async {
  if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return null;
  try {
    final palette = await DynamicColorPlugin.getCorePalette();
    if (palette != null) return Color(palette.primary.get(50));
  } catch (_) {}
  try {
    return await DynamicColorPlugin.getAccentColor();
  } catch (_) {
    return null;
  }
});
