import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/weather_availability_strings.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/screens/legal/legal_content.dart';
import 'package:frontend/screens/weather/trip_weather_screen.dart';
import 'package:frontend/services/weather_service.dart';

import 'support/probe_harness.dart';

/// OpenWeather migration: the forecast reaches about 5 days ahead, so trip
/// days beyond it are labelled "not available yet"; ambiguous destinations
/// get a localized hint; a failed refresh keeps the last good forecast.
/// Mocked requests only: nothing reaches the backend or OpenWeather.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> available({List<String> days = const ['2027-03-10']}) =>
      {
        'success': true,
        'available': true,
        'cached': false,
        'location': {'name': 'Rio de Janeiro', 'country': 'BR'},
        'dates': {
          'start': '2027-03-10',
          'end': '2027-03-14',
          'forecastStart': days.first,
          'forecastEnd': days.last,
        },
        'forecast': [
          for (final d in days)
            {
              'date': d,
              'icon': 'clear',
              'label': 'Clear sky',
              'tempMax': 30,
              'tempMin': 21,
              'precipitationProbability': 10,
            },
        ],
      };

  setUp(() async {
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

  // Responses are served in order; the last one repeats.
  Future<T> withBackend<T>(
    List<http.Response> responses,
    List<int> counter,
    Future<T> Function() body,
  ) {
    return http.runWithClient(body, () => MockClient((request) async {
          final i = counter[0]++;
          return responses[i < responses.length ? i : responses.length - 1];
        }));
  }

  http.Response json(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
      );

  group('WeatherService', () {
    var nextTripId = 9000;

    test('a failed refresh returns the last forecast, marked stale', () async {
      final id = nextTripId++;
      final count = [0];
      await withBackend([json(available()), json({}, 503)], count, () async {
        final first = await WeatherService.fetchWeather(id);
        final second = await WeatherService.fetchWeather(id, force: true);
        expect(second['available'], true);
        expect(second['stale'], true);
        expect(second['forecast'], first['forecast']);
        // The stale copy never replaces the cached answer.
        final third = await WeatherService.fetchWeather(id);
        expect(third.containsKey('stale'), isFalse);
      });
      expect(count[0], 2);
    });

    test('a provider outage reported by the backend keeps the last forecast',
        () async {
      final id = nextTripId++;
      final count = [0];
      await withBackend([
        json(available()),
        json({
          'success': true,
          'available': false,
          'reason': 'forecast_unavailable',
          'message': 'Weather forecast is temporarily unavailable.',
        }),
      ], count, () async {
        await WeatherService.fetchWeather(id);
        final again = await WeatherService.fetchWeather(id, force: true);
        expect(again['available'], true);
        expect(again['stale'], true);
      });
    });

    test('no stale forecast after the trip was invalidated', () async {
      final id = nextTripId++;
      final count = [0];
      await withBackend([json(available()), json({}, 503)], count, () async {
        await WeatherService.fetchWeather(id);
        WeatherService.invalidate(id);
        await expectLater(
          WeatherService.fetchWeather(id),
          throwsA(isA<Exception>()),
        );
      });
    });

    test('no stale forecast for a missing trip (404)', () async {
      final id = nextTripId++;
      final count = [0];
      await withBackend([json(available()), json({}, 404)], count, () async {
        await WeatherService.fetchWeather(id);
        await expectLater(
          WeatherService.fetchWeather(id, force: true),
          throwsA(isA<Exception>()),
        );
      });
    });

    test('home hero and Trip Weather get the same forecast from one request',
        () async {
      final id = nextTripId++;
      final count = [0];
      await withBackend([json(available(days: ['2027-03-10', '2027-03-11']))],
          count, () async {
        final hero = await WeatherService.fetchWeather(id);
        final screen = await WeatherService.fetchWeather(id);
        expect(screen, same(hero));
      });
      expect(count[0], 1);
    });
  });

  group('TripWeatherScreen', () {
    Future<void> pump(WidgetTester tester, Map<String, dynamic> body) async {
      WeatherService.invalidate(sampleTrip().id!);
      tester.view.physicalSize = const Size(1300, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await withBackend([json(body)], [0], () async {
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: TripWeatherScreen(trip: sampleTrip()),
        ));
        await settle(tester);
      });
    }

    String t(String key) => WeatherAvailabilityStrings.resolve(key, 'en');

    testWidgets('later trip days are marked "not available yet"',
        (tester) async {
      final body = available(days: ['2027-03-10', '2027-03-11']);
      (body['dates'] as Map)['unavailableFrom'] = '2027-03-12';
      (body['dates'] as Map)['unavailableTo'] = '2027-03-14';
      await pump(tester, body);

      expect(find.text('Clear'), findsNWidgets(2));
      final card = find.byKey(const ValueKey('weather-not-yet-available'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(
            of: card, matching: find.text(t('weatherAvailability.notYet'))),
        findsOneWidget,
      );
      // The range names the first and last unavailable day (formatted by
      // the screen's date helper, ISO when locale data is not loaded).
      final range = tester
          .widgetList<Text>(find.descendant(of: card, matching: find.byType(Text)))
          .first
          .data!;
      expect(range, anyOf(contains('12 Mar'), contains('2027-03-12')));
      expect(range, anyOf(contains('14 Mar'), contains('2027-03-14')));
    });

    testWidgets('no card when the whole trip is forecast', (tester) async {
      await pump(tester, available(days: ['2027-03-10']));
      expect(find.byKey(const ValueKey('weather-not-yet-available')),
          findsNothing);
    });

    testWidgets('a trip beyond the window says "not available yet"',
        (tester) async {
      await pump(tester, {
        'success': true,
        'available': false,
        'reason': 'forecast_not_yet_available',
        'message': 'backend text',
      });
      expect(find.textContaining(t('weatherAvailability.notYet')),
          findsOneWidget);
      expect(find.textContaining('backend text'), findsNothing);
    });

    testWidgets('an ambiguous destination shows the localized hint',
        (tester) async {
      await AppPreferences.instance.setLanguage('fr');
      await pump(tester, {
        'success': true,
        'available': false,
        'reason': 'ambiguous_destination',
        'message': 'backend text',
      });
      expect(
        find.text(WeatherAvailabilityStrings.resolve(
            'weatherAvailability.ambiguous', 'fr')),
        findsOneWidget,
      );
    });
  });

  group('country-only destination', () {
    for (final lang in WeatherAvailabilityStrings.languages) {
      testWidgets('$lang: asks for a city', (tester) async {
        await AppPreferences.instance.setLanguage(lang);
        WeatherService.invalidate(sampleTrip().id!);
        tester.view.physicalSize = const Size(1300, 3000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await withBackend([
          json({
            'success': true,
            'available': false,
            'reason': 'country_only_destination',
            'message': 'backend text',
          }),
        ], [0], () async {
          await tester.pumpWidget(MaterialApp(
            theme: AppTheme.lightTheme,
            home: TripWeatherScreen(trip: sampleTrip()),
          ));
          await settle(tester);
        });
        expect(
          find.text(WeatherAvailabilityStrings.resolve(
              'weatherAvailability.countryOnly', lang)),
          findsOneWidget,
        );
        expect(find.text('backend text'), findsNothing);
      });
    }
  });

  test('privacy policy section 3 discloses OpenWeather processing', () {
    final section = PrivacyContent.sections
        .firstWhere((s) => s.title.startsWith('3.'));
    expect(section.title, '3. How We Share Information');
    expect(
      section.body,
      contains(
        'To provide weather forecasts, our servers send your trip '
        'destination and its corresponding geographical coordinates to '
        'OpenWeather. These requests do not include your name, email '
        'address, or account details.',
      ),
    );
    // The existing text is kept.
    expect(section.body, startsWith('We only share your information'));
  });

  test('every availability string exists in all six languages', () {
    for (final entry in WeatherAvailabilityStrings.strings.entries) {
      expect(entry.value.keys.toSet(),
          WeatherAvailabilityStrings.languages.toSet(),
          reason: entry.key);
      for (final value in entry.value.values) {
        expect(value.trim(), isNotEmpty);
      }
    }
  });
}
