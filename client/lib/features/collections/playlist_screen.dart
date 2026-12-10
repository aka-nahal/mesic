// PLACEHOLDER: owned by features/collections. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class PlaylistScreen extends StatelessWidget {
  const PlaylistScreen({super.key, required this.id});

  final int id;

  @override
  Widget build(BuildContext context) => PlaceholderScreen(
    title: 'Playlist',
    owner: 'features/collections',
    icon: Icons.queue_music_rounded,
    description: 'Playlists with editing, reordering, smart shuffle and collaborators.',
    detail: 'Playlist #$id',
  );
}
