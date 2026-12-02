import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/auth_guard.dart';
import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/ai_error_strings.dart';
import 'package:frontend/core/l10n/ai_recovery_strings.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/network/ai_error.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/screens/planner/planner_screen.dart';
import 'package:frontend/screens/trip_details.dart';
import 'package:frontend/services/trip_service.dart';

import 'support/probe_harness.dart';

/// Phase 3 Step 3: one 60 s client timeout for every AI trip request,
/// classified as a timeout (never "AI busy"), never retried automatically,
/// and the UI recovers without claiming the backend did nothing. All
/// waiting uses simulated time.
void main() {
  const timeout = TripService.aiRequestTimeout;
  String en(String key) => AppLocalizations.resolve(key, 'en');
  String rec(String key) => AiRecoveryStrings.resolve(key, 'en');
  final timeoutMessage = AiErrorStrings.resolve('aiError.timeout', 'en');

  test('one policy: every AI request uses the same 60 s timeout', () {
    expect(TripService.aiRequestTimeout, const Duration(seconds: 60));
    expect(TripService.generateRequestTimeout, TripService.aiRequestTimeout);
  });

  // ------------------------------------------------------------------
  // Service level: classification and no automatic retry
  // ------------------------------------------------------------------

  group('service timeouts', () {
    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      TokenStore.debugForceSecureStorage = false;
      TokenStore.instance.resetForTesting();
      await TokenStore.instance.saveSession(
        accessToken: 'test-token',
        refreshToken: 'test-refresh',
      );
    });
    tearDown(() => TokenStore.debugForceSecureStorage = null);

    final calls = <String, Future<Object?> Function()>{
      'generateTrip': () => TripService().generateTrip(sampleTrip()),
      'regenerateItinerary': () => TripService().regenerateItinerary(42),
      'swapActivity': () =>
          TripService().swapActivity(tripId: 42, day: 1, time: 'Morning'),
      'updateTrip (AI date edit)': () =>
          TripService().updateTrip(tripId: 42, trip: sampleTrip()),
    };

    for (final entry in calls.entries) {
      testWidgets('${entry.key}: times out at 60 s as timeout, once',
          (tester) async {
        var aiRequests = 0;
        Object? caught;
        var done = false;
        await http.runWithClient(() async {
          unawaited(entry.value().then<void>(
            (_) => done = true,
            onError: (Object e) {
              caught = e;
              done = true;
            },
          ));
          await tester.pump(timeout - const Duration(seconds: 1));
          expect(done, isFalse, reason: 'gave up before 60 s');

          await tester.pump(const Duration(seconds: 2));
          expect(done, isTrue);

          // Much later: still exactly one request (no automatic retry).
          await tester.pump(const Duration(minutes: 5));
        }, () => MockClient((request) {
              if (request.url.path != '/api/auth/refresh') aiRequests++;
              return Completer<http.Response>().future;
            }));

        expect(caught, isA<AiRequestException>());
        expect(caught, isNot(isA<AiBusyException>()));
        expect(classifyAiError(caught!), AiErrorKind.timeout);
        expect(aiErrorMessage(caught!, language: 'en'), timeoutMessage);
        expect('$caught', isNot(contains('http')));
        expect(aiRequests, 1);
      });
    }
  });

  // ------------------------------------------------------------------
  // Trip details: loading ends, lock released, data and values kept
  // ------------------------------------------------------------------

  group('trip details timeouts', () {
    late _Backend backend;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      TokenStore.debugForceSecureStorage = false;
      TokenStore.instance.resetForTesting();
      backend = _Backend();
    });
    tearDown(() => TokenStore.debugForceSecureStorage = null);

    Future<void> openDetails(WidgetTester tester) async {
      addTearDown(tester.view.reset);
      await pumpShell(tester, const Size(1440, 900));
      await AppPreferences.instance.setLanguage('en');
      await AppPreferences.instance.setAiConsentGiven(true);
      AuthGuard.navigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => TripDetailsScreen(trip: sampleTrip()),
        ),
      );
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
    }

    Future<void> passTimeout(WidgetTester tester) async {
      await tester.pump(timeout + const Duration(seconds: 1));
      await settle(tester);
    }

    IconButton iconButton(WidgetTester tester, String key) =>
        tester.widget<IconButton>(find.byKey(Key(key)));

    void expectUnlocked(WidgetTester tester) {
      expect(iconButton(tester, 'trip-action-edit').onPressed, isNotNull);
      expect(iconButton(tester, 'trip-action-regenerate').onPressed, isNotNull);
      final swaps = tester.widgetList<IconButton>(
        find.ancestor(
          of: find.byIcon(Icons.swap_horiz, skipOffstage: false),
          matching: find.byType(IconButton, skipOffstage: false),
        ),
      );
      expect(swaps, isNotEmpty);
      expect(swaps.every((b) => b.onPressed != null), isTrue);
    }

    void expectTripDataKept() {
      expect(find.text('Rio de Janeiro, Brazil', skipOffstage: false),
          findsWidgets);
      expect(
        find.text('Sunrise walk along Copacabana and Ipanema promenade',
            skipOffstage: false),
        findsWidgets,
      );
    }

    Finder sheetField() => find.descendant(
          of: find.byKey(const Key('edit-trip-sheet')),
          matching: find.byType(TextField),
        );

    Future<void> tapSave(WidgetTester tester) async {
      final save = find.byKey(const Key('edit-trip-save'));
      await tester.ensureVisible(save);
      await tester.pump();
      await tester.tap(save);
      await settle(tester);
    }

    testWidgets('regenerate timeout: overlay ends, lock released, honest '
        'banner, explicit Retry sends exactly one more request',
        (tester) async {
      var calls = 0;
      backend.regenerate = (_) {
        calls++;
        return calls == 1
            ? Completer<http.Response>().future
            : Future.value(_ok(_tripJson(firstActivity: 'Regenerated walk')));
      };

      await http.runWithClient(() async {
        await openDetails(tester);
        await tester.tap(find.byKey(const Key('trip-action-regenerate')));
        await settle(tester);
        await tester.tap(find.text(en('details.regenerate')));
        await settle(tester);
        expect(find.text(en('details.regeneratingItinerary')), findsOneWidget);

        await passTimeout(tester);

        expect(find.text(en('details.regeneratingItinerary')), findsNothing);
        expectUnlocked(tester);
        expectTripDataKept();
        expect(find.text(rec('recovery.regenerateTimedOut')), findsOneWidget);
        expect(find.text(rec('recovery.regenerateFailed')), findsNothing,
            reason: 'must not claim the itinerary is unchanged');
        expect(
          tester.widget<Text>(find.byKey(const Key('ai-failure-message'))).data,
          timeoutMessage,
        );

        // No automatic retry, even much later.
        await tester.pump(const Duration(minutes: 3));
        expect(calls, 1);

        await tester.tap(find.byKey(const Key('ai-failure-retry')));
        await settle(tester);
        expect(calls, 2);
        expect(find.text('Regenerated walk', skipOffstage: false),
            findsOneWidget);
        expect(backend.aiRequests.where((r) => r.contains('generate')),
            everyElement('POST /api/trips/42/regenerate'));
      }, backend.client);
    });

    testWidgets('swap timeout: spinner ends, lock released, trip kept, '
        'no automatic retry', (tester) async {
      backend.swap = (_) => Completer<http.Response>().future;

      await http.runWithClient(() async {
        await openDetails(tester);
        final swap = find.byIcon(Icons.swap_horiz).first;
        await tester.ensureVisible(swap);
        await settle(tester);
        await tester.tap(swap);
        await settle(tester);
        expect(iconButton(tester, 'trip-action-regenerate').onPressed, isNull);

        await passTimeout(tester);

        expectUnlocked(tester);
        expectTripDataKept();
        expect(find.text(timeoutMessage), findsOneWidget);

        await tester.pump(const Duration(minutes: 3));
        expect(backend.aiRequests, ['POST /api/trips/42/swap-activity']);
      }, backend.client);
    });

    testWidgets('AI date edit timeout: sheet stays open with the values, '
        'honest message, explicit retry resends them', (tester) async {
      var calls = 0;
      backend.patch = (request) {
        calls++;
        if (calls == 1) return Completer<http.Response>().future;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        return Future.value(_ok(_tripJson(
          destination: body['destination'] as String,
          endDate: body['endDate'] as String,
        )));
      };

      await http.runWithClient(() async {
        await openDetails(tester);
        await tester.tap(find.byKey(const Key('trip-action-edit')));
        await settle(tester);

        await tester.enterText(sheetField(), 'Lisbon, Portugal');
        // Change the end date: the backend rebuilds the itinerary with AI.
        await tester.tap(find.descendant(
          of: find.byKey(const Key('edit-trip-sheet')),
          matching: find.byIcon(Icons.event_outlined),
        ));
        await settle(tester);
        await tester.tap(find.text('16'));
        await tester.tap(find.text('OK'));
        await settle(tester);

        await tapSave(tester);
        await passTimeout(tester);

        expect(find.byKey(const Key('edit-trip-sheet')), findsOneWidget);
        expect(
          tester.widget<TextField>(sheetField()).controller!.text,
          'Lisbon, Portugal',
        );
        // Step 5: title and reason are separate lines of one status panel.
        expect(find.text(rec('recovery.editTimedOut')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('edit-trip-error')),
            matching: find.text(timeoutMessage),
          ),
          findsOneWidget,
        );
        expect(find.textContaining(rec('recovery.editFailed')), findsNothing,
            reason: 'must not claim the changes were not saved');
        expect(
          tester
              .widget<ButtonStyleButton>(find.byKey(const Key('edit-trip-save')))
              .onPressed,
          isNotNull,
          reason: 'loading ended',
        );
        expect(iconButton(tester, 'trip-action-edit').onPressed, isNotNull,
            reason: 'lock released');

        await tester.pump(const Duration(minutes: 3));
        expect(calls, 1, reason: 'no automatic retry');

        await tapSave(tester);
        expect(calls, 2);
        expect(backend.patchBodies[0]['endDate'], startsWith('2027-03-16'));
        expect(backend.patchBodies[1], backend.patchBodies[0]);
        expect(find.byKey(const Key('edit-trip-sheet')), findsNothing);
        expect(find.text('Lisbon, Portugal', skipOffstage: false),
            findsWidgets);
      }, backend.client);
    });
  });

  // ------------------------------------------------------------------
  // Planner: generation dialog ends, form kept, honest hint, no retry
  // ------------------------------------------------------------------

  testWidgets('generate timeout: dialog closes, button re-enabled, values '
      'kept, My Trips hint, one request', (tester) async {
    addTearDown(tester.view.reset);
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    addTearDown(() => TokenStore.debugForceSecureStorage = null);

    var generateRequests = 0;
    final inner = fakeBackend();
    http.Client backend() => MockClient((request) async {
          if (request.url.path == '/api/trips/generate') {
            generateRequests++;
            return Completer<http.Response>().future;
          }
          final copy = http.Request(request.method, request.url)
            ..headers.addAll(request.headers);
          copy.bodyBytes = request.bodyBytes;
          return http.Response.fromStream(await inner.send(copy));
        });

    await http.runWithClient(() async {
      await pumpShell(tester, const Size(1440, 900));
      await AppPreferences.instance.setLanguage('en');
      await AppPreferences.instance.setAiConsentGiven(true);
      AuthGuard.navigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const PlannerScreen(initialDestination: 'Lisbon'),
        ),
      );
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 600));

      for (final label in ['planner.departure', 'planner.return']) {
        // The planner shows date labels upper-cased.
        final field = find.text(en(label).toUpperCase()).first;
        await tester.ensureVisible(field);
        await settle(tester);
        await tester.tap(field);
        await settle(tester);
        await tester.tap(find.text('OK'));
        await settle(tester);
      }

      final create = find.text(en('planner.createWithAI'));
      await tester.ensureVisible(create);
      await settle(tester);
      await tester.tap(create);
      await settle(tester);
      expect(find.text(en('planner.creatingItinerary')), findsOneWidget);
      expect(generateRequests, 1);

      await tester.pump(timeout + const Duration(seconds: 1));
      await settle(tester);

      expect(find.text(en('planner.creatingItinerary')), findsNothing);
      expect(find.text(en('planner.createWithAI')), findsOneWidget);
      expect(find.text(en('planner.buildingItinerary')), findsNothing);
      expect(
        find.text('$timeoutMessage\n${rec('recovery.generateTimedOut')}'),
        findsOneWidget,
      );
      expect(find.text(en('planner.aiBusy')), findsNothing);
      expect(
        tester
            .widgetList<EditableText>(find.byType(EditableText))
            .any((e) => e.controller.text == 'Lisbon'),
        isTrue,
        reason: 'destination kept',
      );

      await tester.pump(const Duration(minutes: 3));
      expect(generateRequests, 1, reason: 'no automatic retry / new trip');
    }, backend);
  });

  test('timeout strings exist in all six languages', () {
    const keys = [
      'recovery.regenerateTimedOut',
      'recovery.editTimedOut',
      'recovery.editTimedOutClosed',
      'recovery.generateTimedOut',
    ];
    for (final key in keys) {
      final table = AiRecoveryStrings.strings[key]!;
      expect(table.keys.toSet(), AiRecoveryStrings.languages.toSet(),
          reason: key);
      for (final lang in AiRecoveryStrings.languages.skip(1)) {
        expect(table[lang], isNot(table['en']), reason: '$key/$lang');
      }
    }
  });
}

