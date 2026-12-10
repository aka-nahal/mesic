// App updates from GitHub releases. Checked at launch and every 24 h while running (when
// "Check for updates automatically" is on, the default) and on demand from Settings.
// Android downloads the signed APK in the app and hands it to the system installer (it
// installs over this one because every release is signed with the same key); desktop opens
// the right download for this install in the browser.
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/json.dart';
import '../storage/prefs.dart';
import 'releases.dart';

export 'releases.dart';

/// How often the automatic check runs.
const updateCheckInterval = Duration(hours: 24);

/// This build: version, build number and a platform name for About.
@immutable
class AppInfo {
  const AppInfo({required this.version, this.buildNumber = '', required this.platform});
  final String version;
  final String buildNumber;
  final String platform;
}

String platformLabel(TargetPlatform p) => switch (p) {
  TargetPlatform.android => 'Android',
  TargetPlatform.iOS => 'iOS',
  TargetPlatform.linux => 'Linux',
  TargetPlatform.macOS => 'macOS',
  TargetPlatform.windows => 'Windows',
  TargetPlatform.fuchsia => 'Fuchsia',
};

final appInfoProvider = FutureProvider<AppInfo>((ref) async {
  final info = await PackageInfo.fromPlatform();
  return AppInfo(version: info.version, buildNumber: info.buildNumber, platform: platformLabel(defaultTargetPlatform));
});

/// How this copy was installed (decides the download offered). Overridden in tests.
final installKindProvider = Provider<InstallKind>((ref) {
  if (kIsWeb) return InstallKind.unsupported;
  var exe = '';
  try {
    exe = Platform.resolvedExecutable;
  } catch (_) {}
  return installKindFor(defaultTargetPlatform, executable: exe);
});

typedef ReleaseFetcher = Future<ReleaseInfo?> Function();

/// Fetches the latest release (null when the repository has none yet). Overridden in tests.
final releaseFetcherProvider = Provider<ReleaseFetcher>((ref) => fetchLatestRelease);

Future<ReleaseInfo?> fetchLatestRelease() async {
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
      headers: {'Accept': 'application/vnd.github+json', 'User-Agent': 'Mesic'},
      validateStatus: (s) => s != null && (s < 300 || s == 404),
    ),
  );
  try {
    final res = await dio.getUri<Object?>(latestReleaseApi);
    if (res.statusCode == 404) return null;
    return ReleaseInfo.fromJson(asJson(res.data));
  } finally {
    dio.close();
  }
}

@immutable
class UpdatePrefs {
  const UpdatePrefs({this.auto = true, this.lastCheck});

  /// Check at launch and every 24 h.
  final bool auto;
  final DateTime? lastCheck;

  /// Same shape as the old app's `mesic.updates`: `{auto: true, lastCheck: <ms>}`.
  factory UpdatePrefs.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const UpdatePrefs();
    final ms = asInt(j['lastCheck']);
    return UpdatePrefs(
      auto: asBool(j['auto'], true),
      lastCheck: ms > 0 ? DateTime.fromMillisecondsSinceEpoch(ms) : null,
    );
  }

  Map<String, dynamic> toJson() => {'auto': auto, 'lastCheck': lastCheck?.millisecondsSinceEpoch ?? 0};

  /// Whether the automatic check is due at [now].
  bool dueAt(DateTime now) => auto && (lastCheck == null || now.difference(lastCheck!) >= updateCheckInterval);
}

@immutable
class UpdateState {
  const UpdateState({
    this.prefs = const UpdatePrefs(),
    this.current = '',
    this.available,
    this.checking = false,
    this.progress,
    this.error,
    this.dismissed = false,
    this.checked = false,
  });

  final UpdatePrefs prefs;

  /// This build's version ("0.2.0"); empty until the first check.
  final String current;

  /// A newer release, when there is one.
  final ReleaseInfo? available;
  final bool checking;

  /// Android: APK download progress 0..1 (null when not downloading).
  final double? progress;
  final String? error;

  /// The banner was dismissed for this release (this run only).
  final bool dismissed;

  /// A check finished during this run (so "up to date" can be shown).
  final bool checked;

  bool get downloading => progress != null;
  bool get showBanner => available != null && !dismissed;

  UpdateState copyWith({
    UpdatePrefs? prefs,
    String? current,
    ReleaseInfo? Function()? available,
    bool? checking,
    double? Function()? progress,
    String? Function()? error,
    bool? dismissed,
    bool? checked,
  }) => UpdateState(
    prefs: prefs ?? this.prefs,
    current: current ?? this.current,
    available: available != null ? available() : this.available,
    checking: checking ?? this.checking,
    progress: progress != null ? progress() : this.progress,
    error: error != null ? error() : this.error,
    dismissed: dismissed ?? this.dismissed,
    checked: checked ?? this.checked,
  );
}

final updateControllerProvider = NotifierProvider<UpdateController, UpdateState>(UpdateController.new);

class UpdateController extends Notifier<UpdateState> {
  Timer? _timer;
  CancelToken? _download;

