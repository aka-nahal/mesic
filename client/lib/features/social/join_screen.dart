// PLACEHOLDER: owned by features/social. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class JoinScreen extends StatelessWidget {
  const JoinScreen({super.key, required this.code});

  final String code;

  @override
  Widget build(BuildContext context) => PlaceholderScreen(
    title: 'Join session',
    owner: 'features/social',
    icon: Icons.group_add_rounded,
    description: 'Join a group session with a code.',
    detail: 'Join session $code',
  );
}
