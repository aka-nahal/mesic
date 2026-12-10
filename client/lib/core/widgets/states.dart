// Empty, error and async states, so every screen handles them the same way.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_error.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import 'buttons.dart';

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.title,
    this.message,
    this.icon = Icons.library_music_rounded,
    this.action,
    this.compact = false,
  });

  final String title;
  final String? message;
  final IconData icon;

  /// Usually a [MesicButton].
  final Widget? action;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: EdgeInsets.all(compact ? Space.lg : Space.x4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: compact ? 56 : 88,
                height: compact ? 56 : 88,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [c.accent.withValues(alpha: 0.28), c.accent.withValues(alpha: 0.06)],
                  ),
                ),
                child: Icon(icon, size: compact ? 26 : 40, color: c.accentStrong),
              ),
              SizedBox(height: compact ? Space.md : Space.xl),
              Text(title, style: compact ? t.title : t.titleLarge, textAlign: TextAlign.center),
              if (message != null) ...[
                const SizedBox(height: Space.sm),
                Text(
                  message!,
                  style: t.body.copyWith(color: c.textSecondary),
                  textAlign: TextAlign.center,
                ),
              ],
              if (action != null) ...[const SizedBox(height: Space.xl), action!],
            ],
          ),
        ),
      ),
    );
  }
}

class ErrorState extends StatelessWidget {
  const ErrorState({super.key, required this.error, this.onRetry, this.compact = false});
  final Object error;
  final VoidCallback? onRetry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final e = ApiException.from(error);
    final (icon, title) = switch (e) {
      NetworkException() => (Icons.wifi_off_rounded, "Can't reach your server"),
      NotFoundException() => (Icons.search_off_rounded, 'Not found'),
      ForbiddenException() => (Icons.lock_outline_rounded, 'No access'),
      _ => (Icons.error_outline_rounded, 'Something went wrong'),
    };
    return EmptyState(
      icon: icon,
      title: title,
      message: e.message,
      compact: compact,
      action: onRetry == null
          ? null
          : MesicButton.tonal(label: 'Try again', icon: Icons.refresh_rounded, onPressed: onRetry),
    );
  }
}

/// Renders an [AsyncValue]: [data] when ready, [loading] (default: spinner) while loading,
/// [ErrorState] with a retry on failure. Keeps showing stale data while refreshing.
class AsyncView<T> extends StatelessWidget {
  const AsyncView({super.key, required this.value, required this.data, this.loading, this.onRetry});
  final AsyncValue<T> value;
  final Widget Function(T data) data;
  final Widget? loading;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => switch (value) {
    AsyncValue(:final value?, hasValue: true) => data(value),
    AsyncValue(:final error?) => ErrorState(error: error, onRetry: onRetry),
    _ => loading ?? const Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
  };
}
