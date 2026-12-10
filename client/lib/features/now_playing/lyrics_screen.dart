// PLACEHOLDER: owned by features/now_playing. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class LyricsScreen extends StatelessWidget {
  const LyricsScreen({super.key});

  @override
  Widget build(BuildContext context) => const PlaceholderScreen(
    title: 'Lyrics',
    owner: 'features/now_playing',
    icon: Icons.lyrics_rounded,
    description: 'Synced lyrics that follow the song.',
  );
}
