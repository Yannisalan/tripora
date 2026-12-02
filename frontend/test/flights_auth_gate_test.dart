import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/auth_guard.dart';
import 'package:frontend/core/auth/login_gate.dart';
import 'package:frontend/core/auth/signed_in_gate.dart';
import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/l10n/auth_gate_strings.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/main.dart';
import 'package:frontend/routes/app_routes.dart';
import 'package:frontend/screens/auth/login_screen.dart';
import 'package:frontend/screens/main_shell.dart';
import 'package:frontend/screens/travel/check_flight_prices_screen.dart';
import 'package:frontend/screens/travel/flight_search_screen.dart';

import 'support/probe_harness.dart';

/// Phase 4 / H3: flight search needs an account (the backend endpoints are
/// `@jwt_required`). Guests must reach it only through the existing
/// LoginGate flow, and no flight request may leave a guest session.
void main() {
  String en(String key) => AppLocalizations.resolve(key, 'en');
  final gateTitle = AuthGateStrings.resolve('gate.flightsSignInRequired', 'en');
  final prompt = find.byKey(const Key('signed-in-gate-prompt'));
  final signIn = find.byKey(const Key('signed-in-gate-sign-in'));

  const prefill = <String, dynamic>{
    'origin': 'IST',
    'destination': 'LHR',
    'departDate': '2027-03-10',
  };

  /// Counts flight API calls; everything else is the shared fake backend.
  late List<String> flightRequests;
  http.Client backend() {
    final inner = fakeBackend();
    return MockClient((request) async {
      if (request.url.path.startsWith('/api/travel/flights')) {
        flightRequests.add(
          '${request.url.path} auth=${request.headers['Authorization'] != null}',
        );
        return http.Response(
          jsonEncode({
            'success': true,
            'results': {'flights': <Object>[], 'count': 0},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      final copy = http.Request(request.method, request.url)
        ..headers.addAll(request.headers);
      copy.bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await inner.send(copy));
    });
  }

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    flightRequests = [];
    LoginGate.clear();
    MainShell.currentIndex.value = 0;
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
  });

  tearDown(() {
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
    LoginGate.clear();
    MainShell.currentIndex.value = 0;
  });

  /// The real app, as a guest (no stored session).
  Future<void> pumpGuestApp(
    WidgetTester tester, {
    String initialRoute = AppRoutes.home,
  }) async {
    addTearDown(tester.view.reset);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    SharedPreferences.setMockInitialValues({});
    await TokenStore.instance.clear();
    await AppPreferences.instance.load();
    await AppPreferences.instance.setLanguage('en');
    await tester.pumpWidget(TriporaApp(initialRoute: initialRoute));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 600));
  }

  /// What a successful sign-in does: store a session, then the login
  /// screen hands over to LoginGate.apply (login_screen.dart).
  Future<void> completeLogin(WidgetTester tester) async {
    expect(find.byType(LoginScreen), findsOneWidget);
    await TokenStore.instance.saveSession(
      accessToken: 'test-token',
      refreshToken: 'test-refresh',
    );
    LoginGate.apply(tester.element(find.byType(LoginScreen)));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> search(WidgetTester tester) async {
    final button = find.text(en('flights.search'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await settle(tester);
  }

  test('flight routes are protected like the other account features', () {
    expect(LoginGate.isProtected(AppRoutes.travelFlights), isTrue);
    expect(LoginGate.isProtected(AppRoutes.checkFlightPrices), isTrue);
    // Unchanged.
    for (final route in [
      AppRoutes.planner,
      AppRoutes.trips,
      AppRoutes.profile,
      AppRoutes.itinerary,
    ]) {
      expect(LoginGate.isProtected(route), isTrue, reason: route);
    }
    for (final route in [AppRoutes.home, AppRoutes.explore, AppRoutes.login]) {
      expect(LoginGate.isProtected(route), isFalse, reason: route);
    }
    expect(LoginGate.flightsTab, 2);
  });

  testWidgets('guest opens the Flights tab: sign-in prompt, no search form, '
      'no request; after login the tab shows flight search', (tester) async {
    await http.runWithClient(() async {
      await pumpGuestApp(tester);

      // Real tab navigation (sidebar at 1440 px).
      await tester.tap(find.text(en('nav.flights')).first);
      await settle(tester);

      expect(MainShell.currentIndex.value, LoginGate.flightsTab);
      expect(prompt, findsOneWidget);
      expect(find.text(gateTitle), findsOneWidget);
      expect(find.byType(FlightSearchScreen), findsNothing);
      expect(find.text(en('flights.search')), findsNothing);
      expect(flightRequests, isEmpty);

      await tester.tap(signIn);
      await settle(tester);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(flightRequests, isEmpty);

      await completeLogin(tester);

      // Back on the shell, on the Flights tab, with the real search.
      expect(MainShell.currentIndex.value, LoginGate.flightsTab);
      expect(prompt, findsNothing);
      expect(find.byType(FlightSearchScreen), findsOneWidget);
      expect(find.text(en('flights.search')), findsOneWidget);
    }, backend);
  });

  testWidgets('guest pushing the flight route: prompt, then login continues '
      'to the route with its prefill and the search works', (tester) async {
    await http.runWithClient(() async {
      await pumpGuestApp(tester);

      AuthGuard.navigatorKey.currentState!
          .pushNamed(AppRoutes.travelFlights, arguments: prefill);
      await settle(tester);

      expect(prompt, findsOneWidget);
      expect(find.byType(FlightSearchScreen), findsNothing);
      // A back button is available on the pushed route.
      expect(find.byType(BackButton), findsOneWidget);
      expect(flightRequests, isEmpty);

      await tester.tap(signIn);
      await settle(tester);
      await completeLogin(tester);

      expect(find.byType(FlightSearchScreen), findsOneWidget);
      expect(find.text('IST'), findsOneWidget);
      expect(find.text('LHR'), findsOneWidget);

      await search(tester);
      expect(flightRequests, ['/api/travel/flights/search auth=true']);
    }, backend);
  });

  testWidgets('guest deep link / refresh on /travel/flights goes through '
      'Login first, then to flight search', (tester) async {
    await http.runWithClient(() async {
      // Same as main(): a guest requesting a protected route starts on
      // Login with the destination remembered.
      expect(LoginGate.isProtected(AppRoutes.travelFlights), isTrue);
      LoginGate.setReturnTo(AppRoutes.travelFlights);
      await pumpGuestApp(tester, initialRoute: AppRoutes.login);

      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.byType(FlightSearchScreen), findsNothing);

      await completeLogin(tester);
      expect(find.byType(FlightSearchScreen), findsOneWidget);
      expect(flightRequests, isEmpty);
    }, backend);
  });

  testWidgets('guest on /check-flights also gets the prompt', (tester) async {
    await http.runWithClient(() async {
      await pumpGuestApp(tester);
      AuthGuard.navigatorKey.currentState!
          .pushNamed(AppRoutes.checkFlightPrices);
      await settle(tester);
      expect(prompt, findsOneWidget);
      expect(find.byType(CheckFlightPricesScreen), findsNothing);
      expect(flightRequests, isEmpty);
    }, backend);
  });

  testWidgets('signed-in user: Flights tab and route work without any '
      'prompt, and search sends one authenticated request', (tester) async {
    addTearDown(tester.view.reset);
    await http.runWithClient(() async {
      await pumpShell(tester, const Size(1440, 900));
      await AppPreferences.instance.setLanguage('en');

      await tester.tap(find.text(en('nav.flights')).first);
      await settle(tester);
      expect(prompt, findsNothing);
      expect(find.byType(FlightSearchScreen), findsOneWidget);

      AuthGuard.navigatorKey.currentState!
          .pushNamed(AppRoutes.travelFlights, arguments: prefill);
      await settle(tester);
      expect(prompt, findsNothing);
      expect(find.text('IST'), findsOneWidget);
      await search(tester);
      expect(flightRequests, ['/api/travel/flights/search auth=true']);
    }, backend);
  });

  testWidgets('the tab re-checks the session when selected', (tester) async {
    await http.runWithClient(() async {
      await pumpGuestApp(tester);
      MainShell.currentIndex.value = LoginGate.flightsTab;
      await settle(tester);
      expect(prompt, findsOneWidget);

      // Session appears (e.g. another sign-in path) and the tab is
      // selected again: the real search replaces the prompt.
      await TokenStore.instance.saveSession(
        accessToken: 'test-token',
        refreshToken: 'test-refresh',
      );
      MainShell.currentIndex.value = 0;
      await settle(tester);
      MainShell.currentIndex.value = LoginGate.flightsTab;
      await settle(tester);
      expect(prompt, findsNothing);
      expect(find.byType(FlightSearchScreen), findsOneWidget);

      // Session gone again (logout re-roots in the app; here we only
      // clear it) and the tab is selected: prompt again.
      await TokenStore.instance.clear();
      MainShell.currentIndex.value = 0;
      await settle(tester);
      MainShell.currentIndex.value = LoginGate.flightsTab;
      await settle(tester);
      expect(prompt, findsOneWidget);
      expect(find.byType(FlightSearchScreen), findsNothing);
      expect(flightRequests, isEmpty);
    }, backend);
  });

  testWidgets('prompt has no layout errors at 320 px in all six languages, '
      'light and dark', (tester) async {
    addTearDown(tester.view.reset);
    await http.runWithClient(() async {
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        for (final lang in AuthGateStrings.languages) {
          tester.view.physicalSize = const Size(320, 640);
          tester.view.devicePixelRatio = 1;
          SharedPreferences.setMockInitialValues({});
          await TokenStore.instance.clear();
          await AppPreferences.instance.load();
          await AppPreferences.instance.setLanguage(lang);
          MainShell.currentIndex.value = LoginGate.flightsTab;
          await tester.pumpWidget(TriporaApp(themeMode: mode));
          await settle(tester);
          expect(prompt, findsOneWidget, reason: '$lang ${mode.name}');
          expect(
            find.text(AuthGateStrings.resolve(
                'gate.flightsSignInRequired', lang)),
            findsOneWidget,
          );
          final r = tester.getRect(signIn);
          expect(r.right, lessThanOrEqualTo(320));
          expect(r.left, greaterThanOrEqualTo(0));
        }
      }
      expect(flightRequests, isEmpty);
    }, backend);
  });

  test('gate strings exist in all six languages', () {
    expect(AuthGateStrings.languages, ['en', 'es', 'fr', 'de', 'it', 'pt']);
    for (final entry in AuthGateStrings.strings.entries) {
      expect(entry.value.keys.toSet(), AuthGateStrings.languages.toSet());
      for (final lang in AuthGateStrings.languages.skip(1)) {
        expect(entry.value[lang], isNot(entry.value['en']),
            reason: '${entry.key}/$lang');
      }
      expect(AppLocalizations.resolve(entry.key, 'en'), entry.key,
          reason: 'must not shadow app_localizations.dart');
    }
    expect(SignedInGate, isNotNull);
  });
}
