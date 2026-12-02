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

/// Phase 4 / M3: flight searches stop waiting after
/// [DuffelService.flightSearchTimeout] and show the existing localized H2
/// timeout message. Mocked requests and simulated time only.
void main() {
  const searchPath = '/api/travel/flights/search';
  const timeout = DuffelService.flightSearchTimeout;
  String fe(String key, [String lang = 'en']) =>
      FlightErrorStrings.resolve(key, lang);
  String en(String key, [Map<String, String> params = const {}]) =>
      AppLocalizations.resolve(key, 'en', params: params);

  http.Response json(Object body, int status) => http.Response(
      jsonEncode(body), status,
      headers: {'content-type': 'application/json'});

  http.Response threeFlights() =>
      json({'success': true, 'results': currentShapeResults()}, 200);

  /// A different, one-flight answer, so stale and fresh results differ.
  http.Response oneFlight() => json({
        'success': true,
        'results': {
          'flights': [(currentShapeResults()['flights'] as List).first],
        },
      }, 200);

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

  test('the limit is 30 seconds', () {
    expect(timeout, const Duration(seconds: 30));
  });

  // ------------------------------------------------------------------
  // Service
  // ------------------------------------------------------------------

  group('DuffelService', () {
    /// Starts [call], answering each non-refresh request after [delay]
    /// (never, when null). Returns what the call produced and how many
    /// requests were sent, after [wait] of simulated time.
    Future<(Object? result, Object? error, int requests)> run(
      WidgetTester tester,
      Future<Object?> Function() call, {
      Duration? delay,
      http.Response Function()? reply,
      required Duration wait,
    }) async {
      var requests = 0;
      Object? result;
      Object? error;
      await http.runWithClient(() async {
        unawaited(call().then<void>((r) => result = r,
            onError: (Object e) => error = e));
        await tester.pump(wait);
      }, () => MockClient((request) {
            if (request.url.path == '/api/auth/refresh') {
              return Future.value(
                  json({'success': true, 'accessToken': 'renewed'}, 200));
            }
            requests++;
            if (delay == null) return Completer<http.Response>().future;
            return Future.delayed(delay, reply ?? threeFlights);
          }));
      return (result, error, requests);
    }

    Future<Object?> flights() => DuffelService().searchFlights(
        origin: 'IST', destination: 'LHR', departDate: '2027-03-10');

    testWidgets('an answer before the limit succeeds normally',
        (tester) async {
      final (result, error, requests) = await run(tester, flights,
          delay: timeout - const Duration(seconds: 1),
          wait: timeout + const Duration(minutes: 1));
      expect(error, isNull);
      expect((result as Map)['flights'], hasLength(3));
      expect(requests, 1);
    });

    testWidgets('no answer: fails as timeout at 30 s, never earlier, '
        'one request only', (tester) async {
      var requests = 0;
      Object? error;
      var done = false;
      await http.runWithClient(() async {
        unawaited(flights().then<void>((_) => done = true,
            onError: (Object e) {
          error = e;
          done = true;
        }));
        await tester.pump(timeout - const Duration(seconds: 1));
        expect(done, isFalse, reason: 'gave up before 30 s');
        await tester.pump(const Duration(seconds: 2));
        expect(done, isTrue);
        // Much later: still exactly one request (no automatic retry).
        await tester.pump(const Duration(minutes: 10));
      }, () => MockClient((request) {
            if (request.url.path != '/api/auth/refresh') requests++;
            return Completer<http.Response>().future;
          }));

      expect(error, isA<FlightSearchException>());
      final failure = error! as FlightSearchException;
      expect(failure.kind, FlightErrorKind.timeout);
      expect(failure.statusCode, isNull);
      expect(flightErrorMessage(failure, language: 'en'),
          fe('flightError.timeout'));
      expect(requests, 1);
    });

    testWidgets('a late answer after the timeout is ignored', (tester) async {
      final (result, error, requests) = await run(tester, flights,
          delay: timeout + const Duration(seconds: 5),
          wait: timeout + const Duration(minutes: 1));
      expect(result, isNull, reason: 'late results never delivered');
      expect(classifyFlightError(error!), FlightErrorKind.timeout);
      expect(requests, 1);
    });

    testWidgets('the price search uses the same limit', (tester) async {
      final (_, error, requests) = await run(
          tester,
          () => DuffelService().searchFlightPrices(
              origin: 'IST', destination: 'LHR', departDate: '2027-03-10'),
          wait: timeout + const Duration(seconds: 1));
      expect(classifyFlightError(error!), FlightErrorKind.timeout);
      expect(requests, 1);
    });

    testWidgets('stay and car searches keep their old behavior (no limit)',
        (tester) async {
      http.Response ok() => json({'success': true, 'results': {'x': 1}}, 200);
      final calls = <Future<Object?> Function()>[
        () => DuffelService().searchStays(
            location: 'Paris', checkIn: '2027-03-10', checkOut: '2027-03-12'),
        () => DuffelService().searchCars(
            pickup: 'CDG',
            dropoff: 'CDG',
            pickupDateTime: '2027-03-10T10:00',
            dropoffDateTime: '2027-03-12T10:00'),
      ];
      for (final call in calls) {
        final (result, error, _) = await run(tester, call,
            delay: const Duration(minutes: 2),
            reply: ok,
            wait: const Duration(minutes: 3));
        expect(error, isNull);
        expect(result, {'x': 1});
      }
    });

    final unchanged = <String, (FutureOr<http.Response> Function(http.Request), FlightErrorKind)>{
      'network': (
        (_) => throw http.ClientException('XMLHttpRequest error.'),
        FlightErrorKind.network,
      ),
      'provider 502': (
        (_) => http.Response('<html>Bad Gateway</html>', 502),
        FlightErrorKind.provider,
      ),
      'rate limited 429': (
        (_) => json({'success': false}, 429),
        FlightErrorKind.rateLimited,
      ),
      'invalid input 400': (
        (_) => json({'success': false}, 400),
        FlightErrorKind.invalidInput,
      ),
      'HTTP 408 (still a timeout)': (
        (_) => json({'success': false}, 408),
        FlightErrorKind.timeout,
      ),
    };
    for (final entry in unchanged.entries) {
      testWidgets('unchanged classification: ${entry.key}', (tester) async {
        Object? error;
        var requests = 0;
        await http.runWithClient(() async {
          unawaited(flights().then<void>((_) {},
              onError: (Object e) => error = e));
          await tester.pump(const Duration(minutes: 2));
        }, () => MockClient((request) async {
              requests++;
              return entry.value.$1(request);
            }));
        expect(classifyFlightError(error!), entry.value.$2);
        expect(requests, 1);
      });
    }

    testWidgets('unchanged classification: 401 with a dead session',
        (tester) async {
      Object? error;
      await http.runWithClient(() async {
        unawaited(flights().then<void>((_) {},
            onError: (Object e) => error = e));
        await tester.pump(const Duration(minutes: 2));
      }, () => MockClient((request) async {
            if (request.url.path == '/api/auth/refresh') {
              return json({'success': false}, 401);
            }
            return json({'msg': 'expired'}, 401);
          }));
      expect(classifyFlightError(error!), FlightErrorKind.sessionExpired);
    });
  });

  // ------------------------------------------------------------------
  // Screen
  // ------------------------------------------------------------------

  group('FlightSearchScreen', () {
    const prefill = {
      'origin': 'IST',
      'destination': 'LHR',
      'departDate': '2027-03-10',
    };

    /// One completer per search request, in send order. The test decides
    /// when (and whether) each one answers.
    late List<Completer<http.Response>> pending;

    http.Client backend() => MockClient((request) {
          if (request.url.path == '/api/auth/refresh') {
            return Future.value(json({'success': false}, 401));
          }
          if (request.url.path != searchPath) {
            return Future.value(http.Response('{}', 404));
          }
          final c = Completer<http.Response>();
          pending.add(c);
          return c.future;
        });

    setUp(() => pending = []);

    Future<void> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1300, 2800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: const FlightSearchScreen(prefill: prefill),
      ));
      await settle(tester);
    }

    Finder searchButton() => find.text(en('flights.search'));

    Future<void> tapSearch(WidgetTester tester) async {
      await tester.ensureVisible(searchButton());
      await tester.tap(searchButton());
      await tester.pump(const Duration(milliseconds: 100));
    }

    /// The search button, whose label reads "Searching" while busy.
    Finder searchOrBusyButton() => find.ancestor(
        of: find.text(en('flights.search')).evaluate().isNotEmpty
            ? searchButton()
            : find.text(en('flights.searching')),
        matching: find.bySubtype<ButtonStyleButton>());

    bool searchEnabled(WidgetTester tester) =>
        tester.widget<ButtonStyleButton>(searchOrBusyButton()).enabled;

    Future<void> answer(WidgetTester tester, int i, http.Response r) async {
      pending[i].complete(r);
      await settle(tester);
    }

    /// Lets the request time out, with some slack.
    Future<void> passTimeout(WidgetTester tester) async {
      await tester.pump(timeout + const Duration(seconds: 1));
      await settle(tester);
    }

    testWidgets('an answer before the limit shows results normally',
        (tester) async {
      await http.runWithClient(() async {
        await pump(tester);
        await tapSearch(tester);
        await tester.pump(timeout - const Duration(seconds: 2));
        expect(find.byKey(const Key('flight-results-skeleton')),
            findsOneWidget);
        await answer(tester, 0, threeFlights());

        expect(find.byType(FlightResultCard), findsNWidgets(3));
        expect(find.byKey(const Key('flight-error-state')), findsNothing);
        // Past the old deadline nothing changes.
        await passTimeout(tester);
        expect(find.byType(FlightResultCard), findsNWidgets(3));
        expect(find.byKey(const Key('flight-error-state')), findsNothing);
        expect(pending, hasLength(1));
      }, backend);
    });

    testWidgets('timeout: localized message, loading stops, Retry offered, '
        'no automatic retry', (tester) async {
      await http.runWithClient(() async {
        final handle = tester.ensureSemantics();
        await pump(tester);
        await tapSearch(tester);
        expect(searchEnabled(tester), isFalse, reason: 'loading');
        tester.takeAnnouncements();

        await tester.pump(timeout - const Duration(seconds: 1));
        expect(find.byKey(const Key('flight-results-skeleton')),
            findsOneWidget, reason: 'still waiting before 30 s');

        await passTimeout(tester);
        expect(find.byKey(const Key('flight-results-skeleton')),
            findsNothing, reason: 'loading stops');
        expect(searchEnabled(tester), isTrue);
        expect(find.byKey(const Key('flight-error-state')), findsOneWidget);
        expect(find.text(fe('flightError.timeout')), findsOneWidget);
        expect(
          find.descendant(
              of: find.byKey(const Key('flight-state-action')),
              matching: find.text(en('common.retry'))),
          findsOneWidget,
        );
        expect(tester.takeAnnouncements().map((a) => a.message), [
          en('flights.a11yError', {'message': fe('flightError.timeout')}),
        ]);

        // Waiting much longer never sends another request.
        await tester.pump(const Duration(minutes: 10));
        expect(pending, hasLength(1));
        handle.dispose();
      }, backend);
    });

    testWidgets('the timeout message is localized in every language',
        (tester) async {
      for (final lang in ['es', 'fr', 'de', 'it', 'pt']) {
        await AppPreferences.instance.setLanguage(lang);
        pending = [];
        await http.runWithClient(() async {
          await pump(tester);
          await tester.ensureVisible(find.text(
              AppLocalizations.resolve('flights.search', lang)));
          await tester.tap(
              find.text(AppLocalizations.resolve('flights.search', lang)));
          await tester.pump(const Duration(milliseconds: 100));
          await passTimeout(tester);
          expect(find.text(fe('flightError.timeout', lang)), findsOneWidget,
              reason: lang);
          expect(fe('flightError.timeout', lang),
              isNot(fe('flightError.timeout', 'en')));
        }, backend);
      }
    });

    testWidgets('manual Retry sends exactly one more request and shows its '
        'results', (tester) async {
      await http.runWithClient(() async {
        await pump(tester);
        await tapSearch(tester);
        await passTimeout(tester);
        expect(pending, hasLength(1));

        final retry = find.byKey(const Key('flight-state-action'));
        await tester.tap(retry);
        await tester.pump(const Duration(milliseconds: 100));
        expect(pending, hasLength(2), reason: 'exactly one new request');
        expect(find.byKey(const Key('flight-results-skeleton')),
            findsOneWidget);

        // Tapping search again while the retry runs sends nothing.
        expect(searchEnabled(tester), isFalse);
        await tester.ensureVisible(searchOrBusyButton());
        await tester.tap(searchOrBusyButton(), warnIfMissed: false);
        await tester.pump(const Duration(milliseconds: 100));
        expect(pending, hasLength(2));

        await answer(tester, 1, threeFlights());
        expect(find.byType(FlightResultCard), findsNWidgets(3));
        expect(find.byKey(const Key('flight-error-state')), findsNothing);

        await tester.pump(const Duration(minutes: 10));
        expect(pending, hasLength(2), reason: 'no automatic retry');
      }, backend);
    });

    testWidgets('a retry that also times out fails the same way, once',
        (tester) async {
      await http.runWithClient(() async {
        await pump(tester);
        await tapSearch(tester);
        await passTimeout(tester);
        await tester.tap(find.byKey(const Key('flight-state-action')));
        await tester.pump(const Duration(milliseconds: 100));
        await passTimeout(tester);
        expect(find.text(fe('flightError.timeout')), findsOneWidget);
        expect(find.byKey(const Key('flight-results-skeleton')), findsNothing);
        await tester.pump(const Duration(minutes: 10));
        expect(pending, hasLength(2));
      }, backend);
    });

    testWidgets('earlier results stay visible after a timed-out search',
        (tester) async {
      await http.runWithClient(() async {
        await pump(tester);
        await tapSearch(tester);
        await answer(tester, 0, threeFlights());
        expect(find.byType(FlightResultCard), findsNWidgets(3));

        await tapSearch(tester);
        await passTimeout(tester);

        expect(find.byKey(const Key('flight-error-over-results')),
            findsOneWidget);
        expect(find.byKey(const Key('flight-error-state')), findsNothing);
        expect(
          find.text('${fe('flightError.timeout')}\n'
              '${fe('flightError.previousResults')}'),
          findsOneWidget,
        );
        expect(find.byType(FlightResultCard), findsNWidgets(3),
            reason: 'earlier results not erased');
        expect(searchEnabled(tester), isTrue);
        expect(pending, hasLength(2));
      }, backend);
    });

    testWidgets('a late answer never overwrites newer results',
        (tester) async {
      await http.runWithClient(() async {
        await pump(tester);
        await tapSearch(tester);
        await passTimeout(tester);

        // Retry; the new search answers with one flight.
        await tester.tap(find.byKey(const Key('flight-state-action')));
        await tester.pump(const Duration(milliseconds: 100));
        await answer(tester, 1, oneFlight());
        expect(find.byType(FlightResultCard), findsOneWidget);

        // The first (timed-out) request finally answers with three.
        await answer(tester, 0, threeFlights());
        expect(find.byType(FlightResultCard), findsOneWidget,
            reason: 'stale answer ignored');
        expect(find.byKey(const Key('flight-error-state')), findsNothing);
        expect(find.byKey(const Key('flight-error-over-results')),
            findsNothing);
        expect(pending, hasLength(2));
      }, backend);
    });

    testWidgets('a late failure after the timeout changes nothing',
        (tester) async {
      await http.runWithClient(() async {
        await pump(tester);
        await tapSearch(tester);
        await answer(tester, 0, threeFlights());

        await tapSearch(tester);
        await passTimeout(tester);
        await tester.tap(
            find.byKey(const Key('flight-error-over-results-action')));
        await tester.pump(const Duration(milliseconds: 100));
        await answer(tester, 2, oneFlight());
        expect(find.byType(FlightResultCard), findsOneWidget);

        // The timed-out request now fails late: no error appears.
        pending[1].complete(http.Response('<html>Bad Gateway</html>', 502));
        await settle(tester);
        expect(find.byType(FlightResultCard), findsOneWidget);
        expect(find.byKey(const Key('flight-error-over-results')),
            findsNothing);
        expect(find.text(fe('flightError.provider')), findsNothing);
        expect(pending, hasLength(3));
      }, backend);
    });

    testWidgets('existing provider error handling is unchanged',
        (tester) async {
      await http.runWithClient(() async {
        await pump(tester);
        await tapSearch(tester);
        await answer(tester, 0, http.Response('<html>Bad Gateway</html>', 502));
        expect(find.text(fe('flightError.provider')), findsOneWidget);
        expect(find.text(fe('flightError.timeout')), findsNothing);
        expect(find.byKey(const Key('flight-results-skeleton')), findsNothing);
        await passTimeout(tester);
        expect(find.text(fe('flightError.provider')), findsOneWidget,
            reason: 'a timer never replaces a real error');
        expect(pending, hasLength(1));
      }, backend);
    });
  });
}
