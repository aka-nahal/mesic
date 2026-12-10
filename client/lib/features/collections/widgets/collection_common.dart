// Shared pieces of the collection pages: hero header, action row, prompts and confirms,
// share links.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';

/// Hero header for playlists, Liked Songs and History: palette-lit (or [gradient]) backdrop,
/// artwork, overline, big title, meta line.
class CollectionHero extends StatelessWidget {
  const CollectionHero({
    super.key,
    required this.art,
    required this.overline,
    required this.title,
    this.meta,
    this.detail,
    this.subtitle,
    this.coverId,
    this.useBackdrop = true,
    this.onTitleTap,
    this.titleTapTooltip = 'Rename',
    this.artSize,
  });

  final Widget Function(double size) art;
  final String overline;
  final String title;

  /// Meta line under the title (owner · songs · duration).
  final Widget? meta;

  /// Extra line (e.g. smart rules) under [meta].
  final Widget? detail;

  /// Free text right under the title (a playlist's description).
  final String? subtitle;

  /// Cover whose palette tints the backdrop (null: brand colours).
  final String? coverId;
  final bool useBackdrop;
  final VoidCallback? onTitleTap;
  final String titleTapTooltip;
  final double? artSize;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final top = MediaQuery.paddingOf(context).top + (desktop ? 64 : 56);
    final g = Space.gutter(context);
    final width = MediaQuery.sizeOf(context).width;

    Widget titleText(TextStyle style, TextAlign align, {int maxLines = 3}) {
      final text = Text(title, style: style, textAlign: align, maxLines: maxLines, overflow: TextOverflow.ellipsis);
      if (onTitleTap == null) return text;
      return Tooltip(
        message: titleTapTooltip,
        child: Pressable(onTap: onTitleTap, scale: 0.99, child: text),
      );
    }

    Widget? subtitleText(TextAlign align) => subtitle == null
        ? null
        : Text(
            subtitle!,
            key: const ValueKey('collection-subtitle'),
            maxLines: desktop ? 2 : 3,
            overflow: TextOverflow.ellipsis,
            textAlign: align,
            style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.78)),
          );

    final Widget content;
    if (desktop) {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          art(artSize ?? 232),
          const SizedBox(width: Space.x3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(overline, style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.8))),
                const SizedBox(height: Space.sm),
                LayoutBuilder(
                  builder: (context, box) {
                    final big = t.display.copyWith(color: c.textPrimary, fontSize: title.length > 22 ? 48 : 64);
                    final painter = TextPainter(
                      text: TextSpan(text: title, style: big),
                      maxLines: 1,
                      textDirection: Directionality.of(context),
                      textScaler: MediaQuery.textScalerOf(context),
                    )..layout();
                    final fits = painter.width * 0.6 <= box.maxWidth;
                    painter.dispose();
                    // Shrinking a very long name to one line makes it unreadably small: wrap instead.
                    if (!fits) {
                      return titleText(t.headlineLarge.copyWith(color: c.textPrimary), TextAlign.start);
                    }
                    return FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: titleText(big, TextAlign.start, maxLines: 1),
                    );
                  },
                ),
                if (subtitle != null) ...[const SizedBox(height: Space.sm), subtitleText(TextAlign.start)!],
                if (meta != null) ...[const SizedBox(height: Space.md), meta!],
                if (detail != null) ...[const SizedBox(height: Space.sm), detail!],
              ],
            ),
          ),
        ],
      );
    } else {
      content = Column(
        children: [
          art(artSize ?? (width * 0.56).clamp(150.0, 260.0)),
          const SizedBox(height: Space.xl),
          Text(overline, style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.75))),
          const SizedBox(height: Space.xs),
          titleText(t.headline.copyWith(color: c.textPrimary), TextAlign.center),
          if (subtitle != null) ...[const SizedBox(height: Space.xs), subtitleText(TextAlign.center)!],
          if (meta != null) ...[const SizedBox(height: Space.sm), meta!],
          if (detail != null) ...[const SizedBox(height: Space.xs), detail!],
        ],
      );
    }
    final padded = Padding(
      padding: EdgeInsets.fromLTRB(g, top + Space.md, g, desktop ? Space.x3 : Space.xl),
      child: content,
    );
    if (!useBackdrop) return padded;
    return ArtworkBackdrop(coverId: coverId, fadeToBackground: true, child: padded);
  }
}

/// A gradient tile used as artwork for Liked Songs / History.
class GradientArt extends StatelessWidget {
  const GradientArt({super.key, required this.size, required this.icon, this.gradient = Brand.signature, this.radius});
  final double size;
  final IconData icon;
  final Gradient gradient;
  final double? radius;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      gradient: gradient,
      borderRadius: Radii.circular(radius ?? (size > 120 ? Radii.artHero : Radii.artSmall)),
      boxShadow: size > 120 && radius == null ? Elevation.art(Brand.pink) : null,
    ),
    child: Icon(icon, color: Colors.white, size: size * 0.42),
  );
}

