import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/core/auth/auth_guard.dart';
import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/ai_loading_strings.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/screens/planner/planner_screen.dart';
import 'package:frontend/screens/trip_details.dart';
import 'package:frontend/services/trip_service.dart';
import 'package:frontend/widgets/ai_loading.dart';
import 'package:frontend/widgets/status_message.dart';

import 'support/probe_harness.dart';

/// Phase 3 Step 4: consistent, honest AI loading feedback and screen-reader
/// announcements (start once; completion/failure through the existing
/// SnackBar or inline error, never twice).
void main() {
  String en(String key) => AppLocalizations.resolve(key, 'en');
  String load(String key) => AiLoadingStrings.resolve(key, 'en');
  const reassure = AiWaitHint.defaultReassureAfter;

  List<String> announced(WidgetTester tester) => [
        for (final a in tester.takeAnnouncements()) a.message,
      ];

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
  });
  tearDown(() => TokenStore.debugForceSecureStorage = null);

  // ------------------------------------------------------------------
  // Planner generation
  // ------------------------------------------------------------------

  group('planner generation', () {
    late int generateRequests;
    late Future<http.Response> Function() generateReply;

    http.Client backend() {
      final inner = fakeBackend();
      return MockClient((request) async {
        if (request.url.path == '/api/trips/generate') {
          generateRequests++;
          return generateReply();
        }
        final copy = http.Request(request.method, request.url)
          ..headers.addAll(request.headers);
        copy.bodyBytes = request.bodyBytes;
        return http.Response.fromStream(await inner.send(copy));
      });
    }

    setUp(() => generateRequests = 0);

    Future<void> openPlannerAndGenerate(WidgetTester tester) async {
      addTearDown(tester.view.reset);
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
        final field = find.text(en(label).toUpperCase()).first;
        await tester.ensureVisible(field);
        await settle(tester);
        await tester.tap(field);
        await settle(tester);
        await tester.tap(find.text('OK'));
        await settle(tester);
      }
      announced(tester); // drop anything before generation
      final create = find.text(en('planner.createWithAI'));
      await tester.ensureVisible(create);
      await settle(tester);
      await tester.tap(create);
      await settle(tester);
    }

    testWidgets('dialog: honest hint, reassurance after a longer wait, no '
        'progress value, button disabled, start announced once',
        (tester) async {
      final pending = Completer<http.Response>();
      generateReply = () => pending.future;

      await http.runWithClient(() async {
        await openPlannerAndGenerate(tester);

        expect(find.text(en('planner.creatingItinerary')), findsOneWidget);
        expect(find.text(load('aiLoading.generateHint')), findsOneWidget);
        expect(find.byKey(const Key('ai-wait-reassurance')), findsNothing);
        // Indeterminate only: no progress value anywhere.
        for (final p in tester.widgetList<ProgressIndicator>(
            find.byType(ProgressIndicator))) {
          expect(p.value, isNull);
        }
        expect(announced(tester), [load('aiLoading.announceGenerateStart')]);

        // The Generate button is disabled; a second tap sends nothing.
        final button = find.ancestor(
          of: find.text(en('planner.buildingItinerary')),
          matching: find.byType(FilledButton),
        );
        expect(tester.widget<FilledButton>(button).onPressed, isNull);

        await tester.pump(reassure - const Duration(seconds: 1));
        expect(find.byKey(const Key('ai-wait-reassurance')), findsNothing);
        await tester.pump(const Duration(seconds: 2));
        expect(find.text(load('aiLoading.stillWorking')), findsOneWidget);

        // The reassurance is visual only; nothing more is spoken.
        expect(announced(tester), isEmpty);
        expect(generateRequests, 1);

        pending.complete(http.Response(
          '{"success":false,"message":"x"}',
          500,
          headers: {'content-type': 'application/json'},
        ));
        await settle(tester);
      }, backend);
    });

    testWidgets('success: dialog closes and completion announced once',
        (tester) async {
      generateReply = () async => http.Response(
            jsonEncode({'success': true, 'trip': sampleTripJson}),
            200,
            headers: {'content-type': 'application/json'},
          );
      await http.runWithClient(() async {
        await openPlannerAndGenerate(tester);
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text(en('planner.creatingItinerary')), findsNothing);
        expect(announced(tester), [
          load('aiLoading.announceGenerateStart'),
          load('aiLoading.announceGenerateDone'),
        ]);
      }, backend);
    });

    testWidgets('failure: loading ends, error via SnackBar only (no extra '
        'announcement)', (tester) async {
      generateReply = () async => http.Response(
            '{"success":false,"message":"Failed"}',
            500,
            headers: {'content-type': 'application/json'},
          );
      await http.runWithClient(() async {
        await openPlannerAndGenerate(tester);
        expect(find.text(en('planner.creatingItinerary')), findsNothing);
        expect(find.text(en('planner.createWithAI')), findsOneWidget);
        expect(find.byType(SnackBar), findsOneWidget);
        expect(announced(tester), [load('aiLoading.announceGenerateStart')]);
      }, backend);
    });
  });

  // ------------------------------------------------------------------
  // Trip details: regenerate, ordinary vs AI save, swap
  // ------------------------------------------------------------------

  group('trip details', () {
    late _Backend backend;
    setUp(() => backend = _Backend());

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
      announced(tester);
    }

    IconButton iconButton(WidgetTester tester, String key) =>
        tester.widget<IconButton>(find.byKey(Key(key)));

    List<IconButton> swapButtons(WidgetTester tester) => tester
        .widgetList<IconButton>(find.ancestor(
          of: find.byIcon(Icons.swap_horiz, skipOffstage: false),
          matching: find.byType(IconButton, skipOffstage: false),
        ))
        .toList();

    void expectUnlocked(WidgetTester tester) {
      expect(iconButton(tester, 'trip-action-edit').onPressed, isNotNull);
      expect(iconButton(tester, 'trip-action-regenerate').onPressed, isNotNull);
      expect(swapButtons(tester).every((b) => b.onPressed != null), isTrue);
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

    Future<void> regenerate(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('trip-action-regenerate')));
      await settle(tester);
      await tester.tap(find.text(en('details.regenerate')));
      await settle(tester);
    }

    testWidgets('regeneration: same hint style as planner, reassurance, '
        'trip still visible, start announced once, success via SnackBar',
        (tester) async {
      final pending = Completer<http.Response>();
      backend.regenerate = (_) => pending.future;

      await http.runWithClient(() async {
        await openDetails(tester);
        await regenerate(tester);

        expect(find.text(en('details.regeneratingItinerary')), findsOneWidget);
        expect(find.text(load('aiLoading.regenerateHint')), findsOneWidget);
        expect(
          tester.widget<Text>(find.byKey(const Key('ai-wait-hint'))).style,
          isNotNull,
        );
        expect(find.text('Rio de Janeiro, Brazil', skipOffstage: false),
            findsWidgets);
        expect(announced(tester),
            [load('aiLoading.announceRegenerateStart')]);

        await tester.pump(reassure + const Duration(seconds: 1));
        expect(find.text(load('aiLoading.stillWorking')), findsOneWidget);
        expect(announced(tester), isEmpty);

        pending.complete(_ok(sampleTripJson));
        await settle(tester);

        expect(find.text(en('details.regeneratingItinerary')), findsNothing);
        expect(find.text(en('details.itineraryRegenerated')), findsOneWidget);
        expect(announced(tester), isEmpty,
            reason: 'the success SnackBar is the announcement');
        expectUnlocked(tester);
      }, backend.client);
    });

    testWidgets('regeneration failure: banner is not a second live region',
        (tester) async {
      backend.regenerate = (_) async => http.Response(
            '{"success":false}',
            500,
            headers: {'content-type': 'application/json'},
          );
      await http.runWithClient(() async {
        await openDetails(tester);
        await regenerate(tester);

        expect(find.byType(SnackBar), findsOneWidget);
        // Step 5: the banner is a StatusMessage; no node inside it may be
        // a live region (the SnackBar already speaks this failure).
        final banner = find.byKey(const Key('ai-failure-banner'));
        expect(tester.widget<StatusMessage>(banner).liveRegion, isFalse);
        expect(
          tester
              .widgetList<Semantics>(find.descendant(
                of: banner,
                matching: find.byType(Semantics),
              ))
              .any((s) => s.properties.liveRegion == true),
          isFalse,
        );
        expect(announced(tester),
            [load('aiLoading.announceRegenerateStart')]);
        expectUnlocked(tester);
      }, backend.client);
    });

    testWidgets('ordinary save: saving wording, no AI hint, no announcement',
        (tester) async {
      final pending = Completer<http.Response>();
      backend.patch = (_) => pending.future;

      await http.runWithClient(() async {
        await openDetails(tester);
        await tester.tap(find.byKey(const Key('trip-action-edit')));
        await settle(tester);
        await tester.enterText(sheetField(), 'Lisbon, Portugal');
        await tapSave(tester);

        expect(find.byKey(const Key('edit-trip-sheet')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('edit-trip-save')),
            matching: find.text(en('details.savingTrip')),
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('edit-trip-ai-hint')), findsNothing);
        expect(find.text(load('aiLoading.rebuildingTitle')), findsNothing);
        expect(announced(tester), isEmpty);
        expect(iconButton(tester, 'trip-action-regenerate').onPressed, isNull);

        pending.complete(_ok(sampleTripJson));
        await settle(tester);
        expect(find.byKey(const Key('edit-trip-sheet')), findsNothing);
        expectUnlocked(tester);
      }, backend.client);
    });

    testWidgets('date change save: AI rebuild wording and hint, announced '
        'once; values kept on failure', (tester) async {
      final pending = Completer<http.Response>();
      backend.patch = (_) => pending.future;

      await http.runWithClient(() async {
        await openDetails(tester);
        await tester.tap(find.byKey(const Key('trip-action-edit')));
        await settle(tester);
        await tester.enterText(sheetField(), 'Lisbon, Portugal');
        await tester.tap(find.descendant(
          of: find.byKey(const Key('edit-trip-sheet')),
          matching: find.byIcon(Icons.event_outlined),
        ));
        await settle(tester);
        await tester.tap(find.text('16'));
        await tester.tap(find.text('OK'));
        await settle(tester);
        // The Material date picker speaks the picked date itself.
        announced(tester);
        await tapSave(tester);

        expect(
          find.descendant(
            of: find.byKey(const Key('edit-trip-save')),
            matching: find.text(load('aiLoading.rebuildingTitle')),
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('edit-trip-ai-hint')), findsOneWidget);
        expect(find.text(load('aiLoading.editHint')), findsWidgets);
        expect(announced(tester), [load('aiLoading.announceEditStart')]);

        pending.complete(http.Response(
          '{"success":false}',
          500,
          headers: {'content-type': 'application/json'},
        ));
        await settle(tester);

        expect(find.byKey(const Key('edit-trip-ai-hint')), findsNothing);
        expect(find.byKey(const Key('edit-trip-error')), findsOneWidget);
        expect(
          tester.widget<TextField>(sheetField()).controller!.text,
          'Lisbon, Portugal',
        );
        expect(announced(tester), isEmpty,
            reason: 'the inline error is the announcement');
        expect(iconButton(tester, 'trip-action-edit').onPressed, isNotNull);
      }, backend.client);
    });

    for (final outcome in ['success', 'failure', 'timeout']) {
      testWidgets('swap $outcome: inline label and spinner end, lock '
          'released, current activity visible until replaced',
          (tester) async {
        final pending = Completer<http.Response>();
        backend.swap = (_) => pending.future;

        await http.runWithClient(() async {
          await openDetails(tester);
          final swap = find.byIcon(Icons.swap_horiz).first;
          await tester.ensureVisible(swap);
          await settle(tester);
          await tester.tap(swap);
          await settle(tester);

          expect(find.byKey(const Key('swap-in-progress')), findsOneWidget);
          expect(find.byTooltip(load('aiLoading.swapInProgress')),
              findsOneWidget);
          expect(swapButtons(tester).every((b) => b.onPressed == null), isTrue,
              reason: 'no repeated swaps');
          expect(
            find.text('Sunrise walk along Copacabana and Ipanema promenade'),
            findsWidgets,
          );
          expect(announced(tester), [load('aiLoading.announceSwapStart')]);

          // Tapping again sends nothing.
          await tester.tap(find.byTooltip(load('aiLoading.swapInProgress')),
              warnIfMissed: false);
          await settle(tester);
          expect(backend.swapRequests, 1);

          switch (outcome) {
            case 'success':
              final json =
                  jsonDecode(jsonEncode(sampleTripJson)) as Map<String, dynamic>;
              (((json['itinerary'] as List).first as Map)['activities']
                  as List)[0]['title'] = 'Swapped walk';
              pending.complete(_ok(json));
              await settle(tester);
            case 'failure':
              pending.complete(http.Response('{"success":false}', 500,
                  headers: {'content-type': 'application/json'}));
              await settle(tester);
            case 'timeout':
              await tester
                  .pump(TripService.aiRequestTimeout + const Duration(seconds: 1));
              await settle(tester);
          }

          expect(find.byKey(const Key('swap-in-progress')), findsNothing);
          expect(
            find.descendant(
              of: find.byType(IconButton),
              matching: find.byType(CircularProgressIndicator),
            ),
            findsNothing,
          );
          expectUnlocked(tester);
          expect(find.byType(SnackBar), findsOneWidget);
          expect(announced(tester), isEmpty,
              reason: 'outcome is spoken by the SnackBar only');
          expect(backend.swapRequests, 1);
        }, backend.client);
      });
    }

    testWidgets('opening the trip announces nothing (not an AI operation)',
        (tester) async {
      await http.runWithClient(() async {
        await openDetails(tester);
        await tester.pump(const Duration(seconds: 2));
        expect(announced(tester), isEmpty);
      }, backend.client);
    });
  });

  test('every loading string exists in all six languages', () {
    const languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];
    expect(AiLoadingStrings.languages, languages);
    for (final entry in AiLoadingStrings.strings.entries) {
      expect(entry.value.keys.toSet(), languages.toSet(), reason: entry.key);
      final english = entry.value['en']!;
      for (final lang in languages.skip(1)) {
        final text = entry.value[lang]!;
        expect(text.trim(), isNotEmpty, reason: '${entry.key}/$lang');
        expect(text, isNot(english), reason: '${entry.key}/$lang is English');
      }
    }
    // No fake progress wording: no percentages or step counters.
    for (final table in AiLoadingStrings.strings.values) {
      for (final text in table.values) {
        expect(text, isNot(contains('%')));
        expect(RegExp(r'\d+\s*/\s*\d+').hasMatch(text), isFalse);
      }
    }
  });
}

http.Response _ok(Map<String, dynamic> trip) => http.Response(
      jsonEncode({'success': true, 'trip': trip}),
      200,
      headers: {'content-type': 'application/json'},
    );

class _Backend {
  Future<http.Response> Function(http.Request)? regenerate;
  Future<http.Response> Function(http.Request)? swap;
  Future<http.Response> Function(http.Request)? patch;
  int swapRequests = 0;
  final _inner = fakeBackend();

  static Future<http.Response> _unexpected(http.Request _) async =>
      http.Response('{"success":false}', 500);

  http.Client client() => MockClient((request) async {
        final path = request.url.path;
        if (request.method == 'POST' && path.endsWith('/regenerate')) {
          return (regenerate ?? _unexpected)(request);
        }
        if (request.method == 'POST' && path.endsWith('/swap-activity')) {
          swapRequests++;
          return (swap ?? _unexpected)(request);
        }
        if (request.method == 'PATCH' && path == '/api/trips/42') {
          return (patch ?? _unexpected)(request);
        }
        final copy = http.Request(request.method, request.url)
          ..headers.addAll(request.headers);
        copy.bodyBytes = request.bodyBytes;
        return http.Response.fromStream(await _inner.send(copy));
      });
}
