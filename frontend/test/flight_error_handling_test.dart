import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/l10n/flight_error_strings.dart';
import 'package:frontend/core/network/flight_error.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/screens/travel/flight_search_screen.dart';
import 'package:frontend/services/duffel_service.dart';
import 'package:frontend/widgets/flights/flight_result_card.dart';

import 'fixtures/flight_fixtures.dart';
import 'support/probe_harness.dart';

/// Phase 4 / H2: flight-search failures are classified centrally and shown
/// only as localized messages. Mocked responses only.
void main() {
  const languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];
  const apiHost = 'api.tripora-test.invalid';
  String en(String key, [Map<String, String> params = const {}]) =>
      AppLocalizations.resolve(key, 'en', params: params);
  String fe(String key, [String lang = 'en']) =>
      FlightErrorStrings.resolve(key, lang);

  const htmlPage = '<!DOCTYPE html><html><head><title>502 Bad Gateway'
      '</title></head><body><h1>Bad Gateway</h1><p>nginx at '
      'https://$apiHost/api/travel/flights/search</p></body></html>';

  /// Backend texts and technical details that must never be shown.
  const forbidden = [
    'http',
    'uri=',
    apiHost,
    '/api/',
    'Exception',
    'Socket',
    'Handshake',
    'TLS',
    '<',
    'Bad Gateway',
    'nginx',
    'Rate limit exceeded',
    'Could not find that location',
    'Travelpayouts',
    'not logged in',
    'Retry-After',
    '42',
  ];

  /// The internal toString (logs only) may name the class and status, but
  /// never carries backend text, HTML or URLs.
  const forbiddenInToString = [
    apiHost,
    '/api/',
    'uri=',
    '<',
    'Bad Gateway',
    'nginx',
    'Rate limit exceeded',
    'Could not find that location',
    'Travelpayouts',
    'not logged in',
    'HandshakeException',
    'Failed to fetch',
  ];

  void expectSafeToString(Object error, String reason) {
    final text = '$error';
    for (final bad in forbiddenInToString) {
      expect(text.contains(bad), isFalse, reason: '$reason leaks "$bad": $text');
    }
  }

  void expectSafe(String message, String reason) {
    for (final bad in forbidden) {
      expect(message.toLowerCase().contains(bad.toLowerCase()), isFalse,
          reason: '$reason leaks "$bad": $message');
    }
  }

  http.Response json(Object body, int status,
          {Map<String, String> headers = const {}}) =>
      http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json', ...headers});

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    await TokenStore.instance.saveSession(
      accessToken: 'test-token',
      refreshToken: 'test-refresh',
    );
    await AppPreferences.instance.load();
    await AppPreferences.instance.setLanguage('en');
  });

  tearDown(() {
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
  });

  // ------------------------------------------------------------------
  // Classification rules
  // ------------------------------------------------------------------

  group('status mapping', () {
    const table = {
      400: FlightErrorKind.invalidInput,
      422: FlightErrorKind.invalidInput,
      403: FlightErrorKind.unexpected,
      404: FlightErrorKind.unexpected,
      408: FlightErrorKind.timeout,
      429: FlightErrorKind.rateLimited,
      500: FlightErrorKind.provider,
      502: FlightErrorKind.provider,
      503: FlightErrorKind.provider,
      504: FlightErrorKind.provider,
    };
    for (final entry in table.entries) {
      test('HTTP ${entry.key} -> ${entry.value.name}', () {
        expect(FlightSearchException.kindForStatus(entry.key), entry.value);
      });
    }
    test('HTTP 401 depends on whether a session survives', () {
      expect(FlightSearchException.kindForStatus(401, hasSession: true),
          FlightErrorKind.authRetry);
      expect(FlightSearchException.kindForStatus(401, hasSession: false),
          FlightErrorKind.sessionExpired);
    });
    test('raw errors: timeout, network, anything else', () {
      expect(classifyFlightError(TimeoutException('x')),
          FlightErrorKind.timeout);
      expect(
        classifyFlightError(http.ClientException(
            'Failed to fetch', Uri.parse('https://$apiHost/x'))),
        FlightErrorKind.network,
      );
      expect(classifyFlightError(Exception('SocketException: refused')),
          FlightErrorKind.network);
      expect(classifyFlightError(StateError('boom')),
          FlightErrorKind.unexpected);
    });
    test('the exception text itself carries no backend message or URL', () {
      final e = FlightSearchException.fromResponse(
        http.Response(htmlPage, 502),
      );
      expect(e.debugMessage, isNull, reason: 'HTML is never kept');
      expectSafeToString(e, 'toString');
    });
  });

  // ------------------------------------------------------------------
  // Service: every category from a mocked backend, one request each
  // ------------------------------------------------------------------

  group('DuffelService.searchFlights', () {
    late int requests;

    Future<Object> failureFrom(
      FutureOr<http.Response> Function(http.Request) reply, {
      Future<http.Response> Function(http.Request)? refresh,
    }) async {
      requests = 0;
      Object? caught;
      await http.runWithClient(() async {
        try {
          await DuffelService().searchFlights(
            origin: 'IST',
            destination: 'LHR',
            departDate: '2027-03-10',
          );
        } catch (e) {
          caught = e;
        }
      }, () => MockClient((request) async {
            if (request.url.path == '/api/auth/refresh') {
              return refresh != null
                  ? refresh(request)
                  : json({'success': true, 'accessToken': 'renewed'}, 200);
            }
            requests++;
            return reply(request);
          }));
      expect(caught, isNotNull);
      return caught!;
    }

    final cases = <String, (FutureOr<http.Response> Function(http.Request), FlightErrorKind)>{
      '400 invalid location (backend message)': (
        (_) => json({'success': false, 'message': 'Could not find that location. Check the spelling or enter its airport code.'}, 400),
        FlightErrorKind.invalidInput,
      ),
      '429 with Retry-After': (
        (_) => json({'success': false, 'message': 'Rate limit exceeded. Please try again later.'}, 429, headers: {'retry-after': '42'}),
        FlightErrorKind.rateLimited,
      ),
      '502 provider (JSON)': (
        (_) => json({'success': false, 'message': 'Travelpayouts rejected the API credentials', 'code': 'PROVIDER_ERROR'}, 502),
        FlightErrorKind.provider,
      ),
      '502 HTML gateway page': (
        (_) => http.Response(htmlPage, 502, headers: {'content-type': 'text/html'}),
        FlightErrorKind.provider,
      ),
      '504 empty body': ((_) => http.Response('', 504), FlightErrorKind.provider),
      '503 limiter unavailable': (
        (_) => json({'success': false, 'message': 'Service temporarily unavailable. Please try again.'}, 503),
        FlightErrorKind.provider,
      ),
      '200 empty body': ((_) => http.Response('', 200), FlightErrorKind.unexpected),
      '200 HTML body': ((_) => http.Response(htmlPage, 200), FlightErrorKind.unexpected),
      '200 JSON without results': (
        (_) => json({'success': true, 'data': []}, 200),
        FlightErrorKind.unexpected,
      ),
      '200 JSON list': ((_) => http.Response('[1,2]', 200), FlightErrorKind.unexpected),
      'network failure with URL': (
        (_) => throw http.ClientException('Failed to fetch', Uri.parse('https://$apiHost/api/travel/flights/search')),
        FlightErrorKind.network,
      ),
      'TLS failure': (
        (_) => throw Exception('HandshakeException: CERTIFICATE_VERIFY_FAILED'),
        FlightErrorKind.network,
      ),
      'client timeout': ((_) => throw TimeoutException('Future not completed'), FlightErrorKind.timeout),
    };

    for (final entry in cases.entries) {
      test('${entry.key} -> ${entry.value.$2.name}, one request, safe', () async {
        final error = await failureFrom(entry.value.$1);
        expect(error, isA<FlightSearchException>());
        expect(classifyFlightError(error), entry.value.$2);
        expect(requests, 1, reason: 'no automatic retry');
        for (final lang in languages) {
          expectSafe(flightErrorMessage(error, language: lang), '${entry.key}/$lang');
        }
        expectSafeToString(error, '${entry.key}/toString');
      });
    }

    test('429 keeps Retry-After internally but never shows it', () async {
      final error = await failureFrom(
        (_) => json({'success': false}, 429, headers: {'retry-after': '42'}),
      ) as FlightSearchException;
      expect(error.retryAfter, const Duration(seconds: 42));
      expect(flightErrorMessage(error), isNot(contains('42')));
    });

    test('401 with session renewed -> authRetry; POST not replayed', () async {
      final error = await failureFrom(
        (_) => json({'msg': 'Token has expired'}, 401),
      );
      expect(classifyFlightError(error), FlightErrorKind.authRetry);
      expect(requests, 1);
      expect(await TokenStore.instance.hasSession(), isTrue);
    });

    test('401 with refresh rejected -> sessionExpired (session cleared by '
        'the existing flow)', () async {
      final error = await failureFrom(
        (_) => json({'msg': 'Token has expired'}, 401),
        refresh: (_) async => json({'success': false}, 401),
      );
      expect(classifyFlightError(error), FlightErrorKind.sessionExpired);
      expect(await TokenStore.instance.hasSession(), isFalse);
    });

    test('no session at all -> sessionExpired, no request sent', () async {
      await TokenStore.instance.clear();
      final error = await failureFrom((_) => json({}, 200));
      expect(classifyFlightError(error), FlightErrorKind.sessionExpired);
      expect(requests, 0);
      expectSafe(flightErrorMessage(error), 'no session');
    });

    test('empty flight list is a result, not an error', () async {
      requests = 0;
      late Map<String, dynamic> result;
      await http.runWithClient(() async {
        result = await DuffelService().searchFlights(
          origin: 'IST',
          destination: 'LHR',
          departDate: '2027-03-10',
        );
      }, () => MockClient((_) async =>
          json({'success': true, 'results': {'flights': [], 'count': 0}}, 200)));
      expect(result['flights'], isEmpty);
    });
  });

  // ------------------------------------------------------------------
  // Messages
  // ------------------------------------------------------------------

  group('messages', () {
    test('every failure kind has a localized message in all six languages',
        () {
      for (final kind in FlightErrorKind.values) {
        final english = flightErrorMessage(
          FlightSearchException(kind),
          language: 'en',
        );
        expect(english, isNot(startsWith('flightError.')), reason: kind.name);
        for (final lang in languages) {
          final text =
              flightErrorMessage(FlightSearchException(kind), language: lang);
          expect(text.trim(), isNotEmpty, reason: '${kind.name}/$lang');
          expect(text, isNot(startsWith('flightError.')));
          expectSafe(text, '${kind.name}/$lang');
          if (lang != 'en') {
            expect(text, isNot(english), reason: '${kind.name}/$lang');
          }
        }
      }
      expect(flightErrorMessage(const FlightSearchException(
          FlightErrorKind.noFlights)), en('flights.noFlights'));
    });

    test('string table: complete, no placeholders, no shadowing', () {
      for (final entry in FlightErrorStrings.strings.entries) {
        expect(entry.value.keys.toSet(), languages.toSet(), reason: entry.key);
        for (final text in entry.value.values) {
          expect(text, isNot(contains('{')));
          expect(text, isNot(contains(r'$')));
        }
        expect(AppLocalizations.resolve(entry.key, 'en'), entry.key);
      }
    });

    test('timeout wording never claims the server stopped', () {
      for (final lang in languages) {
        final text = fe('flightError.timeout', lang).toLowerCase();
        for (final word in ['cancel', 'annul', 'abgebrochen', 'stopp']) {
          expect(text, isNot(contains(word)), reason: lang);
        }
      }
    });
  });

  // ------------------------------------------------------------------
  // Screen behaviour
  // ------------------------------------------------------------------

  group('FlightSearchScreen', () {
    const prefill = {
      'origin': 'IST',
      'destination': 'LHR',
      'departDate': '2027-03-10',
    };
    late List<http.Response Function()> replies;
    late int requests;
    Completer<void>? gate;

    http.Client backend() => MockClient((request) async {
          if (request.url.path == '/api/auth/refresh') {
            return json({'success': false}, 401);
          }
          if (request.url.path != '/api/travel/flights/search') {
            return http.Response('{}', 404);
          }
          requests++;
          if (gate != null) await gate!.future;
          final next = replies.length > 1 ? replies.removeAt(0) : replies.first;
          return next();
        });

    setUp(() {
      requests = 0;
      gate = null;
    });

    Future<void> pump(
      WidgetTester tester, {
      Size size = const Size(1300, 2800),
      ThemeData? theme,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: theme ?? AppTheme.lightTheme,
        home: const FlightSearchScreen(prefill: prefill),
      ));
      await settle(tester);
    }

    Future<void> search(WidgetTester tester) async {
      // The button label in the current app language.
      final button = find.text(AppLocalizations.resolve(
          'flights.search', AppPreferences.instance.language));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await settle(tester);
    }

    void expectNoLeakOnScreen(WidgetTester tester) {
      for (final text in tester.widgetList<Text>(find.byType(Text))) {
        final value = text.data ?? text.textSpan?.toPlainText() ?? '';
        for (final bad in ['http', '<', 'Bad Gateway', 'Exception',
            'Travelpayouts', 'Could not find that location',
            'Rate limit exceeded', apiHost]) {
          expect(value.contains(bad), isFalse, reason: 'screen shows "$value"');
        }
      }
    }

    final failures = <String, (http.Response Function(), String, String?)>{
      'provider 502 HTML': (
        () => http.Response(htmlPage, 502),
        'flightError.provider',
        'common.retry',
      ),
      'invalid input 400': (
        () => json({'success': false, 'message': 'Could not find that location. Check the spelling or enter its airport code.'}, 400),
        'flightError.invalidInput',
        null,
      ),
      'rate limited 429': (
        () => json({'success': false, 'message': 'Rate limit exceeded. Please try again later.'}, 429, headers: {'retry-after': '42'}),
        'flightError.rateLimited',
        'common.retry',
      ),
      'session expired 401': (
        () => json({'msg': 'expired'}, 401),
        'flightError.sessionExpired',
        'home.signIn',
      ),
      'malformed 200': (
        () => http.Response('<html>ok</html>', 200),
        'flightError.unexpected',
        'common.retry',
      ),
    };

    for (final entry in failures.entries) {
      testWidgets('${entry.key}: localized card, loading ends, right action',
          (tester) async {
        await http.runWithClient(() async {
          final handle = tester.ensureSemantics();
          replies = [entry.value.$1];
          await pump(tester);
          await search(tester);

          expect(find.byKey(const Key('flight-results-skeleton')), findsNothing);
          expect(find.byKey(const Key('flight-error-state')), findsOneWidget);
          expect(find.text(fe(entry.value.$2)), findsOneWidget);
          final action = find.byKey(const Key('flight-state-action'));
          if (entry.value.$3 == null) {
            expect(action, findsNothing, reason: 'user corrects the form');
          } else {
            expect(
              find.descendant(of: action, matching: find.text(en(entry.value.$3!))),
              findsOneWidget,
            );
          }
          expect(tester.takeAnnouncements().map((a) => a.message), [
            en('flights.a11yError', {'message': fe(entry.value.$2)}),
          ]);
          expectNoLeakOnScreen(tester);

          // Waiting longer never triggers another request.
          await tester.pump(const Duration(minutes: 2));
          expect(requests, 1);
          handle.dispose();
        }, backend);
      });
    }

    testWidgets('network failure: no URL or socket text on screen',
        (tester) async {
      await http.runWithClient(() async {
        await pump(tester);
        await search(tester);
        expect(find.text(fe('flightError.network')), findsOneWidget);
        expectNoLeakOnScreen(tester);
      }, () => MockClient((_) async => throw http.ClientException(
          'XMLHttpRequest error.',
          Uri.parse('https://$apiHost/api/travel/flights/search'))));
    });

    testWidgets('retry after a failure: loading shows, then results',
        (tester) async {
      await http.runWithClient(() async {
        replies = [
          () => http.Response(htmlPage, 502),
          () => json({'success': true, 'results': currentShapeResults()}, 200),
        ];
        await pump(tester);
        await search(tester);
        expect(find.byKey(const Key('flight-error-state')), findsOneWidget);

        gate = Completer<void>();
        await tester.tap(find.byKey(const Key('flight-state-action')));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byKey(const Key('flight-results-skeleton')), findsOneWidget);
        gate!.complete();
        gate = null;
        await settle(tester);

        expect(requests, 2);
        expect(find.byKey(const Key('flight-error-state')), findsNothing);
        expect(find.byType(FlightResultCard), findsNWidgets(3));
      }, backend);
    });

    testWidgets('a failed later search keeps the earlier results',
        (tester) async {
      await http.runWithClient(() async {
        replies = [
          () => json({'success': true, 'results': currentShapeResults()}, 200),
          () => http.Response(htmlPage, 502),
          () => json({'success': true, 'results': currentShapeResults()}, 200),
        ];
        await pump(tester);
        await search(tester);
        expect(find.byType(FlightResultCard), findsNWidgets(3));

        await search(tester);
        final banner = find.byKey(const Key('flight-error-over-results'));
        expect(banner, findsOneWidget);
        expect(find.byKey(const Key('flight-error-state')), findsNothing);
        expect(
          find.text('${fe('flightError.provider')}\n'
              '${fe('flightError.previousResults')}'),
          findsOneWidget,
        );
        expect(find.byType(FlightResultCard), findsNWidgets(3),
            reason: 'earlier results not erased');
        expectNoLeakOnScreen(tester);

        await tester.tap(
            find.byKey(const Key('flight-error-over-results-action')));
        await settle(tester);
        expect(banner, findsNothing);
        expect(find.byType(FlightResultCard), findsNWidgets(3));
        expect(requests, 3);
      }, backend);
    });

    testWidgets('no flights: the empty state, not an error', (tester) async {
      await http.runWithClient(() async {
        replies = [
          () => json({'success': true, 'results': {'flights': [], 'count': 0}}, 200),
        ];
        await pump(tester);
        await search(tester);
        expect(find.byKey(const Key('flight-empty-state')), findsOneWidget);
        expect(find.byKey(const Key('flight-error-state')), findsNothing);
      }, backend);
    });

    for (final lang in languages) {
      testWidgets('$lang at 320 px, light and dark: messages fit',
          (tester) async {
        await AppPreferences.instance.setLanguage(lang);
        await http.runWithClient(() async {
          for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
            // Fresh screen state for each theme.
            await tester.pumpWidget(const SizedBox());
            await pump(tester, size: const Size(320, 900), theme: theme);
            // First failure without results: the card.
            replies = [() => json({'success': false}, 400)];
            await search(tester);
            expect(find.text(fe('flightError.invalidInput', lang)),
                findsOneWidget);
            final card = find.byKey(const Key('flight-error-state'));
            expect(tester.getRect(card).right, lessThanOrEqualTo(320));

            // Results, then a failure: the banner over the results.
            replies = [
              () => json({'success': true, 'results': currentShapeResults()}, 200),
              () => http.Response(htmlPage, 502),
            ];
            await search(tester);
            await search(tester);
            final banner = find.byKey(const Key('flight-error-over-results'));
            await tester.ensureVisible(banner);
            await settle(tester);
            expect(tester.getRect(banner).right, lessThanOrEqualTo(320));
            expect(tester.getRect(banner).left, greaterThanOrEqualTo(0));
          }
        }, backend);
      });
    }
  });
}
