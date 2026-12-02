import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/ai_error_strings.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/screens/expenses/expense_tracker_screen.dart';

import 'support/probe_harness.dart';

/// Final UI polish: a failed expense load never shows raw exception text
/// (http's ClientException carries the API URL). Service messages are kept.
/// Mocked requests only.
void main() {
  const apiUrl = 'https://api.tripora-test.invalid/api/trips/42/expenses';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    await TokenStore.instance
        .saveSession(accessToken: 'token', refreshToken: 'refresh');
    await AppPreferences.instance.load();
  });

  tearDown(() {
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
  });

  Future<void> pumpExpenses(WidgetTester tester, http.Client Function() client) {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    return http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: ExpenseTrackerScreen(trip: sampleTrip()),
      ));
      await settle(tester);
    }, client);
  }

  List<String> texts(WidgetTester tester) => [
        for (final t in tester.widgetList<Text>(find.byType(Text)))
          t.data ?? t.textSpan?.toPlainText() ?? '',
      ];

  for (final lang in ['en', 'de']) {
    testWidgets('$lang: network failure shows the localized message, no URL',
        (tester) async {
      await AppPreferences.instance.setLanguage(lang);
      await pumpExpenses(
        tester,
        () => MockClient((request) async {
          if (request.url.path.endsWith('/expenses')) {
            throw http.ClientException('Failed to fetch', Uri.parse(apiUrl));
          }
          return http.Response('{}', 404);
        }),
      );

      expect(find.text(AiErrorStrings.resolve('aiError.network', lang)),
          findsOneWidget);
      for (final value in texts(tester)) {
        for (final bad in ['ClientException', 'uri=', 'http', '/api/',
            'Failed to fetch']) {
          expect(value.contains(bad), isFalse, reason: 'shows "$value"');
        }
      }
    });
  }

  testWidgets('a service message keeps its text, without "Exception:"',
      (tester) async {
    await AppPreferences.instance.setLanguage('en');
    await pumpExpenses(
      tester,
      () => MockClient((request) async {
        if (request.url.path.endsWith('/expenses')) {
          return http.Response(
              '{"success":false,"message":"Trip not found."}', 404,
              headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );

    expect(find.text('Trip not found.'), findsOneWidget);
    expect(texts(tester).any((t) => t.contains('Exception')), isFalse);
  });
}
