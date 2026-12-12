// Drag and drop on desktop: drop music files or folders on the window and they join On this
// device (their folders are added to the scanned ones) and play, or go to the end of the
// queue when something is already playing.
import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:material_ui/material_ui.dart';

import '../local/local_library.dart';
import '../models/models.dart';
import '../player/player_providers.dart';
import '../router/router.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import '../widgets/toast.dart';
import 'desktop_window.dart';

/// What a drop does: folders to start scanning, and the songs to play.
@immutable
class DropPlan {
  const DropPlan({this.addFolders = const [], this.files = const [], this.dirs = const []});

  /// Folders to add to On this device (dropped folders, and the folders of dropped songs that
  /// aren't scanned yet).
  final List<String> addFolders;

  /// Dropped song files, in drop order.
  final List<String> files;

  /// Dropped folders: every song inside plays.
  final List<String> dirs;

  bool get isEmpty => files.isEmpty && dirs.isEmpty;
}

bool _isAudio(String path) {
  final dot = path.lastIndexOf('.');
  return dot > 0 && localAudioExtensions.contains(path.substring(dot).toLowerCase());
}

String _withSep(String dir, String sep) => dir.endsWith(sep) ? dir : '$dir$sep';

/// Whether [path] is [folder] or inside it.
bool _inside(String path, String folder, String sep) => path == folder || path.startsWith(_withSep(folder, sep));

String _parent(String path, String sep) {
  final i = path.lastIndexOf(sep);
  return i <= 0 ? sep : path.substring(0, i);
}

/// Sorts dropped [paths] into a plan. [isDir] tells folders from files (the file system in
/// the app, a set in tests); other files are ignored.
DropPlan planDrop(
  List<String> paths, {
  required List<String> folders,
  required bool Function(String path) isDir,
  String sep = '/',
}) {
  final dirs = <String>[];
  final files = <String>[];
  for (final p in paths) {
    if (isDir(p)) {
      dirs.add(p);
    } else if (_isAudio(p)) {
      files.add(p);
    }
  }
  final add = <String>[];
  bool covered(String p) => [...folders, ...add].any((f) => _inside(p, f, sep));
  for (final d in dirs) {
    if (!covered(d)) {
      // A dropped folder replaces scanned folders inside it.
      add.add(d);
    }
  }
  for (final f in files) {
    final dir = _parent(f, sep);
    if (!covered(dir)) add.add(dir);
  }
  return DropPlan(addFolders: add, files: files, dirs: dirs);
}

/// The local tracks a plan plays: dropped files in order, then each dropped folder's songs
/// (in library order).
List<Track> tracksForDrop(DropPlan plan, List<LocalTrack> library, {Set<String> liked = const {}, String sep = '/'}) {
  final byPath = {for (final t in library) t.path: t};
  final out = <Track>[];
  final seen = <String>{};
  for (final f in plan.files) {
    final t = byPath[f];
    if (t != null && seen.add(f)) out.add(t.toTrack(liked: liked.contains(f)));
  }
  for (final d in plan.dirs) {
    for (final t in library) {
      if (_inside(t.path, d, sep) && seen.add(t.path)) out.add(t.toTrack(liked: liked.contains(t.path)));
    }
  }
  return out;
}

/// Reads a provider (`ref.read` of a widget, a provider or a container).
typedef ProviderRead = T Function<T>(ProviderListenable<T> provider);

/// Carries out a drop of [paths]; returns what to tell the user.
Future<String> runDrop(ProviderRead read, List<String> paths, {bool Function(String)? isDir}) async {
  final sep = Platform.pathSeparator;
  final lib = read(localLibraryProvider.notifier);
  await lib.ready;
  final plan = planDrop(
    paths,
    folders: read(localLibraryProvider).folders,
    isDir: isDir ?? FileSystemEntity.isDirectorySync,
    sep: sep,
  );
  if (plan.isEmpty) return 'Drop music files or folders to play them';
  for (final f in plan.addFolders) {
    await lib.addFolder(f); // rescans
  }
  await lib.rescan();
  final s = read(localLibraryProvider);
  final tracks = tracksForDrop(plan, s.tracks, liked: s.liked, sep: sep);
  if (tracks.isEmpty) return 'No songs Mesic can play in what you dropped';
  final player = read(playerProvider.notifier);
  final added = plan.addFolders.isEmpty
      ? ''
      : ' · ${plan.addFolders.length == 1 ? 'its folder is' : '${plan.addFolders.length} folders are'} now in On this device';
  final n = tracks.length == 1 ? '“${tracks.first.title}”' : '${tracks.length} songs';
  if (read(playerProvider).track == null) {
    await player.playTracks(tracks);
    return 'Playing $n$added';
  }
  await player.enqueue(tracks);
  return 'Added $n to the queue$added';
}

/// Wraps the app on desktop: shows a drop hint while files are dragged over the window.
class FileDropHost extends ConsumerStatefulWidget {
  const FileDropHost({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<FileDropHost> createState() => _FileDropHostState();
}

class _FileDropHostState extends ConsumerState<FileDropHost> {
  bool _over = false;

  Future<void> _drop(DropDoneDetails d) async {
    setState(() => _over = false);
    final paths = [for (final f in d.files) f.path];
    if (paths.isEmpty) return;
    String message;
    var error = false;
    try {
      message = await runDrop(ref.read, paths);
    } catch (e) {
      debugPrint('Drop failed: $e');
      message = "Couldn't add what you dropped";
      error = true;
    }
    final ctx = rootNavigatorKey.currentContext;
    if (ctx != null && ctx.mounted) showToast(ctx, message, icon: Icons.library_music_rounded, error: error);
  }

  @override
  Widget build(BuildContext context) {
    if (!isDesktopWindow) return widget.child;
    final c = context.colors;
    return DropTarget(
      onDragEntered: (_) => setState(() => _over = true),
      onDragExited: (_) => setState(() => _over = false),
      onDragDone: (d) => unawaited(_drop(d)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (_over)
            IgnorePointer(
              child: ColoredBox(
                color: c.background.withValues(alpha: 0.82),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: Space.xxl, vertical: Space.xl),
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: Radii.circular(Radii.lg),
                      border: Border.all(color: c.accent, width: 2),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.library_add_rounded, size: 40, color: c.accent),
                        const SizedBox(height: Space.md),
                        Text('Drop to play', style: context.text.titleLarge),
                        const SizedBox(height: 4),
                        Text(
                          'Songs and folders join On this device',
                          style: context.text.bodySmall.copyWith(color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
