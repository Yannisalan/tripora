// Step 5: tap-to-expand on flight cards and bringing opened details into
// view. Widget tests only; no network (a 404 client for fonts).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/models/flight_offer.dart';
import 'package:frontend/widgets/flights/flight_result_card.dart';

import 'fixtures/flight_fixtures.dart';
import 'support/probe_harness.dart' show settle;

String en(String key) => AppLocalizations.resolve(key, 'en');

http.Client noNetwork() => MockClient((_) async => http.Response('', 404));

final _summary = find.byKey(const Key('flight-card-summary'));
final _toggle = find.byKey(const Key('flight-details-toggle'));
final _details = find.byKey(const Key('flight-details'));

FlightOffer _current(int i) =>
    FlightSearchResult.parse(currentShapeResults()).offers[i];

/// Lets the open animation and the delayed scroll finish.
Future<void> _finish(WidgetTester tester) async {
  await settle(tester);
  await tester.pump(const Duration(milliseconds: 400));
  await settle(tester);
}

void main() {
  // -------------------------------------------------------------------------
  // Tap behaviour
  // -------------------------------------------------------------------------

  Future<void> pumpCard(
    WidgetTester tester,
    FlightOffer offer, {
    Size size = const Size(900, 2400),
  }) async {
    tester.view.physicalSize = size;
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

  testWidgets('tapping the summary expands, tapping again collapses', (
    tester,
  ) async {
    await http.runWithClient(() async {
      await pumpCard(tester, _current(0));
      expect(_details, findsNothing);

      await tester.tap(_summary);
      await _finish(tester);
      expect(_details, findsOneWidget);
      expect(find.text(en('flights.hideDetails')), findsOneWidget);

      await tester.tap(_summary);
      await _finish(tester);
      expect(_details, findsNothing);
      expect(find.text(en('flights.showDetails')), findsOneWidget);
    }, noNetwork);
  });

  testWidgets('tapping the journey summary row also toggles', (tester) async {
    await http.runWithClient(() async {
      await pumpCard(tester, _current(0));
      await tester.tap(find.text('LHR'));
      await _finish(tester);
      expect(_details, findsOneWidget);
    }, noNetwork);
  });

  testWidgets('Show details toggles exactly once (no double toggle)', (
    tester,
  ) async {
    await http.runWithClient(() async {
      await pumpCard(tester, _current(0));
      await tester.tap(_toggle);
      await _finish(tester);
      expect(_details, findsOneWidget); // a double toggle would close it
      await tester.tap(_toggle);
      await _finish(tester);
      expect(_details, findsNothing);
    }, noNetwork);
  });

  testWidgets('tapping inside the expanded details does not collapse', (
    tester,
  ) async {
    await http.runWithClient(() async {
      await pumpCard(tester, _current(1));
      await tester.tap(_summary);
      await _finish(tester);

      await tester.tap(find.byKey(const Key('flight-missing-details')));
      await _finish(tester);
      expect(_details, findsOneWidget);

      await tester.tap(find.byKey(const Key('flight-journey-facts')));
      await _finish(tester);
      expect(_details, findsOneWidget);
    }, noNetwork);
  });

  testWidgets('booking link and timeline rows do not toggle the card', (
    tester,
  ) async {
    await http.runWithClient(() async {
      await pumpCard(tester, FlightOffer.parse(richOffer()));
      await tester.tap(_toggle);
      await _finish(tester);

      // The booking button handles its own tap (no plugin in tests, so it
      // shows its "could not open" message); the card stays open.
      final booking = find.byKey(const Key('flight-booking-link'));
      await tester.ensureVisible(booking);
      await tester.tap(booking);
      await _finish(tester);
      expect(_details, findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.textContaining('LH1301'));
      await _finish(tester);
      expect(_details, findsOneWidget);
      expect(
        find.text('Layover in Munich · 1h 30m · Overnight'),
        findsOneWidget,
      );
    }, noNetwork);
  });

  testWidgets('keyboard: Tab to Show details, Enter toggles once', (
    tester,
  ) async {
    await http.runWithClient(() async {
      await pumpCard(tester, _current(0));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _finish(tester);
      expect(_details, findsOneWidget);
    }, noNetwork);
  });

  testWidgets('Step 4 semantics kept: no extra tap action on the summary', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await http.runWithClient(() async {
      await pumpCard(tester, _current(0));
      expect(
        tester.getSemantics(_summary),
        isSemantics(hasTapAction: false, isButton: false),
      );
      await tester.tap(_summary);
      await _finish(tester);
      expect(
        tester.getSemantics(_toggle),
        isSemantics(
          isExpanded: true,
          hasExpandedState: true,
          hasTapAction: true,
          label: en('flights.hideDetails'),
          hint: en('flights.a11yHideHint'),
        ),
      );
    }, noNetwork);
    handle.dispose();
  });

  // -------------------------------------------------------------------------
  // Bringing opened details into view
  // -------------------------------------------------------------------------

  /// A card [above] pixels down a scroll view, with room below it.
  Future<ScrollController> pumpInList(
    WidgetTester tester,
    FlightOffer offer, {
    required double above,
    Size size = const Size(400, 800),
    bool disableAnimations = false,
  }) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: disableAnimations),
            child: Scaffold(
              body: SingleChildScrollView(
                controller: controller,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  children: [
                    SizedBox(height: above),
                    FlightResultCard(key: ObjectKey(offer), offer: offer),
                    const SizedBox(height: 900),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    return controller;
  }

  double cardTop(WidgetTester tester) =>
      tester.getTopLeft(find.byType(FlightResultCard)).dy;
  double cardBottom(WidgetTester tester) =>
      tester.getBottomLeft(find.byType(FlightResultCard)).dy;

  testWidgets('clipped details are scrolled into view', (tester) async {
    await http.runWithClient(() async {
      final c = await pumpInList(tester, _current(1), above: 420);
      expect(cardBottom(tester), lessThanOrEqualTo(800));
      await tester.tap(_summary);
      await _finish(tester);

      expect(c.offset, greaterThan(0));
      // The card's bottom (its new details) now clears the viewport bottom
      // and the bottom-bar clearance...
      expect(cardBottom(tester), lessThanOrEqualTo(800 - 12 + 1));
      // ...and the summary is still on screen.
      expect(cardTop(tester), greaterThanOrEqualTo(-1));
    }, noNetwork);
  });

  testWidgets('a card taller than the screen keeps its summary in view', (
    tester,
  ) async {
    await http.runWithClient(() async {
      final c = await pumpInList(
        tester,
        FlightOffer.parse(richOffer()),
        above: 300,
        size: const Size(320, 700),
      );
      await tester.tap(_summary);
      await _finish(tester);
      expect(c.offset, greaterThan(0));
      // Scrolled only as far as the card's top, never past it.
      expect(cardTop(tester), closeTo(0, 1));
    }, noNetwork);
  });

  testWidgets('no scrolling when the details are already visible', (
    tester,
  ) async {
    await http.runWithClient(() async {
      final c = await pumpInList(
        tester,
        _current(0),
        above: 0,
        size: const Size(400, 2000),
      );
      await tester.tap(_summary);
      await _finish(tester);
      expect(_details, findsOneWidget);
      expect(c.offset, 0);
    }, noNetwork);
  });

  testWidgets('collapsing never scrolls', (tester) async {
    await http.runWithClient(() async {
      final c = await pumpInList(tester, _current(1), above: 420);
      await tester.tap(_summary);
      await _finish(tester);
      final opened = c.offset;
      expect(opened, greaterThan(0));

      await tester.tap(_summary);
      await _finish(tester);
      expect(_details, findsNothing);
      expect(c.offset, opened);
    }, noNetwork);
  });

  testWidgets('closing before the scroll fires cancels it', (tester) async {
    await http.runWithClient(() async {
      final c = await pumpInList(tester, _current(1), above: 420);
      await tester.tap(_summary);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(_toggle);
      await _finish(tester);
      expect(_details, findsNothing);
      expect(c.offset, 0);
    }, noNetwork);
  });

  testWidgets('reduced motion: jumps instead of animating', (tester) async {
    await http.runWithClient(() async {
      final c = await pumpInList(
        tester,
        _current(1),
        above: 420,
        disableAnimations: true,
      );
      await tester.tap(_summary);
      await tester.pump(); // first frame: the open animation starts
      // Frames as a device draws them; the scroll fires at ~240 ms.
      for (var i = 0; i < 13; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final atFire = c.offset;
      expect(atFire, greaterThan(0));
      await _finish(tester);
      // Already at its final position when it fired: a jump, not an
      // animation.
      expect(c.offset, atFire);
    }, noNetwork);
  });

  // -------------------------------------------------------------------------
  // Widths
  // -------------------------------------------------------------------------

  for (final width in [320.0, 375.0, 430.0, 1280.0]) {
    testWidgets(
      'at ${width.toInt()} px: tap opens and details come into view',
      (tester) async {
        await http.runWithClient(() async {
          for (final offer in [
            _current(1), // sparse-data panel
            FlightOffer.parse(airportChangeOffer()), // segment timeline
            FlightOffer.parse(mixedOffer()), // mixed round trip + booking link
          ]) {
            final c = await pumpInList(
              tester,
              offer,
              above: 360,
              size: Size(width, 800),
            );
            await tester.tap(_summary);
            await _finish(tester);
            expect(_details, findsOneWidget);
            expect(tester.takeException(), isNull);
            final top = cardTop(tester);
            final bottom = cardBottom(tester);
            // Either the whole card fits, or its top is pinned in view.
            expect(
              bottom <= 800 - 12 + 1 || top.abs() < 1,
              isTrue,
              reason: 'offset ${c.offset}, top $top, bottom $bottom',
            );
          }
        }, noNetwork);
      },
    );
  }
}
