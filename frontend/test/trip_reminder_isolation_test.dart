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
import 'package:frontend/trip_reminder.dart';

import 'support/probe_harness.dart';

/// Records reminder operations instead of calling the notification plugin.
/// Mirrors TripReminderScheduler: schedule cancels the trip's reminders,
/// waits for permission, then creates them.
class FakeReminderOps implements TripReminderOps {
  final Set<String> pending = {};
  final List<String> log = [];

  /// When set, scheduling waits here (the permission prompt).
  Completer<void>? permission;

  @override
  Future<void> scheduleForTrip(TripLike trip) async {
    pending.remove(trip.id);
    log.add('schedule-start ${trip.id}');
    final gate = permission;
    if (gate != null) await gate.future;
    pending.add(trip.id);
    log.add('scheduled ${trip.id}');
  }

  @override
  Future<void> cancelForTripId(String tripId) async {
    pending.remove(tripId);
    log.add('cancel $tripId');
  }

  @override
  Future<void> cancelAllPending() async {
    pending.clear();
    log.add('cancel-all');
  }

  List<String> get scheduledIds => [
        for (final entry in log)
          if (entry.startsWith('scheduled ')) entry.substring(10),
      ];
}

/// Phase 4 reminder privacy: local trip reminders belong to the active
/// session only. Mocked backend and mocked reminder operations only.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> trip(int id, String destination) {
    final json = jsonDecode(jsonEncode(sampleTripJson)) as Map<String, dynamic>;
    json['id'] = id;
    json['destination'] = destination;
    json['itinerary'] = [(json['itinerary'] as List).first];
    return json;
  }

  final serverTrips = {
    'token-a': [trip(1, 'Alpha City, A-land'), trip(2, 'Avalon, A-land')],
    'token-b': [trip(7, 'Beta Town, B-land')],
  };

  http.Response ok(Object body) => http.Response(jsonEncode(body), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  late FakeReminderOps reminders;
  late TripReminderOps original;

  /// When true, every trip request waits for its own completer.
  late bool holdRequests;
  late List<Completer<void>> gates;
  late List<String> requests;

  String tokenOf(http.Request r) =>
      (r.headers['Authorization'] ?? r.headers['authorization'] ?? '')
          .replaceFirst('Bearer ', '');

  http.Client backend() => MockClient((request) async {
        final path = request.url.path;
        final method = request.method;
        if (path == '/api/auth/logout') return ok({'success': true});
        if (path == '/api/auth/refresh') {
          return http.Response('{"success":false}', 401);
        }
        if (path == '/api/auth/account' && method == 'DELETE') {
          return ok({'success': true});
        }
        final token = tokenOf(request);
        final trips = serverTrips[token] ?? const [];
        requests.add('$method $path $token');
        if (holdRequests) {
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
        }
        if (method == 'GET' && path == '/api/trips') {
          return ok({'success': true, 'trips': trips});
        }
        if (path == '/api/trips/generate') {
          return ok({'success': true, 'trip': trip(3, 'Atlantis, A-land')});
        }
        final single = RegExp(r'^/api/trips/(\d+)').firstMatch(path)!;
        final id = int.parse(single.group(1)!);
        if (method == 'DELETE') return ok({'success': true});
        return ok({
          'success': true,
          'trip': trips.firstWhere((t) => t['id'] == id,
              orElse: () => trip(id, 'Somewhere, A-land')),
        });
      });

  Future<void> signIn(String token) => TokenStore.instance
      .saveSession(accessToken: token, refreshToken: 'refresh-$token');

  Future<void> drain() => pumpEventQueue(times: 60);

  void release() {
    for (final g in gates) {
      if (!g.isCompleted) g.complete();
    }
  }

  void ignore(Future<Object?> f) => f.then((_) {}, onError: (_) {});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    original = TripService.reminderOps;
    reminders = FakeReminderOps();
    TripService.reminderOps = reminders;
    await TripService.clearOfflineCache();
    reminders.log.clear();
    holdRequests = false;
    gates = [];
    requests = [];
  });

  tearDown(() async {
    release();
    final permission = reminders.permission;
    if (permission != null && !permission.isCompleted) permission.complete();
    await drain();
    TripService.reminderOps = original;
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
  });

  /// A signs in and loads its list, which schedules A's reminders.
  Future<void> aWithReminders() async {
    await signIn('token-a');
    await TripService().getTrips();
    await drain();
    expect(reminders.pending, {'1', '2'});
  }

  group('a session end cancels every pending reminder', () {
    test('normal logout', () async {
      await http.runWithClient(() async {
        await aWithReminders();
        await AuthService().logout();
        expect(reminders.pending, isEmpty);
        expect(reminders.log.last, 'cancel-all');
      }, backend);
    });

    test('forced logout (AuthGuard)', () async {
      await http.runWithClient(() async {
        await aWithReminders();
        await AuthGuard.handleUnauthorized();
        expect(reminders.pending, isEmpty);
      }, backend);
    });

    test('account deletion', () async {
      await http.runWithClient(() async {
        await aWithReminders();
        await AuthService().deleteAccount(currentPassword: 'pw-123456');
        expect(reminders.pending, isEmpty);
      }, backend);
    });

    test('a failing cancel never stops the rest of the clean-up', () async {
      await http.runWithClient(() async {
        await aWithReminders();
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('tripora.offline_trips_v1'), isNotNull);
        TripService.reminderOps = _ThrowingCancelAll(reminders);

        await AuthService().logout();
        expect(prefs.getString('tripora.offline_trips_v1'), isNull,
            reason: 'offline cache still cleared');
        expect(await TokenStore.instance.hasSession(), isFalse);
      }, backend);
    });
  });

  group('late answers after logout schedule nothing', () {
    final late = <String, Future<Object?> Function()>{
      'trip list': () => TripService().getTrips(),
      'single trip': () => TripService().getTrip(1),
      'generate': () =>
          TripService().generateTrip(TripModel.fromJson(trip(0, 'Atlantis'))),
      'update': () => TripService()
          .updateTrip(tripId: 2, trip: TripModel.fromJson(trip(2, 'Avalon'))),
      'regenerate': () => TripService().regenerateItinerary(2),
      'swap': () =>
          TripService().swapActivity(tripId: 2, day: 1, time: 'Morning'),
    };

    for (final entry in late.entries) {
      test(entry.key, () async {
        await http.runWithClient(() async {
          await signIn('token-a');
          holdRequests = true;
          ignore(entry.value());
          await drain();
          expect(gates, hasLength(1));

          await AuthService().logout();
          reminders.log.clear();
          release();
          await drain();

          expect(reminders.pending, isEmpty);
          expect(reminders.scheduledIds, isEmpty,
              reason: 'nothing scheduled: ${reminders.log}');
          expect(requests, hasLength(1), reason: 'nothing retried');
        }, backend);
      });
    }
  });

  test('logout while scheduling waits for permission leaves nothing behind',
      () async {
    await http.runWithClient(() async {
      await signIn('token-a');
      reminders.permission = Completer<void>();
      ignore(TripService().getTrip(1));
      await drain();
      expect(reminders.log, ['schedule-start 1']);

      // Logout runs its cancel-all while scheduling is still waiting.
      await AuthService().logout();
      expect(reminders.log.last, 'cancel-all');

      // Permission is granted afterwards: the reminders are created, then
      // removed again because the session has ended.
      reminders.permission!.complete();
      await drain();
      expect(reminders.log, [
        'schedule-start 1',
        'cancel-all',
        'scheduled 1',
        'cancel 1',
      ]);
      expect(reminders.pending, isEmpty);
    }, backend);
  });

  test('queued schedules from the old session never run after logout',
      () async {
    await http.runWithClient(() async {
      await signIn('token-a');
      reminders.permission = Completer<void>();
      // The list holds two trips: the second waits behind the first.
      ignore(TripService().getTrips());
      await drain();
      expect(reminders.log, ['schedule-start 1']);

      await AuthService().logout();
      reminders.permission!.complete();
      await drain();
      expect(reminders.log.where((e) => e.contains(' 2')), isEmpty,
          reason: 'trip 2 was never scheduled');
      expect(reminders.pending, isEmpty);
    }, backend);
  });

  test('B\'s first list fetch schedules only B\'s reminders, even with A\'s '
      'old schedule still finishing', () async {
    await http.runWithClient(() async {
      await signIn('token-a');
      reminders.permission = Completer<void>();
      ignore(TripService().getTrip(1));
      await drain();

      await AuthService().logout();
      await signIn('token-b');
      final b = TripService().getTrips();
      await drain();
      reminders.permission!.complete();
      reminders.permission = null;
      expect([for (final t in await b) t.destination], ['Beta Town, B-land']);
      await drain();

      expect(reminders.pending, {'7'});
      expect(reminders.scheduledIds.where((id) => id != '7'), ['1'],
          reason: 'only A\'s in-progress one, cancelled again');
      expect(reminders.log.indexOf('cancel 1'),
          lessThan(reminders.log.indexOf('schedule-start 7')),
          reason: 'A\'s clean-up finishes before B\'s scheduling starts');
    }, backend);
  });

  group('same session (unchanged behavior)', () {
    test('list, single read and every write schedule as before', () async {
      await http.runWithClient(() async {
        await signIn('token-a');
        await TripService().getTrips();
        await TripService().getTrip(1);
        await TripService()
            .generateTrip(TripModel.fromJson(trip(0, 'Atlantis')));
        await TripService().updateTrip(
            tripId: 2, trip: TripModel.fromJson(trip(2, 'Avalon')));
        await TripService().regenerateItinerary(2);
        await TripService().swapActivity(tripId: 2, day: 1, time: 'Morning');
        await drain();

        expect(reminders.scheduledIds, ['1', '2', '1', '3', '2', '2', '2']);
        expect(reminders.pending, {'1', '2', '3'});
        expect(reminders.log.where((e) => e.startsWith('cancel')), isEmpty);
      }, backend);
    });

    test('deleting a trip cancels exactly its reminders', () async {
      await http.runWithClient(() async {
        await aWithReminders();
        await TripService().deleteTrip(2);
        expect(reminders.pending, {'1'});
        expect(reminders.log.last, 'cancel 2');
      }, backend);
    });

    test('M2 signal and P1 isolation still apply', () async {
      await http.runWithClient(() async {
        await signIn('token-a');
        final before = TripService.tripsRevision.value;
        await TripService().updateTrip(
            tripId: 2, trip: TripModel.fromJson(trip(2, 'Avalon')));
        expect(TripService.tripsRevision.value, before + 1);

        holdRequests = true;
        Object? error;
        TripService().getTrips().then<void>((_) {},
            onError: (Object e) {
          error = e;
        });
        await drain();
        await AuthService().logout();
        release();
        await drain();
        expect(error, isA<TripSessionChangedException>());
      }, backend);
    });
  });
}

class _ThrowingCancelAll extends FakeReminderOps {
  _ThrowingCancelAll(this.inner);
  final FakeReminderOps inner;

  @override
  Future<void> cancelAllPending() async =>
      throw StateError('plugin unavailable');
}
