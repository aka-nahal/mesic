// A person's round avatar: initials on a stable brand-family colour, with an optional
// presence ring (live, away) and a host crown.
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../group/group_rules.dart';

final _tints = [
  Brand.pink,
  Brand.violet,
  Brand.pinkHot,
  Brand.signature.colors.last,
  Brand.pinkDeep,
  Brand.signature.colors.first,
];

/// The avatar colour for [name] (same person, same colour, on every device).
Color avatarColor(String name) => _tints[avatarHue(name) % _tints.length];

class MemberAvatar extends StatelessWidget {
  const MemberAvatar({
    super.key,
    required this.name,
    this.size = 40,
    this.online = true,
    this.host = false,
    this.ring = false,
    this.ringColor,
  });

  final String name;
  final double size;

  /// Disconnected members are faded.
  final bool online;
  final bool host;

  /// A ring around the avatar (e.g. the person whose song is playing).
  final bool ring;
  final Color? ringColor;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final base = avatarColor(name);
    final ringW = (size * 0.06).clamp(2.0, 4.0);
    final face = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.lerp(base, Colors.white, 0.18)!, Color.lerp(base, Colors.black, 0.22)!],
        ),
        border: ring ? Border.all(color: ringColor ?? c.accent, width: ringW) : null,
        boxShadow: online ? [BoxShadow(color: base.withValues(alpha: 0.35), blurRadius: size * 0.3)] : null,
      ),
      child: Text(
        initials(name),
        style: TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w800,
          fontSize: size * 0.38,
          height: 1,
          letterSpacing: -0.5,
        ),
      ),
    );
    return Semantics(
      label: '$name${host ? ', host' : ''}${online ? '' : ', away'}',
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            AnimatedOpacity(opacity: online ? 1 : 0.4, duration: Motion.medium, child: face),
            if (host)
              Positioned(
                top: -size * 0.16,
                right: -size * 0.08,
                child: Container(
                  padding: EdgeInsets.all(size * 0.06),
                  decoration: BoxDecoration(color: c.surfaceRaised, shape: BoxShape.circle),
                  child: Icon(Icons.star_rounded, size: (size * 0.32).clamp(10.0, 20.0), color: Brand.warning),
                ),
              ),
            if (online)
              Positioned(
                right: 0,
                bottom: 0,
                child: Container(
                  width: (size * 0.26).clamp(8.0, 14.0),
                  height: (size * 0.26).clamp(8.0, 14.0),
                  decoration: BoxDecoration(
                    color: c.accent,
                    shape: BoxShape.circle,
                    border: Border.all(color: c.surfaceRaised, width: 2),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
