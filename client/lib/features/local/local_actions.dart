// Lyrics actions. Songs stored on this device: bringing in lyrics (a file the user picks, or
// LRCLIB) and going back to the song's own. Server songs: asking the server to look again.
import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/local/local_library.dart';
import '../../core/models/models.dart';
import '../../core/widgets/context_menu.dart';
import '../../core/widgets/toast.dart';
import '../now_playing/lyrics_view.dart' show lyricsProvider;

const _lyricsTypes = XTypeGroup(
  label: 'Lyrics',
  extensions: ['lrc', 'txt'],
  mimeTypes: ['text/plain', 'application/octet-stream'],
  uniformTypeIdentifiers: ['public.plain-text', 'public.data'],
);

/// Biggest lyrics file taken (a real one is a few kB).
const maxLyricsFileBytes = 512 * 1024;

/// Replaces the system picker in tests.
@visibleForTesting
Future<XFile?> Function()? debugPickLyricsFile;

/// Lets the user pick an .lrc (or plain text) file and keeps it as [t]'s lyrics.
Future<void> importLyricsFile(BuildContext context, WidgetRef ref, Track t) async {
  final pick = debugPickLyricsFile ?? () => openFile(acceptedTypeGroups: const [_lyricsTypes]);
  try {
    final file = await pick();
    if (file == null) return;
    if (await file.length() > maxLyricsFileBytes) {
      if (context.mounted) showToast(context, 'That file is too big to be lyrics', error: true);
      return;
    }
    final text = decodeLyricsBytes(await file.readAsBytes());
    final parsed = Lyrics.parseLrc(text);
    if (parsed.lines.every((l) => l.text.trim().isEmpty)) {
      if (context.mounted) showToast(context, 'No lyrics in that file', error: true);
      return;
    }
    await ref.read(localLibraryProvider.notifier).importLyrics(t.id, text);
    ref.invalidate(lyricsProvider(t.id));
    if (context.mounted) {
      showToast(
        context,
        parsed.synced ? 'Synced lyrics added to "${t.title}"' : 'Lyrics added to "${t.title}"',
        icon: Icons.lyrics_rounded,
      );
    }
  } catch (e) {
    debugPrint('Lyrics import failed: $e');
    if (context.mounted) showToast(context, "Couldn't read that file", error: true);
  }
}

/// Looks [t] up on LRCLIB and keeps what it finds.
Future<void> findLyricsOnline(BuildContext context, WidgetRef ref, Track t) async {
  showToast(context, 'Looking for lyrics…', icon: Icons.travel_explore_rounded);
  try {
    final found = await ref.read(localLibraryProvider.notifier).fetchLrclib(t.id);
    ref.invalidate(lyricsProvider(t.id));
    if (!context.mounted) return;
    showToast(
      context,
      found ? 'Found lyrics for "${t.title}"' : 'No lyrics found online for "${t.title}"',
      icon: found ? Icons.lyrics_rounded : Icons.search_off_rounded,
    );
  } catch (e) {
    debugPrint('LRCLIB lookup failed: $e');
    if (context.mounted) showToast(context, "Couldn't reach LRCLIB", error: true);
  }
}

/// Asks the server to look server song [t] up on LRCLIB again (after a miss, or new lyrics
/// published since).
Future<void> searchServerLyricsAgain(BuildContext context, WidgetRef ref, Track t) async {
  showToast(context, 'Looking for lyrics…', icon: Icons.travel_explore_rounded);
  try {
    final found = await ref.read(apiProvider).refreshLyrics(t.id);
    ref.invalidate(lyricsProvider(t.id));
    if (!context.mounted) return;
    showToast(
      context,
      found != null ? 'Found lyrics for "${t.title}"' : 'Still no lyrics for "${t.title}"',
      icon: found != null ? Icons.lyrics_rounded : Icons.search_off_rounded,
    );
  } catch (e) {
    debugPrint('Lyrics refresh failed: $e');
    if (context.mounted) showToast(context, "Couldn't look for lyrics right now", error: true);
  }
}

/// Goes back to the lyrics in the song's tags or .lrc file.
Future<void> resetLyrics(BuildContext context, WidgetRef ref, Track t) async {
  await ref.read(localLibraryProvider.notifier).clearImportedLyrics(t.id);
  ref.invalidate(lyricsProvider(t.id));
  if (context.mounted) showToast(context, 'Showing the song’s own lyrics', icon: Icons.restore_rounded);
}

/// The extra menu entries for a song on this device.
List<MenuAction> localTrackMenuActions(BuildContext context, WidgetRef ref, Track t) {
  final source = ref.read(lyricsProvider(t.id)).value?.source;
  return [
    MenuAction(
      label: 'Import lyrics file…',
      icon: Icons.file_open_rounded,
      onSelected: () => importLyricsFile(context, ref, t),
    ),
    MenuAction(
      label: 'Find lyrics online',
      icon: Icons.travel_explore_rounded,
      onSelected: () => findLyricsOnline(context, ref, t),
    ),
    if (source == 'imported' || source == 'lrclib')
      MenuAction(
        label: 'Use the song’s own lyrics',
        icon: Icons.restore_rounded,
        onSelected: () => resetLyrics(context, ref, t),
      ),
  ];
}
