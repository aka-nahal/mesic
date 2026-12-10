// PLACEHOLDER: owned by features/collections. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({super.key});

  @override
  Widget build(BuildContext context) => const PlaceholderScreen(
    title: 'Your Library',
    owner: 'features/collections',
    icon: Icons.library_music_rounded,
    description: 'Playlists, saved albums, followed artists and folders.',
  );
}
