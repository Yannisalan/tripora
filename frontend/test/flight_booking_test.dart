// Step 6: booking-link presentation (destination domain, external
// navigation) and the unchanged/strengthened verification rules.
// Launching is captured on url_launcher's platform channel: no real
// navigation or booking request ever happens.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

String en(String key, [Map<String, String> params = const {}]) =>
    AppLocalizations.resolve(key, 'en', params: params);

http.Client noNetwork() => MockClient((_) async => http.Response('', 404));

FlightBookingLink? parse(Object? booking) => FlightBookingLink.parse(booking);
FlightBookingLink? verified(String url, {String? provider}) =>
    parse({'url': url, 'verified': true, 'provider': provider});

const _launcher = MethodChannel('plugins.flutter.io/url_launcher');

void main() {
  // -------------------------------------------------------------------------
  // Domain extraction
  // -------------------------------------------------------------------------

  group('display domain', () {
    test('host only: no scheme, path, query or fragment', () {
      final link = verified(
        'https://www.example-airline.test/book/step-2?offer=0001&x=y#seat',
      )!;
      expect(link.displayDomain, 'example-airline.test');
      expect(link.url.toString(), contains('offer=0001')); // URL untouched
    });

    test('www handling', () {
      expect(
        verified('https://WWW.Example.com/')!.displayDomain,
        'example.com',
      );
      // Only one leading www. is removed.
      expect(
        verified('https://www.www.example.com/')!.displayDomain,
        'www.example.com',
      );
      // "www.com" is itself the domain: nothing removed.
      expect(verified('https://www.com/')!.displayDomain, 'www.com');
      // Other subdomains are kept: they say which site opens.
      expect(
        verified('https://book.example.com/')!.displayDomain,
        'book.example.com',
      );
    });

    test('trailing dot and port are not shown', () {
      expect(verified('https://example.com./x')!.displayDomain, 'example.com');
      expect(
        verified('https://example.com:8443/x')!.displayDomain,
        'example.com',
      );
    });

    test('punycode hosts are shown as punycode', () {
      expect(
        verified('https://xn--bcher-kva.example/')!.displayDomain,
        'xn--bcher-kva.example',
      );
    });
  });

  // -------------------------------------------------------------------------
  // Verification rules (existing ones kept, unsafe hosts added)
  // -------------------------------------------------------------------------

  group('verification', () {
    test('unverified links are rejected', () {
      expect(parse(null), isNull);
      expect(parse({'url': 'https://example.com/'}), isNull);
      expect(parse({'url': 'https://example.com/', 'verified': false}), isNull);
      expect(
        parse({'url': 'https://example.com/', 'verified': 'true'}),
        isNull,
      );
      expect(parse({'url': 'https://example.com/', 'verified': 1}), isNull);
    });

    test('http and other schemes are rejected', () {
      for (final url in [
        'http://example.com/',
        'ftp://example.com/',
        'javascript:alert(1)',
        'data:text/html,hi',
        'mailto:a@example.com',
        'file:///etc/passwd',
        'intent://example.com#Intent;end',
        '//example.com/',
      ]) {
        expect(verified(url), isNull, reason: url);
      }
    });

    test('malformed URLs are rejected', () {
      for (final url in [
        '',
        'not a url',
        'https://',
        'https:///nohost',
        'https://exa mple.com/',
        'https://user:pw@example.com/',
        'https://user@example.com/',
      ]) {
        expect(verified(url), isNull, reason: url);
      }
    });

    test('hosts without a safe, readable domain name are rejected', () {
      for (final url in [
        'https://192.168.0.1/book',
        'https://8.8.8.8/',
        'https://[::1]/',
        'https://localhost/',
        'https://intranet/',
        'https://exämple.com/',
        'https://-bad-.com/',
        'https://example.123/',
        'https://${'a' * 64}.com/',
      ]) {
        expect(verified(url), isNull, reason: url);
      }
    });

    test('verified link on an offer: shown; otherwise no link at all', () {
      expect(FlightOffer.parse(richOffer()).booking, isNotNull);
      final unverified = richOffer()
        ..['booking'] = {
          'url': 'https://www.example-airline.test/book',
          'verified': false,
        };
      expect(FlightOffer.parse(unverified).booking, isNull);
      final ip = richOffer()
        ..['booking'] = {'url': 'https://10.0.0.1/book', 'verified': true};
      expect(FlightOffer.parse(ip).booking, isNull);
    });
  });

  // -------------------------------------------------------------------------
  // Presentation and activation
  // -------------------------------------------------------------------------

  Future<void> pumpExpanded(
    WidgetTester tester,
    Map<String, dynamic> json, {
    Size size = const Size(900, 2400),
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: FlightResultCard(offer: FlightOffer.parse(json)),
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const Key('flight-details-toggle')));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
  }

  final button = find.byKey(const Key('flight-booking-link'));
  final domain = find.byKey(const Key('flight-booking-domain'));

  String domainText(WidgetTester tester) =>
      (tester.widget<Text>(domain).textSpan!).toPlainText();

  testWidgets('button shows provider, domain and external indication', (
    tester,
  ) async {
    await http.runWithClient(() async {
      await pumpExpanded(tester, richOffer());
      expect(
        find.descendant(
          of: button,
          matching: find.text('Continue to Lufthansa'),
        ),
        findsOneWidget,
      );
      expect(
        domainText(tester),
        'example-airline.test · ${en('flights.bookingOpensOutside')}',
      );
      expect(
        find.descendant(
          of: button,
          matching: find.byIcon(Icons.open_in_new_rounded),
        ),
        findsOneWidget,
      );
      // No URL parts anywhere on screen.
      for (final part in ['https', 'www.', '/book', 'offer=', '0001']) {
        expect(find.textContaining(part), findsNothing, reason: part);
      }
    }, noNetwork);
  });

  testWidgets('no provider: neutral wording, still the domain', (tester) async {
    await http.runWithClient(() async {
      final json = richOffer()
        ..['booking'] = {
          'url': 'https://tickets.example-agency.test/x?y=1',
          'verified': true,
        };
      await pumpExpanded(tester, json);
      expect(
        find.descendant(
          of: button,
          matching: find.text(en('flights.openBookingPage')),
        ),
        findsOneWidget,
      );
      expect(domainText(tester), startsWith('tickets.example-agency.test'));
    }, noNetwork);
  });

  testWidgets('unverified link: no button at all', (tester) async {
    await http.runWithClient(() async {
      final json = richOffer()
        ..['booking'] = {
          'url': 'https://www.example-airline.test/book',
          'verified': false,
        };
      await pumpExpanded(tester, json);
      expect(button, findsNothing);
      expect(find.textContaining('example-airline'), findsNothing);
    }, noNetwork);
  });

  for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
    for (final width in [320.0, 375.0, 430.0]) {
      testWidgets('long domain wraps in full at ${width.toInt()} px '
          '(${theme.brightness.name})', (tester) async {
        await http.runWithClient(() async {
          const host =
              'reservations.booking-partner-for-international-travel.example.com';
          final json = richOffer()
            ..['booking'] = {
              'url': 'https://$host/very/long/path?with=query',
              'verified': true,
              'provider': 'An Unusually Long Booking Partner Name Ltd',
            };
          await pumpExpanded(
            tester,
            json,
            size: Size(width, 2600),
            theme: theme,
          );
          expect(tester.takeException(), isNull);
          // The whole host is there (never cut off) and wraps instead.
          expect(domainText(tester), startsWith(host));
          final rendered = tester.renderObject<RenderParagraph>(
            find.descendant(of: domain, matching: find.byType(RichText)),
          );
          expect(rendered.didExceedMaxLines, isFalse);
          expect(tester.getSize(domain).height, greaterThan(20));
          // Inside the card, inside the screen.
          expect(tester.getTopRight(button).dx, lessThanOrEqualTo(width));
        }, noNetwork);
      });
    }
  }

  testWidgets('activation opens exactly the verified URL; card stays open', (
    tester,
  ) async {
    final launched = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_launcher, (
      call,
    ) async {
      if (call.method == 'launch') {
        launched.add((call.arguments as Map)['url'] as String);
        return true;
      }
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _launcher,
        null,
      ),
    );
    await http.runWithClient(() async {
      await pumpExpanded(tester, richOffer());
      await tester.ensureVisible(button);
      await tester.tap(button);
      await settle(tester);

      expect(launched, ['https://www.example-airline.test/book?offer=0001']);
      expect(find.byKey(const Key('flight-details')), findsOneWidget);
      expect(find.text(en('flights.bookingOpenFailed')), findsNothing);
    }, noNetwork);
  });

  testWidgets('accessible label and hint', (tester) async {
    final handle = tester.ensureSemantics();
    await http.runWithClient(() async {
      await pumpExpanded(tester, richOffer());
      expect(
        tester.getSemantics(button),
        isSemantics(
          label: 'Continue to Lufthansa\nexample-airline.test',
          hint: en('flights.a11yOpensExternal'),
          isButton: true,
          hasTapAction: true,
        ),
      );
      // The visible "Opens outside Tripora" is not read a second time.
      expect(
        tester.getSemantics(button).label,
        isNot(contains(en('flights.bookingOpensOutside'))),
      );
    }, noNetwork);
    handle.dispose();
  });
}
