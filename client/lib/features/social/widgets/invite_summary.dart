// The top of an invite (join page, signed in or as a guest): who hosts, what kind of
// session, its code and how many are in. Plus the small notes under it.
import 'package:material_ui/material_ui.dart';

import '../../../core/models/models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../group/group_api.dart';
import '../group/session_cards.dart';
import 'member_avatar.dart';

/// A rounded card around an invite.
class InviteCard extends StatelessWidget {
  const InviteCard({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(Space.x3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: Radii.circular(Radii.xl),
        border: Border.all(color: c.outline),
        boxShadow: Elevation.card(c.accent),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

class InviteSummary extends StatelessWidget {
  const InviteSummary({super.key, required this.info});
  final GroupLookup info;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    final host = info.host ?? 'Someone';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(gradient: Brand.signature, borderRadius: Radii.circular(Radii.artHero)),
              child: Icon(
                info.mode == GroupMode.jam ? Icons.speaker_group_rounded : Icons.headphones_rounded,
                color: Colors.white,
                size: 44,
              ),
            ),
            Positioned(right: -16, bottom: -12, child: MemberAvatar(name: host, size: 44, host: true)),
          ],
        ),
        const SizedBox(height: Space.xl),
        Text(
          '$host invited you',
          textAlign: TextAlign.center,
          style: t.headline.copyWith(fontWeight: FontWeight.w900, letterSpacing: -0.5),
        ),
        const SizedBox(height: Space.xs),
        Text(
          info.mode == GroupMode.jam
              ? 'A Jam: the music plays on $host’s device and everyone adds to the queue.'
              : 'Listen together: everyone hears the same song at the same moment, on their own device.',
          textAlign: TextAlign.center,
          style: t.body.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: Space.xl),
        SessionCode(code: info.code, size: 32),
        const SizedBox(height: Space.md),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < info.maxMembers; i++)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: AnimatedContainer(
                  duration: Motion.medium,
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i < info.memberCount ? c.accent : c.surfaceHigh,
                  ),
                ),
              ),
            const SizedBox(width: Space.sm),
            Text('${info.memberCount} of ${info.maxMembers} here', style: t.label.copyWith(color: c.textSecondary)),
          ],
        ),
      ],
    );
  }
}

/// A small explanation under an invite ("This session is full.").
class InviteNote extends StatelessWidget {
  const InviteNote({super.key, required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: Radii.circular(Radii.md)),
      child: Row(
        children: [
          Icon(icon, size: 18, color: c.textSecondary),
          const SizedBox(width: Space.sm),
          Expanded(child: Text(text, style: context.text.bodySmall)),
          ?action,
        ],
      ),
    );
  }
}
