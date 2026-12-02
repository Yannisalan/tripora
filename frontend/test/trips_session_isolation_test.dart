import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/auth_guard.dart';
import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/models/trip_model.dart';
import 'package:frontend/services/auth_service.dart';
import 'package:frontend/services/trip_service.dart';

import 'support/probe_harness.dart';

/// Phase 4 / P1: a trip read started in one session can never deliver its
/// answer to, or write it into the offline cache of, a later session on the
/// same device. Mocked backend only.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const listKey = 'tripora.offline_trips_v1';
  const tripPrefix = 'tripora.offline_trip_';

  Map<String, dynamic> trip(int id, String destination) {
    final json = jsonDecode(jsonEncode(sampleTripJson)) as Map<String, dynamic>;
    json['id'] = id;
    json['destination'] = destination;
    json['itinerary'] = [(json['itinerary'] as List).first];
    return json;
  }

  /// Each user's server-side trips, by access token.
  final serverTrips = {
    'token-a': [trip(1, 'Alpha City, A-land'), trip(2, 'Avalon, A-land')],
    'token-b': [trip(7, 'Beta Town, B-land')],
  };

  http.Response ok(Object body) => http.Response(jsonEncode(body), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  /// Every trip GET waits for its own completer, in arrival order, and
  /// records which session sent it.
  late List<Completer<void>> gates;
  late List<String> listGets;
  late List<String> tripGets;
  late bool networkDown;

  String tokenOf(http.Request r) =>
      (r.headers['Authorization'] ?? r.headers['authorization'] ?? '')
          .replaceFirst('Bearer ', '');

  http.Client backend() => MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/auth/logout') return ok({'success': true});
        if (path == '/api/auth/refresh') {
          return http.Response('{"success":false}', 401);
        }
        final token = tokenOf(request);
        final single = RegExp(r'^/api/trips/(\d+)$').firstMatch(path);
        if (request.method == 'GET' &&
            (path == '/api/trips' || single != null)) {
          (single == null ? listGets : tripGets).add(token);
          // The answer is captured on arrival, for the session that asked.
          final trips = serverTrips[token] ?? const [];
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
          if (networkDown) {
            throw http.ClientException('Failed to fetch', request.url);
          }
          if (single != null) {
            final id = int.parse(single.group(1)!);
            return ok({
              'success': true,
              'trip': trips.firstWhere((t) => t['id'] == id),
            });
          }
          return ok({'success': true, 'trips': trips});
        }
        if (request.method == 'PATCH' && single != null) {
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
          return ok({
            'success': true,
            'trip': trip(int.parse(single.group(1)!), 'Edited by A, A-land'),
          });
        }
        return http.Response('{}', 404);
      });

  Future<void> signIn(String token) => TokenStore.instance
      .saveSession(accessToken: token, refreshToken: 'refresh-$token');

  /// Lets requests arrive and unawaited cache writes finish.
  Future<void> drain() => pumpEventQueue(times: 50);

  Future<List<String>> cachedDestinations() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(listKey);
    final list = raw == null ? const [] : jsonDecode(raw) as List;
    return [for (final t in list) (t as Map)['destination'] as String];
  }

  Future<Set<String>> cachedTripSlots() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getKeys().where((k) => k.startsWith(tripPrefix)).toSet();
  }

  /// Captures a future's outcome without an unhandled error.
  void watch(Future<Object?> f,
      void Function(Object? value, Object? error) onDone) {
    f.then((v) => onDone(v, null), onError: (Object e) => onDone(null, e));
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    // Start every test from a clean session generation.
    await TripService.clearOfflineCache();
    TripService.isOffline = false;
    gates = [];
    listGets = [];
    tripGets = [];
    networkDown = false;
  });

  tearDown(() async {
    for (final g in gates) {
      if (!g.isCompleted) g.complete();
    }
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
  });

  test('A pending, A logs out, B signs in: B gets its own request and only '
      'its own trips; A\'s late answer is discarded and never cached',
      () async {
    await http.runWithClient(() async {
      await signIn('token-a');
      Object? aValue;
      Object? aError;
      var aDone = false;
      watch(TripService().getTrips(), (v, e) {
        aValue = v;
        aError = e;
        aDone = true;
      });
      await drain();
      expect(listGets, ['token-a']);

      await AuthService().logout();
      await signIn('token-b');

      Object? bValue;
      watch(TripService().getTrips(), (v, e) => bValue = v ?? e);
      await drain();
      expect(listGets, ['token-a', 'token-b'],
          reason: 'B never joins A\'s pending request');

      // B answers first, then A's request finally returns.
      gates[1].complete();
      await drain();
      gates[0].complete();
      await drain();

      expect(bValue, isA<List<TripModel>>());
      expect([for (final t in bValue! as List<TripModel>) t.destination],
          ['Beta Town, B-land']);

      expect(aDone, isTrue);
      expect(aValue, isNull, reason: 'A\'s trips are never delivered');
      expect(aError, isA<TripSessionChangedException>());
      expect('$aError', isNot(contains('Alpha')));

      expect(await cachedDestinations(), ['Beta Town, B-land']);
      expect(await cachedTripSlots(), {'${tripPrefix}7'});
      expect(TripService.isOffline, isFalse);
      expect(listGets, hasLength(2), reason: 'nothing retried');
    }, backend);
  });

  test('A\'s answer arriving after logout, before B asks, leaves the cache '
      'empty and B starts fresh', () async {
    await http.runWithClient(() async {
      await signIn('token-a');
      Object? aError;
      watch(TripService().getTrips(), (_, e) => aError = e);
      await drain();

      await AuthService().logout();
      gates[0].complete();
      await drain();
      expect(aError, isA<TripSessionChangedException>());
      expect(await cachedDestinations(), isEmpty);
      expect(await cachedTripSlots(), isEmpty);

      await signIn('token-b');
      final b = TripService().getTrips();
      await drain();
      gates[1].complete();
      expect([for (final t in await b) t.destination], ['Beta Town, B-land']);
      expect(listGets, ['token-a', 'token-b']);
    }, backend);
  });

  test('A late answer cannot overwrite the cache B already saved', () async {
    await http.runWithClient(() async {
      await signIn('token-a');
      watch(TripService().getTrips(), (_, _) {});
      await drain();
      await AuthService().logout();
      await signIn('token-b');

      final b = TripService().getTrips();
      await drain();
      gates[1].complete();
      await b;
      await drain();
      expect(await cachedDestinations(), ['Beta Town, B-land']);

      gates[0].complete();
      await drain();
      expect(await cachedDestinations(), ['Beta Town, B-land']);
      expect(await cachedTripSlots(), {'${tripPrefix}7'});
    }, backend);
  });

  test('A late offline fallback never hands B\'s cached trips to A and '
      'never flips the offline flag', () async {
    await http.runWithClient(() async {
      await signIn('token-a');
      Object? aValue;
      Object? aError;
      watch(TripService().getTrips(), (v, e) {
        aValue = v;
        aError = e;
      });
      await drain();
      await AuthService().logout();

      // B signs in and its list is cached.
      await signIn('token-b');
      final b = TripService().getTrips();
      await drain();
      gates[1].complete();
      await b;
      await drain();

      // A's old request now fails as "offline".
      networkDown = true;
      gates[0].complete();
      await drain();
      expect(aValue, isNull);
      expect(aError, isA<TripSessionChangedException>());
      expect(TripService.isOffline, isFalse);
    }, backend);
  });

  test('forced logout (AuthGuard) invalidates the pending request too',
      () async {
    await http.runWithClient(() async {
      await signIn('token-a');
      Object? aError;
      watch(TripService().getTrips(), (_, e) => aError = e);
      await drain();

      await AuthGuard.handleUnauthorized();
      await signIn('token-b');
      final b = TripService().getTrips();
      await drain();
      expect(listGets, ['token-a', 'token-b']);

      gates[0].complete();
      gates[1].complete();
      expect([for (final t in await b) t.destination], ['Beta Town, B-land']);
      await drain();
      expect(aError, isA<TripSessionChangedException>());
      expect(await cachedDestinations(), ['Beta Town, B-land']);
    }, backend);
  });

  test('late single-trip read and late edit answer from A are not cached '
      'for B', () async {
    await http.runWithClient(() async {
      await signIn('token-a');
      Object? readError;
      watch(TripService().getTrip(1), (_, e) => readError = e);
      watch(
        TripService().updateTrip(
            tripId: 2, trip: TripModel.fromJson(trip(2, 'Edited by A'))),
        (_, _) {},
      );
      await drain();
      expect(gates, hasLength(2));

      await AuthService().logout();
      await signIn('token-b');
      gates[0].complete();
      gates[1].complete();
      await drain();

      expect(readError, isA<TripSessionChangedException>());
      expect(await cachedDestinations(), isEmpty);
      expect(await cachedTripSlots(), isEmpty);
    }, backend);
  });

  test('same session: concurrent reads still share one request, each with '
      'its own list', () async {
    await http.runWithClient(() async {
      await signIn('token-a');
      final first = TripService().getTrips();
      final second = TripService().getTrips();
      await drain();
      expect(listGets, ['token-a'], reason: 'deduplicated');

      gates[0].complete();
      final a = await first;
      final b = await second;
      expect([for (final t in a) t.destination],
          ['Alpha City, A-land', 'Avalon, A-land']);
      expect(identical(a, b), isFalse);
      a.clear();
      expect(b, hasLength(2), reason: 'one caller\'s edit never leaks');
      await drain();
      expect(await cachedDestinations(),
          ['Alpha City, A-land', 'Avalon, A-land']);
    }, backend);
  });

  test('same session: a read after the shared one finished starts a new '
      'request (no stale reuse), and nothing is retried', () async {
    await http.runWithClient(() async {
      await signIn('token-a');
      final first = TripService().getTrips();
      await drain();
      gates[0].complete();
      await first;

      final again = TripService().getTrips();
      await drain();
      expect(listGets, hasLength(2));
      gates[1].complete();
      await again;
      await drain();
      expect(listGets, hasLength(2));
    }, backend);
  });
}
