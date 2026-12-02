import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import '../auth/token_store.dart';
import '../l10n/app_localizations.dart';
import '../l10n/flight_error_strings.dart';
import '../preferences/app_preferences.dart';
import 'ai_error.dart' show isNetworkFailure, AiRequestException;

/// Classification of travel-search (flight) failures. It is separate from
/// the AI classification ([AiRequestException]); only the generic
/// network-failure check is shared.
///
/// Services throw [FlightSearchException]. Screens show only
/// [flightErrorMessage]. That is localized text, so backend messages,
/// HTML error pages, URLs and socket/TLS details never reach the user.
enum FlightErrorKind {
  /// The backend could not be reached (offline, DNS, refused, fetch/CORS).
  network,

  /// The client stopped waiting (a `TimeoutException`, or HTTP 408). This
  /// says nothing about whether the server stopped.
  timeout,

  /// HTTP 401 and the session is gone: the refresh was rejected and
  /// AuthGuard has already sent the user to Login. Or there was no
  /// session at all.
  sessionExpired,

  /// HTTP 401 while a session still exists: the token was renewed (or
  /// renewal could not reach the server) but the POST was not replayed.
  /// Searching again is enough.
  authRetry,

  /// The search succeeded but returned no flights. Not a failure: the
  /// screen shows its existing "No flights found" state.
  noFlights,

  /// HTTP 400/422: the backend rejected the cities, codes or dates.
  invalidInput,

  /// HTTP 429 from Tripora's rate limiter.
  rateLimited,

  /// HTTP 5xx (the backend maps provider failures to 502), including HTML
  /// gateway pages.
  provider,

  /// Anything else: other 4xx, an empty or non-JSON success body, a body
  /// without `results`, or an unknown exception.
  unexpected,
}

/// A classified travel-search failure.
class FlightSearchException implements Exception {
  const FlightSearchException(
    this.kind, {
    this.statusCode,
    this.retryAfter,
    this.debugMessage,
  });

  final FlightErrorKind kind;
  final int? statusCode;

  /// Server `Retry-After` (seconds form). Kept for later use, never shown.
  final Duration? retryAfter;

  /// Backend JSON `message`, for logs only. Never shown; never taken from a
  /// non-JSON (HTML) body.
  final String? debugMessage;

  /// Maps an HTTP status to a kind.
  static FlightErrorKind kindForStatus(int status, {bool hasSession = true}) {
    if (status == 401) {
      return hasSession
          ? FlightErrorKind.authRetry
          : FlightErrorKind.sessionExpired;
    }
    if (status == 400 || status == 422) return FlightErrorKind.invalidInput;
    if (status == 408) return FlightErrorKind.timeout;
    if (status == 429) return FlightErrorKind.rateLimited;
    if (status >= 500) return FlightErrorKind.provider;
    return FlightErrorKind.unexpected;
  }

  /// Builds the exception for a non-2xx [response].
  factory FlightSearchException.fromResponse(
    http.Response response, {
    bool hasSession = true,
  }) {
    final status = response.statusCode;
    return FlightSearchException(
      kindForStatus(status, hasSession: hasSession),
      statusCode: status,
      retryAfter: AiRequestException.parseRetryAfter(
        response.headers['retry-after'],
      ),
      debugMessage: _jsonMessage(response.body),
    );
  }

  static String? _jsonMessage(String body) {
    if (body.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['message'] != null) {
        return decoded['message'].toString();
      }
    } catch (_) {
      // HTML or other non-JSON body: never kept.
    }
    return null;
  }

  @override
  String toString() =>
      'FlightSearchException(${kind.name}'
      '${statusCode == null ? '' : ', HTTP $statusCode'})';
}

/// Runs [send] and turns a network failure or timeout into a
/// [FlightSearchException]. Never retries.
Future<http.Response> sendFlightRequest(
  Future<http.Response> Function() send,
) async {
  try {
    return await send();
  } on TimeoutException {
    throw const FlightSearchException(FlightErrorKind.timeout);
  } on FlightSearchException {
    rethrow;
  } catch (error) {
    if (isNetworkFailure(error)) {
      throw const FlightSearchException(FlightErrorKind.network);
    }
    // Failed before any response, e.g. no usable token ("You are not
    // logged in." from AuthService). The text is never carried.
    final hasSession = await TokenStore.instance.hasSession();
    throw FlightSearchException(
      hasSession ? FlightErrorKind.unexpected : FlightErrorKind.sessionExpired,
      debugMessage: 'Request failed before a response (${error.runtimeType}).',
    );
  }
}

/// Throws the classified failure for a non-2xx [response]. For 401 the
/// token store tells a live session from a dead one (ApiClient has already
/// tried to renew it and, when renewal was rejected, AuthGuard cleared it).
Future<Never> throwFlightFailure(http.Response response) async {
  final hasSession = response.statusCode == 401
      ? await TokenStore.instance.hasSession()
      : true;
  throw FlightSearchException.fromResponse(response, hasSession: hasSession);
}

/// Classifies any error thrown by a travel-search call.
FlightErrorKind classifyFlightError(Object error) {
  if (error is FlightSearchException) return error.kind;
  if (error is TimeoutException) return FlightErrorKind.timeout;
  if (isNetworkFailure(error)) return FlightErrorKind.network;
  return FlightErrorKind.unexpected;
}

/// Localization key for [kind]. `noFlights` reuses the existing empty-state
/// title.
String flightErrorMessageKey(FlightErrorKind kind) {
  switch (kind) {
    case FlightErrorKind.noFlights:
      return 'flights.noFlights';
    case FlightErrorKind.network:
    case FlightErrorKind.timeout:
    case FlightErrorKind.sessionExpired:
    case FlightErrorKind.authRetry:
    case FlightErrorKind.invalidInput:
    case FlightErrorKind.rateLimited:
    case FlightErrorKind.provider:
    case FlightErrorKind.unexpected:
      return 'flightError.${kind.name}';
  }
}

/// Localized, user-safe message for a travel-search [error].
String flightErrorMessage(Object error, {String? language}) {
  final lang = language ?? AppPreferences.instance.language;
  final key = flightErrorMessageKey(classifyFlightError(error));
  return key.startsWith('flightError.')
      ? FlightErrorStrings.resolve(key, lang)
      : AppLocalizations.resolve(key, lang);
}

extension FlightErrorMessageX on BuildContext {
  /// Localized, user-safe message for a travel-search [error].
  String flightErrorMessage(Object error) => _message(error);
}

String _message(Object error) => flightErrorMessage(error);