/// Action row under a hero: [leading] buttons, then shuffle + play on the right.
class CollectionActionRow extends StatelessWidget {
  const CollectionActionRow({
    super.key,
    this.leading = const [],
    required this.playing,
    required this.onPlay,
    this.onShuffle,
    this.shuffleTooltip = 'Shuffle',
  });

  final List<Widget> leading;
  final bool playing;
  final VoidCallback? onPlay;
  final VoidCallback? onShuffle;
  final String shuffleTooltip;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final g = Space.gutter(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.sm, g, Space.lg),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: leading),
            ),
          ),
          const SizedBox(width: Space.sm),
          if (onShuffle != null) ...[
            CircleIconButton(
              icon: Icons.shuffle_rounded,
              tooltip: shuffleTooltip,
              size: 44,
              iconColor: c.textSecondary,
              onPressed: onShuffle,
            ),
            const SizedBox(width: Space.sm),
          ],
          PlayButton(playing: playing, size: 56, onPressed: onPlay),
        ],
      ),
    );
  }
}

/// Opens [actions] anchored under the button on desktop, as a sheet on touch.
class MoreButton extends StatelessWidget {
  const MoreButton({super.key, required this.actions, this.size = 44, this.tooltip = 'More'});
  final List<MenuAction> Function() actions;
  final double size;
  final String tooltip;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (ctx) => CircleIconButton(
      icon: Icons.more_horiz_rounded,
      iconColor: context.colors.textSecondary,
      tooltip: tooltip,
      size: size,
      onPressed: () {
        final box = ctx.findRenderObject() as RenderBox?;
        final pos = Breakpoints.isDesktop(context) && box != null
            ? box.localToGlobal(box.size.bottomLeft(Offset.zero))
            : null;
        showContextMenu(context, actions: actions(), position: pos);
      },
    ),
  );
}

/// Yes/no confirmation (dialog on desktop, sheet on phones). True when confirmed.
Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool destructive = false,
}) async {
  final ok = await showMesicSheet<bool>(
    context,
    title: title,
    builder: (ctx) {
      final c = ctx.colors;
      return Padding(
        padding: const EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, style: ctx.text.body.copyWith(color: c.textSecondary)),
            const SizedBox(height: Space.xxl),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                MesicButton.ghost(label: 'Cancel', onPressed: () => Navigator.of(ctx).pop(false)),
                const SizedBox(width: Space.sm),
                MesicButton(
                  label: confirmLabel,
                  color: destructive ? c.danger : null,
                  onPressed: () => Navigator.of(ctx).pop(true),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
  return ok ?? false;
}

/// Asks for a line of text (rename, new playlist). Null when cancelled or blank.
Future<String?> promptText(
  BuildContext context, {
  required String title,
  String initial = '',
  String hint = '',
  String confirmLabel = 'Save',
  String? message,
}) => showMesicSheet<String>(
  context,
  title: title,
  builder: (_) => _PromptBody(initial: initial, hint: hint, confirmLabel: confirmLabel, message: message),
);

class _PromptBody extends StatefulWidget {
  const _PromptBody({required this.initial, required this.hint, required this.confirmLabel, this.message});
  final String initial;
  final String hint;
  final String confirmLabel;
  final String? message;

  @override
  State<_PromptBody> createState() => _PromptBodyState();
}

class _PromptBodyState extends State<_PromptBody> {
  late final _ctl = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _ctl.text.trim();
    if (v.isNotEmpty) Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.md + MediaQuery.viewInsetsOf(context).bottom),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.message != null) ...[
          Text(widget.message!, style: context.text.bodySmall.copyWith(color: context.colors.textSecondary)),
          const SizedBox(height: Space.md),
        ],
        TextField(
          controller: _ctl,
          autofocus: true,
          maxLength: 200,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(hintText: widget.hint, counterText: ''),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: Space.xl),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            MesicButton.ghost(label: 'Cancel', onPressed: () => Navigator.of(context).pop()),
            const SizedBox(width: Space.sm),
            MesicButton.primary(label: widget.confirmLabel, onPressed: _ctl.text.trim().isEmpty ? null : _submit),
          ],
        ),
      ],
    ),
  );
}

/// Creates a share link for [kind]/[id] and copies it.
Future<void> shareLink(BuildContext context, WidgetRef ref, ShareKind kind, Id id) async {
  try {
    final s = await ref.read(apiProvider).createShare(kind, id);
    await Clipboard.setData(ClipboardData(text: s.url));
    if (context.mounted) showToast(context, 'Link copied', icon: Icons.link_rounded);
  } catch (e) {
    if (context.mounted) showToast(context, "Couldn't create a share link", error: true);
  }
}

/// A small toggle pill used for "Smart shuffle" and filters on backdrops.
class TogglePill extends StatelessWidget {
  const TogglePill({super.key, required this.label, required this.icon, required this.on, required this.onTap});
  final String label;
  final IconData icon;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    toggled: on,
    child: Pill(label: label, icon: icon, selected: on, onTap: onTap),
  );
}
