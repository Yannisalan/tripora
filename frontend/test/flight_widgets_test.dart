// Flight result widgets and the flight search screen (Phase 1, frontend
// only), against an in-memory fake of POST /api/travel/flights/search.
// No request leaves the test process.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/l10n/flight_error_strings.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/models/flight_offer.dart';
import 'package:frontend/routes/app_routes.dart';
import 'package:frontend/screens/itinerary/itinerary_screen.dart';
import 'package:frontend/screens/travel/flight_search_screen.dart';
import 'package:frontend/widgets/flights/flight_result_card.dart';
import 'package:frontend/widgets/flights/route_timeline.dart';

import 'fixtures/flight_fixtures.dart';
import 'support/probe_harness.dart' show settle, sampleTripJson;

String en(String key, [Map<String, String> params = const {}]) =>
    AppLocalizations.resolve(key, 'en', params: params);

/// Fake flight-search endpoint. Records request bodies; [gate] holds the
/// response back until completed.
class FakeFlightBackend {
  FakeFlightBackend(this.respond);

  http.Response Function() respond;
  final List<Map<String, dynamic>> requests = [];
  Completer<void>? gate;

  http.Client client() => MockClient((request) async {
    if (request.method == 'POST' &&
        request.url.path == '/api/travel/flights/search') {
      requests.add(Map<String, dynamic>.from(jsonDecode(request.body) as Map));
      if (gate != null) await gate!.future;
      return respond();
    }
    return http.Response('{}', 404);
  });
}

