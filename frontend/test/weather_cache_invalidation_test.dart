import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/models/trip_model.dart';
import 'package:frontend/services/trip_service.dart';
import 'package:frontend/services/weather_service.dart';
import 'package:frontend/trip_reminder.dart';

import 'support/probe_harness.dart';

/// Reminders are not under test here; keep the plugin out of it.
class _NoReminders implements TripReminderOps {
  @override
  Future<void> scheduleForTrip(TripLike trip) async {}
  @override
  Future<void> cancelForTripId(String tripId) async {}
  @override
  Future<void> cancelAllPending() async {}
}

/// Phase 4 / P2: a trip's cached forecast is dropped when the backend
/// confirms a new destination or new dates for that trip, and only then.
/// Mocked trip and weather endpoints only.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// WeatherService caches are process-global: every test uses fresh ids.
  var nextId = 900;

  /// Server-side trips by id.
  late Map<int, Map<String, dynamic>> server;

  /// Each weather request: "<id> <destination> <start>..<end>" as the
  /// server saw the trip when the request arrived.
  late List<String> weatherRequests;

  /// When set, each weather request waits for its own completer.
  List<Completer<void>>? weatherGates;

  /// When set, the next trip write fails with this status.
  int? failNextWrite;

  late TripReminderOps originalReminders;

  Map<String, dynamic> trip(int id, String destination,
      {String start = '2027-03-10', String end = '2027-03-14'}) {
    final json = jsonDecode(jsonEncode(sampleTripJson)) as Map<String, dynamic>;
    json['id'] = id;
    json['destination'] = destination;
    json['startDate'] = start;
    json['endDate'] = end;
    json['itinerary'] = [(json['itinerary'] as List).first];
    return json;
  }

  http.Response ok(Object body) => http.Response(jsonEncode(body), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  http.Client backend() => MockClient((request) async {
        final path = request.url.path;
        final method = request.method;

        final weather = RegExp(r'^/api/trips/(\d+)/weather$').firstMatch(path);
        if (weather != null) {
          final id = int.parse(weather.group(1)!);
          final t = server[id]!;
          final seen = '${t['destination']} ${t['startDate']}..${t['endDate']}';
          weatherRequests.add('$id $seen');
          final gates = weatherGates;
          if (gates != null) {
            final gate = Completer<void>();
            gates.add(gate);
            await gate.future;
          }
          return ok({
            'available': true,
            'location': {'name': t['destination']},
            'dates': {
              'forecastStart': t['startDate'],
              'forecastEnd': t['endDate'],
            },
            'forecast': const [],
          });
        }

        if (method == 'GET' && path == '/api/trips') {
          return ok({'success': true, 'trips': server.values.toList()});
        }

        final single = RegExp(r'^/api/trips/(\d+)(/.*)?$').firstMatch(path);
        if (single == null) return http.Response('{}', 404);
        final id = int.parse(single.group(1)!);
        final sub = single.group(2);

        if (method != 'GET') {
          final failure = failNextWrite;
          if (failure != null) {
            failNextWrite = null;
            return http.Response('{"success":false,"message":"boom"}', failure);
          }
        }
        if (method == 'GET') {
          return ok({'success': true, 'trip': server[id]});
        }
        final updated = Map<String, dynamic>.from(server[id]!);
        if (method == 'PATCH') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          for (final key in ['destination', 'startDate', 'endDate']) {
            if (body[key] != null) updated[key] = body[key];
          }
        } else if (sub == '/regenerate') {
          updated['estimatedCost'] = {'total': 1, 'currency': 'EUR'};
        } else if (sub == '/swap-activity') {
          updated['itinerary'] = [
            {
              'day': 1,
              'title': 'Swapped',
              'activities': [
                {'time': 'Morning', 'title': 'New activity'},
              ],
            },
          ];
        }
        server[id] = updated;
        return ok({'success': true, 'trip': updated});
      });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    await TokenStore.instance
        .saveSession(accessToken: 'token', refreshToken: 'refresh');
    originalReminders = TripService.reminderOps;
    TripService.reminderOps = _NoReminders();
    server = {};
    weatherRequests = [];
    weatherGates = null;
    failNextWrite = null;
  });

  tearDown(() {
    for (final g in weatherGates ?? const <Completer<void>>[]) {
      if (!g.isCompleted) g.complete();
    }
    TripService.reminderOps = originalReminders;
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
  });

  /// A trip the app has loaded (so its details are known) with a warm
  /// forecast.
  Future<int> loadedWithForecast(String destination,
      {String start = '2027-03-10', String end = '2027-03-14'}) async {
    final id = nextId++;
    server[id] = trip(id, destination, start: start, end: end);
    await TripService().getTrip(id);
    await WeatherService.fetchWeather(id);
    return id;
  }

  Future<TripModel> update(int id,
      {String? destination, String? start, String? end}) {
    final current = Map<String, dynamic>.from(server[id]!);
    if (destination != null) current['destination'] = destination;
    if (start != null) current['startDate'] = start;
    if (end != null) current['endDate'] = end;
    return TripService()
        .updateTrip(tripId: id, trip: TripModel.fromJson(current));
  }

  final changes = <String, Future<TripModel> Function(int id)>{
    'destination': (id) => update(id, destination: 'Lisbon, Portugal'),
    'start date': (id) => update(id, start: '2027-03-11'),
    'end date': (id) => update(id, end: '2027-03-16'),
  };

  for (final entry in changes.entries) {
    test('a confirmed ${entry.key} change invalidates that trip\'s forecast, '
        'and the next request uses the new details', () async {
      await http.runWithClient(() async {
        final id = await loadedWithForecast('Rio de Janeiro, Brazil');
        expect(weatherRequests, hasLength(1));

        await entry.value(id);
        final data = await WeatherService.fetchWeather(id);

        expect(weatherRequests, hasLength(2), reason: 'cache dropped');
        final t = server[id]!;
        expect(weatherRequests.last,
            '$id ${t['destination']} ${t['startDate']}..${t['endDate']}');
        expect((data['location'] as Map)['name'], t['destination']);
        expect((data['dates'] as Map)['forecastStart'], t['startDate']);
        expect((data['dates'] as Map)['forecastEnd'], t['endDate']);

        // The new forecast is cached as usual.
        await WeatherService.fetchWeather(id);
        expect(weatherRequests, hasLength(2));
      }, backend);
    });
  }

  test('an update that keeps destination and dates keeps the cache',
      () async {
    await http.runWithClient(() async {
      final id = await loadedWithForecast('Rio de Janeiro, Brazil');
      await update(id); // same values, e.g. only budget or travelers
      await WeatherService.fetchWeather(id);
      expect(weatherRequests, hasLength(1));
    }, backend);
  });

  test('only whitespace around the destination is not a change', () async {
    await http.runWithClient(() async {
      final id = await loadedWithForecast('Rio de Janeiro, Brazil');
      await update(id, destination: '  Rio de Janeiro, Brazil ');
      await WeatherService.fetchWeather(id);
      expect(weatherRequests, hasLength(1));
    }, backend);
  });

  test('regeneration and swaps keep the cache', () async {
    await http.runWithClient(() async {
      final id = await loadedWithForecast('Rio de Janeiro, Brazil');
      await TripService().regenerateItinerary(id);
      await TripService().swapActivity(tripId: id, day: 1, time: 'Morning');
      await WeatherService.fetchWeather(id);
      expect(weatherRequests, hasLength(1));
    }, backend);
  });

  for (final status in [500, 502]) {
    test('a failed update (HTTP $status) does not invalidate', () async {
      await http.runWithClient(() async {
        final id = await loadedWithForecast('Rio de Janeiro, Brazil');
        failNextWrite = status;
        await expectLater(update(id, destination: 'Lisbon, Portugal'),
            throwsA(anything));
        await WeatherService.fetchWeather(id);
        expect(weatherRequests, hasLength(1));
      }, backend);
    });
  }

  test('other trips keep their cached forecast', () async {
    await http.runWithClient(() async {
      final changed = await loadedWithForecast('Rio de Janeiro, Brazil');
      final other = await loadedWithForecast('Kyoto, Japan');
      expect(weatherRequests, hasLength(2));

      await update(changed, destination: 'Lisbon, Portugal');
      await WeatherService.fetchWeather(other);
      expect(weatherRequests, hasLength(2), reason: 'other trip cached');
      await WeatherService.fetchWeather(changed);
      expect(weatherRequests, hasLength(3));
      expect(weatherRequests.last, startsWith('$changed Lisbon'));
    }, backend);
  });

  test('a change seen in a fresh trip list (e.g. edited on another device) '
      'also invalidates', () async {
    await http.runWithClient(() async {
      final id = await loadedWithForecast('Rio de Janeiro, Brazil');
      server[id]!['destination'] = 'Lisbon, Portugal';
      await TripService().getTrips();
      await WeatherService.fetchWeather(id);
      expect(weatherRequests, hasLength(2));
      expect(weatherRequests.last, startsWith('$id Lisbon'));
    }, backend);
  });

  test('re-reading an unchanged trip list keeps every forecast', () async {
    await http.runWithClient(() async {
      final a = await loadedWithForecast('Rio de Janeiro, Brazil');
      final b = await loadedWithForecast('Kyoto, Japan');
      await TripService().getTrips();
      await TripService().getTrips();
      await WeatherService.fetchWeather(a);
      await WeatherService.fetchWeather(b);
      expect(weatherRequests, hasLength(2));
    }, backend);
  });

  test('an old in-flight answer cannot overwrite the newer forecast',
      () async {
    await http.runWithClient(() async {
      final id = nextId++;
      server[id] = trip(id, 'Rio de Janeiro, Brazil');
      await TripService().getTrip(id);

      weatherGates = [];
      // Weather for the OLD details is still loading...
      final old = WeatherService.fetchWeather(id);
      await pumpEventQueue();
      expect(weatherRequests, ['$id Rio de Janeiro, Brazil 2027-03-10..2027-03-14']);

      // ...when the destination change is confirmed.
      await update(id, destination: 'Lisbon, Portugal');

      // A new request does not join the old one.
      final fresh = WeatherService.fetchWeather(id);
      await pumpEventQueue();
      expect(weatherRequests, hasLength(2));
      expect(weatherRequests.last, startsWith('$id Lisbon'));

      weatherGates![1].complete();
      expect(((await fresh)['location'] as Map)['name'], 'Lisbon, Portugal');

      // The old answer arrives last.
      weatherGates![0].complete();
      expect(((await old)['location'] as Map)['name'],
          'Rio de Janeiro, Brazil', reason: 'its own caller still gets it');

      // The cache holds the newer forecast, without another request.
      final cached = await WeatherService.fetchWeather(id);
      expect((cached['location'] as Map)['name'], 'Lisbon, Portugal');
      expect(weatherRequests, hasLength(2));
    }, backend);
  });

  test('without any change the 30-minute cache and in-flight sharing behave '
      'as before', () async {
    await http.runWithClient(() async {
      final id = nextId++;
      server[id] = trip(id, 'Rio de Janeiro, Brazil');
      await TripService().getTrip(id);

      final first = WeatherService.fetchWeather(id);
      final second = WeatherService.fetchWeather(id);
      await first;
      await second;
      expect(weatherRequests, hasLength(1), reason: 'shared request');

      await TripService().getTrip(id);
      await WeatherService.fetchWeather(id);
      expect(weatherRequests, hasLength(1), reason: 'served from cache');

      await WeatherService.fetchWeather(id, force: true);
      expect(weatherRequests, hasLength(2), reason: 'force still refetches');
      expect(WeatherService.ttl, const Duration(minutes: 30));
    }, backend);
  });

  test('a trip seen for the first time only records its details', () async {
    await http.runWithClient(() async {
      final id = nextId++;
      server[id] = trip(id, 'Rio de Janeiro, Brazil');
      await WeatherService.fetchWeather(id); // no trip read yet
      await TripService().getTrip(id);
      await WeatherService.fetchWeather(id);
      expect(weatherRequests, hasLength(1));
    }, backend);
  });
}
