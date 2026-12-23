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

/// Expense totals when expenses, the budget and the account use different
/// currencies. Mocked backend only.
void main() {
  // Units per 1 USD.
  const fullRates = {
    'USD': 1,
    'EUR': 0.9365,
    'GBP': 0.78357,
    'CAD': 1.4381,
    'INR': 92.85,
  };

  String en(String key, [Map<String, String> params = const {}]) =>
      AppLocalizations.resolve(key, 'en', params: params);

  late Map<String, num> rates;
  late num budget;
  late String budgetCurrency;
  late List<Map<String, dynamic>> server;
  late Completer<http.Response> answer;

  Map<String, dynamic> expense(int id, num amount, String currency,
          [String category = 'other']) =>
      {
        'id': id,
        'tripId': 42,
        'amount': amount,
        'currency': currency,
        'category': category,
        'description': 'Expense $id',
        'date': '2026-11-25',
        'paymentMethod': 'other',
        'createdAt': '2026-11-25T10:00:0${id}Z',
      };

  http.Response reply(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  http.Client client() => MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/rates/base/USD')) return reply({'rates': rates});
        if (request.method != 'GET') {
          answer = Completer<http.Response>();
          return answer.future;
        }
        if (path.endsWith('/expenses')) {
          return reply({
            'budgetAmount': budget,
            'budgetCurrency': budgetCurrency,
            'budgetCurrencyKnown': true,
            'expenses': server,
          });
        }
        return http.Response('{}', 404);
      });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    await TokenStore.instance
        .saveSession(accessToken: 'token', refreshToken: 'refresh');
    rates = fullRates;
    budget = 10000;
    budgetCurrency = 'EUR';
    server = [expense(1, 5000, 'USD')];
  });
  tearDown(() {
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
  });

  /// Long enough for the 700 ms animations of the summary card.
  Future<void> settleAll(WidgetTester tester) async {
    await settle(tester);
    await settle(tester);
    await settle(tester);
  }

  Future<void> run(WidgetTester tester, Future<void> Function() body,
          {String display = 'EUR'}) =>
      http.runWithClient(() async {
        final prefs = AppPreferences.instance;
        await prefs.setLanguage('en');
        await prefs.setCurrency(display);
        await prefs.ensureRates(force: true);
        tester.view.physicalSize = const Size(500, 1800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: ExpenseTrackerScreen(trip: sampleTrip()),
        ));
        await settleAll(tester);
        await body();
      }, client);

  /// The amount next to the "Spent" label.
  String spent(WidgetTester tester) {
    final row = find
        .ancestor(of: find.text(en('expense.spent')), matching: find.byType(Row))
        .first;
    return tester
        .widgetList<Text>(find.descendant(of: row, matching: find.byType(Text)))
        .last
        .data!;
  }

  List<String> categories(WidgetTester tester) => [
        for (final chip in tester.widgetList<Chip>(find.byType(Chip)))
          (chip.label as Text).data!,
      ];

  void expectSummary(WidgetTester tester,
      {required String total, required String remaining, required int percent}) {
    expect(spent(tester), total);
    expect(find.text(en('expense.remaining', {'amount': remaining})),
        findsOneWidget);
    expect(find.text(en('expense.percentUsed', {'n': '$percent'})),
        findsOneWidget);
  }

  void expectNoTotals() {
    expect(find.text(en('expense.ratesUnavailable')), findsOneWidget);
    expect(find.text(en('expense.spent')), findsNothing);
    expect(find.text(en('expense.byCategory')), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('remaining'), findsNothing);
    expect(find.textContaining('of budget used'), findsNothing);
  }

  testWidgets('1. a USD expense counts in EUR against a EUR budget',
      (tester) async {
    await run(tester, () async {
      expectSummary(tester,
          total: '€4682.50', remaining: '€5317.50', percent: 47);
      expect(categories(tester), ['Other  €4682.50']);
      // The "Spent" amount and the expense row agree.
      expect(find.text('€4682.50'), findsNWidgets(2));
      expect(find.textContaining('€5000.00'), findsNothing);
    });
  });

  testWidgets('2. on a USD account, a EUR budget and its totals stay in EUR',
      (tester) async {
    await run(tester, () async {
      expect(find.text('€10000.00'), findsOneWidget);
      expectSummary(tester,
          total: '€4682.50', remaining: '€5317.50', percent: 47);
      expect(categories(tester), ['Other  €4682.50']);
      expect(find.textContaining(r'$'), findsNothing);
    }, display: 'USD');
  });

  testWidgets('3. mixed currencies add up within and across categories',
      (tester) async {
    server = [
      expense(1, 1000, 'USD', 'food'), // €936.50
      expense(2, 100, 'GBP', 'food'), // €119.52
      expense(3, 500, 'EUR', 'transport'),
    ];
    await run(tester, () async {
      expectSummary(tester,
          total: '€1556.02', remaining: '€8443.98', percent: 16);
      expect(categories(tester), [
        '${en('expense.category.food')}  €1056.02',
        '${en('expense.category.transport')}  €500.00',
      ]);
    });
  });

  testWidgets('4. one currency: plain sums, even without its rate',
      (tester) async {
    server = [expense(1, 1000, 'EUR'), expense(2, 250.5, 'EUR')];
    for (final table in [
      fullRates,
      {'USD': 1, 'GBP': 0.78357},
    ]) {
      rates = table;
      await run(tester, () async {
        expectSummary(tester,
            total: '€1250.50', remaining: '€8749.50', percent: 13);
        expect(categories(tester), ['Other  €1250.50']);
        expect(find.text(en('expense.ratesUnavailable')), findsNothing);
      });
    }
  });

  testWidgets('5. a missing rate hides every total until it arrives',
      (tester) async {
    rates = {'USD': 1, 'GBP': 0.78357};
    await run(tester, () async {
      expectNoTotals();
      // The budget and the expense, in its own currency, stay visible.
      expect(find.text('€10000.00'), findsOneWidget);
      expect(find.text(r'$5000.00'), findsOneWidget);

      rates = fullRates;
      await AppPreferences.instance.ensureRates(force: true);
      await settleAll(tester);
      expect(find.text(en('expense.ratesUnavailable')), findsNothing);
      expectSummary(tester,
          total: '€4682.50', remaining: '€5317.50', percent: 47);
    });
  });

  testWidgets('6a. the 90% warning uses the converted amount', (tester) async {
    budget = 4900; // €4682.50 is 96%; the raw 5000 would be over budget.
    await run(tester, () async {
      expect(find.text(en('expense.overBudgetWarning')), findsNothing);
      expect(find.text(en('expense.percentUsed', {'n': '96'})), findsOneWidget);
      final bar = find.byType(LinearProgressIndicator);
      expect(
        tester.widget<LinearProgressIndicator>(bar).valueColor!.value,
        tester.element(bar).triporaColors.appStatus.warning,
      );
    });
  });

  testWidgets('6b. over budget and category order use converted amounts',
      (tester) async {
    budget = 2000;
    server = [
      expense(1, 1000, 'USD', 'food'), // €936.50, the larger raw number
      expense(2, 900, 'GBP', 'transport'), // €1075.65
    ];
    await run(tester, () async {
      expect(spent(tester), '€2012.15'); // the raw sum, 1900, is under budget
      expect(find.text(en('expense.overBudgetWarning')), findsOneWidget);
      expect(find.text(en('expense.overBudgetBy', {'amount': '€12.15'})),
          findsOneWidget);
      expect(categories(tester), [
        '${en('expense.category.transport')}  €1075.65',
        '${en('expense.category.food')}  €936.50',
      ]);
    });
  });

  // Converting 1500 CAD to CAD gives 1500.0000000000002: without rounding,
  // spending the whole budget counted as going over it.
  group('8. at the budget limit:', () {
    for (final (currency, limit, symbol) in [
      ('CAD', 1500, r'CA$'),
      ('INR', 1000, '₹'),
      ('EUR', 19, '€'),
    ]) {
      Future<void> spend(WidgetTester tester, num amount,
          Future<void> Function() body) {
        budget = limit;
        budgetCurrency = currency;
        server = [expense(1, amount, currency)];
        return run(tester, body, display: currency);
      }

      testWidgets('$currency $limit, all of it spent: no warning',
          (tester) async {
        await spend(tester, limit, () async {
          expectSummary(tester,
              total: '$symbol$limit.00',
              remaining: '${symbol}0.00',
              percent: 100);
          expect(find.text(en('expense.overBudgetWarning')), findsNothing);
        });
      });

      testWidgets('$currency $limit, one cent over: warning', (tester) async {
        await spend(tester, limit + 0.01, () async {
          expect(spent(tester), '$symbol$limit.01');
          expect(find.text(en('expense.overBudgetWarning')), findsOneWidget);
          expect(
              find.text(en('expense.overBudgetBy', {'amount': '${symbol}0.01'})),
              findsOneWidget);
        });
      });

      testWidgets('$currency $limit, one cent left: no warning',
          (tester) async {
        await spend(tester, limit - 0.01, () async {
          expect(spent(tester), '$symbol${limit - 1}.99');
          expect(find.text(en('expense.remaining', {'amount': '${symbol}0.01'})),
              findsOneWidget);
          expect(find.text(en('expense.overBudgetWarning')), findsNothing);
        });
      });
    }

    testWidgets('a converted expense equal to the budget: no warning',
        (tester) async {
      budget = 4682.5; // USD 5,000
      await run(tester, () async {
        expectSummary(tester,
            total: '€4682.50', remaining: '€0.00', percent: 100);
        expect(find.text(en('expense.overBudgetWarning')), findsNothing);
      });
    });
  });

  testWidgets('7. adding, editing and deleting update the converted totals',
      (tester) async {
    await run(tester, () async {
      // Add USD 1,000 (the form starts in the budget currency).
      await tester.tap(find.byType(FloatingActionButton));
      await settle(tester);
      await tester.enterText(find.byType(TextFormField).at(0), '1000');
      await tester.tap(find.text('EUR'));
      await settle(tester);
      await tester.tap(find.text('USD').last);
      await settle(tester);
      await tester.tap(find.text(en('expense.add')).last);
      await settleAll(tester);
      expect(spent(tester), '€5619.00', reason: 'before the backend answers');
      answer.complete(reply({'expense': expense(2, 1000, 'USD')}, 201));
      await settleAll(tester);
      expectSummary(tester,
          total: '€5619.00', remaining: '€4381.00', percent: 56);

      // Edit it to USD 2,000.
      await tester.tap(find.text('Expense 2'));
      await settle(tester);
      await tester.enterText(find.byType(TextFormField).at(0), '2000');
      await tester.tap(find.text(en('common.save')));
      await settle(tester);
      answer.complete(reply({'expense': expense(2, 2000, 'USD')}));
      await settleAll(tester);
      expectSummary(tester,
          total: '€6555.50', remaining: '€3444.50', percent: 66);

      // Delete it (newest first).
      await tester.tap(find.byIcon(Icons.delete_outline).first);
      await settle(tester);
      await tester.tap(find.text(en('common.delete')));
      await settle(tester);
      answer.complete(reply({'success': true}));
      await settleAll(tester);
      expectSummary(tester,
          total: '€4682.50', remaining: '€5317.50', percent: 47);
      expect(categories(tester), ['Other  €4682.50']);
    });
  });

  test('the "rates unavailable" message exists in all six languages', () {
    final messages = {
      for (final language in AppPreferences.validLanguages)
        AppLocalizations.resolve('expense.ratesUnavailable', language),
    };
    expect(messages, hasLength(6));
    expect(messages, isNot(contains('expense.ratesUnavailable')));
  });
}