http.Response ok(Map<String, dynamic> results) => http.Response(
  jsonEncode({'success': true, 'results': results}),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  setUp(() async {
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    SharedPreferences.setMockInitialValues({});
    await TokenStore.instance.saveSession(
      accessToken: 'test-token',
      refreshToken: 'test-refresh',
    );
  });
  tearDown(() {
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
  });

  // ---------------------------------------------------------------------
  // Card
  // ---------------------------------------------------------------------

  Future<void> pumpCard(WidgetTester tester, FlightOffer offer) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: FlightResultCard(offer: offer),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('current shape: shows what is known, marks the rest', (
    tester,
  ) async {
    await http.runWithClient(() async {
      final offers = FlightSearchResult.parse(currentShapeResults()).offers;
      await pumpCard(tester, offers[0]);

      // Code only: the badge shows "TK", no duplicate "TK" label beside it,
      // and screen readers still hear the airline.
      expect(find.text('TK'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^Airline TK, ')), findsOneWidget);
      expect(find.text('IST'), findsOneWidget);
      expect(find.text('LHR'), findsOneWidget);
      expect(find.text(en('flights.direct').toUpperCase()), findsOneWidget);
      // Date-only departure, no arrival time: said once, not per airport.
      expect(find.text(en('flights.timesUnavailable')), findsOneWidget);
      expect(find.text('Time unavailable'), findsNothing);
      expect(find.text('Thu, Dec 3'), findsOneWidget);
      // The id contains "TK1979" but is not a flight number.
      expect(find.textContaining('1979'), findsNothing);

      await tester.tap(find.byKey(const Key('flight-details-toggle')));
      await settle(tester);
      expect(find.byKey(const Key('flight-details')), findsOneWidget);
      // No segments: the details panel, not a timeline.
      expect(find.byKey(const Key('flight-missing-details')), findsOneWidget);
      // Still no per-row "Time unavailable" in the expanded details.
      expect(find.text('Time unavailable'), findsNothing);
      expect(find.byKey(const Key('flight-booking-link')), findsNothing);
      expect(find.text(en('flights.hideDetails')), findsOneWidget);
    }, () => MockClient((_) async => http.Response('', 404)));
  });

  testWidgets('missing airline and price read as unavailable', (tester) async {
    await http.runWithClient(() async {
      final offers = FlightSearchResult.parse(currentShapeResults()).offers;
      await pumpCard(tester, offers[1]);
      expect(find.text(en('flights.airlineUnavailable')), findsOneWidget);
      expect(find.text(en('flights.oneStop').toUpperCase()), findsOneWidget);

      await pumpCard(tester, offers[2]);
      expect(find.text(en('flights.priceUnavailable')), findsOneWidget);
      expect(
        find.text(en('flights.stops', {'n': '2'}).toUpperCase()),
        findsOneWidget,
      );
      expect(find.textContaining('{'), findsNothing);

      await tester.tap(find.byKey(const Key('flight-details-toggle')));
      await settle(tester);
      expect(find.text(en('flights.missingConnections')), findsOneWidget);
      expect(find.text(en('flights.missingPrice')), findsOneWidget);
    }, () => MockClient((_) async => http.Response('', 404)));
  });

  testWidgets('rich shape: legs, layover, +1 day and verified booking link', (
    tester,
  ) async {
    await http.runWithClient(() async {
      await pumpCard(tester, FlightOffer.parse(richOffer()));

      expect(find.text('Lufthansa'), findsOneWidget);
      expect(find.text(en('flights.outbound').toUpperCase()), findsOneWidget);
      expect(
        find.text(en('flights.returnJourney').toUpperCase()),
        findsOneWidget,
      );
      expect(find.text('15h 30m'), findsOneWidget);
      expect(find.text('+1'), findsNWidgets(2));
      // Multi-leg: no single flight number in the header.
      expect(find.textContaining('Flight LH'), findsNothing);

      await tester.tap(find.byKey(const Key('flight-details-toggle')));
      await settle(tester);

      expect(
        find.text('Layover in Munich · 1h 30m · Overnight'),
        findsOneWidget,
      );
      expect(find.textContaining('LH1301'), findsOneWidget);
      expect(find.textContaining('LH410'), findsOneWidget);
      // Code-only leg airline: the badge shows "LH"; the text is just the
      // flight number, not "LH · LH9000".
      expect(find.textContaining('LH9000'), findsOneWidget);
      expect(find.textContaining('LH · LH9000'), findsNothing);
      expect(find.text(en('flights.timesUnavailable')), findsNothing);
      // The city is not repeated when the airport name already has it.
      expect(find.text('Munich Airport'), findsOneWidget);
      expect(find.byKey(const Key('flight-booking-link')), findsOneWidget);
      expect(find.text('Continue to Lufthansa'), findsOneWidget);
      expect(find.text(en('flights.legDetailsUnavailable')), findsNothing);
    }, () => MockClient((_) async => http.Response('', 404)));
  });

  // ---------------------------------------------------------------------
  // Screen
  // ---------------------------------------------------------------------

  const prefill = {
    'origin': 'IST',
    'destination': 'LHR',
    'departDate': '2026-12-01',
    'returnDate': '2026-12-09',
    'passengers': 2,
  };

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1300, 2800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: const FlightSearchScreen(prefill: prefill),
      ),
    );
    await settle(tester);
  }

  Future<void> search(WidgetTester tester) async {
    final button = find.text(en('flights.search'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await settle(tester);
  }

  double top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;

  testWidgets('unsupported controls are hidden; prefill and search kept', (
    tester,
  ) async {
    final backend = FakeFlightBackend(() => ok(currentShapeResults()));
    await http.runWithClient(() async {
      await pumpScreen(tester);

      expect(find.text(en('flights.departDate')), findsOneWidget);
      expect(find.text(en('flights.returnDate')), findsNothing);
      expect(find.text(en('flights.passengers')), findsNothing);
      expect(find.text(en('flights.cabin')), findsNothing);
      expect(find.text(en('flights.travelDetails')), findsNothing);
      expect(find.text('2026-12-01'), findsOneWidget);

      await search(tester);

      expect(backend.requests, hasLength(1));
      final body = backend.requests.single;
      expect(body['origin'], 'IST');
      expect(body['destination'], 'LHR');
      expect(body['departDate'], '2026-12-01');
      // A hidden return date is never sent.
      expect(body.containsKey('returnDate'), isFalse);

      expect(find.byType(FlightResultCard), findsNWidgets(3));
      expect(find.text(en('flights.results', {'n': '3'})), findsOneWidget);
      expect(find.text(currentShapeResults()['disclaimer']), findsOneWidget);
    }, backend.client);
  });

  testWidgets('sorting and the direct-only filter', (tester) async {
    final backend = FakeFlightBackend(() => ok(currentShapeResults()));
    await http.runWithClient(() async {
      await pumpScreen(tester);
      await search(tester);

      final tk = find.text('TK').last;
      final pc = find.text('PC').last;
      final unnamed = find.text(en('flights.airlineUnavailable'));

      // Default: lowest price first (389.50, 512.00, then no price).
      expect(top(tester, unnamed), lessThan(top(tester, tk)));
      expect(top(tester, tk), lessThan(top(tester, pc)));

      await tester.tap(find.byKey(const Key('flight-sort-departure')));
      await settle(tester);
      // Dec 1, Dec 2, Dec 3.
      expect(top(tester, unnamed), lessThan(top(tester, pc)));
      expect(top(tester, pc), lessThan(top(tester, tk)));

      await tester.tap(find.byKey(const Key('flight-filter-direct')));
      await settle(tester);
      expect(find.byType(FlightResultCard), findsOneWidget);
      expect(
        find.text(en('flights.showingOf', {'shown': '1', 'n': '3'})),
        findsOneWidget,
      );
    }, backend.client);
  });

  testWidgets('no direct flights: message and a way back', (tester) async {
    final results = currentShapeResults();
    results['flights'] = (results['flights'] as List).sublist(1);
    final backend = FakeFlightBackend(() => ok(results));
    await http.runWithClient(() async {
      await pumpScreen(tester);
      await search(tester);
      await tester.tap(find.byKey(const Key('flight-filter-direct')));
      await settle(tester);

      expect(find.byKey(const Key('flight-no-direct-state')), findsOneWidget);
      expect(find.byType(FlightResultCard), findsNothing);
      // No contradictory "0 flights" / "0 of 2 flights shown" header.
      expect(find.text(en('flights.results', {'n': '0'})), findsNothing);
      expect(find.textContaining(' of 2 '), findsNothing);
      expect(
        find.text(en('flights.availableFlights').toUpperCase()),
        findsNothing,
      );
      // The filter stays visible and selected.
      expect(find.byKey(const Key('flight-filter-direct')), findsOneWidget);

      await tester.tap(find.text(en('flights.showAllFlights')));
      await settle(tester);
      expect(find.byType(FlightResultCard), findsNWidgets(2));
    }, backend.client);
  });

  testWidgets('empty results', (tester) async {
    final backend = FakeFlightBackend(
      () => ok({'flights': [], 'count': 0, 'disclaimer': ''}),
    );
    await http.runWithClient(() async {
      await pumpScreen(tester);
      await search(tester);
      expect(find.byKey(const Key('flight-empty-state')), findsOneWidget);
      expect(find.text(en('flights.noFlights')), findsOneWidget);
      expect(find.byKey(const Key('flight-sort-price')), findsNothing);
    }, backend.client);
  });

  testWidgets('loading skeleton, then error with a working retry', (
    tester,
  ) async {
    final backend = FakeFlightBackend(
      () => http.Response(
        jsonEncode({
          'success': false,
          'message': 'Flight search is temporarily unavailable.',
        }),
        502,
        headers: {'content-type': 'application/json'},
      ),
    );
    backend.gate = Completer<void>();
    await http.runWithClient(() async {
      await pumpScreen(tester);
      final button = find.text(en('flights.search'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('flight-results-skeleton')), findsOneWidget);

      backend.gate!.complete();
      backend.gate = null;
      await settle(tester);

      expect(find.byKey(const Key('flight-results-skeleton')), findsNothing);
      expect(find.byKey(const Key('flight-error-state')), findsOneWidget);
      // Phase 4 / H2: the localized provider message, never the backend's
      // own text.
      expect(
        find.text(FlightErrorStrings.resolve('flightError.provider', 'en')),
        findsOneWidget,
      );
      expect(
        find.text('Flight search is temporarily unavailable.'),
        findsNothing,
      );

      backend.respond = () => ok(currentShapeResults());
      final retry = find.byKey(const Key('flight-state-action'));
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await settle(tester);

      expect(backend.requests, hasLength(2));
      expect(find.byKey(const Key('flight-error-state')), findsNothing);
      expect(find.byType(FlightResultCard), findsNWidgets(3));
    }, backend.client);
  });

  testWidgets('narrow phone width lays out without overflow', (tester) async {
    final backend = FakeFlightBackend(
      () => ok({
        'flights': [richOffer(), ...currentShapeResults()['flights']],
      }),
    );
    await http.runWithClient(() async {
      tester.view.physicalSize = const Size(320, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: const FlightSearchScreen(prefill: prefill),
        ),
      );
      await settle(tester);
      await search(tester);
      final toggle = find.byKey(const Key('flight-details-toggle')).first;
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(FlightResultCard), findsNWidgets(4));
    }, backend.client);
  });

  // ---------------------------------------------------------------------
  // QA pass additions
  // ---------------------------------------------------------------------

  testWidgets('French app locale formats flight dates and times in French', (
    tester,
  ) async {
    await http.runWithClient(() async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          locale: const Locale('fr'),
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Scaffold(
            body: SingleChildScrollView(
              child: FlightResultCard(offer: FlightOffer.parse(richOffer())),
            ),
          ),
        ),
      );
      await settle(tester);
      // The real app path: date symbols come from the delegates, so the
      // language-neutral fallback is not used.
      expect(find.text('mar. 1 déc.'), findsOneWidget);
      expect(find.text('22:10'), findsOneWidget);
      expect(find.text('Tue, Dec 1'), findsNothing);
    }, () => MockClient((_) async => http.Response('', 404)));
  });

  testWidgets('desktop width: the price sits at the right edge of the card', (
    tester,
  ) async {
    await http.runWithClient(() async {
      tester.view.physicalSize = const Size(1280, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final offers = FlightSearchResult.parse(currentShapeResults()).offers;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Column(
              children: [
                FlightResultCard(offer: offers[0]),
                FlightResultCard(offer: offers[2]),
              ],
            ),
          ),
        ),
      );
      await settle(tester);
      final cardRight = tester
          .getTopRight(find.byType(FlightResultCard).first)
          .dx;
      final priceRight = tester.getTopRight(find.text(r'$512.00')).dx;
      // Card padding is 20; the price ends at the content edge.
      expect(cardRight - priceRight, lessThan(24));
      final naRight = tester
          .getTopRight(find.text(en('flights.priceUnavailable')))
          .dx;
      expect(cardRight - naRight, lessThan(24));
    }, () => MockClient((_) async => http.Response('', 404)));
  });

  testWidgets('itinerary "Search flights" still pre-fills the flight search', (
    tester,
  ) async {
    final backend = FakeFlightBackend(() => ok(currentShapeResults()));
    await http.runWithClient(() async {
      tester.view.physicalSize = const Size(1300, 2800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // Real trips have no origin field, and their destination is the
      // catalogue's "City, Country" (Phase 4 / H1).
      final trip = {
        ...sampleTripJson,
        'destination': 'London, United Kingdom',
        'startDate': '2026-12-05',
        'endDate': '2026-12-09',
        'travelers': 2,
      };
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          // The real route builder for /travel/flights.
          routes: {
            AppRoutes.travelFlights: AppRoutes.routes[AppRoutes.travelFlights]!,
          },
          home: ItineraryScreen(tripData: trip),
        ),
      );
      await settle(tester);

      final open = find.widgetWithText(FilledButton, en('flights.search'));
      await tester.ensureVisible(open);
      await tester.tap(open);
      await settle(tester);

      expect(find.byType(FlightSearchScreen), findsOneWidget);
      // Only the city is pre-filled: the backend lookup cannot resolve a
      // trailing ", Country". There is no origin to pre-fill.
      expect(find.text('London'), findsOneWidget);
      expect(find.text('London, United Kingdom'), findsNothing);
      // The user types the origin, as for any search.
      await tester.enterText(
        find.byType(TextFormField).first,
        'Istanbul',
      );
      expect(find.text('2026-12-05'), findsOneWidget);
      // Return date is pre-filled into state but hidden.
      expect(find.text('2026-12-09'), findsNothing);

      await search(tester);
      final body = backend.requests.single;
      expect(body['origin'], 'ISTANBUL');
      expect(body['destination'], 'LONDON');
      expect(body['departDate'], '2026-12-05');
      expect(body['passengers'], 2);
      expect(body.containsKey('returnDate'), isFalse);
      expect(find.byType(FlightResultCard), findsNWidgets(3));
    }, backend.client);
  });

  testWidgets('only the missing time is named', (tester) async {
    await http.runWithClient(() async {
      final json = richOffer();
      // No segments, so the missing journey arrival cannot be taken from
      // a last segment and stays unavailable.
      final out = Map<String, dynamic>.from(json['segments'][0] as Map)
        ..['arrivalTime'] = ''
        ..remove('legs');
      json['segments'] = [out];
      await pumpCard(tester, FlightOffer.parse(json));
      expect(find.text(en('flights.arrivalTimeUnavailable')), findsOneWidget);
      expect(find.text(en('flights.timesUnavailable')), findsNothing);
      expect(find.textContaining('10:10'), findsOneWidget);
    }, () => MockClient((_) async => http.Response('', 404)));
  });

  group('card prices with the real currency preferences', () {
    http.Response rates(Map<String, num> table) => http.Response(
      jsonEncode({'base': 'USD', 'rates': table}),
      200,
      headers: {'content-type': 'application/json'},
    );

    Future<void> loadRates(http.Response response) => http.runWithClient(
      () => AppPreferences.instance.ensureRates(force: true),
      () => MockClient((_) async => response),
    );

    tearDown(() async {
      await AppPreferences.instance.setCurrency('USD');
    });

    testWidgets('converted into the preferred currency when rates exist', (
      tester,
    ) async {
      await AppPreferences.instance.setCurrency('EUR');
      await loadRates(rates({'USD': 1, 'EUR': 0.9, 'GBP': 0.8}));
      expect(AppPreferences.instance.canConvert('USD'), isTrue);
      await http.runWithClient(() async {
        final offer = FlightSearchResult.parse(currentShapeResults()).offers[0];
        await pumpCard(tester, offer);
        expect(find.text('€460.80'), findsOneWidget); // 512 USD x 0.9
        expect(find.textContaining('USD'), findsNothing);
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('missing rate: original amount in its own currency', (
      tester,
    ) async {
      await AppPreferences.instance.setCurrency('EUR');
      // The table has no EUR rate.
      await loadRates(rates({'USD': 1, 'GBP': 0.8}));
      expect(AppPreferences.instance.canConvert('USD'), isFalse);
      await http.runWithClient(() async {
        await pumpCard(tester, FlightOffer.parse(longPriceOffer()));
        expect(find.text(r'$12,345.67 USD'), findsOneWidget);
        expect(find.textContaining('€'), findsNothing);
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('GBP preference converts with grouping', (tester) async {
      await AppPreferences.instance.setCurrency('GBP');
      await loadRates(rates({'USD': 1, 'EUR': 0.9, 'GBP': 0.8}));
      await http.runWithClient(() async {
        await pumpCard(tester, FlightOffer.parse(longPriceOffer()));
        expect(find.text('£9,876.54'), findsOneWidget); // 12345.67 x 0.8
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('price sorting is unchanged by the display formatter', (
      tester,
    ) async {
      await AppPreferences.instance.setCurrency('EUR');
      await loadRates(rates({'USD': 1, 'GBP': 0.8}));
      final offers = FlightSearchResult.parse(currentShapeResults()).offers;
      final sorted = sortAndFilterFlights(
        offers,
        sort: FlightSort.price,
        priceInCommonCurrency: (p) =>
            AppPreferences.instance.convert(p.amount, from: p.currency),
      );
      expect(sorted.map((o) => o.id).first, '-2026-12-01');
      expect(sorted.last.price, isNull); // price unavailable stays last
    });
  });

  testWidgets('airport change: both codes, no layover label or duration', (
    tester,
  ) async {
    await http.runWithClient(() async {
      await pumpCard(tester, FlightOffer.parse(airportChangeOffer()));
      await tester.tap(find.byKey(const Key('flight-details-toggle')));
      await settle(tester);

      expect(find.byKey(const Key('flight-airport-change')), findsOneWidget);
      expect(find.text('Airport change: LHR → LGW'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Airport change from LHR to LGW'),
        findsOneWidget,
      );
      // Not a normal layover, and no 14:00 -> 16:00 "2h" wait.
      expect(find.textContaining('Layover'), findsNothing);
      expect(find.textContaining('2h'), findsNothing);
      expect(find.textContaining('Overnight'), findsNothing);
    }, () => MockClient((_) async => http.Response('', 404)));
  });

  // ---------------------------------------------------------------------
  // Steps 2-3: expanded details (journey sections + missing list)
  // ---------------------------------------------------------------------

  group('expanded details', () {
    final missing = find.byKey(const Key('flight-missing-details'));
    final facts = find.byKey(const Key('flight-journey-facts'));
    Finder inMissing(String text) =>
        find.descendant(of: missing, matching: find.text(text));
    Finder inFacts(String text) =>
        find.descendant(of: facts, matching: find.text(text));
    Finder anywhere(String part) => find.textContaining(part);

    Future<void> expand(WidgetTester tester, Map<String, dynamic> json) async {
      await pumpCard(tester, FlightOffer.parse(json));
      await tester.tap(find.byKey(const Key('flight-details-toggle')));
      await settle(tester);
    }

    const missingKeys = [
      'flights.missingTimes',
      'flights.missingDepartureTime',
      'flights.missingArrivalTime',
      'flights.missingDuration',
      'flights.missingAirline',
      'flights.missingFlightNumber',
      'flights.missingStops',
      'flights.missingConnections',
      'flights.missingLegDetails',
      'flights.missingPrice',
    ];
    void expectMissing(Set<String> keys) {
      for (final k in missingKeys) {
        expect(
          inMissing(en(k)),
          keys.contains(k) ? findsOneWidget : findsNothing,
          reason: k,
        );
      }
    }

    /// Summary information must not be repeated in the expanded part.
    void expectNoSummaryRepeats() {
      for (final label in [
        'Stops:',
        'Price:',
        'Airline:',
        'Departs:',
        'Arrives:',
        'Travel time:',
      ]) {
        expect(anywhere(label), findsNothing, reason: label);
      }
    }

    testWidgets('current response, direct fare with code-only airline', (
      tester,
    ) async {
      await http.runWithClient(() async {
        final json = (currentShapeResults()['flights'] as List)[0];
        await expand(tester, Map<String, dynamic>.from(json as Map));
        // Only what the summary lacks: the full date with year.
        expect(inFacts('Date: Thursday, December 3, 2026'), findsOneWidget);
        expect(anywhere('Route:'), findsNothing); // no airport names sent
        expectNoSummaryRepeats();
        expect(
          inMissing(en('flights.notInResults').toUpperCase()),
          findsOneWidget,
        );
        // Airline IS known (TK) and the flight is direct: not listed.
        expectMissing({
          'flights.missingTimes',
          'flights.missingDuration',
          'flights.missingFlightNumber',
        });
        expect(find.byType(RouteTimeline), findsNothing);
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('current response, connecting fare without airline', (
      tester,
    ) async {
      await http.runWithClient(() async {
        final json = (currentShapeResults()['flights'] as List)[1];
        await expand(tester, Map<String, dynamic>.from(json as Map));
        expectNoSummaryRepeats();
        expectMissing({
          'flights.missingTimes',
          'flights.missingDuration',
          'flights.missingAirline',
          'flights.missingFlightNumber',
          'flights.missingConnections',
          'flights.missingLegDetails',
        });
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('partial details, everything known: no missing section', (
      tester,
    ) async {
      await http.runWithClient(() async {
        await expand(tester, partialDirectOffer());
        expect(inFacts('Date: Friday, December 4, 2026'), findsOneWidget);
        expect(missing, findsNothing);
        expectNoSummaryRepeats();
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('airport names, when sent, are added to the facts', (
      tester,
    ) async {
      await http.runWithClient(() async {
        final json = partialDirectOffer();
        final seg = Map<String, dynamic>.from((json['segments'] as List)[0]);
        seg['departureAirport'] = {
          'code': 'AEP',
          'name': 'Aeroparque Jorge Newbery',
          'city': 'Buenos Aires',
        };
        json['segments'] = [seg];
        await expand(tester, json);
        expect(
          inFacts('Route: Aeroparque Jorge Newbery (AEP) → Montevideo (MVD)'),
          findsOneWidget,
        );
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('partial details: times known, connections and number not', (
      tester,
    ) async {
      await http.runWithClient(() async {
        await expand(tester, partialConnectingOffer());
        expectMissing({
          'flights.missingDuration',
          'flights.missingFlightNumber',
          'flights.missingConnections',
          'flights.missingLegDetails',
        });
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('unknown stop count is reported, never shown as direct', (
      tester,
    ) async {
      await http.runWithClient(() async {
        final json = Map<String, dynamic>.from(
          (currentShapeResults()['flights'] as List)[0] as Map,
        );
        final seg = Map<String, dynamic>.from((json['segments'] as List)[0])
          ..remove('stops');
        json['segments'] = [seg];
        await expand(tester, json);
        expect(find.text(en('flights.direct').toUpperCase()), findsNothing);
        expect(inMissing(en('flights.missingStops')), findsOneWidget);
        expect(inMissing(en('flights.missingConnections')), findsOneWidget);
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('complete segments: timelines, no missing list, labels once', (
      tester,
    ) async {
      await http.runWithClient(() async {
        await expand(tester, richOffer());
        expect(missing, findsNothing);
        expect(facts, findsNothing);
        expect(find.byType(RouteTimeline), findsNWidgets(2));
        expect(find.textContaining('Overnight'), findsOneWidget);
        // Each direction is named exactly once, also when expanded.
        expect(find.text(en('flights.outbound').toUpperCase()), findsOneWidget);
        expect(
          find.text(en('flights.returnJourney').toUpperCase()),
          findsOneWidget,
        );
        // Each timeline sits under its own direction label.
        final ret = tester
            .getTopLeft(find.text(en('flights.returnJourney').toUpperCase()))
            .dy;
        final timelines = find.byType(RouteTimeline);
        expect(tester.getTopLeft(timelines.at(0)).dy, lessThan(ret));
        expect(tester.getTopLeft(timelines.at(1)).dy, greaterThan(ret));
        expect(find.byKey(const Key('flight-booking-link')), findsOneWidget);
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('airport change still shown with segments', (tester) async {
      await http.runWithClient(() async {
        await expand(tester, airportChangeOffer());
        expect(missing, findsNothing);
        expect(find.text('Airport change: LHR → LGW'), findsOneWidget);
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('mixed round trip: each journey keeps its own context', (
      tester,
    ) async {
      await http.runWithClient(() async {
        await expand(tester, mixedOffer());
        expect(find.text(en('flights.outbound').toUpperCase()), findsOneWidget);
        expect(
          find.text(en('flights.returnJourney').toUpperCase()),
          findsOneWidget,
        );
        expect(find.byType(RouteTimeline), findsOneWidget);
        // Return facts sit under the RETURN label; the timeline above it.
        final ret = tester
            .getTopLeft(find.text(en('flights.returnJourney').toUpperCase()))
            .dy;
        expect(tester.getTopLeft(find.byType(RouteTimeline)).dy, lessThan(ret));
        expect(inFacts('Date: Thursday, December 10, 2026'), findsOneWidget);
        expect(tester.getTopLeft(facts).dy, greaterThan(ret));
        expectMissing({'flights.missingFlightNumber'});
        expect(find.byKey(const Key('flight-booking-link')), findsOneWidget);
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('collapsing hides every expanded section', (tester) async {
      await http.runWithClient(() async {
        await expand(tester, mixedOffer());
        await tester.tap(find.byKey(const Key('flight-details-toggle')));
        await settle(tester);
        expect(find.byType(RouteTimeline), findsNothing);
        expect(facts, findsNothing);
        expect(missing, findsNothing);
        expect(find.byKey(const Key('flight-booking-link')), findsNothing);
      }, () => MockClient((_) async => http.Response('', 404)));
    });
  });

  testWidgets('derived journey times: summary, details and labels agree', (
    tester,
  ) async {
    await http.runWithClient(() async {
      // The journey sends no times; its segments do.
      await pumpCard(tester, FlightOffer.parse(airportChangeOffer()));
      expect(find.textContaining('10:00'), findsOneWidget);
      expect(find.textContaining('5:30'), findsOneWidget);
      expect(find.text(en('flights.timesUnavailable')), findsNothing);
      expect(find.text(en('flights.departureTimeUnavailable')), findsNothing);
      expect(find.text(en('flights.arrivalTimeUnavailable')), findsNothing);

      await tester.tap(find.byKey(const Key('flight-details-toggle')));
      await settle(tester);
      // Summary and timeline show the same first departure / last arrival.
      expect(find.textContaining('10:00'), findsNWidgets(2));
      expect(find.textContaining('5:30'), findsNWidgets(2));
    }, () => MockClient((_) async => http.Response('', 404)));
  });

  // Step 7 QA fix: a long price on a narrow card moved to its own line
  // instead of shrinking to ~10 px.
  testWidgets('long price on a narrow card: own line, full size', (
    tester,
  ) async {
    await http.runWithClient(() async {
      final json = longPriceOffer()
        ..['price'] = {'amount': 12345.67, 'currency': 'EUR'};
      // No exchange rates in tests: "€12,345.67 EUR" (original currency).
      Future<void> at(double width) async {
        tester.view.physicalSize = Size(width, 1600);
        tester.view.devicePixelRatio = 1;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: FlightResultCard(offer: FlightOffer.parse(json)),
              ),
            ),
          ),
        );
        await settle(tester);
      }

      addTearDown(tester.view.reset);
      await at(320);
      expect(find.byKey(const Key('flight-header-stacked')), findsOneWidget);
      final price = find.textContaining('12,345.67');
      // (Near) full size. The test font draws every glyph a full em wide,
      // so it may still shave a few percent here; real fonts are narrower.
      expect(
        tester.getRect(price).height,
        greaterThanOrEqualTo(0.9 * tester.getSize(price).height),
      );
      expect(tester.takeException(), isNull);

      await at(1280);
      expect(find.byKey(const Key('flight-header-stacked')), findsNothing);
    }, () => MockClient((_) async => http.Response('', 404)));
  });

  // Step 7 QA fixes, German at 320 px: summary duration and stops label were
  // cut off with "...", and "Fluggesellschaft nicht verfügbar" broke
  // mid-word beside the price.
  group('German at 320 px', () {
    Future<void> pumpDe(WidgetTester tester, Map<String, dynamic> json) async {
      await AppPreferences.instance.setLanguage('de');
      addTearDown(() => AppPreferences.instance.setLanguage('en'));
      tester.view.physicalSize = const Size(320, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          locale: const Locale('de'),
          supportedLocales: const [Locale('en'), Locale('de')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: FlightResultCard(offer: FlightOffer.parse(json)),
            ),
          ),
        ),
      );
      await settle(tester);
    }

    bool cutOff(WidgetTester tester, Finder f) {
      final p = tester.renderObject<RenderParagraph>(
        find.descendant(of: f, matching: find.byType(RichText)).first,
      );
      return p.didExceedMaxLines;
    }

    testWidgets('summary durations wrap, never "..."', (tester) async {
      await http.runWithClient(() async {
        await pumpDe(tester, richOffer());
        final durations = find.byKey(const Key('flight-summary-duration'));
        expect(durations, findsNWidgets(2));
        expect(tester.widget<Text>(durations.first).data, '15 Std. 30 Min.');
        expect(tester.widget<Text>(durations.first).maxLines, isNull);
        expect(cutOff(tester, durations.first), isFalse);
        expect(tester.takeException(), isNull);
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('stops label scales down, never "..."', (tester) async {
      await http.runWithClient(() async {
        await pumpDe(
          tester,
          Map<String, dynamic>.from(
            (currentShapeResults()['flights'] as List)[2] as Map,
          ),
        );
        final label = find.byKey(const Key('flight-stops-label'));
        expect(tester.widget<Text>(label).data, '2 STOPPS');
        expect(tester.widget<Text>(label).overflow, isNull);
        expect(cutOff(tester, label), isFalse);
      }, () => MockClient((_) async => http.Response('', 404)));
    });

    testWidgets('a long single word in the airline label moves the price '
        'to its own line', (tester) async {
      await http.runWithClient(() async {
        await pumpDe(
          tester,
          Map<String, dynamic>.from(
            (currentShapeResults()['flights'] as List)[1] as Map,
          ),
        );
        expect(find.text('Fluggesellschaft nicht verfügbar'), findsOneWidget);
        expect(find.byKey(const Key('flight-header-stacked')), findsOneWidget);
      }, () => MockClient((_) async => http.Response('', 404)));
    });
  });
}
