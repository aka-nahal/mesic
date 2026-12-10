// Linux: make `mesic://` links open this copy when it isn't installed from the .deb (the
// tarball, source builds). Writes a per-user .desktop entry for the running executable and
// registers it as the scheme handler, like the old app did for dev builds and AppImages.
import 'dart:io';

import 'package:flutter/foundation.dart';

const _desktopId = 'app.mesic.player.desktop';

/// The .desktop entry for a bundle whose executable is [exe].
String desktopEntryFor(String exe) {
  final dir = File(exe).parent.path;
  return [
    '[Desktop Entry]',
    'Type=Application',
    'Name=Mesic',
    'GenericName=Music player',
    'Comment=Your music, your server',
    'Exec="$exe" %u',
    'Icon=$dir/data/flutter_assets/assets/brand/icon.png',
    'Terminal=false',
    'Categories=AudioVideo;Audio;Player;',
    'MimeType=x-scheme-handler/mesic;',
    'StartupWMClass=app.mesic.player',
    '',
  ].join('\n');
}

Future<void> registerLinuxDesktopEntry() async {
  if (kIsWeb || !Platform.isLinux || Platform.environment.containsKey('FLUTTER_TEST')) return;
  try {
    // The .deb ships its own entry (and registers the scheme through MimeType=).
    for (final d in ['/usr/share/applications', '/usr/local/share/applications']) {
      if (File('$d/$_desktopId').existsSync()) return;
    }
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return;
    final dataHome = Platform.environment['XDG_DATA_HOME'] ?? '$home/.local/share';
    final file = File('$dataHome/applications/$_desktopId');
    final entry = desktopEntryFor(Platform.resolvedExecutable);
    if (file.existsSync() && file.readAsStringSync() == entry) return;
    await file.parent.create(recursive: true);
    await file.writeAsString(entry);
    await _run('xdg-mime', ['default', _desktopId, 'x-scheme-handler/mesic']);
    await _run('update-desktop-database', [file.parent.path]);
  } catch (e) {
    debugPrint('Desktop entry: $e');
  }
}

Future<void> _run(String cmd, List<String> args) async {
  try {
    await Process.run(cmd, args);
  } catch (_) {
    // Tool not installed: the entry still works once the desktop rescans.
  }
}
