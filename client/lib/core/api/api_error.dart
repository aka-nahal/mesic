import 'dart:io' show TlsException;

import 'package:dio/dio.dart';

/// Every failure from [MesicApi] is one of these. Switch on the type for behaviour and show
/// [message] to the user (it is already human-readable).
sealed class ApiException implements Exception {
  const ApiException(this.message, {this.statusCode, this.serverMessage});

  /// Human-readable, safe to show in the UI.
  final String message;
  final int? statusCode;

  /// The server's own `{"error": ...}` text, when it sent one.
  final String? serverMessage;

  /// Converts anything thrown by dio (or parsing) into an [ApiException].
  factory ApiException.from(Object error) {
    if (error is ApiException) return error;
    if (error is DioException) {
      final inner = error.error;
      if (inner is ApiException) return inner;
      // TLS handshake failures (bad, expired or self-signed certificate) arrive as `unknown`
      // or `connectionError`; they are not "unreachable" and must never trigger a fallback
      // to plain http.
      if (inner is TlsException) return const NetworkException(_badCertificate, certificate: true);
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.transformTimeout:
          return const NetworkException('The server took too long to answer.', timeout: true);
        case DioExceptionType.connectionError:
        case DioExceptionType.unknown when error.response == null:
          return const NetworkException("Can't reach the server. Check the address and your connection.");
        case DioExceptionType.badCertificate:
          return const NetworkException(_badCertificate, certificate: true);
        case DioExceptionType.cancel:
          return const CancelledException();
        case DioExceptionType.badResponse:
        case DioExceptionType.unknown:
          break;
      }
      final res = error.response;
      final status = res?.statusCode;
      final body = res?.data;
      final serverMsg = body is Map && body['error'] is String ? body['error'] as String : null;
      return ApiException.status(status ?? 0, serverMsg);
    }
    if (error is FormatException || error is TypeError) {
      return InvalidResponseException('Unexpected answer from the server ($error).');
    }
    return InvalidResponseException(error.toString());
  }

  /// Maps an HTTP status (and optional server message) to the matching subtype.
  factory ApiException.status(int status, [String? serverMessage]) => switch (status) {
    401 => UnauthorizedException(serverMessage: serverMessage),
    403 => ForbiddenException(serverMessage: serverMessage),
    404 => NotFoundException(serverMessage: serverMessage),
    409 => ConflictException(serverMessage: serverMessage),
    429 => RateLimitedException(serverMessage: serverMessage),
    _ => ServerException(status, serverMessage),
  };

  bool get isNetwork => this is NetworkException;

  @override
  String toString() => statusCode == null ? message : '$message ($statusCode)';
}

/// Offline, DNS failure, refused connection, timeout.
final class NetworkException extends ApiException {
  const NetworkException(super.message, {this.timeout = false, this.certificate = false});
  final bool timeout;

  /// The server answered but its TLS certificate isn't trusted.
  final bool certificate;
}

const _badCertificate = "The server's certificate isn't trusted (expired, self-signed or for another name).";

/// 401 that a token refresh could not fix: the session is over (signed out elsewhere,
/// device revoked, password changed).
final class UnauthorizedException extends ApiException {
  const UnauthorizedException({super.serverMessage}) : super('Your session has ended. Sign in again.', statusCode: 401);
}

final class ForbiddenException extends ApiException {
  const ForbiddenException({super.serverMessage}) : super("You don't have access to that.", statusCode: 403);
}

final class NotFoundException extends ApiException {
  const NotFoundException({super.serverMessage}) : super("That isn't here anymore.", statusCode: 404);
}

final class ConflictException extends ApiException {
  ConflictException({super.serverMessage})
    : super(serverMessage ?? 'That conflicts with the current state.', statusCode: 409);
}

final class RateLimitedException extends ApiException {
  const RateLimitedException({super.serverMessage})
    : super('Too many attempts. Wait a minute and try again.', statusCode: 429);
}

/// Any other non-2xx answer (400 carries the server's explanation in [serverMessage]).
final class ServerException extends ApiException {
  ServerException(int status, [String? serverMessage])
    : super(
        status >= 500
            ? 'The server had a problem ($status). Try again in a moment.'
            : (serverMessage ?? 'The server refused the request ($status).'),
        statusCode: status,
        serverMessage: serverMessage,
      );
}

/// The answer didn't parse (wrong server, proxy page, incompatible version).
final class InvalidResponseException extends ApiException {
  const InvalidResponseException(super.message);
}

/// [MesicApi.login] with a wrong username or password (401 there is not an expired session).
final class WrongCredentialsException extends ApiException {
  const WrongCredentialsException() : super('Wrong username or password.', statusCode: 401);
}

/// No session (not signed in yet).
final class NoSessionException extends ApiException {
  const NoSessionException() : super('Not signed in.');
}

final class CancelledException extends ApiException {
  const CancelledException() : super('Cancelled.');
}
