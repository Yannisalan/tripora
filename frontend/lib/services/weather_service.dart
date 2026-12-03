import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

import '../core/config/app_config.dart';
import '../core/network/api_client.dart';

/// Fetches the weather forecast for a trip from the Tripora backend
/// (``GET /api/trips/<id>/weather``) with a lightweight 30-minute in-memory
/// cache keyed by trip id.
///
/// Concurrent calls for the same trip are collapsed onto a single backend
/// request (a shared in-flight future), because the weather screen can be
/// mounted twice in quick succession and would otherwise fire two
/// simultaneous forecast fetches. Home hero and Trip Weather share this
/// cache, so they always show the same forecast.
///
/// When the backend or the weather provider (OpenWeather, called only by the
/// backend) is temporarily unavailable, the last forecast received for the
/// trip is returned instead, marked `stale: true`, if it is at most
/// [staleMaxAge] old and was not invalidated.
class WeatherService {
  WeatherService._();

  static const String baseUrl = AppConfig.apiBaseUrl;
  static const Duration ttl = Duration(minutes: 30);

  /// Oldest forecast shown when a refresh fails (see class docs).
  static const Duration staleMaxAge = Duration(hours: 24);

  /// Max time to wait for the backend. The Render free tier spins down
  /// after inactivity, so a cold start can take tens of seconds; without
  /// a timeout the request can hang for a very long time and surface as a
  /// silent "unavailable" once the browser finally gives up.
  static const Duration requestTimeout = Duration(seconds: 25);

  static final Map<int, _CacheEntry> _cache = {};

  /// In-flight requests keyed by trip id. While a future for a trip is
  /// pending, further calls for that trip await the same future instead of
  /// issuing a parallel backend request.
  static final Map<int, Future<Map<String, dynamic>>> _inflight = {};

  /// The destination and dates each trip's forecast depends on, as last
  /// confirmed by the backend (see [noteTripDetails]).
  static final Map<int, String> _tripInputs = {};

  /// Bumped by [invalidate]. A request records it when it starts and only
  /// caches its answer if it is unchanged, so a response for the old trip
  /// details can never replace or outlive the invalidation.
  static final Map<int, int> _generation = {};

  // ----------------------------------------------------------
  // INVALIDATION (Phase 4 / P2)
  // ----------------------------------------------------------

  /// Records the destination and dates the backend confirmed for a trip
  /// (TripService calls this after a successful read or write). When they
  /// differ from the previously recorded ones, that trip's forecast is
  /// invalidated. Other trips, and trips whose details did not change, keep
  /// their cache. The first record for a trip only stores it.
  static void noteTripDetails(
    int tripId, {
    required String destination,
    required DateTime startDate,
    required DateTime endDate,
  }) {
    final inputs = '${destination.trim()}|${_day(startDate)}|${_day(endDate)}';
    final previous = _tripInputs[tripId];
    _tripInputs[tripId] = inputs;
    if (previous != null && previous != inputs) invalidate(tripId);
  }

  /// Drops [tripId]'s cached forecast and detaches any request still
  /// running for it: the next call starts a fresh request, and the old
  /// one's answer is not cached.
  static void invalidate(int tripId) {
    _cache.remove(tripId);
    _inflight.remove(tripId);
    _generation[tripId] = (_generation[tripId] ?? 0) + 1;
  }

  static String _day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  // ----------------------------------------------------------
  // PUBLIC API
  // ----------------------------------------------------------

  /// Returns the parsed weather payload for [tripId].
  /// Serves from cache when fresh; otherwise calls the backend.
  /// Concurrent calls share one in-flight request per trip.
  static Future<Map<String, dynamic>> fetchWeather(
    int tripId, {
    bool force = false,
  }) async {
    final pending = _inflight[tripId];
    if (pending != null) {
      // A network request for this trip is already running — reuse it.
      return pending;
    }

    if (!force) {
      final now = DateTime.now();
      final cached = _cache[tripId];
      if (cached != null && now.difference(cached.fetchedAt) < ttl) {
        return cached.data;
      }
    }

    final future = _fetchFromBackend(tripId);
    _inflight[tripId] = future;
    try {
      return await future;
    } finally {
      if (_inflight[tripId] == future) {
        _inflight.remove(tripId);
      }
    }
  }

