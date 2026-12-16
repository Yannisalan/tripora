import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/services/auth_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _jwtWithExp(int expSeconds) {
  String part(Map<String, Object> value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${part({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${part({'sub': '1', 'exp': expSeconds})}.signature';
}

int _inOneHour() =>
    DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000;

http.Response _json(int status, Map<String, Object> body,
        {Map<String, String> headers = const {}}) =>
    http.Response(jsonEncode(body), status,
        headers: {'content-type': 'application/json', ...headers});

Future<EmailVerificationException> _failure(MockClient client) async {
  try {
    await http.runWithClient(
      () => AuthService().resendVerificationEmail(),
      () => client,
    );
  } on EmailVerificationException catch (error) {
    return error;
  }
  fail('expected EmailVerificationException');
}

void main() {
  late Duration originalTimeout;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    await TokenStore.instance.saveSession(
      accessToken: _jwtWithExp(_inOneHour()),
      refreshToken: 'refresh-token',
    );
    originalTimeout = AuthService.resendTimeout;
  });

  tearDown(() {
    AuthService.resendTimeout = originalTimeout;
    TokenStore.instance.resetForTesting();
    TokenStore.debugForceSecureStorage = null;
  });

  test('success posts to the existing endpoint with the session token',
      () async {
    late http.Request seen;
    final client = MockClient((request) async {
      seen = request;
      return _json(200, {'success': true});
    });
    final result = await http.runWithClient(
      () => AuthService().resendVerificationEmail(),
      () => client,
    );
    expect(result, ResendResult.sent);
    expect(seen.method, 'POST');
    expect(seen.url.path, '/api/auth/verify-email/resend');
    expect(seen.headers['Authorization'], startsWith('Bearer '));
    expect(seen.body, isEmpty);           // no e-mail address is sent
  });

  test('200 with alreadyVerified: true is reported distinctly', () async {
    final client = MockClient((_) async => _json(200, {
          'success': true,
          'alreadyVerified': true,
          'message': 'Your email is already verified.',
        }));
    final result = await http.runWithClient(
      () => AuthService().resendVerificationEmail(),
      () => client,
    );
    expect(result, ResendResult.alreadyVerified);
  });

  test('200 with alreadyVerified false or absent means a code was sent',
      () async {
    for (final body in <Map<String, Object>>[
      {'success': true, 'message': 'A new verification code has been sent.'},
      {'success': true, 'alreadyVerified': false},
      {'success': true, 'alreadyVerified': 'true'},   // only a JSON true counts
    ]) {
      final result = await http.runWithClient(
        () => AuthService().resendVerificationEmail(),
        () => MockClient((_) async => _json(200, body)),
      );
      expect(result, ResendResult.sent, reason: '$body');
    }
  });

  test('200 with an unreadable body is treated as sent, not as verified',
      () async {
    final result = await http.runWithClient(
      () => AuthService().resendVerificationEmail(),
      () => MockClient((_) async => http.Response('', 200)),
    );
    expect(result, ResendResult.sent);
  });

  test('server cooldown keeps its code and wait', () async {
    final e = await _failure(MockClient((_) async => _json(
        429, {'error': 'resend_cooldown', 'retryAfter': 42},
        headers: {'retry-after': '42'})));
    expect(e.code, 'resend_cooldown');
    expect(e.retryAfterSeconds, 42);
  });

  test('inbox budget (resend_limited) keeps its code and wait', () async {
    final e = await _failure(MockClient((_) async =>
        _json(429, {'error': 'resend_limited', 'retryAfter': 1800})));
    expect(e.code, 'resend_limited');
    expect(e.retryAfterSeconds, 1800);
  });

  test('generic limiter 429 uses the Retry-After header', () async {
    final e = await _failure(MockClient((_) async => _json(
        429, {'success': false, 'message': 'Rate limit exceeded.'},
        headers: {'retry-after': '754'})));
    expect(e.code, 'rate_limited');
    expect(e.retryAfterSeconds, 754);
  });

  test('401 means sign in again', () async {
    final e = await _failure(MockClient((_) async =>
        _json(401, {'success': false, 'message': 'Authentication is required.'})));
    expect(e.code, 'unauthorized');
  });

  test('no stored session means sign in again, without a request', () async {
    await TokenStore.instance.clear();
    final e = await _failure(
        MockClient((_) async => fail('no request expected')));
    expect(e.code, 'unauthorized');
  });

  test('503 delivery failure', () async {
    final e = await _failure(MockClient((_) async =>
        _json(503, {'success': false, 'message': 'We could not send the email.'})));
    expect(e.code, 'delivery_unavailable');
  });

  test('network error never leaks the raw exception text', () async {
    final e = await _failure(MockClient((_) async => throw http.ClientException(
        'Failed to fetch', Uri.parse('https://api.example/api/auth/verify-email/resend'))));
    expect(e.code, 'network');
    expect(e.message, isNot(contains('Failed to fetch')));
    expect(e.message, isNot(contains('http')));
  });

  test('a hung request times out as a network failure', () async {
    AuthService.resendTimeout = const Duration(milliseconds: 50);
    final e = await _failure(MockClient((_) async {
      await Future<void>.delayed(const Duration(seconds: 2));
      return _json(200, {'success': true});
    }));
    expect(e.code, 'network');
  });

  test('empty or non-JSON error body does not crash', () async {
    final e = await _failure(
        MockClient((_) async => http.Response('<html>bad gateway</html>', 502)));
    expect(e.code, 'resend_failed');
  });
}
