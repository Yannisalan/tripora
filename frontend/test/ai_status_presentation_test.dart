import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/core/auth/auth_guard.dart';
import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/ai_loading_strings.dart';
import 'package:frontend/core/l10n/ai_presentation_strings.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/core/utils/itinerary_integrity.dart';
import 'package:frontend/screens/itinerary/itinerary_screen.dart';
import 'package:frontend/screens/trip_details.dart';
import 'package:frontend/widgets/status_message.dart';

import 'support/probe_harness.dart';

/// Phase 3 Step 5: status presentation that never depends on colour alone,
/// and an honest notice when part of a stored itinerary cannot be shown.
void main() {
  const languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];
  String en(String key) => AppLocalizations.resolve(key, 'en');
  String pres(String key, [String lang = 'en']) =>
      AiPresentationStrings.resolve(key, lang);

  Map<String, dynamic> copyTrip() =>
      jsonDecode(jsonEncode(sampleTripJson)) as Map<String, dynamic>;

  /// Day 2 is a string (unreadable) and day 3 has one non-object activity.
  Map<String, dynamic> malformedTrip() {
    final json = copyTrip();
    final days = json['itinerary'] as List;
    days[1] = 'garbled day';
    ((days[2] as Map)['activities'] as List).add(42);
    return json;
  }

  // ------------------------------------------------------------------
  // B. Detection rules (unit)
  // ------------------------------------------------------------------

  group('ItineraryIntegrity', () {
    test('a fully valid itinerary has no problems', () {
      final result = ItineraryIntegrity.inspect(sampleTripJson['itinerary']);
      expect(result.hasProblems, isFalse);
    });

    test('missing optional fields and absent activities are not problems',
        () {
      final result = ItineraryIntegrity.inspect([
        {'day': 1},
        {
          'activities': [
            {'title': 'Only a title'},
            <String, dynamic>{},
          ],
        },
        {'day': 3, 'activities': null},
        {'day': 4, 'activities': []},
      ]);
      expect(result.hasProblems, isFalse);
    });

    test('unreadable days and activities are counted, nothing guessed', () {
      final result = ItineraryIntegrity.inspect(malformedTrip()['itinerary']);
      expect(result.unreadableDays, 1);
      expect(result.unreadableActivities, 1);
      expect(result.unreadableItinerary, isFalse);
      expect(result.hasProblems, isTrue);
    });

    test('activities present but not a list is a problem', () {
      final result = ItineraryIntegrity.inspect([
        {'day': 1, 'activities': 'morning walk'},
      ]);
      expect(result.unreadableActivities, 1);
    });

    test('maps with non-string keys are unreadable (screens cannot read '
        'them either)', () {
      final result = ItineraryIntegrity.inspect([
        {1: 'x'},
      ]);
      expect(result.unreadableDays, 1);
    });

    test('JSON string itineraries: valid is fine, garbage is unreadable', () {
      expect(
        ItineraryIntegrity.inspect(jsonEncode(sampleTripJson['itinerary']))
            .hasProblems,
        isFalse,
      );
      expect(
        ItineraryIntegrity.inspect('{not json').unreadableItinerary,
        isTrue,
      );
      expect(ItineraryIntegrity.inspect(null).hasProblems, isFalse);
      expect(ItineraryIntegrity.inspect('  ').hasProblems, isFalse);
      expect(ItineraryIntegrity.inspect(const []).hasProblems, isFalse);
    });

    test('expected day count is unknown: fewer days than dates is NOT '
        'reported', () {
      // The trip spans 5 dates but only 2 readable days are stored.
      final days = (sampleTripJson['itinerary'] as List).take(2).toList();
      expect(ItineraryIntegrity.inspect(days).hasProblems, isFalse);
    });
  });

  // ------------------------------------------------------------------
  // A/D. Status presentation (component)
  // ------------------------------------------------------------------

  group('StatusMessage', () {
    Future<void> pumpKinds(WidgetTester tester, ThemeData theme) async {
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: Scaffold(
          body: ListView(
            children: [
              for (final kind in StatusKind.values)
                StatusMessage(
                  key: Key('status-${kind.name}'),
                  kind: kind,
                  title: 'Title ${kind.name}',
                  message: 'Message ${kind.name}',
                ),
            ],
          ),
        ),
      ));
    }

    for (final dark in [false, true]) {
      testWidgets('each kind has its own icon, colour and spoken name '
          '(${dark ? 'dark' : 'light'})', (tester) async {
        final handle = tester.ensureSemantics();
        await AppPreferences.instance.setLanguage('en');
        final theme = dark ? AppTheme.darkTheme : AppTheme.lightTheme;
        await pumpKinds(tester, theme);

        final status = theme.extension<AppStatusColors>()!;
        final expected = {
          StatusKind.success: (Icons.check_circle_outline, status.success),
          StatusKind.info: (Icons.info_outline, status.info),
          StatusKind.warning: (Icons.warning_amber_rounded, status.warning),
          StatusKind.error: (Icons.error_outline, status.error),
        };
        final icons = <IconData>{};
        for (final entry in expected.entries) {
          final box = find.byKey(Key('status-${entry.key.name}'));
          final icon = tester.widget<Icon>(
            find.descendant(of: box, matching: find.byType(Icon)),
          );
          expect(icon.icon, entry.value.$1);
          expect(icon.color, entry.value.$2);
          expect(icon.semanticLabel, pres('status.${entry.key.name}'));
          icons.add(icon.icon!);

          // Icon name, title and message are read as ONE node.
          expect(
            tester.getSemantics(find.descendant(
              of: box,
              matching: find.byType(MergeSemantics),
            )),
            matchesSemantics(
              label: '${pres('status.${entry.key.name}')}\n'
                  'Title ${entry.key.name}\nMessage ${entry.key.name}',
            ),
          );
        }
        expect(icons, hasLength(4), reason: 'distinct icons per kind');
        handle.dispose();
      });
    }

    testWidgets('not a live region unless asked', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Column(children: [
            StatusMessage(
              key: Key('quiet'),
              kind: StatusKind.error,
              message: 'm',
            ),
            StatusMessage(
              key: Key('live'),
              kind: StatusKind.error,
              message: 'm',
              liveRegion: true,
            ),
          ]),
        ),
      ));
      bool live(String key) => tester
          .widgetList<Semantics>(find.descendant(
            of: find.byKey(Key(key)),
            matching: find.byType(Semantics),
          ))
          .any((s) => s.properties.liveRegion == true);
      expect(live('quiet'), isFalse);
      expect(live('live'), isTrue);
    });
  });

  // ------------------------------------------------------------------
  // Trip details and itinerary screen integration
  // ------------------------------------------------------------------

  group('screens', () {
    late Map<String, dynamic> served;
    Future<http.Response> Function(http.Request)? regenerate;
    Future<http.Response> Function(http.Request)? swap;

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
        final copy = http.Request(request.method, request.url)
          ..headers.addAll(request.headers);
        copy.bodyBytes = request.bodyBytes;
        return http.Response.fromStream(await inner.send(copy));
      });
    }

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      TokenStore.debugForceSecureStorage = false;
      TokenStore.instance.resetForTesting();
      served = copyTrip();
      regenerate = null;
      swap = null;
    });
    tearDown(() => TokenStore.debugForceSecureStorage = null);

    Future<void> openDetails(
      WidgetTester tester, {
      Size size = const Size(1440, 900),
      ThemeMode? themeMode,
      String lang = 'en',
    }) async {
      addTearDown(tester.view.reset);
      await pumpShell(tester, size, themeMode: themeMode);
      await AppPreferences.instance.setLanguage(lang);
      await AppPreferences.instance.setAiConsentGiven(true);
      AuthGuard.navigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => TripDetailsScreen(
            trip: sampleTrip(),
          ),
        ),
      );
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
    }

    final notice = find.byKey(
      const Key('itinerary-incomplete-notice'),
      skipOffstage: false,
    );

    testWidgets('fully valid itinerary: no notice', (tester) async {
      await http.runWithClient(() async {
        await openDetails(tester);
        expect(notice, findsNothing);
      }, backend);
    });

    testWidgets('fewer stored days than trip dates: no notice (count '
        'unknown)', (tester) async {
      served['itinerary'] = (served['itinerary'] as List).take(2).toList();
      await http.runWithClient(() async {
        await openDetails(tester);
        expect(notice, findsNothing);
      }, backend);
    });

    testWidgets('malformed entries: notice shown, readable days kept, '
        'nothing invented', (tester) async {
      served = malformedTrip();
      await http.runWithClient(() async {
        await openDetails(tester);

        expect(notice, findsOneWidget);
        expect(find.text(pres('itinerary.incompleteTitle'), skipOffstage: false),
            findsOneWidget);
        // Info, not an error, and never mentions the AI.
        expect(tester.widget<StatusMessage>(notice).kind, StatusKind.info);
        for (final lang in languages) {
          for (final key in [
            'itinerary.incompleteTitle',
            'itinerary.incompleteBody',
          ]) {
            expect(pres(key, lang).toLowerCase(),
                isNot(anyOf(contains(' ai '), contains(' ia '),
                    contains(' ki '))),
                reason: '$key/$lang must not blame the AI');
          }
        }

        // Days 1, 3 and 4 are shown; the garbled day 2 is not replaced by
        // any invented day.
        for (final d in [1, 3, 4]) {
          expect(
            find.text('Day $d: Copacabana, Santa Teresa and the historic centre',
                skipOffstage: false),
            findsWidgets,
            reason: 'day $d kept',
          );
        }
        expect(find.textContaining('garbled', skipOffstage: false),
            findsNothing);
        expect(find.textContaining('Day 2:', skipOffstage: false),
            findsNothing);
      }, backend);
    });

    testWidgets('itinerary screen: notice only when entries are unreadable',
        (tester) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      await AppPreferences.instance.setLanguage('en');

      Future<void> show(Map<String, dynamic> trip) async {
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: ItineraryScreen(tripData: {'success': true, 'trip': trip}),
        ));
        await tester.pump(const Duration(milliseconds: 300));
      }

      await show(copyTrip());
      expect(notice, findsNothing);

      await show(malformedTrip());
      expect(notice, findsOneWidget);
      expect(
        find.text('Sunrise walk along Copacabana and Ipanema promenade',
            skipOffstage: false),
        findsWidgets,
      );
    });

    testWidgets('success and error SnackBars carry distinct icons and '
        'spoken names', (tester) async {
      final handle = tester.ensureSemantics();
      var call = 0;
      regenerate = (_) async {
        call++;
        return call == 1
            ? http.Response('{"success":false}', 500,
                headers: {'content-type': 'application/json'})
            : http.Response(jsonEncode({'success': true, 'trip': served}), 200,
                headers: {'content-type': 'application/json'});
      };
      await http.runWithClient(() async {
        await openDetails(tester);
        Future<void> regen() async {
          await tester.tap(find.byKey(const Key('trip-action-regenerate')));
          await settle(tester);
          final confirm = find.text(en('details.regenerate'));
          if (confirm.evaluate().isNotEmpty) {
            await tester.tap(confirm);
            await settle(tester);
          }
        }

        await regen();
        Icon snackIcon() => tester.widget<Icon>(find.descendant(
              of: find.byType(SnackBar),
              matching: find.byType(Icon),
            ));
        expect(snackIcon().icon, Icons.error_outline);
        expect(snackIcon().semanticLabel, pres('status.error'));
        // Failure banner: error icon too, so not colour alone.
        expect(
          tester.widget<StatusMessage>(
              find.byKey(const Key('ai-failure-banner'))).kind,
          StatusKind.error,
        );

        await tester.tap(find.byKey(const Key('ai-failure-retry')));
        await settle(tester);
        expect(snackIcon().icon, Icons.check_circle_outline);
        expect(snackIcon().semanticLabel, pres('status.success'));
        expect(find.bySemanticsLabel(RegExp('^${pres('status.success')}')),
            findsOneWidget);
      }, backend);
      handle.dispose();
    });

    // ----------------------------------------------------------------
    // E. Responsive / theme matrix: failure banner + incomplete notice +
    // swap label + long names. Any overflow fails the test.
    // ----------------------------------------------------------------

    final longActivity =
        'Sunrise walk along the Copacabana, Ipanema and Leblon promenades '
        'with a stop at Arpoador rock and Forte de Copacabana';

    Future<void> exerciseLayout(
      WidgetTester tester, {
      required double width,
      required ThemeMode themeMode,
      required String lang,
    }) async {
      served = malformedTrip();
      final days = served['itinerary'] as List;
      final first = days[0] as Map;
      first['title'] =
          'Day 1: Copacabana, Santa Teresa, Lapa and the historic centre of '
          'Rio de Janeiro';
      ((first['activities'] as List)[0] as Map)['title'] = longActivity;
      regenerate = (_) async => http.Response('{"success":false}', 500,
          headers: {'content-type': 'application/json'});
      final pendingSwap = Completer<http.Response>();
      swap = (_) => pendingSwap.future;

      await openDetails(
        tester,
        size: Size(width, 900),
        themeMode: themeMode,
        lang: lang,
      );

      // Failed regeneration: banner with Retry/Dismiss.
      await tester.tap(find.byKey(const Key('trip-action-regenerate')));
      await settle(tester);
      await tester.tap(find.text(AppLocalizations.resolve(
          'details.regenerate', lang)));
      await settle(tester);
      ScaffoldMessenger.of(tester.element(find.byType(TripDetailsScreen)))
          .removeCurrentSnackBar();
      await settle(tester);

      final retry = find.byKey(const Key('ai-failure-retry'));
      await tester.ensureVisible(retry);
      await settle(tester);
      final retryRect = tester.getRect(retry);
      expect(retryRect.left, greaterThanOrEqualTo(0));
      expect(retryRect.right, lessThanOrEqualTo(width));
      expect(notice, findsOneWidget);
      await tester.ensureVisible(notice);
      await settle(tester);
      expect(tester.getRect(notice).right, lessThanOrEqualTo(width));

      // Swap in progress: label next to a long activity name.
      final swapButton = find.byIcon(Icons.swap_horiz).first;
      await tester.ensureVisible(swapButton);
      await settle(tester);
      await tester.tap(swapButton);
      await settle(tester);
      final label = find.byKey(const Key('swap-in-progress'));
      expect(label, findsOneWidget);
      expect(find.text(AiLoadingStrings.resolve('aiLoading.swapInProgress', lang)),
          findsOneWidget);
      expect(tester.getRect(label).right, lessThanOrEqualTo(width));

      pendingSwap.complete(http.Response('{"success":false}', 500,
          headers: {'content-type': 'application/json'}));
      await settle(tester);
    }

    for (final width in [320.0, 375.0, 430.0, 1440.0]) {
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        testWidgets('layout ${width.toInt()} ${mode.name} (de)',
            (tester) async {
          await http.runWithClient(
            () => exerciseLayout(
              tester,
              width: width,
              themeMode: mode,
              lang: 'de',
            ),
            backend,
          );
        });
      }
    }

    for (final lang in languages) {
      testWidgets('layout 320 light ($lang)', (tester) async {
        await http.runWithClient(
          () => exerciseLayout(
            tester,
            width: 320,
            themeMode: ThemeMode.light,
            lang: lang,
          ),
          backend,
        );
      });
    }
  });

  test('every presentation string exists in all six languages', () {
    expect(AiPresentationStrings.languages, languages);
    for (final entry in AiPresentationStrings.strings.entries) {
      expect(entry.value.keys.toSet(), languages.toSet(), reason: entry.key);
      for (final lang in languages) {
        expect(entry.value[lang]!.trim(), isNotEmpty,
            reason: '${entry.key}/$lang');
      }
    }
    // Long messages must translate (status names may legitimately match,
    // e.g. "Error" in Spanish).
    for (final key in ['itinerary.incompleteTitle', 'itinerary.incompleteBody']) {
      final table = AiPresentationStrings.strings[key]!;
      for (final lang in languages.skip(1)) {
        expect(table[lang], isNot(table['en']), reason: '$key/$lang');
      }
    }
  });
}
