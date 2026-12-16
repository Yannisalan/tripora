import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/l10n/verify_resend_strings.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/screens/auth/verify_email_screen.dart';
import 'package:frontend/services/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Scriptable stand-in for the backend calls the screen makes.
class FakeAuthService extends AuthService {
  final List<Object> resendScript = [];   // Completer<ResendResult> | ResendResult | Exception
  final List<Object> verifyScript = [];   // Map | Exception
  int resendCalls = 0;
  final List<String> verifiedCodes = [];

  @override
  Future<ResendResult> resendVerificationEmail() async {
    resendCalls += 1;
    final next =
        resendScript.isEmpty ? ResendResult.sent : resendScript.removeAt(0);
    if (next is Completer<ResendResult>) return next.future;
    if (next is Exception) throw next;
    return next as ResendResult;
  }

  @override
  Future<Map<String, dynamic>> verifyEmail(String code) async {
    verifiedCodes.add(code);
    final next = verifyScript.isEmpty
        ? <String, dynamic>{'emailVerified': true}
        : verifyScript.removeAt(0);
    if (next is Exception) throw next;
    return next as Map<String, dynamic>;
  }

  @override
  Future<Map<String, dynamic>> getCurrentUser() async => {
        'user': {'email': 'traveler@example.com', 'emailVerified': false},
      };
}

EmailVerificationException _err(String code, {int? retry}) =>
    EmailVerificationException(code: code, message: code, retryAfterSeconds: retry);

final _resend = find.byKey(const Key('verifyEmailResend'));
final _code = find.byKey(const Key('verifyEmailCode'));

String _label(WidgetTester tester) {
  final button = tester.widget<TextButton>(_resend);
  return (button.child! as Text).data!;
}

bool _enabled(WidgetTester tester) =>
    tester.widget<TextButton>(_resend).onPressed != null;

