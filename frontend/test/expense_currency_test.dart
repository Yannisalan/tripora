import 'dart:async';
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

/// CFA expenses, and older expenses in a currency without an exchange rate.
/// Mocked backend only.
void main() {
  // Units per 1 USD, for every supported currency.
  const fullRates = <String, double>{
    'USD': 1,
    'EUR': 0.9365,
    'GBP': 0.78357,
    'CAD': 1.4381,
    'AUD': 1.5393,
    'AED': 3.6725,
    'JPY': 161.76,
    'CHF': 0.86617,
    'INR': 92.85,
    'CFA': 590,
  };
  const unsupported = [
    'BRL', 'CNY', 'DKK', 'HKD', 'KRW', 'MXN', 'NOK', 'NZD', 'SAR', 'SEK',
    'SGD', 'TRY', 'ZAR', //
  ];

  String en(String key, [Map<String, String> params = const {}]) =>
      AppLocalizations.resolve(key, 'en', params: params);
  String note(String currencies) =>
      en('expense.notInTotals', {'currencies': currencies});

  late Map<String, double> rates;
  late num? budget;
  late String budgetCurrency;
  late List<Map<String, dynamic>> server;
  late List<Map<String, dynamic>> writes;
  late Completer<http.Response> answer;

  Map<String, dynamic> expense(int id, num amount, String currency,
          [String category = 'food']) =>
      {
        'id': id,
        'tripId': 42,
        'amount': amount,
        'currency': currency,
        'category': category,
        'description': 'Expense $id',
        'date': '2026-11-25',
        'paymentMethod': 'card',
      };

  http.Response reply(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  http.Client client() => MockClient((request) async {
        if (request.url.path.endsWith('/rates/base/USD')) {
          return reply({'rates': rates});
        }
        if (request.method != 'GET') {
          writes.add({
            'method': request.method,
            if (request.body.isNotEmpty)
              ...jsonDecode(request.body) as Map<String, dynamic>,
          });
          answer = Completer<http.Response>();
          return answer.future;
        }
        return reply({
          'budgetAmount': budget,
          'budgetCurrency': budgetCurrency,
          'budgetCurrencyKnown': budget != null,
          'expenses': server,
        });
      });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    await TokenStore.instance
        .saveSession(accessToken: 'token', refreshToken: 'refresh');
    rates = fullRates;
    budget = 1000;
    budgetCurrency = 'EUR';
    writes = [];
  });
  tearDown(() {
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
  });

  Future<void> settleAll(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await settle(tester);
    }
  }

  Future<void> run(WidgetTester tester, Future<void> Function() body) =>
      http.runWithClient(() async {
        final prefs = AppPreferences.instance;
        await prefs.setLanguage('en');
        await prefs.setCurrency('EUR');
        await prefs.ensureRates(force: true);
        tester.view.physicalSize = const Size(500, 1800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: ExpenseTrackerScreen(trip: sampleTrip()),
        ));
        await settleAll(tester);
        await body();
      }, client);

  /// The expense row and the "Spent" line both show it.
  void expectSpent(String amount) => expect(find.text(amount), findsNWidgets(2));

  test('the rates above cover every currency the app offers', () {
    expect(fullRates.keys.toSet(), AppPreferences.validCurrencies.toSet());
  });

  testWidgets('a CFA expense counts in a budget of every supported currency',
      (tester) async {
    budget = 1000000;
    server = [expense(1, 59000, 'CFA')]; // USD 100
    for (final MapEntry(key: currency, value: rate) in fullRates.entries) {
      budgetCurrency = currency;
      await run(tester, () async {
        expectSpent('${AppPreferences.symbolFor(currency)}'
            '${(100 * rate).toStringAsFixed(2)}');
        expect(find.byIcon(Icons.info_outline), findsNothing);
      });
    }
  });

  testWidgets('expenses of every supported currency count in a CFA budget',
      (tester) async {
    budget = 1000000;
    budgetCurrency = 'CFA';
    for (final MapEntry(key: currency, value: rate) in fullRates.entries) {
      server = [expense(1, 100 * rate, currency)];
      await run(tester, () async {
        expectSpent('${AppPreferences.symbolFor('CFA')}59000.00');
      });
    }
  });

  testWidgets('adding, editing and deleting a CFA expense', (tester) async {
    budget = 100000;
    budgetCurrency = 'CFA';
    server = [];
    final symbol = AppPreferences.symbolFor('CFA');
    await run(tester, () async {
      await tester.tap(find.byType(FloatingActionButton));
      await settle(tester);
      await tester.enterText(find.byType(TextFormField).at(0), '5000');
      await tester.tap(find.text(en('expense.add')).last);
      await settleAll(tester);
      expect(writes.last, containsPair('currency', 'CFA'));
      answer.complete(reply({'expense': expense(1, 5000, 'CFA')}, 201));
      await settleAll(tester);
      expectSpent('${symbol}5000.00');

      await tester.tap(find.text('Expense 1'));
      await settle(tester);
      await tester.enterText(find.byType(TextFormField).at(0), '7000');
      await tester.tap(find.text(en('common.save')));
      await settleAll(tester);
      expect(writes.last, containsPair('currency', 'CFA'));
      answer.complete(reply({'expense': expense(1, 7000, 'CFA')}));
      await settleAll(tester);
      expectSpent('${symbol}7000.00');

      await tester.tap(find.byIcon(Icons.delete_outline));
      await settle(tester);
      await tester.tap(find.text(en('common.delete')));
      await settle(tester);
      answer.complete(reply({'success': true}));
      await settleAll(tester);
      expect(find.text(en('expense.noExpenses')), findsOneWidget);
    });
  });

  testWidgets('an unsupported currency is left out of the totals, and said so',
      (tester) async {
    server = [
      expense(1, 100, 'EUR'),
      expense(2, 999999, 'NOK'),
      expense(3, 5, 'SEK', 'transport'),
    ];
    await run(tester, () async {
      expect(find.text(note('NOK, SEK')), findsOneWidget);
      expect(find.text(en('expense.ratesUnavailable')), findsNothing);
      expectSpent('€100.00');
      expect(find.text(en('expense.remaining', {'amount': '€900.00'})),
          findsOneWidget);
      expect(find.text(en('expense.overBudgetWarning')), findsNothing);
      expect(find.byType(Chip), findsOneWidget);
      // Still listed, in their own currency.
      expect(find.text('NOK 999999.00'), findsOneWidget);
      expect(find.text('SEK 5.00'), findsOneWidget);
    });
  });

  testWidgets('the explanation also shows without a budget', (tester) async {
    budget = null;
    server = [expense(1, 10, 'NOK')];
    await run(tester, () async {
      expect(find.text(note('NOK')), findsOneWidget);
      expect(find.text(en('expense.byCategory')), findsNothing);
    });
  });

  testWidgets('a rate that is only missing now still hides the totals',
      (tester) async {
    rates = {'USD': 1, 'EUR': 0.9365};
    server = [expense(1, 10, 'GBP'), expense(2, 10, 'NOK')];
    await run(tester, () async {
      expect(find.text(en('expense.ratesUnavailable')), findsOneWidget);
      expect(find.text(en('expense.spent')), findsNothing);
      expect(find.text(note('NOK')), findsOneWidget);
    });
  });

  testWidgets('an expense in any unsupported currency can be edited',
      (tester) async {
    for (final currency in unsupported) {
      server = [expense(1, 10, currency)];
      await run(tester, () async {
        await tester.tap(find.text('Expense 1'));
        await settle(tester);
        expect(tester.takeException(), isNull, reason: currency);
        await tester.enterText(find.byType(TextFormField).at(0), '20');
        await tester.tap(find.text(en('common.save')));
        await settleAll(tester);
        expect(writes.last, containsPair('amount', 20), reason: currency);
        expect(writes.last, containsPair('currency', currency));
        answer.complete(reply({'expense': expense(1, 20, currency)}));
        await settleAll(tester);
        expect(find.text('$currency 20.00'), findsOneWidget);
      });
    }
  });

  testWidgets('changing it to a supported currency brings it into the totals',
      (tester) async {
    server = [expense(1, 10, 'NOK')];
    await run(tester, () async {
      await tester.tap(find.text('Expense 1'));
      await settle(tester);
      await tester.tap(find.text('NOK'));
      await settle(tester);
      await tester.tap(find.text('EUR').last);
      await settle(tester);
      await tester.tap(find.text(en('common.save')));
      await settleAll(tester);
      answer.complete(reply({'expense': expense(1, 10, 'EUR')}));
      await settleAll(tester);
      expect(find.text(note('NOK')), findsNothing);
      expectSpent('€10.00');
    });
  });

  testWidgets('a new expense is not offered an unsupported currency',
      (tester) async {
    server = [expense(1, 10, 'NOK')];
    await run(tester, () async {
      await tester.tap(find.byType(FloatingActionButton));
      await settle(tester);
      await tester.tap(find.text('EUR'));
      await settle(tester);
      expect(find.text('CFA'), findsWidgets);
      for (final currency in unsupported) {
        expect(find.text(currency), findsNothing);
      }
    });
  });
}
