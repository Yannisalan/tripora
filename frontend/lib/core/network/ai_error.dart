import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import '../auth/token_store.dart';
import '../l10n/ai_error_strings.dart';
import '../l10n/app_localizations.dart';
import '../preferences/app_preferences.dart';

/// Central classification of failed AI requests (generate, regenerate,
/// swap and itinerary-rebuilding edits).
///
/// Services throw [AiBusyException] or [AiRequestException]. Widgets never
/// show an exception's text: they call [aiErrorMessage] (or
/// `context.aiErrorMessage`). That returns only a localized message, so raw
/// exception text, server bodies, HTML error pages and API URLs never reach
/// the user.

/// What went wrong with an AI request, as far as the user is concerned.
enum AiErrorKind {
  /// Backend answered HTTP 503 `ai_busy`: the AI provider stayed rate
  /// limited or unavailable after the backend's own retries.
  busy,

  /// HTTP 429 from Tripora's rate limiter. [AiRequestException.retryAfter]
  /// carries the server's `Retry-After` hint when one was sent.
  rateLimited,

  /// The backend could not be reached (offline, DNS, refused, CORS/fetch).
  network,

  /// The client gave up waiting (client-side timeout, or HTTP 408).
  timeout,

  /// HTTP 401 while a session still exists: the token was renewed (or the
  /// renewal could not reach the server) but the request was not replayed.
  /// Trying again is enough.
  authRetry,

  /// HTTP 401 and the session is gone: the refresh token was rejected and
  /// [AuthGuard] has logged the user out.
  sessionExpired,

  /// HTTP 5xx other than `ai_busy`, including HTML gateway pages.
  server,

  /// Other HTTP 4xx (validation, not found, forbidden).
  invalidRequest,

  /// Anything else, including a 2xx response without a usable trip.
  unexpected,
}

/// Thrown when the backend reports the AI is busy (HTTP 503 `ai_busy`).
///
/// A client-side timeout is NOT this: it is
/// [AiRequestException] with [AiErrorKind.timeout].
class AiBusyException implements Exception {
  const AiBusyException([this.message = 'The AI is busy right now.']);

  final String message;

  @override
  String toString() => message;
}

/// A classified failure of an AI-backed request.
class AiRequestException implements Exception {
  const AiRequestException(
    this.kind, {
    this.statusCode,
    this.retryAfter,
    this.debugMessage,
  });

  /// Builds the exception for a non-2xx [response] that is not `ai_busy`.
  ///
  /// [hasSession] is only read for HTTP 401: it tells a live session (retry
  /// is enough) from a dead one (the user was logged out).
  factory AiRequestException.fromResponse(
    http.Response response, {
    bool hasSession = true,
  }) {
    final status = response.statusCode;
    return AiRequestException(
      kindForStatus(status, hasSession: hasSession),
      statusCode: status,
      retryAfter: parseRetryAfter(response.headers['retry-after']),
      debugMessage: _jsonMessage(response.body),
    );
  }

  final AiErrorKind kind;

  /// HTTP status, when the failure came from a response.
  final int? statusCode;

  /// Server's `Retry-After` hint (seconds form only). Not shown or acted on
  /// yet; kept so a later step can offer a countdown.
  final Duration? retryAfter;

  /// The backend's JSON `message`, for logs and debugging only. Never shown
  /// to users and never taken from a non-JSON (HTML) body.
  final String? debugMessage;

  /// Maps an HTTP status to a kind. `ai_busy` is decided before this, from
  /// the JSON body.
  static AiErrorKind kindForStatus(int status, {bool hasSession = true}) {
    if (status == 401) {
      return hasSession ? AiErrorKind.authRetry : AiErrorKind.sessionExpired;
    }
    if (status == 408) return AiErrorKind.timeout;
    if (status == 429) return AiErrorKind.rateLimited;
    if (status >= 500) return AiErrorKind.server;
    if (status >= 400) return AiErrorKind.invalidRequest;
    return AiErrorKind.unexpected;
  }

  /// Parses a `Retry-After` header given in whole seconds (the form
  /// Tripora's backend sends). The HTTP-date form is not supported and
  /// yields null.
  static Duration? parseRetryAfter(String? value) {
    if (value == null) return null;
    final seconds = int.tryParse(value.trim());
    if (seconds == null || seconds < 0) return null;
    return Duration(seconds: seconds);
  }