Map<String, dynamic> _tripJson({
  String? destination,
  String? firstActivity,
  String? endDate,
}) {
  final json = jsonDecode(jsonEncode(sampleTripJson)) as Map<String, dynamic>;
  if (destination != null) json['destination'] = destination;
  if (endDate != null) json['endDate'] = endDate;
  if (firstActivity != null) {
    final day = (json['itinerary'] as List).first as Map<String, dynamic>;
    ((day['activities'] as List).first as Map<String, dynamic>)['title'] =
        firstActivity;
  }
  return json;
}

http.Response _ok(Map<String, dynamic> trip) => http.Response(
      jsonEncode({'success': true, 'trip': trip}),
      200,
      headers: {'content-type': 'application/json'},
    );

/// Programmable AI endpoints; everything else from [fakeBackend].
class _Backend {
  Future<http.Response> Function(http.Request)? regenerate;
  Future<http.Response> Function(http.Request)? swap;
  Future<http.Response> Function(http.Request)? patch;

  final aiRequests = <String>[];
  final patchBodies = <Map<String, dynamic>>[];
  final _inner = fakeBackend();

  static Future<http.Response> _unexpected(http.Request _) async =>
      http.Response('{"success":false}', 500);

  http.Client client() => MockClient((request) async {
        final path = request.url.path;
        final label = '${request.method} $path';
        if (request.method == 'POST' && path.endsWith('/regenerate')) {
          aiRequests.add(label);
          return (regenerate ?? _unexpected)(request);
        }
        if (request.method == 'POST' && path.endsWith('/swap-activity')) {
          aiRequests.add(label);
          return (swap ?? _unexpected)(request);
        }
        if (request.method == 'POST' && path == '/api/trips/generate') {
          aiRequests.add(label);
          return _unexpected(request);
        }
        if (request.method == 'PATCH' && path == '/api/trips/42') {
          aiRequests.add(label);
          patchBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          return (patch ?? _unexpected)(request);
        }
        final copy = http.Request(request.method, request.url)
          ..headers.addAll(request.headers);
        copy.bodyBytes = request.bodyBytes;
        return http.Response.fromStream(await _inner.send(copy));
      });
}
