import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/core/auth/auth_guard.dart';
import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/ai_error_strings.dart';
import 'package:frontend/core/l10n/ai_recovery_strings.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/screens/trip_details.dart';

import 'support/probe_harness.dart';

/// Phase 3 Step 2: recovery after failed AI operations in Trip details,
/// edit values kept after a failed save, and one AI mutation at a time.
void main() {
  String en(String key) => AppLocalizations.resolve(key, 'en');
  String rec(String key) => AiRecoveryStrings.resolve(key, 'en');
  final serverMessage = AiErrorStrings.resolve('aiError.server', 'en');

  Map<String, dynamic> tripJson({
    String? destination,
    String? firstActivity,
  }) {
    final json = jsonDecode(jsonEncode(sampleTripJson)) as Map<String, dynamic>;
    if (destination != null) json['destination'] = destination;
    if (firstActivity != null) {
      final day = (json['itinerary'] as List).first as Map<String, dynamic>;
      ((day['activities'] as List).first as Map<String, dynamic>)['title'] =
          firstActivity;
    }
    return json;
  }

  http.Response ok(Map<String, dynamic> trip) => http.Response(
        jsonEncode({'success': true, 'trip': trip}),
        200,
        headers: {'content-type': 'application/json'},
      );
  http.Response serverError() => http.Response(
        '{"success":false,"message":"Failed to regenerate itinerary."}',
        500,
        headers: {'content-type': 'application/json'},
      );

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

  IconButton iconButton(WidgetTester tester, String key) =>
      tester.widget<IconButton>(find.byKey(Key(key)));

  List<IconButton> swapButtons(WidgetTester tester) => tester
      .widgetList<IconButton>(
        find.ancestor(
          of: find.byIcon(Icons.swap_horiz, skipOffstage: false),
          matching: find.byType(IconButton, skipOffstage: false),
        ),
      )
      .toList();

  void expectActionsEnabled(WidgetTester tester, bool enabled) {
    final matcher = enabled ? isNotNull : isNull;
    expect(iconButton(tester, 'trip-action-edit').onPressed, matcher);
    expect(iconButton(tester, 'trip-action-regenerate').onPressed, matcher);
  }

  Future<void> startRegenerate(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('trip-action-regenerate')));
    await settle(tester);
    await tester.tap(find.text(en('details.regenerate')));
    await settle(tester);
  }

  Future<void> tapFirstSwap(WidgetTester tester) async {
    final swap = find.byIcon(Icons.swap_horiz).first;
    await tester.ensureVisible(swap);
    await settle(tester);
    await tester.tap(swap);
    await settle(tester);
  }

  Future<void> tapSave(WidgetTester tester) async {
    final save = find.byKey(const Key('edit-trip-save'));
    await tester.ensureVisible(save);
    await tester.pump();
    await tester.tap(save);
    await settle(tester);
  }

  Finder sheetField() => find.descendant(
        of: find.byKey(const Key('edit-trip-sheet')),
        matching: find.byType(TextField),
      );

  // ------------------------------------------------------------------
  // A. Failed regeneration
  // ------------------------------------------------------------------

  group('failed regeneration', () {
    testWidgets('trip and actions stay, reason and Retry shown; Retry '
        'repeats the same regeneration', (tester) async {
      var calls = 0;
      backend.regenerate = (request) async {
        calls++;
        return calls == 1
            ? serverError()
            : ok(tripJson(firstActivity: 'Regenerated walk'));
      };

      await http.runWithClient(() async {
        await openDetails(tester);
        await startRegenerate(tester);

        // Failure: banner with the classified message and Retry.
        expect(find.byKey(const Key('ai-failure-banner')), findsOneWidget);
        expect(find.text(rec('recovery.regenerateFailed')), findsOneWidget);
        expect(
          tester.widget<Text>(find.byKey(const Key('ai-failure-message'))).data,
          serverMessage,
        );
        expect(find.byKey(const Key('ai-failure-retry')), findsOneWidget);

        // Main actions stay visible and enabled; Refresh too.
        expect(find.byKey(const Key('trip-action-edit')), findsOneWidget);
        expect(find.byKey(const Key('trip-action-regenerate')), findsOneWidget);
        expect(find.byTooltip(en('common.refresh')), findsOneWidget);
        expectActionsEnabled(tester, true);

        // Existing trip data is still shown.
        expect(find.text('Rio de Janeiro, Brazil', skipOffstage: false),
            findsWidgets);
        expect(
          find.text('Sunrise walk along Copacabana and Ipanema promenade',
              skipOffstage: false),
          findsWidgets,
        );

        // Retry: no confirmation dialog, same endpoint, no new trip.
        await tester.tap(find.byKey(const Key('ai-failure-retry')));
        await settle(tester);

        expect(find.byType(AlertDialog), findsNothing);
        expect(calls, 2);
        expect(
          backend.aiRequests,
          ['POST /api/trips/42/regenerate', 'POST /api/trips/42/regenerate'],
        );
        expect(find.byKey(const Key('ai-failure-banner')), findsNothing);
        expect(find.text('Regenerated walk', skipOffstage: false), findsOneWidget);
      }, backend.client);
    });

    testWidgets('Dismiss hides the banner without sending anything',
        (tester) async {
      backend.regenerate = (_) async => serverError();
      await http.runWithClient(() async {
        await openDetails(tester);
        await startRegenerate(tester);
        await tester.tap(find.byKey(const Key('ai-failure-dismiss')));
        await settle(tester);
        expect(find.byKey(const Key('ai-failure-banner')), findsNothing);
        expect(backend.aiRequests, hasLength(1));
        expectActionsEnabled(tester, true);
      }, backend.client);
    });
  });

  // ------------------------------------------------------------------
  // B. Failed edit
  // ------------------------------------------------------------------

  group('failed edit', () {
    testWidgets('sheet stays open with the values; retry sends them and '
        'success updates the trip', (tester) async {
      var calls = 0;
      backend.patch = (request) async {
        calls++;
        if (calls == 1) return serverError();
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        return ok(tripJson(destination: body['destination'] as String));
      };

      await http.runWithClient(() async {
        await openDetails(tester);
        await tester.tap(find.byKey(const Key('trip-action-edit')));
        await settle(tester);

        await tester.enterText(sheetField(), 'Lisbon, Portugal');
        await tapSave(tester);
        await settle(tester);

        // Failed: sheet open, values intact, error shown, trip unchanged.
        expect(find.byKey(const Key('edit-trip-sheet')), findsOneWidget);
        expect(
          tester.widget<TextField>(sheetField()).controller!.text,
          'Lisbon, Portugal',
        );
        expect(find.byKey(const Key('edit-trip-error')), findsOneWidget);
        // Step 5: title and reason are separate lines of one status panel.
        expect(find.text(rec('recovery.editFailed')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('edit-trip-error')),
            matching: find.text(serverMessage),
          ),
          findsOneWidget,
        );
        expect(
          iconButton(tester, 'trip-action-edit').onPressed,
          isNotNull,
          reason: 'lock released after failure',
        );

        // Retry with the same values.
        await tapSave(tester);
        await settle(tester);

        expect(calls, 2);
        expect(backend.patchBodies[0]['destination'], 'Lisbon, Portugal');
        expect(backend.patchBodies[1], backend.patchBodies[0]);
        expect(find.byKey(const Key('edit-trip-sheet')), findsNothing);
        expect(find.text('Lisbon, Portugal', skipOffstage: false), findsWidgets);
        expect(find.byKey(const Key('ai-failure-banner')), findsNothing);
      }, backend.client);
    });

    testWidgets('closing after a failure keeps the values for Review changes',
        (tester) async {
      backend.patch = (_) async => serverError();

      await http.runWithClient(() async {
        await openDetails(tester);
        await tester.tap(find.byKey(const Key('trip-action-edit')));
        await settle(tester);
        await tester.enterText(sheetField(), 'Porto, Portugal');
        await tapSave(tester);
        await settle(tester);

        // Close the sheet on purpose (barrier tap).
        await tester.tapAt(const Offset(20, 20));
        await settle(tester);
        expect(find.byKey(const Key('edit-trip-sheet')), findsNothing);

        // Saved trip untouched; banner offers the unsaved values.
        expect(find.text('Rio de Janeiro, Brazil', skipOffstage: false),
            findsWidgets);
        expect(find.text(rec('recovery.editFailedClosed')), findsOneWidget);
        await tester.tap(find.byKey(const Key('ai-failure-retry')));
        await settle(tester);

        expect(find.byKey(const Key('edit-trip-sheet')), findsOneWidget);
        expect(
          tester.widget<TextField>(sheetField()).controller!.text,
          'Porto, Portugal',
        );
        expect(find.byKey(const Key('edit-trip-error')), findsOneWidget);
        expect(backend.patchBodies, hasLength(1), reason: 'no auto retry');
      }, backend.client);
    });

    testWidgets('dismissing an unchanged sheet discards the draft',
        (tester) async {
      await http.runWithClient(() async {
        await openDetails(tester);
        await tester.tap(find.byKey(const Key('trip-action-edit')));
        await settle(tester);
        await tester.enterText(sheetField(), 'Madrid, Spain');
        await tester.tapAt(const Offset(20, 20));
        await settle(tester);

        await tester.tap(find.byKey(const Key('trip-action-edit')));
        await settle(tester);
        expect(
          tester.widget<TextField>(sheetField()).controller!.text,
          'Rio de Janeiro, Brazil',
        );
        expect(backend.patchBodies, isEmpty);
      }, backend.client);
    });
  });

  // ------------------------------------------------------------------
  // C. One AI mutation at a time
  // ------------------------------------------------------------------

  group('operation conflicts', () {
    testWidgets('swap in flight disables Regenerate, Edit and other swaps; '
        'success releases the lock', (tester) async {
      final pending = Completer<http.Response>();
      backend.swap = (_) => pending.future;

      await http.runWithClient(() async {
        await openDetails(tester);
        await tapFirstSwap(tester);

        expectActionsEnabled(tester, false);
        expect(
          iconButton(tester, 'trip-action-regenerate').tooltip,
          rec('recovery.updateInProgress'),
        );
        expect(swapButtons(tester).every((b) => b.onPressed == null), isTrue);

        // Tapping the disabled actions does nothing.
        await tester.tap(find.byKey(const Key('trip-action-regenerate')),
            warnIfMissed: false);
        await tester.tap(find.byKey(const Key('trip-action-edit')),
            warnIfMissed: false);
        await settle(tester);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byKey(const Key('edit-trip-sheet')), findsNothing);

        pending.complete(ok(tripJson(firstActivity: 'Swapped walk')));
        await settle(tester);

        expectActionsEnabled(tester, true);
        expect(swapButtons(tester).every((b) => b.onPressed != null), isTrue);
        expect(backend.aiRequests, ['POST /api/trips/42/swap-activity']);
      }, backend.client);
    });

    testWidgets('a failed swap releases the lock', (tester) async {
      backend.swap = (_) async => serverError();
      await http.runWithClient(() async {
        await openDetails(tester);
        await tapFirstSwap(tester);
        expectActionsEnabled(tester, true);
        expect(swapButtons(tester).every((b) => b.onPressed != null), isTrue);
      }, backend.client);
    });

    testWidgets('regeneration in flight blocks swap and edit; failure '
        'releases the lock', (tester) async {
      final pending = Completer<http.Response>();
      backend.regenerate = (_) => pending.future;

      await http.runWithClient(() async {
        await openDetails(tester);
        await startRegenerate(tester);

        expectActionsEnabled(tester, false);
        expect(swapButtons(tester).every((b) => b.onPressed == null), isTrue);

        pending.complete(serverError());
        await settle(tester);

        expectActionsEnabled(tester, true);
        expect(swapButtons(tester).every((b) => b.onPressed != null), isTrue);
        expect(backend.aiRequests, ['POST /api/trips/42/regenerate']);
      }, backend.client);
    });

    testWidgets('edit save in flight blocks swap and regenerate; success '
        'releases the lock', (tester) async {
      final pending = Completer<http.Response>();
      backend.patch = (_) => pending.future;

      await http.runWithClient(() async {
        await openDetails(tester);
        await tester.tap(find.byKey(const Key('trip-action-edit')));
        await settle(tester);
        await tapSave(tester);
        await settle(tester);

        expectActionsEnabled(tester, false);
        expect(swapButtons(tester).every((b) => b.onPressed == null), isTrue);
        // The sheet's own Save is disabled while saving (no double send).
        expect(
          tester
              .widget<ButtonStyleButton>(
                find.byKey(const Key('edit-trip-save')),
              )
              .onPressed,
          isNull,
        );

        pending.complete(ok(tripJson()));
        await settle(tester);

        expect(find.byKey(const Key('edit-trip-sheet')), findsNothing);
        expectActionsEnabled(tester, true);
        expect(swapButtons(tester).every((b) => b.onPressed != null), isTrue);
        expect(backend.aiRequests, ['PATCH /api/trips/42']);
      }, backend.client);
    });

    testWidgets('a slow trip load cannot overwrite a newer AI result',
        (tester) async {
      backend.swap = (_) async => ok(tripJson(firstActivity: 'Swapped walk'));

      await http.runWithClient(() async {
        await openDetails(tester);

        // Start a refresh whose (older) response arrives late.
        final slowLoad = Completer<http.Response>();
        backend.getTrip = (_) => slowLoad.future;
        await tester.tap(find.byTooltip(en('common.refresh')));
        await tester.pump();

        await tapFirstSwap(tester);
        expect(find.text('Swapped walk', skipOffstage: false), findsOneWidget);

        slowLoad.complete(ok(tripJson()));
        await settle(tester);

        expect(find.text('Swapped walk', skipOffstage: false), findsOneWidget,
            reason: 'stale load replaced the newer trip');
      }, backend.client);
    });
  });

  // ------------------------------------------------------------------
  // D. Localization
  // ------------------------------------------------------------------

  test('every recovery string exists in all six languages', () {
    const languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];
    expect(AiRecoveryStrings.languages, languages);
    for (final entry in AiRecoveryStrings.strings.entries) {
      expect(entry.value.keys.toSet(), languages.toSet(), reason: entry.key);
      final english = entry.value['en']!;
      for (final lang in languages.skip(1)) {
        final text = entry.value[lang]!;
        expect(text.trim(), isNotEmpty, reason: '${entry.key}/$lang');
        expect(text, isNot(english), reason: '${entry.key}/$lang is English');
      }
    }
    // Reused existing keys must be translated too.
    for (final key in ['common.tryAgain', 'details.regenerate']) {
      for (final lang in languages) {
        expect(AppLocalizations.resolve(key, lang), isNot(key));
      }
    }
  });
}

/// Fake backend: AI endpoints and the single-trip GET are programmable,
/// everything else is served by the shared [fakeBackend].
class _Backend {
  Future<http.Response> Function(http.Request)? regenerate;
  Future<http.Response> Function(http.Request)? swap;
  Future<http.Response> Function(http.Request)? patch;
  Future<http.Response> Function(http.Request)? getTrip;

  final aiRequests = <String>[];
  final patchBodies = <Map<String, dynamic>>[];

  final _inner = fakeBackend();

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
        if (request.method == 'GET' && path == '/api/trips/42' &&
            getTrip != null) {
          return getTrip!(request);
        }

        final copy = http.Request(request.method, request.url)
          ..headers.addAll(request.headers);
        copy.bodyBytes = request.bodyBytes;
        return http.Response.fromStream(await _inner.send(copy));
      });

  static Future<http.Response> _unexpected(http.Request request) async =>
      http.Response('{"success":false,"message":"unexpected"}', 500);
}
