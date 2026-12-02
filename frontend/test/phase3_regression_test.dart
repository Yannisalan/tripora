import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/core/auth/auth_guard.dart';
import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/ai_error_strings.dart';
import 'package:frontend/core/l10n/ai_loading_strings.dart';
import 'package:frontend/core/l10n/ai_presentation_strings.dart';
import 'package:frontend/core/l10n/ai_recovery_strings.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/network/ai_error.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/screens/planner/planner_screen.dart';
import 'package:frontend/screens/trip_details.dart';
import 'package:frontend/widgets/ai_loading.dart';

import 'support/probe_harness.dart';

/// Phase 3 final regression pass: localization audit across every Phase 3
/// table, and layout checks of the AI states at every probe width that the
/// step-level tests did not already cover. Any overflow fails a test.
void main() {
  const languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];
  const allWidths = <double>[320, 375, 430, 768, 1024, 1280, 1440];

  // ------------------------------------------------------------------
  // G. Localization audit (Steps 1-5)
  // ------------------------------------------------------------------

  final tables = <String, Map<String, Map<String, String>>>{
    'AiErrorStrings': AiErrorStrings.strings,
    'AiRecoveryStrings': AiRecoveryStrings.strings,
    'AiLoadingStrings': AiLoadingStrings.strings,
    'AiPresentationStrings': AiPresentationStrings.strings,
  };

  /// Identical to English on purpose (same word in that language).
  const sameAsEnglish = {
    'status.error/es',
    'status.info/fr',
  };

  group('localization audit', () {
    test('every key in every Phase 3 table has all six languages', () {
      for (final table in tables.entries) {
        for (final entry in table.value.entries) {
          expect(entry.value.keys.toSet(), languages.toSet(),
              reason: '${table.key}: ${entry.key}');
          for (final lang in languages) {
            expect(entry.value[lang]!.trim(), isNotEmpty,
                reason: '${entry.key}/$lang');
          }
        }
      }
    });

    test('no unintended English fallbacks', () {
      for (final table in tables.values) {
        for (final entry in table.entries) {
          for (final lang in languages.skip(1)) {
            if (sameAsEnglish.contains('${entry.key}/$lang')) continue;
            expect(entry.value[lang], isNot(entry.value['en']),
                reason: '${entry.key}/$lang');
          }
        }
      }
    });

    test('no placeholders, unbalanced braces or stray escapes', () {
      for (final table in tables.values) {
        for (final entry in table.entries) {
          for (final text in entry.value.values) {
            expect(text, isNot(contains('{')), reason: entry.key);
            expect(text, isNot(contains('}')), reason: entry.key);
            expect(text, isNot(contains(r'\n')), reason: entry.key);
            expect(text, isNot(contains(r'$')), reason: entry.key);
          }
        }
      }
    });

    test('keys are unique across tables and do not shadow the main table',
        () {
      final seen = <String>{};
      for (final table in tables.values) {
        for (final key in table.keys) {
          expect(seen.add(key), isTrue, reason: 'duplicate $key');
          expect(AppLocalizations.resolve(key, 'en'), key,
              reason: '$key also exists in app_localizations.dart');
        }
      }
    });

    test('every error kind resolves in every language (incl. reused '
        'planner.aiBusy)', () {
      for (final kind in AiErrorKind.values) {
        for (final lang in languages) {
          final text = aiErrorMessage(
            kind == AiErrorKind.busy
                ? const AiBusyException()
                : AiRequestException(kind),
            language: lang,
          );
          expect(text, isNot(startsWith('aiError.')), reason: '$kind/$lang');
          expect(text, isNot(startsWith('planner.')), reason: '$kind/$lang');
        }
      }
    });

    test('reused main-table keys exist in all six languages', () {
      for (final key in [
        'planner.aiBusy',
        'common.tryAgain',
        'details.regenerate',
        'details.savingTrip',
        'details.savingDescription',
        'details.itineraryRegenerated',
        'details.swapSuccess',
        'details.tripUpdated',
        'planner.creatingItinerary',
        'planner.generationFailed',
      ]) {
        for (final lang in languages) {
          expect(AppLocalizations.resolve(key, lang), isNot(key),
              reason: '$key/$lang');
        }
      }
    });
  });

  // ------------------------------------------------------------------
  // H. Layout regression at the remaining widths / states
  // ------------------------------------------------------------------

  group('layout', () {
    late Map<String, dynamic> served;
    Future<http.Response> Function(http.Request)? regenerate;
    Future<http.Response> Function(http.Request)? swap;
    Future<http.Response> Function(http.Request)? patch;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      TokenStore.debugForceSecureStorage = false;
      TokenStore.instance.resetForTesting();
      served = jsonDecode(jsonEncode(sampleTripJson)) as Map<String, dynamic>;
      final days = served['itinerary'] as List;
      days[1] = 'garbled day';
      final first = days[0] as Map;
      first['title'] = 'Day 1: Copacabana, Santa Teresa, Lapa and the '
          'historic centre of Rio de Janeiro';
      ((first['activities'] as List)[0] as Map)['title'] =
          'Sunrise walk along the Copacabana, Ipanema and Leblon promenades '
          'with a stop at Arpoador rock and Forte de Copacabana';
      regenerate = null;
      swap = null;
      patch = null;
    });
    tearDown(() => TokenStore.debugForceSecureStorage = null);

    http.Client backend() {
      final inner = fakeBackend();
      return MockClient((request) async {
        final path = request.url.path;
        if (request.method == 'GET' && path == '/api/trips/42') {
          return http.Response(
            jsonEncode({'success': true, 'trip': served}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.method == 'POST' && path.endsWith('/regenerate')) {
          return regenerate!(request);
        }
        if (request.method == 'POST' && path.endsWith('/swap-activity')) {
          return swap!(request);
        }
        if (request.method == 'PATCH' && path == '/api/trips/42') {
          return patch!(request);
        }
        if (request.method == 'POST' && path == '/api/trips/generate') {
          return Completer<http.Response>().future;
        }
        final copy = http.Request(request.method, request.url)
          ..headers.addAll(request.headers);
        copy.bodyBytes = request.bodyBytes;
        return http.Response.fromStream(await inner.send(copy));
      });
    }

    http.Response fail() => http.Response('{"success":false}', 500,
        headers: {'content-type': 'application/json'});

    Future<void> openDetails(
      WidgetTester tester,
      double width,
      ThemeMode mode,
    ) async {
      addTearDown(tester.view.reset);
      await pumpShell(tester, Size(width, 900), themeMode: mode);
      await AppPreferences.instance.setLanguage('de');
      await AppPreferences.instance.setAiConsentGiven(true);
      AuthGuard.navigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => TripDetailsScreen(trip: sampleTrip()),
        ),
      );
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
    }

    void expectInside(WidgetTester tester, Finder f, double width) {
      final r = tester.getRect(f);
      expect(r.left, greaterThanOrEqualTo(0), reason: '$f');
      expect(r.right, lessThanOrEqualTo(width + 0.01), reason: '$f');
    }

    final modes = [ThemeMode.light, ThemeMode.dark];

    // Trip details: regenerate overlay with reassurance, failure banner,
    // notice and swap label (320/375/430/1440 are in Step 5's matrix).
    for (final width in [768.0, 1024.0, 1280.0]) {
      for (final mode in modes) {
        testWidgets('trip details AI states ${width.toInt()} ${mode.name}',
            (tester) async {
          await http.runWithClient(() async {
            final pendingRegen = Completer<http.Response>();
            regenerate = (_) => pendingRegen.future;
            final pendingSwap = Completer<http.Response>();
            swap = (_) => pendingSwap.future;

            await openDetails(tester, width, mode);
            await tester.tap(find.byKey(const Key('trip-action-regenerate')));
            await settle(tester);
            await tester.tap(
                find.text(AppLocalizations.resolve('details.regenerate', 'de')));
            await settle(tester);
            await tester.pump(AiWaitHint.defaultReassureAfter);
            await settle(tester);
            expect(find.byKey(const Key('ai-wait-reassurance')), findsOneWidget);
            expectInside(tester, find.byKey(const Key('ai-wait-reassurance')),
                width);

            pendingRegen.complete(fail());
            await settle(tester);
            ScaffoldMessenger.of(tester.element(find.byType(TripDetailsScreen)))
                .removeCurrentSnackBar();
            await settle(tester);

            final retry = find.byKey(const Key('ai-failure-retry'));
            await tester.ensureVisible(retry);
            await settle(tester);
            expectInside(tester, retry, width);
            expectInside(
                tester, find.byKey(const Key('ai-failure-dismiss')), width);
            final notice = find.byKey(const Key('itinerary-incomplete-notice'));
            await tester.ensureVisible(notice);
            await settle(tester);
            expectInside(tester, notice, width);

            final swapButton = find.byIcon(Icons.swap_horiz).first;
            await tester.ensureVisible(swapButton);
            await settle(tester);
            await tester.tap(swapButton);
            await settle(tester);
            expectInside(tester, find.byKey(const Key('swap-in-progress')),
                width);
            pendingSwap.complete(fail());
            await settle(tester);
          }, backend);
        });
      }
    }

    // Edit sheet: AI rebuild label + hint, then the error panel, with a
    // long destination, at every width and both themes.
    for (final width in allWidths) {
      for (final mode in modes) {
        testWidgets('edit sheet AI save + error ${width.toInt()} ${mode.name}',
            (tester) async {
          await http.runWithClient(() async {
            final pending = Completer<http.Response>();
            patch = (_) => pending.future;

            await openDetails(tester, width, mode);
            await tester.tap(find.byKey(const Key('trip-action-edit')));
            await settle(tester);
            final field = find.descendant(
              of: find.byKey(const Key('edit-trip-sheet')),
              matching: find.byType(TextField),
            );
            await tester.enterText(field,
                'Saint-Jean-de-Luz, Pyrénées-Atlantiques, Nouvelle-Aquitaine, France');
            await tester.tap(find.descendant(
              of: find.byKey(const Key('edit-trip-sheet')),
              matching: find.byIcon(Icons.event_outlined),
            ));
            await settle(tester);
            await tester.tap(find.text('16'));
            await tester.tap(find.text('OK'));
            await settle(tester);

            final save = find.byKey(const Key('edit-trip-save'));
            await tester.ensureVisible(save);
            await tester.pump();
            await tester.tap(save);
            await settle(tester);
            await tester.pump(AiWaitHint.defaultReassureAfter);
            await settle(tester);

            final hint = find.byKey(const Key('edit-trip-ai-hint'));
            await tester.ensureVisible(hint);
            await settle(tester);
            expectInside(tester, hint, width);
            expectInside(tester, save, width);

            pending.complete(fail());
            await settle(tester);
            final error = find.byKey(const Key('edit-trip-error'));
            await tester.ensureVisible(error);
            await settle(tester);
            expectInside(tester, error, width);
            await tester.ensureVisible(save);
            await settle(tester);
            expectInside(tester, save, width);
            expect(
              tester.widget<ButtonStyleButton>(save).onPressed,
              isNotNull,
              reason: 'Save usable again after the failure',
            );
          }, backend);
        });
      }
    }

    // Planner: generation dialog with reassurance at every width/theme.
    for (final width in allWidths) {
      for (final mode in modes) {
        testWidgets('planner generation dialog ${width.toInt()} ${mode.name}',
            (tester) async {
          addTearDown(tester.view.reset);
          await http.runWithClient(() async {
            await pumpShell(tester, Size(width, 900), themeMode: mode);
            await AppPreferences.instance.setLanguage('de');
            await AppPreferences.instance.setAiConsentGiven(true);
            AuthGuard.navigatorKey.currentState!.push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    const PlannerScreen(initialDestination: 'Lissabon'),
              ),
            );
            await settle(tester);
            await tester.pump(const Duration(milliseconds: 600));
            for (final key in ['planner.departure', 'planner.return']) {
              final f = find
                  .text(AppLocalizations.resolve(key, 'de').toUpperCase())
                  .first;
              await tester.ensureVisible(f);
              await settle(tester);
              await tester.tap(f);
              await settle(tester);
              await tester.tap(find.text('OK'));
              await settle(tester);
            }
            final create = find
                .text(AppLocalizations.resolve('planner.createWithAI', 'de'));
            await tester.ensureVisible(create);
            await settle(tester);
            await tester.tap(create);
            await settle(tester);
            await tester.pump(AiWaitHint.defaultReassureAfter);
            await settle(tester);

            final reassurance = find.byKey(const Key('ai-wait-reassurance'));
            expect(reassurance, findsOneWidget);
            expectInside(tester, reassurance, width);
            expectInside(tester, find.byKey(const Key('ai-wait-hint')), width);
            expect(
              find.text(AiLoadingStrings.resolve('aiLoading.generateHint', 'de')),
              findsOneWidget,
            );

            // Let the shared 60 s timeout fire: the dialog must close and
            // the timeout snackbar must fit too.
            await tester.pump(const Duration(seconds: 41));
            await settle(tester);
            expect(reassurance, findsNothing);
            final snack = find.byType(SnackBar);
            expect(snack, findsOneWidget);
            expectInside(tester, snack, width);
          }, backend);
        });
      }
    }
  });
}
