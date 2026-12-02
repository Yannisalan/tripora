import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/routes/app_routes.dart';
import 'package:frontend/screens/itinerary/itinerary_screen.dart';
import 'package:frontend/screens/travel/flight_search_screen.dart';

import 'support/probe_harness.dart';

/// Phase 4 / H1: the itinerary's "Search flights" pre-fills a destination
/// the backend can actually resolve.
///
/// The fake backend applies the real lookup rule from
/// backend/services/travelpayouts_service.py (resolve_city_to_iata):
/// - a value of up to 3 letters is used as a code;
/// - otherwise a place is accepted only if its name equals the value or
///   contains it (case-insensitive); anything else is a 400 with the
///   backend's message.
/// The place names are the ones the lookup returns for these cities. A
/// "City, Country" value matches none of them, so the old behaviour is
/// rejected here exactly as in production.
void main() {
  String en(String key) => AppLocalizations.resolve(key, 'en');

  const lookupNames = {
    'rio de janeiro': 'RIO',
    'paris': 'PAR',
    'new delhi': 'DEL',
    'new york': 'NYC',
    'são paulo': 'SAO',
    'london': 'LON',
    'istanbul': 'IST',
  };

  /// Same rule as resolve_city_to_iata; null means "not found".
  String? resolve(String value) {
    final text = value.trim();
    if (text.isEmpty) return null;
    if (text.length <= 3 && RegExp(r'^[A-Za-z]+$').hasMatch(text)) {
      return text.toUpperCase();
    }
    final needle = text.toLowerCase();
    String? best;
    for (final entry in lookupNames.entries) {
      if (entry.key == needle) return entry.value;
      if (best == null && entry.key.contains(needle)) best = entry.value;
    }
    return best;
  }

  late List<Map<String, dynamic>> searches;
  late List<String> rejected;

  http.Client backend() => MockClient((request) async {
        if (request.url.path != '/api/travel/flights/search') {
          return http.Response('{}', 404);
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        searches.add(body);
        final origin = resolve('${body['origin'] ?? ''}');
        final destination = resolve('${body['destination'] ?? ''}');
        if (origin == null || destination == null) {
          rejected.add('${body['destination']}');
          return http.Response(
            jsonEncode({
              'success': false,
              'message': 'Could not find that location. Check the spelling '
                  'or enter its airport code.',
            }),
            400,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({
            'success': true,
            'results': {'flights': <Object>[], 'count': 0},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    searches = [];
    rejected = [];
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
  // The fake backend is not "accept everything"
  // ------------------------------------------------------------------

  test('the fake lookup rejects "City, Country" like the backend', () {
    expect(resolve('RIO DE JANEIRO, BRAZIL'), isNull);
    expect(resolve('PARIS, FRANCE'), isNull);
    expect(resolve('SÃO PAULO, BRAZIL'), isNull);
    expect(resolve('RIO DE JANEIRO'), 'RIO');
    expect(resolve('SÃO PAULO'), 'SAO');
    expect(resolve('jfk'), 'JFK');
  });

  // ------------------------------------------------------------------
  // Normalization rule (unit)
  // ------------------------------------------------------------------

  group('flightSearchDestination', () {
    const cases = {
      'Rio de Janeiro, Brazil': 'Rio de Janeiro', // catalogue entry
      'Paris, France': 'Paris', // catalogue entry
      'New Delhi, India': 'New Delhi', // free text
      'New York, United States': 'New York', // catalogue entry
      'São Paulo, Brazil': 'São Paulo', // free text, accent
      'London': 'London', // no comma: unchanged
      '  Lisbon  ': 'Lisbon', // trimmed
      'Kyoto ,  Japan': 'Kyoto', // spaces around the comma
      'rio de janeiro, brazil': 'Rio de Janeiro', // catalogue, any case
      'Washington, D.C., United States': 'Washington', // first comma
      '': '',
      '   ': '',
    };
    for (final entry in cases.entries) {
      test('"${entry.key}" -> "${entry.value}"', () {
        expect(flightSearchDestination(entry.key), entry.value);
      });
    }

    test('null gives no destination', () {
      expect(flightSearchDestination(null), '');
    });
  });

  // ------------------------------------------------------------------
  // Itinerary -> flight search -> exact request body
  // ------------------------------------------------------------------

  Future<void> openFromItinerary(
    WidgetTester tester,
    Object? destination,
  ) async {
    tester.view.physicalSize = const Size(1300, 2800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trip = Map<String, dynamic>.from(sampleTripJson);
    if (destination == null) {
      trip.remove('destination');
    } else {
      trip['destination'] = destination;
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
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
  }

  /// Origin and destination fields of the flight form, in order.
  Finder field(int index) => find.byType(TextFormField).at(index);

  String fieldText(WidgetTester tester, int index) =>
      tester.widget<TextFormField>(field(index)).controller!.text;

  Future<void> typeOriginAndSearch(WidgetTester tester) async {
    // Real trips have no origin: the user types one.
    await tester.enterText(field(0), 'Istanbul');
    final button = find.descendant(
      of: find.byType(FlightSearchScreen),
      matching: find.text(en('flights.search')),
    );
    await tester.ensureVisible(button);
    await tester.tap(button);
    await settle(tester);
  }

  const expected = {
    'Rio de Janeiro, Brazil': 'RIO DE JANEIRO',
    'Paris, France': 'PARIS',
    'New Delhi, India': 'NEW DELHI',
    'New York, United States': 'NEW YORK',
    'São Paulo, Brazil': 'SÃO PAULO',
    'London': 'LONDON',
    'Rio de Janeiro ,   Brazil': 'RIO DE JANEIRO',
  };

  for (final entry in expected.entries) {
    testWidgets('"${entry.key}" is searched as ${entry.value} and resolves',
        (tester) async {
      await http.runWithClient(() async {
        await openFromItinerary(tester, entry.key);
        expect(fieldText(tester, 1), isNot(contains(',')));
        await typeOriginAndSearch(tester);

        expect(searches, hasLength(1));
        final body = searches.single;
        expect(body['destination'], entry.value);
        expect(body['origin'], 'ISTANBUL');
        // Other prefill values unchanged.
        expect(body['departDate'], sampleTripJson['startDate']);
        expect(body['passengers'], sampleTripJson['travelers']);
        expect(body.containsKey('returnDate'), isFalse);

        expect(rejected, isEmpty);
        expect(find.byKey(const Key('flight-error-state')), findsNothing);
        expect(find.byKey(const Key('flight-empty-state')), findsOneWidget);
      }, backend);
    });
  }

  for (final blank in <Object?>['', '   ', null]) {
    testWidgets('destination ${blank == null ? 'missing' : '"$blank"'}: no '
        'prefill and never the "Your Destination" placeholder',
        (tester) async {
      await http.runWithClient(() async {
        await openFromItinerary(tester, blank);

        expect(fieldText(tester, 1), isEmpty);
        expect(
          find.descendant(
            of: find.byType(FlightSearchScreen),
            matching: find.text(en('it.defaultDestination')),
          ),
          findsNothing,
        );

        // The form asks for a destination; nothing is sent.
        await typeOriginAndSearch(tester);
        expect(searches, isEmpty);
        expect(find.text(en('flights.locationRequired')), findsOneWidget);
      }, backend);
    });
  }
}