  @override
  UpdateState build() {
    ref.onDispose(() {
      _timer?.cancel();
      _download?.cancel();
    });
    return UpdateState(prefs: UpdatePrefs.fromJson(ref.read(sharedPreferencesProvider).getJson(PrefKeys.updates)));
  }

  /// Whether this platform gets updates at all (not iOS, web or tests).
  bool get supported => ref.read(installKindProvider) != InstallKind.unsupported;

  InstallKind get installKind => ref.read(installKindProvider);

  /// Launch check plus a timer that re-checks once the 24 h are up (long-running desktops).
  void startAutoChecks() {
    if (!supported || _timer != null) return;
    _timer = Timer.periodic(const Duration(hours: 1), (_) => unawaited(maybeAutoCheck()));
    unawaited(maybeAutoCheck());
  }

  Future<void> maybeAutoCheck({DateTime? now}) async {
    if (!supported || state.checking) return;
    if (state.prefs.dueAt(now ?? DateTime.now())) await check(now: now);
  }

  void setAuto(bool on) => _savePrefs(state.prefs.toJson()..['auto'] = on);

  void _savePrefs(Map<String, dynamic> json) {
    final prefs = UpdatePrefs.fromJson(json);
    state = state.copyWith(prefs: prefs);
    unawaited(ref.read(sharedPreferencesProvider).setJson(PrefKeys.updates, prefs.toJson()));
  }

  Future<String> _currentVersion() async {
    if (state.current.isNotEmpty) return state.current;
    final info = await ref.read(appInfoProvider.future);
    return info.version;
  }

  /// Checks now. Returns the newer release, or null when up to date (or on error, see [UpdateState.error]).
  Future<ReleaseInfo?> check({DateTime? now}) async {
    if (state.checking) return state.available;
    state = state.copyWith(checking: true, error: () => null);
    try {
      final current = await _currentVersion();
      final latest = await ref.read(releaseFetcherProvider)();
      // Only a release that carries this install's download counts: GitHub's "latest" can be
      // a release whose builds are still uploading (or failed).
      final found = latest != null && isNewerVersion(latest.tag, current) && downloadUrlFor(latest, installKind) != null
          ? latest
          : null;
      _savePrefs(state.prefs.toJson()..['lastCheck'] = (now ?? DateTime.now()).millisecondsSinceEpoch);
      state = state.copyWith(
        current: current,
        available: () => found,
        checking: false,
        checked: true,
        dismissed: state.dismissed && found?.tag == state.available?.tag,
      );
      return found;
    } catch (e) {
      debugPrint('Update check failed: $e');
      state = state.copyWith(checking: false, error: () => "Couldn't check for updates. Check your connection.");
      return null;
    }
  }

  /// Hides the banner until the next release (or the next launch).
  void dismiss() => state = state.copyWith(dismissed: true);

  /// Android: download and install the APK. Desktop: open the download for this install.
  Future<void> install() async {
    final release = state.available;
    if (release == null) return;
    final kind = installKind;
    final url = downloadUrlFor(release, kind);
    if (url == null) {
      state = state.copyWith(error: () => 'This release has no download for this device yet. Try again later.');
      return;
    }
    if (kind != InstallKind.android) {
      state = state.copyWith(error: () => null);
      if (!await _open(url)) {
        state = state.copyWith(error: () => "Couldn't open the download. Get it from the release page.");
      }
      return;
    }
    if (state.downloading) return;
    state = state.copyWith(progress: () => 0, error: () => null);
    _download = CancelToken();
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
      await dir.create(recursive: true);
      final file = File('${dir.path}/mesic-${release.version}.apk');
      await Dio().downloadUri(
        url,
        file.path,
        cancelToken: _download,
        onReceiveProgress: (got, total) {
          if (total > 0) state = state.copyWith(progress: () => (got / total).clamp(0.0, 1.0));
        },
      );
      state = state.copyWith(progress: () => null);
      final result = await _installer.invokeMethod<String>('installApk', {'path': file.path});
      if (result == 'permission') {
        state = state.copyWith(error: () => 'Allow Mesic to install apps, then tap Install again.');
      }
    } catch (e) {
      if (e is DioException && CancelToken.isCancel(e)) {
        state = state.copyWith(progress: () => null);
        return;
      }
      debugPrint('APK update failed: $e');
      final why = switch (e) {
        DioException(response: Response(:final statusCode?)) => ' (the server answered $statusCode)',
        DioException() => '. Check your connection',
        _ => '',
      };
      state = state.copyWith(
        progress: () => null,
        error: () => "Couldn't download Mesic ${release.version}$why. Try again, or get it from the release page.",
      );
    } finally {
      _download = null;
    }
  }

  void cancelDownload() => _download?.cancel();

  /// Opens the release page (notes, every download).
  Future<bool> openReleasePage() => _open(state.available?.page ?? releasesPage);

  Future<bool> _open(Uri url) async {
    try {
      return await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('Open $url: $e');
      return false;
    }
  }
}

/// Native side: android/app/src/main/kotlin/app/mesic/player/MainActivity.kt.
const _installer = MethodChannel('app.mesic.player/updates');
