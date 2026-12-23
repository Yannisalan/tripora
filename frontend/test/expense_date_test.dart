import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/models/expense_model.dart';
import 'package:frontend/services/expense_service.dart';

/// The server needs the device's UTC offset to know which day "today" is for
/// the user. Mocked backend only.
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    await TokenStore.instance
        .saveSession(accessToken: 'token', refreshToken: 'refresh');
  });
  tearDown(() {
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
  });

  Future<Map<String, dynamic>> sent(
      Future<ExpenseModel> Function() send) async {
    late Map<String, dynamic> body;
    final saved = await http.runWithClient(
      send,
      () => MockClient((request) async {
        body = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode({'expense': body}), 200);
      }),
    );
    // The day survives the round trip.
    expect(saved.toJson()['date'], body['date']);
    return body;
  }

  // Just after local midnight: the day before in UTC, east of Greenwich.
  final expense = ExpenseModel(
    amount: 10,
    currency: 'EUR',
    category: 'food',
    date: DateTime(2026, 12, 24, 0, 5),
  );

  test('creating an expense sends the local day and the UTC offset', () async {
    final body = await sent(
        () => ExpenseService().createExpense(tripId: 1, expense: expense));
    expect(body['date'], '2026-12-24');
    expect(body['utcOffsetMinutes'], DateTime.now().timeZoneOffset.inMinutes);
  });

  test('editing an expense sends the local day and the UTC offset', () async {
    final body = await sent(
        () => ExpenseService().updateExpense(expenseId: 1, expense: expense));
    expect(body['date'], '2026-12-24');
    expect(body['utcOffsetMinutes'], DateTime.now().timeZoneOffset.inMinutes);
  });
}