  static Future<Map<String, dynamic>> _fetchFromBackend(int tripId) async {
    final now = DateTime.now();
    final generation = _generation[tripId] ?? 0;

    final uri = Uri.parse('$baseUrl/api/trips/$tripId/weather');

    final http.Response response;
    try {
      response = await ApiClient.instance.get(uri).timeout(requestTimeout);
    } on TimeoutException {
      debugPrint(
        'WEATHER FETCH ERROR: timeout after '
        '${requestTimeout.inSeconds}s for $uri',
      );
      final stale = _staleFallback(tripId, generation);
      if (stale != null) return stale;
      throw Exception(
        'Weather request timed out. The server may be starting up — '
        'please try again.',
      );
    } catch (error) {
      debugPrint('WEATHER FETCH ERROR: network failure for $uri: $error');
      final stale = _staleFallback(tripId, generation);
      if (stale != null) return stale;
      throw Exception(
        'Could not reach the weather service. Check your connection and '
        'try again.',
      );
    }

    if (response.statusCode == 401) {
      debugPrint('WEATHER FETCH ERROR: 401 unauthorized for $uri');
      throw Exception('Session expired. Please sign in again.');
    }

    if (response.statusCode == 404) {
      debugPrint('WEATHER FETCH ERROR: 404 trip not found for $uri');
      throw Exception('Trip not found.');
    }

    if (response.statusCode != 200) {
      debugPrint(
        'WEATHER FETCH ERROR: HTTP ${response.statusCode} for $uri '
        'body=${response.body.length > 500 ? response.body.substring(0, 500) : response.body}',
      );
      final stale = _staleFallback(tripId, generation);
      if (stale != null) return stale;
      throw Exception(
        'Weather service is temporarily unavailable '
        '(HTTP ${response.statusCode}).',
      );
    }

    final decoded = _decode(response.body);

    // The provider is down and the backend has nothing recent either: keep
    // showing the forecast this device already has.
    if (decoded['available'] != true &&
        decoded['reason'] == 'forecast_unavailable') {
      final stale = _staleFallback(tripId, generation);
      if (stale != null) return stale;
    }

    // Invalidated while this request ran: the answer may describe the old
    // destination or dates. Its own caller still gets it; it is never
    // cached, so it cannot overwrite a newer forecast.
    if ((_generation[tripId] ?? 0) == generation) {
      _cache[tripId] = _CacheEntry(data: decoded, fetchedAt: now);
    }

    return decoded;
  }

  // ----------------------------------------------------------
  // HELPERS
  // ----------------------------------------------------------

  /// The last available forecast for [tripId], marked `stale`, when it is
  /// recent enough and no invalidation happened since [generation].
  /// Never replaces the cache entry.
  static Map<String, dynamic>? _staleFallback(int tripId, int generation) {
    if ((_generation[tripId] ?? 0) != generation) return null;
    final entry = _cache[tripId];
    if (entry == null || entry.data['available'] != true) return null;
    if (DateTime.now().difference(entry.fetchedAt) > staleMaxAge) return null;
    return {...entry.data, 'stale': true};
  }

  static Map<String, dynamic> _decode(String body) {
    if (body.trim().isEmpty) {
      throw Exception('Empty response from weather service.');
    }
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic>) return decoded;
    return Map<String, dynamic>.from(decoded as Map);
  }
}

class _CacheEntry {
  final Map<String, dynamic> data;
  final DateTime fetchedAt;
  _CacheEntry({required this.data, required this.fetchedAt});
}