Future<void> _pump(
  WidgetTester tester,
  FakeAuthService auth, {
  bool codeJustSent = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1400));
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.lightTheme,
      // The screen gets its own route so that "/" (where LoginGate.apply
      // re-roots after a successful verification) is a separate page.
      initialRoute: '/verify-email',
      routes: {
        '/verify-email': (_) => VerifyEmailScreen(
              email: 'traveler@example.com',
              codeJustSent: codeJustSent,
              authService: auth,
            ),
      },
      onGenerateRoute: (settings) => MaterialPageRoute(
        builder: (_) => Scaffold(body: Text('ROUTE ${settings.name}')),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _teardown(WidgetTester tester) async {
  // Dispose the screen so its countdown timer is cancelled.
  await tester.pumpWidget(const SizedBox());
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppPreferences.instance.setLanguage('en');
  });

  testWidgets('resend sits directly below the code field', (tester) async {
    await _pump(tester, FakeAuthService());
    final codeY = tester.getBottomLeft(_code).dy;
    final resendY = tester.getTopLeft(_resend).dy;
    final verifyY = tester.getTopLeft(find.text('Verify email')).dy;
    expect(resendY, greaterThanOrEqualTo(codeY - 1));
    expect(resendY, lessThan(verifyY));
    await _teardown(tester);
  });

  testWidgets('after registration the button waits 60 s, then enables',
      (tester) async {
    final auth = FakeAuthService();
    await _pump(tester, auth, codeJustSent: true);
    expect(_label(tester), 'Send a new code in 60s');
    expect(_enabled(tester), isFalse);

    await tester.pump(const Duration(seconds: 30));
    expect(_label(tester), 'Send a new code in 30s');

    await tester.pump(const Duration(seconds: 30));
    expect(_label(tester), 'Send a new code');
    expect(_enabled(tester), isTrue);
    expect(auth.resendCalls, 0);
    await _teardown(tester);
  });

  testWidgets('reached from sign-in, the server decides: enabled at once',
      (tester) async {
    await _pump(tester, FakeAuthService());
    expect(_label(tester), 'Send a new code');
    expect(_enabled(tester), isTrue);
    await _teardown(tester);
  });

  testWidgets(
      'successful resend: one request, sending state, message, field cleared, '
      '60 s countdown', (tester) async {
    final auth = FakeAuthService();
    final pending = Completer<ResendResult>();
    auth.resendScript.add(pending);
    await _pump(tester, auth);

    await tester.enterText(_code, '111111');
    await tester.tap(_resend);
    await tester.pump();
    expect(_label(tester), 'Sending…');
    expect(_enabled(tester), isFalse);
    expect(find.text('Verify email'), findsOneWidget);

    // Tapping the (disabled) button while sending does nothing.
    await tester.tap(_resend, warnIfMissed: false);
    await tester.pump();
    expect(auth.resendCalls, 1);

    pending.complete(ResendResult.sent);
    await tester.pump();
    expect(find.text('A new code is on its way.'), findsOneWidget);
    expect(tester.widget<TextFormField>(_code).controller!.text, isEmpty);
    expect(_label(tester), 'Send a new code in 60s');
    expect(_enabled(tester), isFalse);

    await tester.pump(const Duration(seconds: 60));
    expect(_enabled(tester), isTrue);
    await _teardown(tester);
  });

  testWidgets('rapid taps in the same frame send exactly one request',
      (tester) async {
    final auth = FakeAuthService();
    auth.resendScript.add(Completer<ResendResult>());
    await _pump(tester, auth);

    final onPressed = tester.widget<TextButton>(_resend).onPressed!;
    onPressed();
    onPressed();
    onPressed();
    await tester.pump();
    expect(auth.resendCalls, 1);
    await _teardown(tester);
  });

  testWidgets('network failure: useful message, button restored, retry works',
      (tester) async {
    final auth = FakeAuthService();
    auth.resendScript.add(_err('network'));
    await _pump(tester, auth);

    await tester.tap(_resend);
    await tester.pump();
    expect(find.text(VerifyResendStrings.strings['verifyResend.network']!['en']!),
        findsOneWidget);
    expect(_enabled(tester), isTrue);
    expect(_label(tester), 'Send a new code');
    expect(find.textContaining('ClientException'), findsNothing);

    await tester.tap(_resend);
    await tester.pump();
    expect(auth.resendCalls, 2);
    expect(find.text('A new code is on its way.'), findsOneWidget);
    expect(find.text(VerifyResendStrings.strings['verifyResend.network']!['en']!),
        findsNothing);
    await _teardown(tester);
  });

  testWidgets('server rate limit locks the button for the server\'s wait',
      (tester) async {
    final auth = FakeAuthService();
    auth.resendScript.add(_err('resend_limited', retry: 1800));
    await _pump(tester, auth);

    await tester.tap(_resend);
    await tester.pump();
    expect(find.text(VerifyResendStrings.strings['verifyResend.tooMany']!['en']!),
        findsOneWidget);
    expect(_label(tester), 'Send a new code in 30 min');
    expect(_enabled(tester), isFalse);

    await tester.pump(const Duration(seconds: 1741));
    expect(_label(tester), 'Send a new code in 59s');
    await tester.pump(const Duration(seconds: 59));
    expect(_enabled(tester), isTrue);
    await _teardown(tester);
  });

  testWidgets('generic 429 from the request limiter is handled the same way',
      (tester) async {
    final auth = FakeAuthService();
    auth.resendScript.add(_err('rate_limited', retry: 90));
    await _pump(tester, auth);
    await tester.tap(_resend);
    await tester.pump();
    expect(find.text(VerifyResendStrings.strings['verifyResend.tooMany']!['en']!),
        findsOneWidget);
    expect(_label(tester), 'Send a new code in 90s');
    await _teardown(tester);
  });

  testWidgets('server cooldown: countdown from the server, no error shown',
      (tester) async {
    final auth = FakeAuthService();
    auth.resendScript.add(_err('resend_cooldown', retry: 42));
    await _pump(tester, auth);

    await tester.tap(_resend);
    await tester.pump();
    expect(find.byKey(const Key('verifyEmailError')), findsNothing);
    expect(_label(tester), 'Send a new code in 42s');
    expect(_enabled(tester), isFalse);
    await _teardown(tester);
  });

  testWidgets('delivery failure (503): message, button restored',
      (tester) async {
    final auth = FakeAuthService();
    auth.resendScript.add(_err('delivery_unavailable'));
    await _pump(tester, auth);
    await tester.tap(_resend);
    await tester.pump();
    expect(find.text(VerifyResendStrings.strings['verifyResend.failed']!['en']!),
        findsOneWidget);
    expect(_enabled(tester), isTrue);
    await _teardown(tester);
  });

  testWidgets('expired code: message, resend, then the newest code verifies',
      (tester) async {
    final auth = FakeAuthService();
    auth.verifyScript.add(_err('code_expired'));
    await _pump(tester, auth);

    await tester.enterText(_code, '111111');
    await tester.tap(find.text('Verify email'));
    await tester.pump();
    expect(find.text('This code has expired. Send a new code and try again.'),
        findsOneWidget);
    expect(_enabled(tester), isTrue);

    await tester.tap(_resend);
    await tester.pump();
    expect(find.text('A new code is on its way.'), findsOneWidget);

    await tester.enterText(_code, '654321');
    await tester.tap(find.text('Verify email'));
    await tester.pumpAndSettle();
    expect(auth.verifiedCodes, ['111111', '654321']);
    expect(find.text('ROUTE /'), findsOneWidget);   // continued to the app
    expect(find.byKey(const Key('verifyEmailCode')), findsNothing);
    await _teardown(tester);
  });

  testWidgets(
      'already verified elsewhere: no "code sent", no countdown, continues',
      (tester) async {
    final auth = FakeAuthService();
    auth.resendScript.add(ResendResult.alreadyVerified);
    await _pump(tester, auth);

    await tester.tap(_resend);
    await tester.pump();
    expect(auth.resendCalls, 1);
    expect(find.text('A new code is on its way.'), findsNothing);
    expect(find.textContaining('Send a new code in'), findsNothing);
    expect(find.text('Your email is already verified.'), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.text('ROUTE /'), findsOneWidget);       // continued to the app
    expect(find.byKey(const Key('verifyEmailCode')), findsNothing);
    expect(auth.verifiedCodes, isEmpty);
    await _teardown(tester);
  });

  testWidgets(
      'already verified after "Sending…": no countdown timer is started',
      (tester) async {
    final auth = FakeAuthService();
    final pending = Completer<ResendResult>();
    auth.resendScript.add(pending);
    await _pump(tester, auth);
    await tester.tap(_resend);
    await tester.pump();
    expect(_label(tester), 'Sending…');
    pending.complete(ResendResult.alreadyVerified);
    await tester.pumpAndSettle();
    // pumpAndSettle would time out if a periodic countdown timer were
    // still scheduling frames; reaching here means none was started.
    expect(find.text('ROUTE /'), findsOneWidget);
    await _teardown(tester);
  });

  testWidgets('session ended during resend: sent to sign-in', (tester) async {
    final auth = FakeAuthService();
    auth.resendScript.add(_err('unauthorized'));
    await _pump(tester, auth);
    await tester.tap(_resend);
    await tester.pumpAndSettle();
    expect(find.text('ROUTE /login'), findsOneWidget);
    await _teardown(tester);
  });

  testWidgets(
      'leaving and coming back: no automatic resend, server rules apply again',
      (tester) async {
    final auth = FakeAuthService();
    await _pump(tester, auth, codeJustSent: true);
    expect(_enabled(tester), isFalse);
    await tester.pumpWidget(const SizedBox());          // navigate away

    await _pump(tester, auth);                          // back via sign-in
    expect(_enabled(tester), isTrue);
    expect(auth.resendCalls, 0);
    await _teardown(tester);
  });

  testWidgets('French labels', (tester) async {
    await AppPreferences.instance.setLanguage('fr');
    final auth = FakeAuthService();
    auth.resendScript.add(_err('network'));
    await _pump(tester, auth);
    await tester.tap(_resend);
    await tester.pump();
    expect(find.text(VerifyResendStrings.strings['verifyResend.network']!['fr']!),
        findsOneWidget);
    await AppPreferences.instance.setLanguage('en');
    await _teardown(tester);
  });

  test('every resend string is translated into every language', () {
    for (final entry in VerifyResendStrings.strings.entries) {
      for (final lang in VerifyResendStrings.languages) {
        final text = entry.value[lang];
        expect(text, isNotNull, reason: '${entry.key} missing $lang');
        expect(text!.trim(), isNotEmpty);
        if (entry.key == 'verifyResend.inMinutes') {
          expect(text, contains('{m}'), reason: '${entry.key} $lang');
        }
      }
    }
  });
}
