import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/ai_error_strings.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/network/ai_error.dart';
import 'package:frontend/services/trip_service.dart';

import 'support/probe_harness.dart';

/// Phase 3 Step 1: every AI failure is classified centrally and shown only
/// as a localized message. No raw exception text, server body, HTML page
/// or API URL may reach the user.
void main() {
  const languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];
  const apiHost = 'api.tripora-test.invalid';

  const htmlPage = '<!DOCTYPE html><html><head><title>502 Bad Gateway'
      '</title></head><body><h1>Bad Gateway</h1>'
      '<p>upstream https://$apiHost/api/trips/generate</p></body></html>';

  /// Strings that must never appear in a user-facing message.
  const forbidden = [
    'http',
    'uri=',
    apiHost,
    '/api/',
    'Exception',
    'ClientException',
    'SocketException',
    '<',
    'Bad Gateway',
    'Maintenance',
    'Rate limit exceeded',
    'Internal server error',
    'Failed to fetch',
    'not logged in',
  ];

  void expectSafeInAllLanguages(Object error, String expectedKey) {
    for (final lang in languages) {
      final message = aiErrorMessage(error, language: lang);
      final expected = expectedKey == 'planner.aiBusy'
          ? AppLocalizations.resolve(expectedKey, lang)
          : AiErrorStrings.resolve(expectedKey, lang);
      expect(message, expected, reason: '$lang / $expectedKey');
      expect(message, isNot(expectedKey), reason: '$lang key missing');
      for (final bad in forbidden) {
        expect(
          message.toLowerCase().contains(bad.toLowerCase()),
          isFalse,
          reason: '$lang message leaks "$bad": $message',
        );
      }
    }
  }

  /// Routes /api/auth/refresh to [refresh] and everything else to [api].
  http.Client backend(
    Future<http.Response> Function(http.Request) api, {
    Future<http.Response> Function(http.Request)? refresh,
  }) {
    return MockClient((request) {
      if (request.url.path == '/api/auth/refresh') {
        return (refresh ??
            (_) async => http.Response(
                  '{"success":true,"accessToken":"renewed-token"}',
                  200,
                  headers: {'content-type': 'application/json'},
                ))(request);
      }
      return api(request);
    });
  }

  http.Client respond(
    int status,
    String body, {
    Map<String, String> headers = const {},
  }) =>
      backend((_) async => http.Response(body, status, headers: headers));

  /// Runs [call] against [client] and returns what it threw.
  Future<Object> failureOf(
    Future<Object?> Function() call,
    http.Client Function() client,
  ) async {
    Object? caught;
    await http.runWithClient(() async {
      try {
        await call();
      } catch (error) {
        caught = error;
      }
    }, client);
    expect(caught, isNotNull, reason: 'call should have failed');
    return caught!;
  }

  Future<Object?> generate() => TripService().generateTrip(sampleTrip());
  Future<Object?> regenerate() => TripService().regenerateItinerary(1);
  Future<Object?> swap() =>
      TripService().swapActivity(tripId: 1, day: 1, time: 'Morning');
  Future<Object?> update() =>
      TripService().updateTrip(tripId: 1, trip: sampleTrip());

  final aiCalls = <String, Future<Object?> Function()>{
    'generateTrip': generate,
    'regenerateItinerary': regenerate,
    'swapActivity': swap,
    'updateTrip': update,
  };

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    await TokenStore.instance.saveSession(
      accessToken: 'test-token',
      refreshToken: 'test-refresh',
    );
  });

  tearDown(() {
    TokenStore.debugForceSecureStorage = null;
  });

  group('HTTP 429 rate limit', () {
    for (final entry in aiCalls.entries) {
      test('${entry.key} -> rateLimited with Retry-After', () async {
        final error = await failureOf(
          entry.value,
          () => respond(
            429,
            '{"success":false,"message":"Rate limit exceeded. Please try again later."}',
            headers: {
              'content-type': 'application/json',
              'retry-after': '42',
            },
          ),
        );
        expect(error, isA<AiRequestException>());
        final ai = error as AiRequestException;
        expect(ai.kind, AiErrorKind.rateLimited);
        expect(ai.statusCode, 429);
        expect(ai.retryAfter, const Duration(seconds: 42));
        expectSafeInAllLanguages(error, 'aiError.rateLimited');
      });
    }

    test('missing or HTTP-date Retry-After leaves retryAfter null', () {
      expect(AiRequestException.parseRetryAfter(null), isNull);
      expect(
        AiRequestException.parseRetryAfter('Wed, 21 Oct 2026 07:28:00 GMT'),
        isNull,
      );
      expect(AiRequestException.parseRetryAfter('-1'), isNull);
      expect(
        AiRequestException.parseRetryAfter(' 30 '),
        const Duration(seconds: 30),
      );
    });
  });

  group('HTTP 503', () {
    for (final entry in aiCalls.entries) {
      test('${entry.key}: ai_busy stays AiBusyException', () async {
        final error = await failureOf(
          entry.value,
          () => respond(
            503,
            '{"error":"ai_busy","message":"The AI is busy right now, please try again in a minute."}',
            headers: {'content-type': 'application/json'},
          ),
        );
        expect(error, isA<AiBusyException>());
        expect(classifyAiError(error), AiErrorKind.busy);
        expectSafeInAllLanguages(error, 'planner.aiBusy');
      });

      test('${entry.key}: other 503 is a server error, not AI busy',
          () async {
        final error = await failureOf(
          entry.value,
          () => respond(
            503,
            '{"success":false,"message":"Maintenance"}',
            headers: {'content-type': 'application/json', 'retry-after': '30'},
          ),
        );
        expect(error, isNot(isA<AiBusyException>()));
        expect(classifyAiError(error), AiErrorKind.server);
        expect((error as AiRequestException).retryAfter,
            const Duration(seconds: 30));
        expectSafeInAllLanguages(error, 'aiError.server');
      });
    }
  });

  group('HTTP 5xx', () {
    for (final entry in aiCalls.entries) {
      test('${entry.key}: 500 JSON -> server', () async {
        final error = await failureOf(
          entry.value,
          () => respond(
            500,
            '{"success":false,"message":"Failed to generate AI itinerary.","error":"Internal server error."}',
            headers: {'content-type': 'application/json'},
          ),
        );
        expect(classifyAiError(error), AiErrorKind.server);
        expect((error as AiRequestException).statusCode, 500);
        expectSafeInAllLanguages(error, 'aiError.server');
      });

      for (final status in [502, 504]) {
        test('${entry.key}: $status HTML page -> server, body never kept',
            () async {
          final error = await failureOf(
            entry.value,
            () => respond(
              status,
              htmlPage,
              headers: {'content-type': 'text/html'},
            ),
          );
          expect(classifyAiError(error), AiErrorKind.server);
          final ai = error as AiRequestException;
          expect(ai.statusCode, status);
          expect(ai.debugMessage, isNull);
          expect('$error', isNot(contains('<')));
          expectSafeInAllLanguages(error, 'aiError.server');
        });
      }
    }
  });

  group('network failures', () {
    for (final entry in aiCalls.entries) {
      test('${entry.key}: ClientException -> network, URL hidden', () async {
        final error = await failureOf(
          entry.value,
          () => backend(
            (request) async => throw http.ClientException(
              'Failed to fetch',
              Uri.parse('https://$apiHost/api/trips/generate'),
            ),
          ),
        );
        expect(error, isA<AiRequestException>());
        expect(classifyAiError(error), AiErrorKind.network);
        expect('$error', isNot(contains(apiHost)));
        expectSafeInAllLanguages(error, 'aiError.network');
      });
    }

    test('raw dart:io style errors classify as network', () {
      for (final text in [
        'SocketException: Connection refused (OS Error)',
        'Failed host lookup: $apiHost',
        'HandshakeException: Handshake error',
      ]) {
        final error = Exception(text);
        expect(classifyAiError(error), AiErrorKind.network, reason: text);
        expectSafeInAllLanguages(error, 'aiError.network');
      }
    });

    test('a raw ClientException reaching the UI is still safe', () {
      final error = http.ClientException(
        'XMLHttpRequest error.',
        Uri.parse('https://$apiHost/api/trips/1/regenerate'),
      );
      expect(classifyAiError(error), AiErrorKind.network);
      expectSafeInAllLanguages(error, 'aiError.network');
    });
  });

  group('timeouts', () {
    testWidgets('generateTrip client timeout -> timeout, not AI busy',
        (tester) async {
      Object? caught;
      final never = Completer<http.Response>();
      await http.runWithClient(() async {
        unawaited(
          TripService().generateTrip(sampleTrip()).then<void>(
                (_) {},
                onError: (Object e) => caught = e,
              ),
        );
        await tester.pump(
          TripService.generateRequestTimeout + const Duration(seconds: 1),
        );
        await tester.pump();
      }, () => backend((_) => never.future));
      expect(caught, isA<AiRequestException>());
      expect(caught, isNot(isA<AiBusyException>()));
      expect(classifyAiError(caught!), AiErrorKind.timeout);
      expectSafeInAllLanguages(caught!, 'aiError.timeout');
    });

    test('sendAiRequest turns a timeout into AiErrorKind.timeout', () async {
      await expectLater(
        sendAiRequest(
          () => Completer<http.Response>().future,
          timeout: const Duration(milliseconds: 10),
        ),
        throwsA(
          isA<AiRequestException>()
              .having((e) => e.kind, 'kind', AiErrorKind.timeout),
        ),
      );
    });

    test('raw TimeoutException and HTTP 408 classify as timeout', () {
      final raw = TimeoutException('Future not completed', const Duration(seconds: 60));
      expect(classifyAiError(raw), AiErrorKind.timeout);
      expectSafeInAllLanguages(raw, 'aiError.timeout');
      expect(AiRequestException.kindForStatus(408), AiErrorKind.timeout);
    });
  });

  group('authentication', () {
    for (final entry in aiCalls.entries) {
      test('${entry.key}: 401 with session renewed -> authRetry, '
          'POST/PATCH not replayed', () async {
        var aiRequests = 0;
        final error = await failureOf(
          entry.value,
          () => backend((_) async {
            aiRequests++;
            return http.Response(
              '{"msg":"Token has expired"}',
              401,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        expect(classifyAiError(error), AiErrorKind.authRetry);
        expect(aiRequests, 1, reason: 'non-idempotent AI call was replayed');
        expect(await TokenStore.instance.hasSession(), isTrue);
        expectSafeInAllLanguages(error, 'aiError.authRetry');
      });

      test('${entry.key}: 401 with refresh rejected -> sessionExpired',
          () async {
        final error = await failureOf(
          entry.value,
          () => backend(
            (_) async => http.Response(
              '{"msg":"Token has expired"}',
              401,
              headers: {'content-type': 'application/json'},
            ),
            refresh: (_) async => http.Response(
              '{"success":false,"message":"Invalid refresh token."}',
              401,
              headers: {'content-type': 'application/json'},
            ),
          ),
        );
        expect(classifyAiError(error), AiErrorKind.sessionExpired);
        expect(await TokenStore.instance.hasSession(), isFalse);
        expectSafeInAllLanguages(error, 'aiError.sessionExpired');
      });
    }

    test('no session at all -> sessionExpired (no "not logged in" text)',
        () async {
      await TokenStore.instance.clear();
      final error = await failureOf(
        generate,
        () => respond(200, '{}'),
      );
      expect(classifyAiError(error), AiErrorKind.sessionExpired);
      expectSafeInAllLanguages(error, 'aiError.sessionExpired');
    });
  });

  group('other responses', () {
    test('HTTP 400/403/404 -> invalidRequest without backend text', () async {
      for (final status in [400, 403, 404]) {
        final error = await failureOf(
          regenerate,
          () => respond(
            status,
            '{"success":false,"message":"Trip not found."}',
            headers: {'content-type': 'application/json'},
          ),
        );
        expect(classifyAiError(error), AiErrorKind.invalidRequest,
            reason: '$status');
        expect(aiErrorMessage(error), isNot(contains('Trip not found')));
        expectSafeInAllLanguages(error, 'aiError.invalidRequest');
      }
    });

    for (final entry in aiCalls.entries) {
      test('${entry.key}: 2xx without a usable trip -> unexpected', () async {
        final error = await failureOf(
          entry.value,
          () => respond(200, '<html>ok</html>'),
        );
        expect(classifyAiError(error), AiErrorKind.unexpected);
        expectSafeInAllLanguages(error, 'aiError.unexpected');
      });
    }
  });

  group('unexpected exceptions', () {
    test('arbitrary errors map to the safe fallback', () {
      final errors = <Object>[
        StateError('Bad state: https://$apiHost/api/trips/1'),
        const FormatException('Unexpected character <html>'),
        Exception('Failed to fetch trip from https://$apiHost'),
        'raw string error',
      ];
      for (final error in errors) {
        // A URL inside generic text is not proof of a network failure,
        // except for the explicit network markers.
        if (isNetworkFailure(error)) continue;
        expect(classifyAiError(error), AiErrorKind.unexpected, reason: '$error');
        expectSafeInAllLanguages(error, 'aiError.unexpected');
      }
    });
  });

  group('localization', () {
    test('every aiError key is translated in all six languages', () {
      expect(AiErrorStrings.languages, languages);
      for (final entry in AiErrorStrings.strings.entries) {
        final english = entry.value['en'];
        expect(english, isNotNull, reason: entry.key);
        expect(entry.value.keys.toSet(), languages.toSet(), reason: entry.key);
        for (final lang in languages.skip(1)) {
          final text = entry.value[lang]!;
          expect(text.trim(), isNotEmpty, reason: '${entry.key}/$lang');
          expect(text, isNot(english),
              reason: '${entry.key}/$lang falls back to English');
        }
      }
    });

    test('every kind maps to a key that resolves in every language', () {
      for (final kind in AiErrorKind.values) {
        final key = aiErrorMessageKey(kind);
        for (final lang in languages) {
          final text = kind == AiErrorKind.busy
              ? AppLocalizations.resolve(key, lang)
              : AiErrorStrings.resolve(key, lang);
          expect(text, isNot(key), reason: '$kind/$lang');
        }
      }
    });

    test('unknown language falls back to English', () {
      expect(
        aiErrorMessage(const AiRequestException(AiErrorKind.network),
            language: 'xx'),
        AiErrorStrings.resolve('aiError.network', 'en'),
      );
    });

    testWidgets('context.aiErrorMessage uses the app language',
        (tester) async {
      late String shown;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              shown = context.aiErrorMessage(
                http.ClientException(
                  'Failed to fetch',
                  Uri.parse('https://$apiHost/api/trips/generate'),
                ),
              );
              return const SizedBox();
            },
          ),
        ),
      );
      expect(shown, aiErrorMessage(const AiRequestException(AiErrorKind.network)));
      expect(shown, isNot(contains(apiHost)));
    });
  });
}
