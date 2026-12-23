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
import 'package:frontend/models/trip_model.dart';
import 'package:frontend/screens/expenses/expense_tracker_screen.dart';
import 'package:frontend/services/trip_service.dart';

import 'support/probe_harness.dart';

/// A budget keeps its own currency, whatever the account prefers, and a
/// budget in an unknown currency is never labelled. Mocked backend only.
void main() {
  const rates = {'USD': 1, 'EUR': 0.9365, 'GBP': 0.78357};

  String en(String key, [Map<String, String> params = const {}]) =>
      AppLocalizations.resolve(key, 'en', params: params);

  late Map<String, dynamic> budget;
  late List<Map<String, dynamic>> expenses;
  late List<Map<String, dynamic>> patches;
  late Completer<http.Response> answer;

  Map<String, dynamic> known(num amount, String currency) => {
        'budgetAmount': amount,
        'budgetCurrency': currency,
        'budgetCurrencyKnown': true,
        'unconfirmedBudgetAmount': null,
      };

  /// What the backend sends for a budget older than the currency field;
  /// 'EUR' is only the account's preferred currency.
  Map<String, dynamic> unknown(num amount) => {
        'budgetAmount': null,
        'budgetCurrency': 'EUR',
        'budgetCurrencyKnown': false,
        'unconfirmedBudgetAmount': amount,
      };

  const none = {
    'budgetAmount': null,
    'budgetCurrency': 'EUR',
    'budgetCurrencyKnown': false,
    'unconfirmedBudgetAmount': null,
  };

  http.Response reply(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  /// The backend's answer to a trip save, echoing the budget it stored.
  http.Response savedTrip(num amount, String? currency) => reply({
        'success': true,
        'trip': {
          ...sampleTripJson,
          'budgetAmount': amount,
          'budgetCurrency': currency,
        },
      });

  http.Client client() => MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/rates/base/USD')) return reply({'rates': rates});
        if (request.method == 'PATCH') {
          patches.add(jsonDecode(request.body) as Map<String, dynamic>);
          answer = Completer<http.Response>();
          return answer.future;
        }
        if (path.endsWith('/expenses')) {
          return reply({...budget, 'expenses': expenses});
        }
        return http.Response('{}', 404);
      });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    await TokenStore.instance
        .saveSession(accessToken: 'token', refreshToken: 'refresh');
    budget = known(10000, 'EUR');
    patches = [];
    expenses = [
      {
        'id': 1,
        'tripId': 42,
        'amount': 5000,
        'currency': 'USD',
        'category': 'other',
        'description': 'Hotel',
        'date': '2026-11-25',
        'paymentMethod': 'other',
      },
    ];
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

  Future<void> run(WidgetTester tester, Future<void> Function() body,
          {String account = 'EUR',
          void Function(Future<BudgetChange?>)? onSave}) =>
      http.runWithClient(() async {
        final prefs = AppPreferences.instance;
        await prefs.setLanguage('en');
        await prefs.setCurrency(account);
        await prefs.ensureRates(force: true);
        tester.view.physicalSize = const Size(500, 1800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: ExpenseTrackerScreen(trip: sampleTrip(), onBudgetSave: onSave),
        ));
        await settleAll(tester);
        await body();
      }, client);

  final selector = find.byKey(const Key('budget-currency'));

  String? selected(WidgetTester tester) => tester
      .state<FormFieldState<String>>(selector)
      .value;

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.byTooltip(en('expense.setTripBudget')));
    await settle(tester);
    expect(selector, findsOneWidget);
  }

  Future<void> choose(WidgetTester tester, String currency) async {
    await tester.tap(selector);
    await settle(tester);
    await tester.tap(find.text(currency).last);
    await settle(tester);
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text(en('expense.saveBudget')));
    await settleAll(tester);
  }

  void expectEurTotals() {
    expect(find.text('€10000.00'), findsOneWidget);
    expect(find.text(en('expense.remaining', {'amount': '€5317.50'})),
        findsOneWidget);
    expect(find.text(en('expense.percentUsed', {'n': '47'})), findsOneWidget);
  }

  /// The amount is there, but no currency symbol goes with it.
  void expectUnlabelled(String amount) {
    expect(find.text(amount), findsOneWidget);
    expect(find.text(en('expense.budgetCurrencyUnknown')), findsOneWidget);
    expect(find.text(en('expense.spent')), findsNothing);
    expect(find.text(en('expense.byCategory')), findsNothing);
    expect(find.textContaining('remaining'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  }

  testWidgets('changing the account currency or language leaves it alone',
      (tester) async {
    await run(tester, () async {
      expectEurTotals();
      await AppPreferences.instance.setCurrency('USD');
      await settleAll(tester);
      expectEurTotals();
      expect(find.textContaining(r'$'), findsNothing);

      await AppPreferences.instance.setLanguage('fr');
      await settleAll(tester);
      expect(find.text('€10000.00'), findsOneWidget);
      await AppPreferences.instance.setLanguage('en');
      expect(patches, isEmpty);
    });
  });

  testWidgets('a new budget starts in the account currency, and can differ',
      (tester) async {
    budget = none;
    expenses = [];
    await run(tester, () async {
      await openSheet(tester);
      expect(selected(tester), 'USD');
      await tester.enterText(find.byType(TextFormField), '1500');
      await choose(tester, 'EUR');
      await save(tester);
      expect(patches.single['budgetAmount'], 1500);
      expect(patches.single['budgetCurrency'], 'EUR');
      expect(find.text('€1500.00'), findsOneWidget);
      answer.complete(savedTrip(1500, 'EUR'));
      await settleAll(tester);
      expect(find.text('€1500.00'), findsOneWidget);
    }, account: 'USD');
  });

  testWidgets('editing only the amount keeps its currency', (tester) async {
    await run(tester, () async {
      await openSheet(tester);
      expect(selected(tester), 'EUR');
      await tester.enterText(find.byType(TextFormField), '12000');
      await save(tester);
      expect(patches.single['budgetAmount'], 12000);
      expect(patches.single['budgetCurrency'], 'EUR');
      answer.complete(savedTrip(12000, 'EUR'));
      await settleAll(tester);
      expect(find.text('€12000.00'), findsOneWidget);
    }, account: 'USD');
  });

  testWidgets('changing EUR to USD keeps the number and recounts the totals',
      (tester) async {
    BudgetChange? reported;
    await run(tester, () async {
      await openSheet(tester);
      expect(find.text(en('expense.budgetNotConverted')), findsNothing);
      await choose(tester, 'USD');
      expect(find.text(en('expense.budgetNotConverted')), findsOneWidget);
      await save(tester);
      answer.complete(savedTrip(10000, 'USD'));
      await settleAll(tester);
      expect(patches.single['budgetAmount'], 10000);
      expect(patches.single['budgetCurrency'], 'USD');
      expect(find.text(r'$10000.00'), findsOneWidget);
      expect(find.text(en('expense.remaining', {'amount': r'$5000.00'})),
          findsOneWidget);
      expect(find.text(en('expense.percentUsed', {'n': '50'})), findsOneWidget);
      expect(reported, (budget: (amount: 10000.0, currency: 'USD')));
      expect(patches.single['budgetChanged'], true);
    }, onSave: (save) => save.then((saved) => reported = saved));
  });

  testWidgets('saving without a change sends nothing', (tester) async {
    await run(tester, () async {
      await openSheet(tester);
      await choose(tester, 'USD');
      await choose(tester, 'EUR');
      await save(tester);
      expect(selector, findsNothing);
      expect(patches, isEmpty);
      expectEurTotals();
    });
  });

  group('removing the budget', () {
    final remove = find.text(en('expense.removeBudget'));

    testWidgets('sends an explicit removal', (tester) async {
      BudgetChange? reported;
      await run(tester, () async {
        await openSheet(tester);
        await tester.tap(remove);
        await settleAll(tester);
        expect(find.text(en('expense.setBudgetTitle')), findsOneWidget);
        expect(patches.single, containsPair('budgetChanged', true));
        expect(patches.single, containsPair('budgetAmount', null));
        expect(patches.single, containsPair('budgetCurrency', null));
        answer.complete(reply({
          'success': true,
          'trip': {
            ...sampleTripJson,
            'budgetAmount': null,
            'budgetCurrency': null,
          },
        }));
        await settleAll(tester);
        expect(find.text(en('expense.setBudgetTitle')), findsOneWidget);
        expect(reported, (budget: null));

        // There is nothing left to remove.
        await openSheet(tester);
        expect(remove, findsNothing);
      }, onSave: (save) => save.then((change) => reported = change));
    });

    testWidgets('is undone when it fails', (tester) async {
      await run(tester, () async {
        await openSheet(tester);
        await tester.tap(remove);
        await settleAll(tester);
        answer.completeError(http.ClientException('offline'));
        await settleAll(tester);
        expectEurTotals();
      });
    });

    testWidgets('works for an unknown currency too', (tester) async {
      budget = unknown(10000);
      await run(tester, () async {
        await openSheet(tester);
        await tester.tap(remove);
        await settleAll(tester);
        expect(patches.single, containsPair('budgetAmount', null));
        answer.complete(reply({'success': false}, 500));
        await settleAll(tester);
        expectUnlabelled('10000.00');
      });
    });
  });

  testWidgets('a save lost while offline restores amount and currency',
      (tester) async {
    await run(tester, () async {
      await openSheet(tester);
      await tester.enterText(find.byType(TextFormField), '700');
      await choose(tester, 'USD');
      await save(tester);
      answer.completeError(http.ClientException('offline'));
      await settleAll(tester);
      expectEurTotals();
    });
  });

  testWidgets('a failed save restores amount and currency', (tester) async {
    await run(tester, () async {
      await openSheet(tester);
      await tester.enterText(find.byType(TextFormField), '700');
      await choose(tester, 'USD');
      await save(tester);
      expect(find.text(r'$700.00'), findsOneWidget);
      answer.complete(reply({'success': false}, 500));
      await settleAll(tester);
      expectEurTotals();
      expect(find.text(r'$700.00'), findsNothing);
    });
  });

  group('an unknown currency', () {
    testWidgets('is shown without a symbol or totals, for any account',
        (tester) async {
      budget = unknown(10000);
      for (final account in ['EUR', 'USD']) {
        await run(tester, () async {
          expectUnlabelled('10000.00');
          // The expense keeps its own, known currency.
          expect(find.text(r'$5000.00'), findsOneWidget);
          expect(find.textContaining('€'), findsNothing);
        }, account: account);
      }
      expect(patches, isEmpty);
    });

    testWidgets('is saved only once the user chooses one', (tester) async {
      budget = unknown(10000);
      await run(tester, () async {
        await tester.tap(find.text(en('expense.chooseCurrency')));
        await settle(tester);
        expect(selected(tester), isNull, reason: 'nothing is suggested');
        await save(tester);
        expect(patches, isEmpty);
        expect(selector, findsOneWidget);

        await choose(tester, 'EUR');
        await save(tester);
        expect(patches.single['budgetAmount'], 10000);
        expect(patches.single['budgetCurrency'], 'EUR');
        answer.complete(savedTrip(10000, 'EUR'));
        await settleAll(tester);
        expectEurTotals();
      });
    });

    testWidgets('comes back when confirming it fails', (tester) async {
      budget = unknown(10000);
      await run(tester, () async {
        await tester.tap(find.text(en('expense.chooseCurrency')));
        await settle(tester);
        await choose(tester, 'EUR');
        await save(tester);
        answer.complete(reply({'success': false}, 500));
        await settleAll(tester);
        expectUnlabelled('10000.00');
      });
    });
  });

  testWidgets('a backend without the field never labels or confirms a budget',
      (tester) async {
    budget = {'budgetAmount': 10000, 'budgetCurrency': 'EUR'};
    await run(tester, () async {
      expectUnlabelled('10000.00');
      await tester.tap(find.text(en('expense.chooseCurrency')));
      await settle(tester);
      await choose(tester, 'EUR');
      await save(tester);
      answer.complete(savedTrip(10000, null));
      await settleAll(tester);
      expectUnlabelled('10000.00');
    });
  });

  test('a trip save marks the budget as unchanged unless told', () async {
    await http.runWithClient(() async {
      for (final changed in [null, true]) {
        final save = changed == null
            ? TripService().updateTrip(tripId: 42, trip: sampleTrip())
            : TripService().updateTrip(
                tripId: 42, trip: sampleTrip(), budgetChanged: changed);
        while (patches.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(patches.removeLast()['budgetChanged'], changed ?? false);
        answer.complete(savedTrip(2400, 'EUR'));
        await save;
      }
    }, client);
  });

  testWidgets('without a budget, expenses are shown in the account currency',
      (tester) async {
    budget = none;
    await run(tester, () async {
      expect(find.text(en('expense.setBudgetTitle')), findsOneWidget);
      expect(find.text('Other  €4682.50'), findsOneWidget);
      expect(find.text('€4682.50'), findsOneWidget);
    });
  });

  group('the trip model', () {
    TripModel parse(Map<String, dynamic> budget) =>
        TripModel.fromJson({...sampleTripJson, ...budget});

    test('sends amount and currency, or an explicit null', () {
      final eur = parse({'budgetAmount': 900, 'budgetCurrency': 'eur'});
      expect(eur.toJson(), containsPair('budgetCurrency', 'EUR'));

      final old = parse({'budgetAmount': 900, 'budgetCurrency': null});
      expect(old.toJson(), containsPair('budgetAmount', 900));
      expect(old.toJson(), containsPair('budgetCurrency', null));

      final empty = parse({'budgetAmount': null, 'budgetCurrency': 'EUR'});
      expect(empty.budgetCurrency, isNull);

      final changed = old.withBudget((amount: 5, currency: 'GBP'));
      expect(changed.budgetAmount, 5);
      expect(changed.budgetCurrency, 'GBP');
      expect(changed.itinerary, old.itinerary);
    });

    test('keeps both in the offline cache', () async {
      await http.runWithClient(() async {
        final trips = await TripService().getTrips();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final cached = await TripService().cachedTrips();
        expect(cached, hasLength(trips.length));
        expect(cached.first.budgetAmount, 2400);
        expect(cached.first.budgetCurrency, 'EUR');
      }, fakeBackend);
    });
  });

  test('the new messages exist in all six languages', () {
    for (final key in [
      'expense.budgetCurrencyUnknown',
      'expense.budgetNotConverted',
      'expense.chooseCurrency',
      'expense.removeBudget',
      'expense.notInTotals',
    ]) {
      final messages = {
        for (final language in AppPreferences.validLanguages)
          AppLocalizations.resolve(key, language),
      };
      expect(messages, hasLength(6), reason: key);
      expect(messages, isNot(contains(key)));
    }
  });
}
