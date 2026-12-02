// Step 7: responsive layout probes for flight RESULTS (the existing screen
// probes only render the empty search form).
//
// Runs the real app shell and the real /travel/flights route (itinerary-
// style prefill) against an in-memory backend that returns the TEST-ONLY
// probe set (test/fixtures/flight_fixtures.dart). Each pump fails on any
// layout error and on flight-specific problems: cards off-screen or too
// wide, unreadable prices, cut-off booking domains, duplicated direction
// labels, missing card summaries.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/core/auth/auth_guard.dart';
import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/design/glass/glass_nav.dart';
import 'package:frontend/core/design/glass/glass_surface.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/routes/app_routes.dart';
import 'package:frontend/screens/main_shell.dart';
import 'package:frontend/screens/travel/flight_search_screen.dart';
import 'package:frontend/widgets/flights/flight_result_card.dart';

import 'fixtures/flight_fixtures.dart';
import 'support/probe_harness.dart';

const _allWidths = <double>[320, 375, 430, 768, 1024, 1280, 1440];
const _languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];
const _cardCount = 7;
const _maxContentWidth = 960.0;

/// The harness backend plus the flight-search endpoint (probe fixtures).
http.Client _probeBackend() {
  final base = fakeBackend();
  return MockClient((request) async {
    if (request.url.path == '/api/travel/flights/search') {
      return http.Response(
        _json({'success': true, 'results': probeResults()}),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
    final copy = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = request.bodyBytes;
    return http.Response.fromStream(await base.send(copy));
  });
}

String _json(Object o) => jsonEncode(o);

/// Records layout errors like the harness' collectErrors, but with the
/// flight-aware backend.
Future<List<String>> _collect(
  WidgetTester tester,
  Future<void> Function(ProbeErrors) body,
) async {
  final errors = ProbeErrors();
  final previous = FlutterError.onError;
  FlutterError.onError = (d) => errors.add(d, '');
  try {
    await http.runWithClient(() => body(errors), _probeBackend);
  } finally {
    FlutterError.onError = previous;
  }
  return errors.items;
}

Future<void> _openResults(WidgetTester tester) async {
  AuthGuard.navigatorKey.currentState!.pushNamed(
    AppRoutes.travelFlights,
    arguments: const {
      'origin': 'IST',
      'destination': 'LHR',
      'departDate': '2026-12-01',
    },
  );
  await settle(tester);
  await tester.pump(const Duration(milliseconds: 400));
  final search = find.widgetWithIcon(ElevatedButton, Icons.search_rounded);
  await tester.ensureVisible(search);
  await tester.tap(search);
  await settle(tester);
  await tester.pump(const Duration(milliseconds: 400));
  await settle(tester);
}

Future<void> _closeResults(WidgetTester tester) async {
  AuthGuard.navigatorKey.currentState!.pop();
  await settle(tester);
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _expandAll(WidgetTester tester) async {
  final cards = find.byType(FlightResultCard);
  for (var i = 0; i < cards.evaluate().length; i++) {
    final card = cards.at(i);
    final open = find.descendant(
      of: card,
      matching: find.byKey(const Key('flight-details')),
    );
    if (open.evaluate().isNotEmpty) continue;
    final toggle = find.descendant(
      of: card,
      matching: find.byKey(const Key('flight-details-toggle')),
    );
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
  }
  await settle(tester);
}

/// Flight-specific checks for the current frame; returns problems found.
List<String> _check(
  WidgetTester tester, {
  required String where,
  required double width,
  required String lang,
  required bool expanded,
}) {
  final problems = <String>[];
  final cards = find.byType(FlightResultCard);
  if (cards.evaluate().length != _cardCount) {
    problems.add('$where: ${cards.evaluate().length} cards');
    return problems;
  }

  for (var i = 0; i < _cardCount; i++) {
    final card = cards.at(i);
    final r = tester.getRect(card);
    if (r.left < -0.5 || r.right > width + 0.5) {
      problems.add('$where: card $i outside the screen ($r)');
    }
    if (width >= 1280 && r.width > _maxContentWidth + 0.5) {
      problems.add('$where: card $i not constrained (${r.width})');
    }
    // Price: never shrunk below a readable size.
    for (final e
        in find
            .descendant(
              of: card,
              matching: find.byKey(const Key('flight-price')),
            )
            .evaluate()) {
      final h = tester.getRect(find.byWidget(e.widget)).height;
      if (h < 12) problems.add('$where: card $i price only ${h}px tall');
    }
    if (find
            .descendant(
              of: card,
              matching: find.byKey(const Key('flight-card-summary')),
            )
            .evaluate()
            .length !=
        1) {
      problems.add('$where: card $i has no screen-reader summary');
    }
  }

  // Durations and stop labels in the summary are never cut off with "...".
  for (final key in ['flight-summary-duration', 'flight-stops-label']) {
    for (final e in find.byKey(Key(key)).evaluate()) {
      final p = tester.renderObject<RenderParagraph>(
        find
            .descendant(
              of: find.byWidget(e.widget),
              matching: find.byType(RichText),
            )
            .first,
      );
      if (p.didExceedMaxLines) problems.add('$where: $key cut off');
    }
  }

  // Each direction is named once per journey (rich + mixed round trips).
  for (final key in ['flights.outbound', 'flights.returnJourney']) {
    final label = AppLocalizations.resolve(key, lang).toUpperCase();
    final n = find.text(label).evaluate().length;
    if (n != 2) problems.add('$where: "$label" shown $n times, expected 2');
  }

  if (expanded) {
    final domains = find.byKey(const Key('flight-booking-domain'));
    if (domains.evaluate().length != 2) {
      problems.add('$where: ${domains.evaluate().length} booking domains');
    }
    var sawLong = false;
    for (var i = 0; i < domains.evaluate().length; i++) {
      final d = domains.at(i);
      final text = tester.widget<Text>(d).textSpan!.toPlainText();
      if (text.startsWith(probeBookingHost)) sawLong = true;
      final p = tester.renderObject<RenderParagraph>(
        find.descendant(of: d, matching: find.byType(RichText)),
      );
      if (p.didExceedMaxLines) problems.add('$where: domain cut off');
      final dr = tester.getRect(d);
      if (dr.right > width + 0.5) problems.add('$where: domain off-screen');
    }
    if (!sawLong) problems.add('$where: long booking domain not shown');
  }
  return problems;
}

/// Collapsed at every width, then expanded at every width.
Future<void> _probe(
  WidgetTester tester,
  ProbeErrors errors,
  List<String> problems, {
  required String label,
  required String lang,
  required List<double> widths,
}) async {
  await _openResults(tester);
  for (final expanded in [false, true]) {
    if (expanded) await _expandAll(tester);
    for (final w in widths) {
      tester.view.physicalSize = Size(w, 900);
      await settle(tester);
      final where =
          '$label ${expanded ? 'expanded' : 'collapsed'} @${w.toInt()}';
      drainErrors(tester, errors, where);
      problems.addAll(
        _check(tester, where: where, width: w, lang: lang, expanded: expanded),
      );
    }
  }
  await _closeResults(tester);
}

void main() {
  setUp(() {
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
  });
  tearDown(() async {
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
    MainShell.currentIndex.value = 0;
    await AppPreferences.instance.setLanguage('en');
  });

  Future<void> run(
    WidgetTester tester, {
    required String lang,
    required String label,
    required List<double> widths,
    ThemeMode? themeMode,
    double textScale = 1.0,
  }) async {
    addTearDown(tester.view.reset);
    if (textScale != 1.0) {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
    final problems = <String>[];
    final found = await _collect(tester, (errors) async {
      await pumpShell(tester, const Size(390, 844), themeMode: themeMode);
      await AppPreferences.instance.setLanguage(lang);
      await settle(tester);
      await _probe(
        tester,
        errors,
        problems,
        label: label,
        lang: lang,
        widths: widths,
      );
    });
    expect(
      [...found, ...problems],
      isEmpty,
      reason: {...found, ...problems}.join('\n'),
    );
  }

  // All widths, every language (light, normal text).
  for (final lang in _languages) {
    testWidgets('flight results clean at every width ($lang, light)', (
      tester,
    ) async {
      await run(tester, lang: lang, label: '$lang/light', widths: _allWidths);
    });
  }

  testWidgets('flight results clean at every width (en, dark)', (tester) async {
    await run(
      tester,
      lang: 'en',
      label: 'en/dark',
      widths: _allWidths,
      themeMode: ThemeMode.dark,
    );
  });

  // 1.3x text: every language in dark, English in light.
  for (final lang in _languages) {
    testWidgets('flight results clean at 1.3x text ($lang, dark)', (
      tester,
    ) async {
      await run(
        tester,
        lang: lang,
        label: '$lang/dark@1.3x',
        widths: const [320, 375, 768, 1440],
        themeMode: ThemeMode.dark,
        textScale: 1.3,
      );
    });
  }

  testWidgets('flight results clean at 1.3x text (en, light)', (tester) async {
    await run(
      tester,
      lang: 'en',
      label: 'en/light@1.3x',
      widths: _allWidths,
      textScale: 1.3,
    );
  });

  // The Flights TAB inside the shell, where the floating bottom bar sits
  // over the content on phones.
  for (final width in const [320.0, 375.0, 430.0]) {
    testWidgets('bottom bar never hides the last card (${width.toInt()} px)', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      final found = await _collect(tester, (errors) async {
        await pumpShell(tester, Size(width, 760));
        MainShell.currentIndex.value = 2; // Flights tab
        await settle(tester);

        String t(String k) => AppLocalizations.resolve(k, 'en');
        await tester.enterText(
          find.widgetWithText(TextFormField, t('flights.from')),
          'IST',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, t('flights.to')),
          'LHR',
        );
        final date = find.widgetWithText(
          TextFormField,
          t('flights.departDate'),
        );
        await tester.ensureVisible(date);
        await settle(tester);
        await tester.tap(date);
        await settle(tester);
        await tester.tap(find.text('OK'));
        await settle(tester);
        final search = find.descendant(
          of: find.byType(FlightSearchScreen),
          matching: find.widgetWithIcon(ElevatedButton, Icons.search_rounded),
        );
        await tester.ensureVisible(search);
        await tester.tap(search);
        await settle(tester);
        await tester.pump(const Duration(milliseconds: 400));
        await settle(tester);

        final nav = find.byType(GlassBottomNav);
        expect(nav, findsOneWidget);
        final navTop = tester.getTopLeft(nav).dy;

        // Scroll to the end; the last card must clear the bar.
        final scrollable = find
            .descendant(
              of: find.byType(FlightSearchScreen),
              matching: find.byType(Scrollable),
            )
            .first;
        final position = tester.state<ScrollableState>(scrollable).position;
        position.jumpTo(position.maxScrollExtent);
        await settle(tester);
        final cards = find.byType(FlightResultCard);
        final last = cards.at(cards.evaluate().length - 1);
        // The visible card (its glass surface, not the 16 px gap below).
        Finder surface() => find
            .descendant(of: last, matching: find.byType(GlassSurface))
            .first;
        expect(tester.getBottomLeft(surface()).dy, lessThanOrEqualTo(navTop));

        // Opening the last card scrolls it clear of the bar too.
        await tester.tap(
          find.descendant(
            of: last,
            matching: find.byKey(const Key('flight-card-summary')),
          ),
        );
        await settle(tester);
        await tester.pump(const Duration(milliseconds: 400));
        await settle(tester);
        final toggle = find.descendant(
          of: last,
          matching: find.byKey(const Key('flight-details-toggle')),
        );

        final viewportTop = tester.getTopLeft(scrollable).dy;
        if (tester.getBottomLeft(toggle).dy > navTop) {
          // Taller than the space above the bar: its top is pinned (Step 5
          // never scrolls past it), and scrolling on reveals the rest
          // above the bar.
          expect(tester.getTopLeft(last).dy, closeTo(viewportTop, 1));
          position.jumpTo(position.maxScrollExtent);
          await settle(tester);
        }
        expect(tester.getBottomLeft(toggle).dy, lessThanOrEqualTo(navTop));
        drainErrors(tester, errors, 'tab @${width.toInt()}');
      });
      expect(found, isEmpty, reason: found.toSet().join('\n'));
    });
  }
}
