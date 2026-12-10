// GitHub releases: version comparison, the release model, and which download suits this
// install. Pure Dart so the update logic is unit-tested without a network.
import 'package:flutter/foundation.dart';

import '../models/json.dart';

/// The repository releases are published to (.github/workflows/app.yml).
const releasesRepo = 'aka-nahal/mesic';

/// `GET` the newest published (non-draft, non-prerelease) release.
final latestReleaseApi = Uri.parse('https://api.github.com/repos/$releasesRepo/releases/latest');

/// Stable link to the newest Android APK. The old app links here too, so keep the asset name.
final latestApkUrl = Uri.parse('https://github.com/$releasesRepo/releases/latest/download/${ReleaseAssets.androidApk}');

/// Release page for everything else ("see all downloads").
final releasesPage = Uri.parse('https://github.com/$releasesRepo/releases/latest');

/// Asset names attached to every release by app.yml. Changing one breaks the updater of
/// every installed copy, so treat them as an API.
abstract final class ReleaseAssets {
  static const androidApk = 'mesic-android.apk';
  static const androidAab = 'mesic-android.aab';
  static const linuxTarball = 'mesic-linux-x64.tar.gz';
  static const linuxDeb = 'mesic-linux-amd64.deb';
  static const windowsZip = 'mesic-windows-x64.zip';
  static const macosDmg = 'mesic-macos.dmg';
}

/// A `major.minor.patch` version ("v1.2.3" or "1.2.3"; build suffixes after `+` are ignored).
@immutable
class SemVer implements Comparable<SemVer> {
  const SemVer(this.major, this.minor, this.patch);
  final int major;
  final int minor;
  final int patch;

  /// Pre-releases ("1.2.0-rc1") and anything else that isn't plain x.y.z give null.
  static SemVer? tryParse(String v) {
    final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)(?:\+[0-9A-Za-z.]+)?$').firstMatch(v.trim());
    if (m == null) return null;
    return SemVer(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }

  @override
  int compareTo(SemVer o) => major != o.major
      ? major.compareTo(o.major)
      : minor != o.minor
      ? minor.compareTo(o.minor)
      : patch.compareTo(o.patch);

  @override
  bool operator ==(Object other) => other is SemVer && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => '$major.$minor.$patch';
}

/// True when [candidate] is a strictly newer plain version than [current].
bool isNewerVersion(String candidate, String current) {
  final a = SemVer.tryParse(candidate);
  final b = SemVer.tryParse(current);
  return a != null && b != null && a.compareTo(b) > 0;
}

@immutable
class ReleaseAsset {
  const ReleaseAsset({required this.name, required this.url, this.size, this.state = 'uploaded'});
  final String name;
  final Uri url;
  final int? size;

  /// GitHub's upload state: only `uploaded` assets can be downloaded.
  final String state;

  bool get ready => state == 'uploaded' && (size == null || size! > 0) && url.hasScheme;

  factory ReleaseAsset.fromJson(Json j) => ReleaseAsset(
    name: asString(j['name']),
    url: Uri.tryParse(asString(j['browser_download_url'])) ?? Uri(),
    size: asIntOrNull(j['size']),
    state: asStringOrNull(j['state']) ?? 'uploaded',
  );
}

/// A published release (`GET /repos/{repo}/releases/latest`).
@immutable
class ReleaseInfo {
  const ReleaseInfo({required this.tag, required this.notes, required this.page, this.assets = const []});

  /// "v0.2.1".
  final String tag;

  /// Markdown release notes (may be empty).
  final String notes;
  final Uri page;
  final List<ReleaseAsset> assets;

  /// "0.2.1".
  String get version => tag.replaceFirst(RegExp('^v'), '');

  ReleaseAsset? asset(String name) {
    for (final a in assets) {
      if (a.name == name) return a;
    }
    return null;
  }

  factory ReleaseInfo.fromJson(Json j) => ReleaseInfo(
    tag: asString(j['tag_name']),
    notes: asString(j['body']),
    page: Uri.tryParse(asString(j['html_url'])) ?? releasesPage,
    assets: asList(j['assets'], ReleaseAsset.fromJson),
  );
}

/// How this copy was installed, which decides the download to offer.
enum InstallKind {
  android,

  /// The .deb (installed under /opt or /usr).
  linuxPackage,

  /// The portable tarball, or a source build.
  linuxPortable,
  windows,
  macos,

  /// iOS, web, tests: no updates.
  unsupported,
}

/// [executable] is `Platform.resolvedExecutable` (used on Linux to tell .deb from tarball).
InstallKind installKindFor(TargetPlatform platform, {String executable = ''}) => switch (platform) {
  TargetPlatform.android => InstallKind.android,
  TargetPlatform.linux =>
    executable.startsWith('/opt/') || executable.startsWith('/usr/')
        ? InstallKind.linuxPackage
        : InstallKind.linuxPortable,
  TargetPlatform.windows => InstallKind.windows,
  TargetPlatform.macOS => InstallKind.macos,
  _ => InstallKind.unsupported,
};

/// The asset name for [kind] (null when there is nothing to download).
String? assetNameFor(InstallKind kind) => switch (kind) {
  InstallKind.android => ReleaseAssets.androidApk,
  InstallKind.linuxPackage => ReleaseAssets.linuxDeb,
  InstallKind.linuxPortable => ReleaseAssets.linuxTarball,
  InstallKind.windows => ReleaseAssets.windowsZip,
  InstallKind.macos => ReleaseAssets.macosDmg,
  InstallKind.unsupported => null,
};

/// The download for this install in [release], or null when the release doesn't (yet) carry
/// a finished upload of it. An update is only offered when this is non-null.
Uri? downloadUrlFor(ReleaseInfo release, InstallKind kind) {
  final name = assetNameFor(kind);
  final asset = name == null ? null : release.asset(name);
  return asset != null && asset.ready ? asset.url : null;
}
