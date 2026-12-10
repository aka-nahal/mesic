// PLACEHOLDER: owned by features/collections. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class ArtistScreen extends StatelessWidget {
  const ArtistScreen({super.key, required this.id});

  final int id;

  @override
  Widget build(BuildContext context) => PlaceholderScreen(
    title: 'Artist',
    owner: 'features/collections',
    icon: Icons.person_rounded,
    description: 'Artist pages with discography, top songs and radio.',
    detail: 'Artist #$id',
  );
}