  static String? _jsonMessage(String body) {
    if (body.isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['message'] != null) {
        return decoded['message'].toString();
      }
    } catch (_) {
      // HTML gateway page or other non-JSON body: never echoed.
    }
    return null;
  }

  @override
  String toString() =>
      debugMessage ?? 'AI request failed (${kind.name}'
          '${statusCode == null ? '' : ', HTTP $statusCode'}).';
}

/// True when [error] means the backend could not be reached. Web-safe:
/// `dart:io` types are matched by name so this file imports no `dart:io`.
/// Timeouts are not included; see [AiErrorKind.timeout].
bool isNetworkFailure(Object error) {
  if (error is http.ClientException) return true;
  final message = error.toString();
  return message.contains('SocketException') ||
      message.contains('HandshakeException') ||
      message.contains('Failed host lookup') ||
      message.contains('Connection reset') ||
      message.contains('Connection refused') ||
      message.toLowerCase().contains('unable to reach host');
}

/// Classifies any error thrown by an AI-backed call.
AiErrorKind classifyAiError(Object error) {
  if (error is AiBusyException) return AiErrorKind.busy;
  if (error is AiRequestException) return error.kind;
  if (error is TimeoutException) return AiErrorKind.timeout;
  if (isNetworkFailure(error)) return AiErrorKind.network;
  return AiErrorKind.unexpected;
}

/// Turns a network failure or client timeout from [send] into an
/// [AiRequestException], so callers never see `ClientException` text (which
/// includes the API URL). The request is never replayed.
Future<http.Response> sendAiRequest(
  Future<http.Response> Function() send, {
  Duration? timeout,
}) async {
  try {
    final request = send();
    return await (timeout == null ? request : request.timeout(timeout));
  } on TimeoutException {
    throw const AiRequestException(AiErrorKind.timeout);
  } on AiRequestException {
    rethrow;
  } on AiBusyException {
    rethrow;
  } catch (error) {
    if (isNetworkFailure(error)) {
      throw const AiRequestException(AiErrorKind.network);
    }
    // Failed before any response, e.g. AuthService.getAuthHeaders() found
    // no usable token ("You are not logged in."). Only the error type is
    // kept for debugging; its text is never carried.
    final hasSession = await TokenStore.instance.hasSession();
    throw AiRequestException(
      hasSession ? AiErrorKind.unexpected : AiErrorKind.sessionExpired,
      debugMessage: 'Request failed before a response '
          '(${error.runtimeType}).',
    );
  }
}

/// Throws the classified failure for a non-2xx AI [response].
///
/// HTTP 503 with `{"error": "ai_busy"}` stays [AiBusyException]. For 401 the
/// token store is checked: [ApiClient] has already tried to renew the
/// session and, when renewal was rejected, [AuthGuard] cleared it.
Future<Never> throwAiFailure(http.Response response, Object? decoded) async {
  if (response.statusCode == 503 &&
      decoded is Map &&
      decoded['error'] == 'ai_busy') {
    throw const AiBusyException();
  }

  final hasSession = response.statusCode == 401
      ? await TokenStore.instance.hasSession()
      : true;

  throw AiRequestException.fromResponse(response, hasSession: hasSession);
}

/// The localization key for [kind].
String aiErrorMessageKey(AiErrorKind kind) {
  switch (kind) {
    case AiErrorKind.busy:
      return 'planner.aiBusy';
    case AiErrorKind.rateLimited:
      return 'aiError.rateLimited';
    case AiErrorKind.network:
      return 'aiError.network';
    case AiErrorKind.timeout:
      return 'aiError.timeout';
    case AiErrorKind.authRetry:
      return 'aiError.authRetry';
    case AiErrorKind.sessionExpired:
      return 'aiError.sessionExpired';
    case AiErrorKind.server:
      return 'aiError.server';
    case AiErrorKind.invalidRequest:
      return 'aiError.invalidRequest';
    case AiErrorKind.unexpected:
      return 'aiError.unexpected';
  }
}

/// The localized, user-safe message for any AI request [error].
String aiErrorMessage(Object error, {String? language}) {
  final lang = language ?? AppPreferences.instance.language;
  final kind = classifyAiError(error);
  if (kind == AiErrorKind.busy) {
    return AppLocalizations.resolve(aiErrorMessageKey(kind), lang);
  }
  return AiErrorStrings.resolve(aiErrorMessageKey(kind), lang);
}

extension AiErrorMessageX on BuildContext {
  /// Localized, user-safe message for an AI request [error], in the
  /// current app language.
  String aiErrorMessage(Object error) => _aiErrorMessage(error);
}

String _aiErrorMessage(Object error) => aiErrorMessage(error);
