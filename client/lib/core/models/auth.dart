import 'package:flutter/foundation.dart';

import 'json.dart';
import 'library.dart';

enum Role {
  admin,
  user;

  static Role parse(Object? v) => v == 'admin' ? Role.admin : Role.user;
}

@immutable
class User {
  const User({required this.id, required this.username, this.role = Role.user, this.allowOriginal});
  final Id id;
  final String username;
  final Role role;

  /// `GET me` only (newer servers): whether Original-quality streams are allowed. Null when
  /// unknown (login answers, older servers).
  final bool? allowOriginal;

  bool get isAdmin => role == Role.admin;

  factory User.fromJson(Json j) => User(
    id: asInt(j['id']),
    username: asString(j['username']),
    role: Role.parse(j['role']),
    allowOriginal: j['allow_original'] is bool ? j['allow_original'] as bool : null,
  );
  Json toJson() => {'id': id, 'username': username, 'role': role.name};
}

/// `POST auth/login` and `auth/refresh` answer. Access tokens live ~15 min; the refresh token
/// rotates on every refresh.
@immutable
class TokenPair {
  const TokenPair({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresIn,
    this.deviceId,
    required this.user,
  });

  final String accessToken;
  final String refreshToken;

  /// Seconds the access token is valid for.
  final int expiresIn;
  final String? deviceId;
  final User user;

  factory TokenPair.fromJson(Json j) => TokenPair(
    accessToken: asString(j['access_token']),
    refreshToken: asString(j['refresh_token']),
    expiresIn: asInt(j['expires_in']),
    deviceId: asStringOrNull(j['device_id']),
    user: User.fromJson(asJson(j['user'])),
  );

  Json toJson() => {
    'access_token': accessToken,
    'refresh_token': refreshToken,
    'expires_in': expiresIn,
    'device_id': deviceId,
    'user': user.toJson(),
  };
}

/// `POST devices/checkin`: this device's download key and whether downloads may play.
@immutable
class DeviceCheckin {
  const DeviceCheckin({
    required this.deviceId,
    required this.downloadKey,
    required this.downloadsAllowed,
    required this.checkinIntervalDays,
    required this.serverTime,
  });
  final String deviceId;
  final String downloadKey;
  final bool downloadsAllowed;
  final int checkinIntervalDays;
  final int serverTime;

  factory DeviceCheckin.fromJson(Json j) => DeviceCheckin(
    deviceId: asString(j['device_id']),
    downloadKey: asString(j['download_key']),
    downloadsAllowed: asBool(j['downloads_allowed']),
    checkinIntervalDays: asInt(j['checkin_interval_days'], 30),
    serverTime: asInt(j['server_time']),
  );
}

/// `GET version` (public).
@immutable
class VersionInfo {
  const VersionInfo({required this.version, this.commit});
  final String version;
  final String? commit;

  /// Strict: this is how sign-in tells a Mesic server from any host that answers JSON, so
  /// `version` must be a version string ("0.1.6") and `commit` a string or null.
  factory VersionInfo.fromJson(Json j) {
    final v = j['version'];
    final commit = j['commit'];
    if (v is! String || !RegExp(r'^\d+\.\d+\.\d+').hasMatch(v) || (commit != null && commit is! String)) {
      throw const FormatException('not a Mesic version response');
    }
    return VersionInfo(version: v, commit: commit as String?);
  }
}
