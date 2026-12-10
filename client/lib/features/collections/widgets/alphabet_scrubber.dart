// A-Z fast-scroll rail: tap or drag along it to jump; a bubble shows the letter.
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../library/library_state.dart' show alphabet;

class AlphabetScrubber extends StatefulWidget {
  const AlphabetScrubber({super.key, required this.available, required this.onLetter});

  /// Letters that have items (others are dimmed but still jump to the nearest).
  final Set<String> available;
  final ValueChanged<String> onLetter;

  @override
  State<AlphabetScrubber> createState() => _AlphabetScrubberState();
}

class _AlphabetScrubberState extends State<AlphabetScrubber> {
  String? _active;

  void _at(double dy, double height) {
    final i = (dy / height * alphabet.length).floor().clamp(0, alphabet.length - 1);
    final letter = alphabet[i];
    if (letter == _active) return;
    setState(() => _active = letter);
    HapticFeedback.selectionClick();
    widget.onLetter(letter);
  }

  void _end([Object? _]) => setState(() => _active = null);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return LayoutBuilder(
      builder: (context, box) {
        final h = box.maxHeight;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Semantics(
              label: 'Alphabet index',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => _at(d.localPosition.dy, h),
                onTapUp: _end,
                onTapCancel: _end,
                onVerticalDragStart: (d) => _at(d.localPosition.dy, h),
                onVerticalDragUpdate: (d) => _at(d.localPosition.dy, h),
                onVerticalDragEnd: _end,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: AnimatedContainer(
                    duration: Motion.fast,
                    width: 24,
                    decoration: BoxDecoration(
                      color: _active != null ? c.textPrimary.withValues(alpha: 0.08) : Colors.transparent,
                      borderRadius: Radii.circular(Radii.pill),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (final l in alphabet)
                          Text(
                            l,
                            style: t.caption.copyWith(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: l == _active
                                  ? c.accentStrong
                                  : widget.available.contains(l)
                                  ? c.textSecondary
                                  : c.textTertiary.withValues(alpha: 0.5),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (_active != null)
              Positioned(
                right: 40,
                top: ((alphabet.indexOf(_active!) + 0.5) / alphabet.length * h - 28).clamp(0, h - 56),
                child: IgnorePointer(
                  child: Container(
                    width: 56,
                    height: 56,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle, boxShadow: Elevation.floating),
                    child: Text(_active!, style: t.titleLarge.copyWith(color: c.onAccent)),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
