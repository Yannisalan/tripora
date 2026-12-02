import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/l10n/weather_strings.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/screens/weather/trip_weather_screen.dart';

import 'support/probe_harness.dart';

/// Phase 4 / M5: the 10 forecast condition keys were missing from every
/// table, so the weather screen showed raw keys such as "weather.rain".
/// Mocked requests only.
void main() {
  const conditionKeys = {
    'clear': 'weather.clear',
    'mostly_clear': 'weather.mostlyClear',
    'partly_cloudy': 'weather.partlyCloudy',
    'cloudy': 'weather.cloudy',
    'fog': 'weather.fog',
    'drizzle': 'weather.drizzle',
    'rain': 'weather.rain',
    'freezing_rain': 'weather.freezingRain',
    'snow': 'weather.snow',
    'thunderstorm': 'weather.thunderstorm',
  };
  const languages = WeatherStrings.languages;

  group('table', () {
    test('exactly the 10 condition keys, in all six languages', () {
      expect(languages, ['en', 'es', 'fr', 'de', 'it', 'pt']);
      expect(WeatherStrings.strings.keys.toSet(), conditionKeys.values.toSet());
      for (final entry in WeatherStrings.strings.entries) {
        expect(entry.value.keys.toSet(), languages.toSet(), reason: entry.key);
        for (final lang in languages) {
          final value = entry.value[lang]!;
          expect(value.trim(), isNotEmpty, reason: '${entry.key}/$lang');
          expect(value, value.trim(), reason: '${entry.key}/$lang');
          expect(value.contains('{'), isFalse,
              reason: 'condition labels take no placeholders');
          expect(value.contains('weather.'), isFalse);
          // Sentence case like the existing labels.
          expect(value[0], value[0].toUpperCase(), reason: '${entry.key}/$lang');
        }
      }
    });

    test('labels differ from each other within a language', () {
      for (final lang in languages) {
        final values = [
          for (final t in WeatherStrings.strings.values) t[lang]!,
        ];
        expect(values.toSet().length, values.length, reason: lang);
      }
    });

    test('no duplicates with the main table', () {
      for (final key in WeatherStrings.strings.keys) {
        expect(AppLocalizations.resolve(key, 'en'), key,
            reason: '$key must live in one table only');
      }
    });

    test('resolve falls back to English, then to the key', () {
      expect(WeatherStrings.resolve('weather.rain', 'xx'), 'Rain');
      expect(WeatherStrings.resolve('weather.nope', 'fr'), 'weather.nope');
    });

    test('every weather.* key used under lib/ now resolves', () {
      final used = <String>{};
      final pattern = RegExp(r'''['"](weather\.[A-Za-z0-9_.]+)['"]''');
      for (final file in Directory('lib').listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        if (file.path.replaceAll('\\', '/').contains('lib/core/l10n/')) {
          continue;
        }
        for (final m in pattern.allMatches(file.readAsStringSync())) {
          used.add(m.group(1)!);
        }
      }
      expect(used, containsAll(conditionKeys.values));
      for (final key in used) {
        for (final lang in languages) {
          final resolved = WeatherStrings.strings.containsKey(key)
              ? WeatherStrings.resolve(key, lang)
              : AppLocalizations.resolve(key, lang);
          expect(resolved, isNot(key), reason: '$key/$lang unresolved');
        }
      }
    });
  });

  group('TripWeatherScreen', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      TokenStore.debugForceSecureStorage = false;
      TokenStore.instance.resetForTesting();
      await TokenStore.instance.saveSession(
        accessToken: 'test-token',
        refreshToken: 'test-refresh',
      );
      await AppPreferences.instance.load();
    });

    tearDown(() {
      TokenStore.debugForceSecureStorage = null;
      TokenStore.instance.resetForTesting();
    });

    http.Client backend() => MockClient((request) async {
          if (request.url.path.endsWith('/weather')) {
            return http.Response(
              jsonEncode({
                'available': true,
                'location': {'name': 'Rio de Janeiro', 'country': 'Brazil'},
                'dates': {
                  'forecastStart': '2027-03-10',
                  'forecastEnd': '2027-03-20',
                },
                'forecast': [
                  for (final (i, icon) in [...conditionKeys.keys, 'unknown']
                      .indexed)
                    {
                      'date': '2027-03-${10 + i}',
                      'icon': icon,
                      'label': 'Backend label $icon',
                      'tempMax': 30,
                      'tempMin': 20,
                      'precipitationProbability': 10,
                    },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('{}', 404);
        });

    for (final lang in languages) {
      testWidgets('$lang: every condition shows its label, never a raw key',
          (tester) async {
        await AppPreferences.instance.setLanguage(lang);
        tester.view.physicalSize = const Size(1300, 6000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await http.runWithClient(() async {
          await tester.pumpWidget(MaterialApp(
            theme: AppTheme.lightTheme,
            home: TripWeatherScreen(trip: sampleTrip()),
          ));
          await settle(tester);
        }, backend);

        for (final key in conditionKeys.values) {
          expect(find.text(WeatherStrings.resolve(key, lang)), findsWidgets,
              reason: '$key/$lang');
        }
        // Unknown codes still use the backend label (unchanged).
        expect(find.text('Backend label unknown'), findsOneWidget);
        for (final text in tester.widgetList<Text>(find.byType(Text))) {
          final value = text.data ?? text.textSpan?.toPlainText() ?? '';
          expect(value.startsWith('weather.'), isFalse,
              reason: 'raw key on screen: $value');
        }
      });
    }
  });
}
