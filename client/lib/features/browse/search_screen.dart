// PLACEHOLDER: owned by features/browse. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class SearchScreen extends StatelessWidget {
  const SearchScreen({super.key});

  @override
  Widget build(BuildContext context) => const PlaceholderScreen(
    title: 'Search',
    owner: 'features/browse',
    icon: Icons.search_rounded,
    description: 'Search your whole library: songs, albums, artists, playlists and lyrics.',
  );
}
