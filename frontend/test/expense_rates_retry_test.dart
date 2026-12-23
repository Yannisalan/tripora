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
import 'package:frontend/screens/expenses/expense_tracker_screen.dart';

import 'support/probe_harness.dart';

/// Kept alone in its file: it needs an app that has never loaded a rate
/// table, and the table is static for the life of the test process.
void main() {
  testWidgets('opening the expense screen retries a failed rate load',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'preferred_language': 'en',
      'preferred_currency': 'EUR',
    });
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    addTearDown(() {
      TokenStore.debugForceSecureStorage = null;
      TokenStore.instance.resetForTesting();
    });
    await TokenStore.instance
        .saveSession(accessToken: 'token', refreshToken: 'refresh');
    await AppPreferences.instance.load();

    var ratesUp = false;
    var rateRequests = 0;
    http.Response reply(Object body, [int status = 200]) => http.Response(
          jsonEncode(body),
          status,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/rates/base/USD')) {
        rateRequests++;
        return ratesUp
            ? reply({'rates': {'USD': 1, 'EUR': 0.9365}})
            : reply({'success': false}, 503);
      }
      return reply({
        'budgetAmount': 10000,
        'budgetCurrency': 'EUR',
        'budgetCurrencyKnown': true,
        'expenses': [
          {
            'id': 1,
            'tripId': 42,
            'amount': 5000,
            'currency': 'USD',
            'category': 'other',
            'description': '',
            'date': '2026-11-25',
          },
        ],
      });
    });

    final unavailable =
        AppLocalizations.resolve('expense.ratesUnavailable', 'en');

    Future<void> open() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: ExpenseTrackerScreen(trip: sampleTrip()),
      ));
      await settle(tester);
      await settle(tester);
      await settle(tester);
    }

    await http.runWithClient(() async {
      await AppPreferences.instance.ensureRates(); // app start: fails
      expect(rateRequests, 1);

      await open();
      expect(rateRequests, 2);
      expect(find.text(unavailable), findsOneWidget);
      expect(find.text('€5000.00'), findsNothing);

      ratesUp = true;
      await open();
      expect(rateRequests, 3);
      expect(find.text(unavailable), findsNothing);
      expect(find.text('€4682.50'), findsNWidgets(2));
    }, () => client);
  });
}
