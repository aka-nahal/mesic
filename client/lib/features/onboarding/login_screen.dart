// Onboarding: connect to a server (validated against GET /api/v1/version), then sign in.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_error.dart';
import '../../core/api/server_url.dart';
import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/storage/prefs.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import '../settings/settings_state.dart';
import 'onboarding_shell.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

enum _Step { server, account }

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _server = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _userFocus = FocusNode();
  final _passFocus = FocusNode();
  _Step _step = _Step.server;
  Uri? _uri;
  VersionInfo? _version;
  String? _serverError;
  String? _loginError;

  /// Why the last session ended ("Your session has ended..."): shown on both steps until a
  /// sign-in succeeds, since the screen opens on the server step.
  String? _notice;
  bool _busy = false;
  bool _showPassword = false;

  @override
  void initState() {
    super.initState();
    final s = ref.read(sessionProvider);
    if (s.server != null) _server.text = editableServer(s.server!);
    _user.text = ref.read(sharedPreferencesProvider).getString(PrefKeys.lastUsername) ?? '';
    _notice = s.notice;
  }

  @override
  void dispose() {
    _server.dispose();
    _user.dispose();
    _pass.dispose();
    _userFocus.dispose();
    _passFocus.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final parsed = parseServerUrl(_server.text);
    if (parsed case InvalidServerUrl(:final reason)) {
      setState(() => _serverError = reason);
      return;
    }
    var uri = (parsed as ValidServerUrl).uri;
    setState(() {
      _busy = true;
      _serverError = null;
    });
    try {
      final (found, v) = await _probe(uri, typedScheme: _server.text.trim().contains('://'));
      uri = found;
      if (!mounted) return;
      setState(() {
        _uri = uri;
        _version = v;
        _step = _Step.account;
        _loginError = null;
      });
      // The account fields exist from the next frame on: focus them as soon as they do.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) (_user.text.isEmpty ? _userFocus : _passFocus).requestFocus();
      });
    } catch (e) {
      if (!mounted) return; // an invite link opened meanwhile
      final err = ApiException.from(e);
      setState(
        () => _serverError = switch (err) {
          NetworkException(certificate: true) =>
            "${displayServer(uri)} has a certificate this device doesn't trust (expired, self-signed or for "
                "another name), so Mesic didn't connect.",
          NetworkException() =>
            "Couldn't reach ${displayServer(uri)}. Check the address, and that the server is running.",
          NotFoundException() ||
          InvalidResponseException() => "${displayServer(uri)} doesn't look like a Mesic server.",
          _ => err.message,
        },
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Probes [uri]; when the user typed no scheme and it can't be reached, tries the other one
  /// (https first for public names, http first on the LAN). A certificate problem is not
  /// "unreachable": it is reported, never answered by silently dropping to plain http.
  Future<(Uri, VersionInfo)> _probe(Uri uri, {required bool typedScheme}) async {
    final session = ref.read(sessionProvider.notifier);
    try {
      return await session.probe(uri);
    } on Object catch (e) {
      final err = ApiException.from(e);
      if (typedScheme || err is! NetworkException || err.certificate) rethrow;
      final other = uri.replace(scheme: uri.scheme == 'https' ? 'http' : 'https');
      try {
        return await session.probe(other);
      } on Object {
        throw e;
      }
    }
  }

  Future<void> _signIn() async {
    if (_user.text.trim().isEmpty || _pass.text.isEmpty) {
      setState(() => _loginError = 'Enter your username and password.');
      return;
    }
    setState(() {
      _busy = true;
      _loginError = null;
    });
    final prefs = ref.read(sharedPreferencesProvider);
    try {
      // A device that never finished first-run setup gets it after this sign-in (router gate).
      await markSetupPendingIfNew(prefs);
      await ref.read(sessionProvider.notifier).login(_uri!, _user.text, _pass.text);
      // The router redirects to setup or Home.
    } catch (e) {
      await clearSetupPending(prefs);
      if (mounted) setState(() => _loginError = ApiException.from(e).message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Onboarding is always dark: it sits on the brand backdrop.
    return Theme(
      data: MesicTheme.dark(),
      child: Builder(builder: _build),
    );
  }

  Widget _build(BuildContext context) {
    final desktop = MediaQuery.sizeOf(context).width >= 980;
    final form = _FormCard(
      child: AnimatedSwitcher(
        duration: Motion.medium,
        switchInCurve: Motion.emphasized,
        switchOutCurve: Curves.easeIn,
        transitionBuilder: (child, a) => FadeTransition(
          opacity: a,
          child: SlideTransition(
            position: Tween(begin: const Offset(0.06, 0), end: Offset.zero).animate(a),
            child: child,
          ),
        ),
        child: _step == _Step.server ? _serverStep(context) : _accountStep(context),
      ),
    );
    return Scaffold(
      body: PaletteBackdrop(
        palette: ArtworkPalette.brand,
        intensity: 0.85,
        child: SafeArea(
          child: desktop
              ? Row(
                  children: [
                    const Expanded(flex: 6, child: _Hero()),
                    Expanded(
                      flex: 5,
                      child: Center(
                        child: SingleChildScrollView(padding: const EdgeInsets.all(Space.x4), child: form),
                      ),
                    ),
                  ],
                )
              : Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(Space.xl, Space.x4, Space.xl, Space.xxl),
                    child: Column(
                      children: [
                        const _Hero(compact: true),
                        const SizedBox(height: Space.x3),
                        form,
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _serverStep(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    return Column(
      key: const ValueKey('server'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const StepHeader(step: 1),
        const SizedBox(height: Space.xl),
        if (_notice != null) ...[_NoticeBox(text: _notice!), const SizedBox(height: Space.lg)],
        Text('Connect to your server', style: t.titleLarge),
        const SizedBox(height: 6),
        Text('The address you open Mesic at in a browser.', style: t.body.copyWith(color: c.textSecondary)),
        const SizedBox(height: Space.xxl),
        TextField(
          controller: _server,
          autofocus: true,
          enabled: !_busy,
          keyboardType: TextInputType.url,
          autocorrect: false,
          textInputAction: TextInputAction.go,
          onSubmitted: (_) => _connect(),
          style: t.body,
          decoration: InputDecoration(
            hintText: '192.168.1.20:8080 or music.example.com',
            prefixIcon: Icon(Icons.dns_rounded, color: c.textSecondary),
            errorText: _serverError,
            errorMaxLines: 3,
          ),
        ),
        const SizedBox(height: Space.xl),
        MesicButton.primary(
          label: 'Continue',
          icon: Icons.arrow_forward_rounded,
          size: ButtonSize.large,
          expand: true,
          loading: _busy,
          onPressed: _connect,
        ),
        const SizedBox(height: Space.md),
        MesicButton.ghost(
          label: 'Use without a server',
          icon: Icons.library_music_rounded,
          expand: true,
          onPressed: _busy ? null : () => ref.read(sessionProvider.notifier).useDeviceOnly(),
        ),
        const SizedBox(height: Space.xs),
        Text(
          'Play the music already on this device. You can connect a server later in Settings.',
          textAlign: TextAlign.center,
          style: t.caption.copyWith(color: c.textTertiary),
        ),
      ],
    );
  }

  Widget _accountStep(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    return AutofillGroup(
      child: Column(
        key: const ValueKey('account'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StepHeader(step: 2, onBack: _busy ? null : () => setState(() => _step = _Step.server)),
          const SizedBox(height: Space.xl),
          Text('Sign in', style: t.titleLarge),
          const SizedBox(height: Space.md),
          if (_notice != null) ...[_NoticeBox(text: _notice!), const SizedBox(height: Space.sm)],
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(color: c.success.withValues(alpha: 0.12), borderRadius: Radii.circular(Radii.sm)),
            child: Row(
              children: [
                Icon(Icons.check_circle_rounded, size: 18, color: c.success),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Text(
                    '${displayServer(_uri!)}  ·  Mesic ${_version?.version ?? ''}',
                    style: t.bodySmall.copyWith(color: c.textPrimary),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Pressable(
                  onTap: _busy ? null : () => setState(() => _step = _Step.server),
                  borderRadius: Radii.circular(Radii.sm),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Space.xs, vertical: Space.xs),
                    child: Text('Change', style: t.label.copyWith(color: c.accentStrong)),
                  ),
                ),
              ],
            ),
          ),
          if (_uri!.scheme == 'http') ...[
            const SizedBox(height: Space.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lock_open_rounded, size: 16, color: c.warning),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Text(
                    'Not encrypted (http). Fine on your home network; over the internet, '
                    'use an https address so your password and music stay private.',
                    style: t.caption.copyWith(color: c.textSecondary),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: Space.xl),
          TextField(
            controller: _user,
            focusNode: _userFocus,
            enabled: !_busy,
            autocorrect: false,
            autofillHints: const [AutofillHints.username],
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => _passFocus.requestFocus(),
            style: t.body,
            decoration: InputDecoration(
              hintText: 'Username',
              prefixIcon: Icon(Icons.person_rounded, color: c.textSecondary),
            ),
          ),
          const SizedBox(height: Space.md),
          TextField(
            controller: _pass,
            focusNode: _passFocus,
            enabled: !_busy,
            obscureText: !_showPassword,
            autofillHints: const [AutofillHints.password],
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _signIn(),
            style: t.body,
            decoration: InputDecoration(
              hintText: 'Password',
              prefixIcon: Icon(Icons.lock_rounded, color: c.textSecondary),
              suffixIcon: IconButton(
                tooltip: _showPassword ? 'Hide password' : 'Show password',
                icon: Icon(
                  _showPassword ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                  color: c.textSecondary,
                ),
                onPressed: () => setState(() => _showPassword = !_showPassword),
              ),
            ),
          ),
          AnimatedSize(
            duration: Motion.medium,
            curve: Motion.emphasized,
            child: _loginError == null
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(top: Space.md),
                    child: Row(
                      children: [
                        Icon(Icons.error_outline_rounded, size: 18, color: c.danger),
                        const SizedBox(width: Space.sm),
                        Expanded(
                          child: Semantics(
                            container: true,
                            liveRegion: true,
                            child: Text(_loginError!, style: t.bodySmall.copyWith(color: c.danger)),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
          const SizedBox(height: Space.xl),
          MesicButton.primary(
            label: 'Sign in',
            size: ButtonSize.large,
            expand: true,
            loading: _busy,
            onPressed: () {
              TextInput.finishAutofillContext();
              _signIn();
            },
          ),
        ],
      ),
    );
  }
}

class _FormCard extends StatelessWidget {
  const _FormCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Container(
        padding: const EdgeInsets.all(Space.x3),
        decoration: BoxDecoration(
          color: c.surfaceRaised.withValues(alpha: c.isDark ? 0.82 : 0.92),
          borderRadius: Radii.circular(Radii.xl),
          border: Border.all(color: c.outline),
          boxShadow: Elevation.floating,
        ),
        child: child,
      ),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({this.compact = false});
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final title = Text(
      compact ? 'Your music,\nyour server.' : 'Your music.\nYour server.\nEverywhere.',
      textAlign: compact ? TextAlign.center : TextAlign.start,
      style: (compact ? t.headlineLarge : t.display.copyWith(fontSize: 72, height: 0.98)).copyWith(color: Colors.white),
    );
    final sub = Text(
      'Stream your own library in the quality you choose. Lossless at home, data-friendly on the go.',
      textAlign: compact ? TextAlign.center : TextAlign.start,
      style: t.body.copyWith(color: Colors.white.withValues(alpha: 0.75), fontSize: compact ? 15 : 17),
    );
    if (compact) {
      return Column(
        children: [
          const MesicLogo(size: 40),
          const SizedBox(height: Space.xxl),
          title,
          const SizedBox(height: Space.md),
          sub,
        ],
      );
    }
    // Scrolls when the window is too short for it (the spacers then shrink to nothing).
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: IntrinsicHeight(child: _heroColumn(context, title, sub)),
        ),
      ),
    );
  }

  Widget _heroColumn(BuildContext context, Widget title, Widget sub) {
    final t = context.text;
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.x6, Space.x4, Space.x4, Space.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const MesicLogo(size: 40),
          const Spacer(),
          title,
          const SizedBox(height: Space.xl),
          ConstrainedBox(constraints: const BoxConstraints(maxWidth: 460), child: sub),
          const SizedBox(height: Space.x3),
          for (final (icon, text) in const [
            (Icons.graphic_eq_rounded, 'Choose the quality for Wi-Fi and mobile data'),
            (Icons.devices_rounded, 'Pick up on another device where you left off'),
            (Icons.download_for_offline_rounded, 'Download music for offline listening'),
            (Icons.groups_rounded, 'Listen together with friends, in sync'),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: Space.md),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.1),
                      borderRadius: Radii.circular(Radii.sm),
                    ),
                    child: Icon(icon, size: 18, color: Colors.white),
                  ),
                  const SizedBox(width: Space.md),
                  Flexible(
                    child: Text(text, style: t.body.copyWith(color: Colors.white.withValues(alpha: 0.85))),
                  ),
                ],
              ),
            ),
          const Spacer(),
          Text('Self-hosted · Open source', style: t.overline.copyWith(color: c.textSecondary)),
        ],
      ),
    );
  }
}

/// Why the previous session ended, e.g. after the device was revoked.
class _NoticeBox extends StatelessWidget {
  const _NoticeBox({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
      decoration: BoxDecoration(color: c.warning.withValues(alpha: 0.12), borderRadius: Radii.circular(Radii.sm)),
      child: Row(
        children: [
          Icon(Icons.info_rounded, size: 18, color: c.warning),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Text(text, style: context.text.bodySmall.copyWith(color: c.textPrimary)),
          ),
        ],
      ),
    );
  }
}
