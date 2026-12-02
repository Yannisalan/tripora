import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/core/auth/auth_guard.dart';
import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/routes/app_routes.dart';
import 'package:frontend/screens/itinerary/itinerary_screen.dart';
import 'package:frontend/screens/planner/planner_screen.dart';
import 'package:frontend/screens/trip_details.dart';

import 'support/probe_harness.dart';

/// Phase 4 / M1: "Edit trip" on the itinerary screen edits the saved trip
/// in place (`PATCH /api/trips/<id>`) through the existing Trip Details edit
/// sheet. It never returns to the planner, which can only create trips.
void main() {
  String en(String key) => AppLocalizations.resolve(key, 'en');

  final editButton = find.byKey(const Key('itinerary-edit-trip'));
  final sheet = find.byKey(const Key('edit-trip-sheet'));

  late List<String> calls;
  late Map<int, Map<String, dynamic>> serverTrips;
  late List<Map<String, dynamic>> patchBodies;

  Map<String, dynamic> tripJson(int id) =>
      (jsonDecode(jsonEncode(sampleTripJson)) as Map<String, dynamic>)
        ..['id'] = id;

  http.Response ok(Object body) => http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  http.Client backend() {
    final inner = fakeBackend();
    return MockClient((request) async {
      final path = request.url.path;
      final single = RegExp(r'^/api/trips/(\d+)$').firstMatch(path);
      if (request.method == 'POST' && path == '/api/trips/generate') {
        calls.add('POST /api/trips/generate');
        final created = tripJson(77);
        serverTrips[77] = created;
        return ok({'success': true, 'trip': created});
      }
      if (single != null && request.method == 'PATCH') {
        final id = int.parse(single.group(1)!);
        calls.add('PATCH $path');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        patchBodies.add(body);
        final updated = {
          ...serverTrips[id] ?? tripJson(id),
          ...body,
          'id': id,
        };
        serverTrips[id] = updated;
        return ok({'success': true, 'trip': updated});
      }
      if (single != null && request.method == 'GET') {
        final id = int.parse(single.group(1)!);
        return ok({'success': true, 'trip': serverTrips[id] ?? tripJson(id)});
      }
      // Any other trip write would be recorded too (route analytics such
      // as /api/admin/page-view are not trip writes).
      if (request.method != 'GET' && path.startsWith('/api/trips')) {
        calls.add('${request.method} $path');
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
    calls = [];
    patchBodies = [];
    serverTrips = {42: tripJson(42)};
  });
  tearDown(() => TokenStore.debugForceSecureStorage = null);

  Future<void> startApp(WidgetTester tester) async {
    addTearDown(tester.view.reset);
    await pumpShell(tester, const Size(1440, 900));
    await AppPreferences.instance.setLanguage('en');
    await AppPreferences.instance.setAiConsentGiven(true);
  }

  /// Opens the real /itinerary route the planner uses, for [trip].
  Future<void> openItinerary(
    WidgetTester tester,
    Map<String, dynamic> trip,
  ) async {
    AuthGuard.navigatorKey.currentState!
        .pushNamed(AppRoutes.itinerary, arguments: trip);
    await settle(tester);
  }

  Future<void> tapEdit(WidgetTester tester) async {
    await tester.ensureVisible(editButton);
    await settle(tester);
    await tester.tap(editButton);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 600));
  }

  Finder sheetField() =>
      find.descendant(of: sheet, matching: find.byType(TextField));

  Future<void> tapSave(WidgetTester tester) async {
    final save = find.byKey(const Key('edit-trip-save'));
    await tester.ensureVisible(save);
    await tester.pump();
    await tester.tap(save);
    await settle(tester);
  }

  Future<void> closeSheet(WidgetTester tester) async {
    await tester.tapAt(const Offset(20, 20));
    await settle(tester);
  }

  testWidgets('Edit trip replaces the itinerary with Trip Details for the '
      'same trip and opens the edit sheet once', (tester) async {
    await http.runWithClient(() async {
      await startApp(tester);
      await openItinerary(tester, tripJson(42));
      expect(find.byType(ItineraryScreen), findsOneWidget);

      await tapEdit(tester);

      // Replaced, not stacked: the stale itinerary is gone.
      expect(find.byType(ItineraryScreen, skipOffstage: false), findsNothing);
      final details =
          tester.widget<TripDetailsScreen>(find.byType(TripDetailsScreen));
      expect(details.trip.id, 42, reason: 'original id preserved');
      expect(details.openEditOnStart, isTrue);

      expect(sheet, findsOneWidget);
      expect(tester.widget<TextField>(sheetField()).controller!.text,
          'Rio de Janeiro, Brazil');

      // Rebuilds and unrelated updates never reopen it.
      await closeSheet(tester);
      expect(sheet, findsNothing);
      await tester.tap(find.byTooltip(en('common.refresh')));
      await settle(tester);
      await AppPreferences.instance.setLanguage('fr');
      await settle(tester);
      await AppPreferences.instance.setLanguage('en');
      await settle(tester);
      await tester.pump(const Duration(seconds: 2));
      expect(sheet, findsNothing);

      // Cancelling changed nothing and sent nothing.
      expect(calls, isEmpty);
      expect(find.text('Rio de Janeiro, Brazil', skipOffstage: false),
          findsWidgets);
    }, backend);
  });

  testWidgets('saving sends PATCH to the original id, never POST /generate, '
      'and shows the server response', (tester) async {
    await http.runWithClient(() async {
      await startApp(tester);
      await openItinerary(tester, tripJson(42));
      await tapEdit(tester);

      await tester.enterText(sheetField(), 'Lisbon, Portugal');
      await tapSave(tester);

      expect(calls, ['PATCH /api/trips/42']);
      expect(calls, isNot(contains('POST /api/trips/generate')));
      expect(patchBodies.single['destination'], 'Lisbon, Portugal');
      expect(patchBodies.single.containsKey('id'), isFalse,
          reason: 'the id travels in the URL only');
      expect(sheet, findsNothing);
      expect(find.text('Lisbon, Portugal', skipOffstage: false), findsWidgets);
      expect(
        tester.widget<TripDetailsScreen>(find.byType(TripDetailsScreen))
            .trip
            .id,
        42,
      );
      // Still one trip on the "server": no duplicate.
      expect(serverTrips.keys, [42]);
    }, backend);
  });

  for (final bad in <Object?>[null, 'abc', 0, -3, '']) {
    testWidgets('trip id ${bad ?? 'missing'}: no Edit trip action',
        (tester) async {
      await http.runWithClient(() async {
        await startApp(tester);
        final trip = tripJson(1)..remove('id');
        if (bad != null) trip['id'] = bad;
        await openItinerary(tester, trip);
        expect(find.byType(ItineraryScreen), findsOneWidget);
        expect(editButton, findsNothing);
        expect(find.text(en('it.editTrip')), findsNothing);
        // The other action is still there.
        expect(find.widgetWithText(FilledButton, en('flights.search')),
            findsOneWidget);
      }, backend);
    });
  }

  testWidgets('a numeric string id is accepted', (tester) async {
    await http.runWithClient(() async {
      await startApp(tester);
      await openItinerary(tester, tripJson(42)..['id'] = '42');
      await tapEdit(tester);
      expect(
        tester.widget<TripDetailsScreen>(find.byType(TripDetailsScreen))
            .trip
            .id,
        42,
      );
    }, backend);
  });

  testWidgets('ordinary Trip Details visits do not open the sheet',
      (tester) async {
    await http.runWithClient(() async {
      await startApp(tester);
      AuthGuard.navigatorKey.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => TripDetailsScreen(trip: sampleTrip()),
      ));
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(TripDetailsScreen), findsOneWidget);
      expect(sheet, findsNothing);
      expect(
        tester.widget<TripDetailsScreen>(find.byType(TripDetailsScreen))
            .openEditOnStart,
        isFalse,
      );
    }, backend);
  });

  testWidgets('full flow: planner creates once, Edit trip updates that '
      'trip, Back returns to the planner', (tester) async {
    await http.runWithClient(() async {
      await startApp(tester);
      AuthGuard.navigatorKey.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => const PlannerScreen(initialDestination: 'Lisbon'),
      ));
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      for (final key in ['planner.departure', 'planner.return']) {
        final field = find.text(en(key).toUpperCase()).first;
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
      await tester.pump(const Duration(milliseconds: 600));

      // Creating still works: exactly one POST /generate.
      expect(calls, ['POST /api/trips/generate']);
      expect(find.byType(ItineraryScreen), findsOneWidget);

      await tapEdit(tester);
      expect(
        tester.widget<TripDetailsScreen>(find.byType(TripDetailsScreen))
            .trip
            .id,
        77,
      );
      await tester.enterText(sheetField(), 'Porto, Portugal');
      await tapSave(tester);

      expect(calls, ['POST /api/trips/generate', 'PATCH /api/trips/77']);
      expect(serverTrips[77]!['destination'], 'Porto, Portugal');

      // Back from Trip Details lands on the planner, not the stale
      // itinerary.
      await tester.pageBack();
      await settle(tester);
      expect(find.byType(PlannerScreen), findsOneWidget);
      expect(find.byType(ItineraryScreen, skipOffstage: false), findsNothing);
      expect(calls, hasLength(2), reason: 'nothing else sent');
    }, backend);
  });
}
