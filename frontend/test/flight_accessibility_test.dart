// Step 4: screen-reader semantics and announcements for flight results.
// Uses Flutter's semantics tree (getSemantics / containsSemantics /
// bySemanticsLabel / takeAnnouncements), not only visible text.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/l10n/flight_error_strings.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/models/flight_offer.dart';
import 'package:frontend/screens/travel/flight_search_screen.dart';
import 'package:frontend/widgets/flights/flight_result_card.dart';

import 'fixtures/flight_fixtures.dart';
import 'support/probe_harness.dart' show settle;

String en(String key, [Map<String, String> params = const {}]) =>
    AppLocalizations.resolve(key, 'en', params: params);

/// intl puts no-break spaces before AM/PM; compare with plain spaces.
String plain(String s) => s.replaceAll(RegExp('[  ]'), ' ');

http.Client noNetwork() => MockClient((_) async => http.Response('', 404));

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

  Future<void> pumpCard(WidgetTester tester, FlightOffer offer) async {
    tester.view.physicalSize = const Size(900, 2000);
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

  String summaryOf(WidgetTester tester) => plain(
    tester.getSemantics(find.byKey(const Key('flight-card-summary'))).label,
  );

  FlightOffer current(int i) =>
      FlightSearchResult.parse(currentShapeResults()).offers[i];

  // -------------------------------------------------------------------------
  // 1. Card summary
  // -------------------------------------------------------------------------

  group('card summary', () {
    testWidgets('code-only airline, date only, direct', (tester) async {
      final handle = tester.ensureSemantics();
      await http.runWithClient(() async {
        await pumpCard(tester, current(0));
        expect(
          summaryOf(tester),
          r'Airline TK, IST to LHR, departs Thursday, December 3, 2026, '
          r'Direct, $512.00',
        );
      }, noNetwork);
      handle.dispose();
    });

    testWidgets('missing airline and times are not announced as facts', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await http.runWithClient(() async {
        await pumpCard(tester, current(1));
        final s = summaryOf(tester);
        expect(
          s,
          r'IST to LHR, departs Tuesday, December 1, 2026, 1 stop, $389.50',
        );
        expect(s, isNot(contains('Airline')));
        expect(s, isNot(contains('arrives')));
        expect(s, isNot(contains('travel time')));
      }, noNetwork);
      handle.dispose();
    });

    testWidgets('missing price is stated as unavailable', (tester) async {
      final handle = tester.ensureSemantics();
      await http.runWithClient(() async {
        await pumpCard(tester, current(2));
        expect(summaryOf(tester), endsWith(en('flights.priceUnavailable')));
      }, noNetwork);
      handle.dispose();
    });

    testWidgets('round trip with full details', (tester) async {
      final handle = tester.ensureSemantics();
      await http.runWithClient(() async {
        await pumpCard(tester, FlightOffer.parse(richOffer()));
        expect(
          summaryOf(tester),
          'Lufthansa, '
          'Outbound, Istanbul (IST) to New York (JFK), '
          'departs Tuesday, December 1, 2026 at 10:10 PM, '
          'arrives Wednesday, December 2, 2026 at 9:40 AM, '
          '1 stop, travel time 15h 30m, '
          'Return, New York (JFK) to Istanbul (IST), '
          'departs Thursday, December 10, 2026 at 6:00 PM, '
          'arrives Friday, December 11, 2026 at 11:00 AM, '
          'Direct, travel time 10h, '
          '€742.30 EUR',
        );
      }, noNetwork);
      handle.dispose();
    });

    testWidgets('summary parts are not read again as separate nodes', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await http.runWithClient(() async {
        await pumpCard(tester, FlightOffer.parse(richOffer()));
        for (final text in [
          'Lufthansa',
          'LH',
          'IST',
          'JFK',
          'New York',
          '1 STOP',
          'DIRECT',
          'OUTBOUND',
          'RETURN',
          '15h 30m',
          '+1',
        ]) {
          expect(find.bySemanticsLabel(text), findsNothing, reason: text);
        }
        expect(
          find.bySemanticsLabel(RegExp('Lufthansa')),
          findsOneWidget, // only the summary
        );
      }, noNetwork);
      handle.dispose();
    });
  });

  // -------------------------------------------------------------------------
  // 2. Expand / collapse
  // -------------------------------------------------------------------------

  testWidgets('toggle exposes expanded state, label and hint', (tester) async {
    final handle = tester.ensureSemantics();
    await http.runWithClient(() async {
      await pumpCard(tester, FlightOffer.parse(richOffer()));
      final toggle = find.byKey(const Key('flight-details-toggle'));

      expect(
        tester.getSemantics(toggle),
        isSemantics(
          label: en('flights.showDetails'),
          hint: en('flights.a11yShowHint'),
          isButton: true,
          hasExpandedState: true,
          isExpanded: false,
          hasTapAction: true,
          isEnabled: true,
        ),
      );
      // Collapsed content is not in the semantics tree.
      expect(find.bySemanticsLabel(RegExp('Layover')), findsNothing);
      expect(find.bySemanticsLabel(RegExp('Continue to')), findsNothing);

      await tester.tap(toggle);
      await settle(tester);

      expect(
        tester.getSemantics(toggle),
        isSemantics(
          label: en('flights.hideDetails'),
          hint: en('flights.a11yHideHint'),
          hasExpandedState: true,
          isExpanded: true,
        ),
      );
      expect(find.bySemanticsLabel(RegExp('Layover')), findsOneWidget);

      await tester.tap(toggle);
      await settle(tester);
      expect(find.bySemanticsLabel(RegExp('Layover')), findsNothing);
    }, noNetwork);
    handle.dispose();
  });

  // -------------------------------------------------------------------------
  // 5. Booking link and expanded-row labels
  // -------------------------------------------------------------------------

  testWidgets('booking link: label and "opens externally" hint', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await http.runWithClient(() async {
      await pumpCard(tester, FlightOffer.parse(richOffer()));
      await tester.tap(find.byKey(const Key('flight-details-toggle')));
      await settle(tester);
      expect(
        tester.getSemantics(find.byKey(const Key('flight-booking-link'))),
        isSemantics(
          // Step 6: the destination domain is read after the title.
          label: 'Continue to Lufthansa\nexample-airline.test',
          hint: en('flights.a11yOpensExternal'),
          isButton: true,
          hasTapAction: true,
        ),
      );
    }, noNetwork);
    handle.dispose();
  });

  testWidgets('flight, layover and airport-change rows read as one phrase', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await http.runWithClient(() async {
      await pumpCard(tester, FlightOffer.parse(richOffer()));
      await tester.tap(find.byKey(const Key('flight-details-toggle')));
      await settle(tester);
      expect(
        find.bySemanticsLabel('Lufthansa, LH1301, Flight time 3h 45m'),
        findsOneWidget,
      );
      // Code-only airline on a leg is named, not just "LH".
      expect(
        find.bySemanticsLabel('Airline LH, LH9000, Flight time 10h'),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel('Layover in Munich, 1h 30m, Overnight'),
        findsOneWidget,
      );
      // No separate node for the leg badge.
      expect(find.bySemanticsLabel('Airline LH'), findsNothing);
    }, noNetwork);
    handle.dispose();
  });

  testWidgets('airport change reads as one understandable phrase', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await http.runWithClient(() async {
      await pumpCard(tester, FlightOffer.parse(airportChangeOffer()));
      await tester.tap(find.byKey(const Key('flight-details-toggle')));
      await settle(tester);
      expect(
        find.bySemanticsLabel('Airport change from LHR to LGW'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel(RegExp('Layover')), findsNothing);
    }, noNetwork);
    handle.dispose();
  });

  // -------------------------------------------------------------------------
  // 3-4. Screen: sort/filter semantics and announcements
  // -------------------------------------------------------------------------

  group('search screen', () {
    late Map<String, dynamic> Function() respondWith;
    var status = 200;
    Completer<void>? gate;

    http.Client backend() => MockClient((request) async {
      if (request.url.path == '/api/travel/flights/search') {
        if (gate != null) await gate!.future;
        final body = status == 200
            ? {'success': true, 'results': respondWith()}
            : {'success': false, 'message': 'Provider unavailable.'};
        return http.Response(
          jsonEncode(body),
          status,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 404);
    });

    setUp(() {
      respondWith = currentShapeResults;
      status = 200;
      gate = null;
    });

    Future<void> pumpAndSearch(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1300, 2800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const FlightSearchScreen(
            prefill: {
              'origin': 'IST',
              'destination': 'LHR',
              'departDate': '2026-12-01',
            },
          ),
        ),
      );
      await settle(tester);
      tester.takeAnnouncements(); // ignore anything from start-up
      final button = find.text(en('flights.search'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await settle(tester);
    }

    List<String> announced(WidgetTester tester) => [
      for (final a in tester.takeAnnouncements()) a.message,
    ];

    testWidgets('sort options are a single-choice group', (tester) async {
      final handle = tester.ensureSemantics();
      await http.runWithClient(() async {
        await pumpAndSearch(tester);
        final price = find.byKey(const Key('flight-sort-price'));
        final dep = find.byKey(const Key('flight-sort-departure'));

        expect(
          tester.getSemantics(price),
          isSemantics(
            label: en('flights.sortPrice'),
            isInMutuallyExclusiveGroup: true,
            hasCheckedState: true,
            isChecked: true,
            hasTapAction: true,
            isButton: false, // not a plain button / checkbox chip
          ),
        );
        expect(
          tester.getSemantics(dep),
          isSemantics(
            label: en('flights.sortDeparture'),
            isInMutuallyExclusiveGroup: true,
            hasCheckedState: true,
            isChecked: false,
          ),
        );

        // Activate through the semantics tap action, as a screen reader
        // would.
        final node = tester.getSemantics(dep);
        node.owner!.performAction(node.id, SemanticsAction.tap);
        await settle(tester);
        expect(tester.getSemantics(dep), isSemantics(isChecked: true));
        expect(tester.getSemantics(price), isSemantics(isChecked: false));
      }, backend);
      handle.dispose();
    });

    testWidgets('direct filter exposes checked / not checked', (tester) async {
      final handle = tester.ensureSemantics();
      await http.runWithClient(() async {
        await pumpAndSearch(tester);
        final filter = find.byKey(const Key('flight-filter-direct'));
        expect(
          tester.getSemantics(filter),
          isSemantics(
            label: en('flights.directOnly'),
            hasCheckedState: true,
            isChecked: false,
            isInMutuallyExclusiveGroup: false,
            hasTapAction: true,
          ),
        );
        await tester.tap(filter);
        await settle(tester);
        expect(
          tester.getSemantics(filter),
          isSemantics(hasCheckedState: true, isChecked: true),
        );
      }, backend);
      handle.dispose();
    });

    testWidgets('one announcement per change, never per card', (tester) async {
      final handle = tester.ensureSemantics();
      await http.runWithClient(() async {
        await pumpAndSearch(tester);
        expect(announced(tester), [
          en('flights.a11yFoundMany', {'n': '3'}),
        ]);

        await tester.tap(find.byKey(const Key('flight-sort-departure')));
        await settle(tester);
        expect(announced(tester), [
          en('flights.a11ySortedBy', {'option': en('flights.sortDeparture')}),
        ]);

        // Re-selecting the current sort says nothing.
        await tester.tap(find.byKey(const Key('flight-sort-departure')));
        await settle(tester);
        expect(announced(tester), isEmpty);

        await tester.tap(find.byKey(const Key('flight-filter-direct')));
        await settle(tester);
        expect(announced(tester), [
          en('flights.showingOf', {'shown': '1', 'n': '3'}),
        ]);

        await tester.tap(find.byKey(const Key('flight-filter-direct')));
        await settle(tester);
        expect(announced(tester), [
          en('flights.a11yShowingAll', {'n': '3'}),
        ]);

        // Expanding a card announces nothing.
        await tester.tap(find.byKey(const Key('flight-details-toggle')).first);
        await settle(tester);
        expect(announced(tester), isEmpty);
      }, backend);
      handle.dispose();
    });

    testWidgets('empty results are announced', (tester) async {
      final handle = tester.ensureSemantics();
      respondWith = () => {'flights': [], 'count': 0};
      await http.runWithClient(() async {
        await pumpAndSearch(tester);
        expect(announced(tester), [en('flights.noFlights')]);
      }, backend);
      handle.dispose();
    });

    testWidgets('no direct flights is announced; "show all" too', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      respondWith = () {
        final r = currentShapeResults();
        r['flights'] = (r['flights'] as List).sublist(1);
        return r;
      };
      await http.runWithClient(() async {
        await pumpAndSearch(tester);
        expect(announced(tester), [
          en('flights.a11yFoundMany', {'n': '2'}),
        ]);
        await tester.tap(find.byKey(const Key('flight-filter-direct')));
        await settle(tester);
        expect(announced(tester), [en('flights.noDirectFlights')]);
        await tester.tap(find.text(en('flights.showAllFlights')));
        await settle(tester);
        expect(announced(tester), [
          en('flights.a11yShowingAll', {'n': '2'}),
        ]);
      }, backend);
      handle.dispose();
    });

    testWidgets('errors are announced once; retry success is announced', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      status = 502;
      await http.runWithClient(() async {
        await pumpAndSearch(tester);
        // Phase 4 / H2: the localized provider message is announced, never
        // the backend's own text.
        expect(announced(tester), [
          en('flights.a11yError', {
            'message': FlightErrorStrings.resolve('flightError.provider', 'en'),
          }),
        ]);
        // The error card is not a live region (no second reading).
        expect(
          tester.getSemantics(find.byKey(const Key('flight-error-state'))),
          isSemantics(isLiveRegion: false),
        );

        status = 200;
        final retry = find.byKey(const Key('flight-state-action'));
        await tester.ensureVisible(retry);
        await tester.tap(retry);
        await settle(tester);
        expect(announced(tester), [
          en('flights.a11yFoundMany', {'n': '3'}),
        ]);
      }, backend);
      handle.dispose();
    });

    testWidgets('loading state is a live region, announced on appearance', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      gate = Completer<void>();
      await http.runWithClient(() async {
        tester.view.physicalSize = const Size(1300, 2800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: const FlightSearchScreen(
              prefill: {
                'origin': 'IST',
                'destination': 'LHR',
                'departDate': '2026-12-01',
              },
            ),
          ),
        );
        await settle(tester);
        final button = find.text(en('flights.search'));
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.bySemanticsLabel(en('flights.searchingForFlights')),
          findsWidgets,
        );
        expect(
          tester.getSemantics(find.byKey(const Key('flight-results-skeleton'))),
          isSemantics(
            isLiveRegion: true,
            label: en('flights.searchingForFlights'),
          ),
        );
        gate!.complete();
        gate = null;
        await settle(tester);
      }, backend);
      handle.dispose();
    });
  });
}
