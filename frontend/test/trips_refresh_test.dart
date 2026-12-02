import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/models/trip_model.dart';
import 'package:frontend/screens/home/home_screen.dart';
import 'package:frontend/screens/main_shell.dart';
import 'package:frontend/screens/trip_details.dart';
import 'package:frontend/screens/trips/trips_screen.dart';
import 'package:frontend/services/trip_service.dart';
import 'package:frontend/widgets/shimmer_loader.dart';

import 'support/probe_harness.dart';

/// Phase 4 / M2: Home and My Trips (kept alive in the shell's
/// IndexedStack) reload quietly after a confirmed trip change made
/// anywhere, and once after a write whose outcome is unknown. Tab switches
/// alone never reload. Mocked backend only.
void main() {
  String en(String key) => AppLocalizations.resolve(key, 'en');

  /// Server-side trips, served by GET /api/trips at request time.
  late Map<int, Map<String, dynamic>> server;
  late int listGets;
  late List<String> writes;

  /// When set, each GET /api/trips waits for its own completer (in arrival
  /// order) and answers with the server state captured on ARRIVAL.
  List<Completer<void>>? listGates;

  /// Next write answer, or null for the default success.
  http.Response Function(http.Request)? failNextWrite;
  bool listFails = false;
  bool listNetworkDown = false;

  Map<String, dynamic> trip(int id, String destination, {String start = '2027-03-10'}) {
    final json = jsonDecode(jsonEncode(sampleTripJson)) as Map<String, dynamic>;
    json['id'] = id;
    json['destination'] = destination;
    json['startDate'] = start;
    json['endDate'] = start;
    json['itinerary'] = [(json['itinerary'] as List).first];
    return json;
  }

  http.Response ok(Object body) => http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  http.Client backend() {
    final inner = fakeBackend();
    return MockClient((request) async {
      final path = request.url.path;
      final method = request.method;

      if (method == 'GET' && path == '/api/trips') {
        listGets++;
        if (listNetworkDown) {
          throw http.ClientException('Failed to fetch', request.url);
        }
        final snapshot = server.values
            .map((t) => jsonDecode(jsonEncode(t)))
            .toList();
        final gates = listGates;
        if (gates != null) {
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
        }
        if (listFails) {
          return http.Response('{"success":false,"message":"boom"}', 500);
        }
        return ok({'success': true, 'trips': snapshot});
      }

      final single = RegExp(r'^/api/trips/(\d+)(/.*)?$').firstMatch(path);
      final isWrite = method != 'GET' &&
          (path == '/api/trips/generate' || single != null);
      if (isWrite) {
        writes.add('$method $path');
        final failure = failNextWrite;
        if (failure != null) {
          failNextWrite = null;
          return failure(request);
        }
        if (path == '/api/trips/generate') {
          final created = trip(50, 'Lisbon, Portugal', start: '2027-01-05');
          server[50] = created;
          return ok({'success': true, 'trip': created});
        }
        final id = int.parse(single!.group(1)!);
        final sub = single.group(2);
        if (method == 'DELETE') {
          server.remove(id);
          return ok({'success': true});
        }
        final updated = Map<String, dynamic>.from(server[id]!);
        if (method == 'PATCH') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          updated['destination'] = body['destination'];
        } else if (sub == '/regenerate') {
          updated['destination'] = 'Regenerated City, Chile';
        } else if (sub == '/swap-activity') {
          updated['destination'] = 'Swapped City, Peru';
        }
        server[id] = updated;
        return ok({'success': true, 'trip': updated});
      }

      if (method == 'GET' && single != null && single.group(2) == null) {
        final id = int.parse(single.group(1)!);
        return ok({'success': true, 'trip': server[id] ?? trip(id, 'Gone')});
      }

      final copy = http.Request(method, request.url)
        ..headers.addAll(request.headers);
      copy.bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await inner.send(copy));
    });
  }

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    server = {42: trip(42, 'Rio de Janeiro, Brazil')};
    listGets = 0;
    writes = [];
    listGates = null;
    failNextWrite = null;
    listFails = false;
    listNetworkDown = false;
    MainShell.currentIndex.value = 0;
  });
  tearDown(() {
    TokenStore.debugForceSecureStorage = null;
    MainShell.currentIndex.value = 0;
  });

  Future<void> startShell(WidgetTester tester) async {
    addTearDown(tester.view.reset);
    await pumpShell(tester, const Size(1440, 900));
    await AppPreferences.instance.setLanguage('en');
    await AppPreferences.instance.setAiConsentGiven(true);
    await settle(tester);
  }

  Finder inScreen(Type screen, String text) => find.descendant(
        of: find.byType(screen, skipOffstage: false),
        matching: find.textContaining(text, skipOffstage: false),
        skipOffstage: false,
      );

  void expectBoth(String text, {bool shown = true}) {
    final matcher = shown ? findsWidgets : findsNothing;
    expect(inScreen(TripsScreen, text), matcher, reason: 'My Trips: $text');
    expect(inScreen(HomeScreen, text), matcher, reason: 'Home: $text');
  }

  testWidgets('start-up still shares one GET /api/trips', (tester) async {
    await http.runWithClient(() async {
      await startShell(tester);
      expect(listGets, 1);
      expectBoth('Rio de Janeiro');
    }, backend);
  });

  final mutations = <String, (Future<Object?> Function(), String)>{
    'generate': (
      () => TripService().generateTrip(TripModel.fromJson(trip(0, 'Lisbon, Portugal'))),
      'Lisbon',
    ),
    'update': (
      () => TripService().updateTrip(
            tripId: 42,
            trip: TripModel.fromJson(trip(42, 'Madrid, Spain')),
          ),
      'Madrid',
    ),
    'regenerate': (() => TripService().regenerateItinerary(42), 'Regenerated City'),
    'swap': (
      () => TripService().swapActivity(tripId: 42, day: 1, time: 'Morning'),
      'Swapped City',
    ),
  };

  for (final entry in mutations.entries) {
    testWidgets('successful ${entry.key} refreshes Home and My Trips with '
        'one shared GET', (tester) async {
      await http.runWithClient(() async {
        await startShell(tester);
        expectBoth(entry.value.$2, shown: false);
        final before = TripService.tripsRevision.value;

        await entry.value.$1();
        await settle(tester);

        expect(TripService.tripsRevision.value, before + 1);
        expect(listGets, 2, reason: 'exactly one refresh GET, shared');
        expectBoth(entry.value.$2);
      }, backend);
    });
  }

  testWidgets('successful delete removes the trip from both lists',
      (tester) async {
    await http.runWithClient(() async {
      server[43] = trip(43, 'Kyoto, Japan', start: '2027-02-01');
      await startShell(tester);
      expectBoth('Kyoto');

      await TripService().deleteTrip(43);
      await settle(tester);

      expect(listGets, 2);
      expectBoth('Kyoto', shown: false);
      expectBoth('Rio de Janeiro');
    }, backend);
  });

  final failures = <String, http.Response Function(http.Request)>{
    '500': (_) => http.Response('{"success":false}', 500,
        headers: {'content-type': 'application/json'}),
    '503 ai_busy': (_) => http.Response(
        '{"error":"ai_busy","message":"busy"}', 503,
        headers: {'content-type': 'application/json'}),
    '400': (_) => http.Response('{"success":false,"message":"bad"}', 400,
        headers: {'content-type': 'application/json'}),
  };
  for (final entry in failures.entries) {
    testWidgets('a failed write (${entry.key}) does not refresh',
        (tester) async {
      await http.runWithClient(() async {
        await startShell(tester);
        final revision = TripService.tripsRevision.value;
        final resync = TripService.tripsResync.value;
        failNextWrite = entry.value;
        await expectLater(
          TripService().regenerateItinerary(42),
          throwsA(anything),
        );
        await settle(tester);
        expect(listGets, 1);
        expect(TripService.tripsRevision.value, revision);
        expect(TripService.tripsResync.value, resync);
      }, backend);
    });
  }

  testWidgets('timeout: one resync GET shows what the server saved',
      (tester) async {
    await http.runWithClient(() async {
      await startShell(tester);
      final revision = TripService.tripsRevision.value;
      final resync = TripService.tripsResync.value;
      // The backend saves the change, but its answer never arrives.
      final hang = Completer<http.Response>();
      Object? caught;
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/regenerate')) {
          writes.add('POST ${request.url.path}');
          server[42] = Map<String, dynamic>.from(server[42]!)
            ..['destination'] = 'Saved Anyway, Italy';
          return hang.future;
        }
        // Forward a fresh copy: a request can only be finalized once.
        final copy = http.Request(request.method, request.url)
          ..headers.addAll(request.headers);
        copy.bodyBytes = request.bodyBytes;
        return http.Response.fromStream(await backend().send(copy));
      });
      await http.runWithClient(() async {
        unawaited(TripService().regenerateItinerary(42).then<void>(
              (_) {},
              onError: (Object e) => caught = e,
            ));
        await tester.pump(TripService.aiRequestTimeout + const Duration(seconds: 1));
        await settle(tester);
      }, () => client);

      expect(caught, isA<AiRequestException>());
      expect((caught! as AiRequestException).kind, AiErrorKind.timeout);
      expect(writes.where((w) => w.endsWith('/regenerate')), hasLength(1),
          reason: 'never retried');
      expect(TripService.tripsRevision.value, revision,
          reason: 'not reported as a completed change');
      expect(TripService.tripsResync.value, resync + 1);
      expect(listGets, 2, reason: 'one quiet re-read');
      expectBoth('Saved Anyway');
    }, backend);
  });

  testWidgets('tab switches never send extra requests', (tester) async {
    await http.runWithClient(() async {
      await startShell(tester);
      for (var i = 0; i < 10; i++) {
        for (final tab in [3, 0, 1, 3, 4, 0]) {
          MainShell.currentIndex.value = tab;
          await tester.pump(const Duration(milliseconds: 50));
        }
      }
      await settle(tester);
      expect(listGets, 1);
    }, backend);
  });

  testWidgets('quiet refresh keeps the list visible (no skeleton), then '
      'shows the new data', (tester) async {
    await http.runWithClient(() async {
      await startShell(tester);
      MainShell.currentIndex.value = 3;
      await settle(tester);
      listGates = [];

      await TripService().updateTrip(
        tripId: 42,
        trip: TripModel.fromJson(trip(42, 'Madrid, Spain')),
      );
      await settle(tester);

      // Refresh in flight: old list still on screen, no skeleton.
      expect(listGates, hasLength(1));
      expect(find.byType(TripsScreenShimmer), findsNothing);
      expect(inScreen(TripsScreen, 'Rio de Janeiro'), findsWidgets);

      listGates!.single.complete();
      await settle(tester);
      expect(inScreen(TripsScreen, 'Madrid'), findsWidgets);
      expect(inScreen(TripsScreen, 'Rio de Janeiro'), findsNothing);
    }, backend);
  });

  testWidgets('quiet refresh failure (500 or offline) keeps the list, no '
      'error page', (tester) async {
    await http.runWithClient(() async {
      await startShell(tester);
      MainShell.currentIndex.value = 3;
      await settle(tester);

      listFails = true;
      await TripService().regenerateItinerary(42);
      await settle(tester);
      expect(listGets, 2);
      expect(inScreen(TripsScreen, 'Rio de Janeiro'), findsWidgets);
      expect(find.text(en('trips.loadError'), skipOffstage: false),
          findsNothing);

      // Offline: the cached list (older) must not replace the screen.
      listFails = false;
      listNetworkDown = true;
      await TripService().swapActivity(tripId: 42, day: 1, time: 'Morning');
      await settle(tester);
      expect(listGets, 3);
      expect(inScreen(TripsScreen, 'Rio de Janeiro'), findsWidgets,
          reason: 'screen kept, not replaced by older offline data');
      expect(find.text(en('trips.loadError'), skipOffstage: false),
          findsNothing);
    }, backend);
  });

  testWidgets('scroll position survives a quiet refresh', (tester) async {
    await http.runWithClient(() async {
      for (var i = 0; i < 10; i++) {
        server[100 + i] = trip(100 + i, 'City $i, Country', start: '2027-0${(i % 9) + 1}-10');
      }
      await startShell(tester);
      MainShell.currentIndex.value = 3;
      await settle(tester);

      final scrollable = find.descendant(
        of: find.byType(TripsScreen),
        matching: find.byType(Scrollable),
      ).first;
      await tester.drag(scrollable, const Offset(0, -600));
      await settle(tester);
      final position = tester.state<ScrollableState>(scrollable).position;
      final before = position.pixels;
      expect(before, greaterThan(0));

      await TripService().updateTrip(
        tripId: 42,
        trip: TripModel.fromJson(trip(42, 'Madrid, Spain')),
      );
      await settle(tester);
      expect(listGets, 2);
      expect(
        tester.state<ScrollableState>(scrollable).position.pixels,
        before,
      );
    }, backend);
  });

  testWidgets('overlapping changes: a late answer to an older read cannot '
      'leave the screens stale', (tester) async {
    await http.runWithClient(() async {
      await startShell(tester);
      listGates = [];

      // Change A, refresh A starts (sees A only).
      await TripService().updateTrip(
        tripId: 42,
        trip: TripModel.fromJson(trip(42, 'Madrid, Spain')),
      );
      await tester.pump();
      expect(listGates, hasLength(1));

      // Change B while refresh A is still running: a NEW read starts
      // instead of reusing A's request.
      await TripService().updateTrip(
        tripId: 42,
        trip: TripModel.fromJson(trip(42, 'Oslo, Norway')),
      );
      await tester.pump();
      expect(listGates, hasLength(2), reason: 'fresh read after change B');

      // B's answer first, then A's stale answer.
      listGates![1].complete();
      await settle(tester);
      listGates![0].complete();
      await settle(tester);

      expectBoth('Oslo');
      expectBoth('Madrid', shown: false);
      expect(listGets, 3, reason: 'no request loop');
    }, backend);
  });

  testWidgets('returning from Trip Details still reloads My Trips',
      (tester) async {
    await http.runWithClient(() async {
      await startShell(tester);
      MainShell.currentIndex.value = 3;
      await settle(tester);
      final card = inScreen(TripsScreen, 'Rio de Janeiro').first;
      await tester.ensureVisible(card);
      await tester.tap(card);
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(TripDetailsScreen), findsOneWidget);
      final before = listGets;

      await tester.pageBack();
      await settle(tester);
      expect(listGets, before + 1);
      expect(writes, isEmpty);
    }, backend);
  });

  testWidgets('offline: a visible reload still falls back to the cached '
      'list and banner (unchanged)', (tester) async {
    await http.runWithClient(() async {
      await startShell(tester); // online: the list is cached
      expect(TripService.isOffline, isFalse);
      MainShell.currentIndex.value = 3;
      await settle(tester);

      listNetworkDown = true;
      // Pull-to-refresh is a visible load: it may use the offline copy.
      final scrollable = find.descendant(
        of: find.byType(TripsScreen),
        matching: find.byType(Scrollable),
      ).first;
      await tester.fling(scrollable, const Offset(0, 400), 1200);
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);

      expect(TripService.isOffline, isTrue);
      expect(inScreen(TripsScreen, 'Rio de Janeiro'), findsWidgets);
      // The existing offline banner is shown.
      expect(inScreen(TripsScreen, en('common.offline')), findsWidgets);
    }, backend);
  });

  testWidgets('rebuilding the shell leaves no stale listeners', (tester) async {
    await http.runWithClient(() async {
      await startShell(tester);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      // ignore: invalid_use_of_protected_member
      expect(TripService.tripsRevision.hasListeners, isFalse);
      // ignore: invalid_use_of_protected_member
      expect(TripService.tripsResync.hasListeners, isFalse);

      await pumpShell(tester, const Size(1440, 900));
      await settle(tester);
      final before = listGets;
      await TripService().regenerateItinerary(42);
      await settle(tester);
      expect(listGets, before + 1, reason: 'one shared GET, no duplicates');
    }, backend);
  });
}
