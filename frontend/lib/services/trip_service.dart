import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show Listenable, ValueNotifier, debugPrint, visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/config/app_config.dart';
import '../core/network/ai_error.dart';
import '../core/network/api_client.dart';
import '../trip_reminder.dart';
import '../core/preferences/app_preferences.dart';
import '../models/trip_model.dart';
import 'notification_service.dart';
import 'weather_service.dart';

// AiBusyException moved to core/network/ai_error.dart; re-exported so
// existing `import 'trip_service.dart'` users keep compiling.
export '../core/network/ai_error.dart'
    show AiBusyException, AiRequestException, AiErrorKind;

/// Adapts TripModel to the TripLike interface TripReminderScheduler
/// expects. If your TripModel's field names differ from `destination`,
/// `startDate`, or `endDate`, update the getters below — nothing else
/// needs to change.
class _TripModelReminderAdapter implements TripLike {
  _TripModelReminderAdapter(this._trip);

  final TripModel _trip;

  @override
  String get id => _trip.id!.toString();

  @override
  String get destination => _trip.destination;

  @override
  DateTime get startDate => _trip.startDate;

  @override
  DateTime get endDate => _trip.endDate;
}

/// The reminder operations [TripService] performs. Tests replace
/// [TripService.reminderOps] with a fake so the notification plugin is
/// never called. Timing, wording and ids stay in [TripReminderScheduler].
class TripReminderOps {
  const TripReminderOps();

  Future<void> scheduleForTrip(TripLike trip) =>
      TripReminderScheduler.scheduleForTrip(trip);

  Future<void> cancelForTripId(String tripId) =>
      TripReminderScheduler.cancelForTripId(tripId);

  /// Cancels every pending local notification of the app.
  ///
  /// ASSUMPTION: trip reminders are Tripora's only local notifications
  /// (NotificationService has a single 'trip_reminders' channel). If
  /// another notification type is ever added, this must filter by id or
  /// payload instead.
  Future<void> cancelAllPending() async {
    final pending = await NotificationService.instance.pending();
    if (pending.isEmpty) return;
    await NotificationService.instance
        .cancelAll([for (final request in pending) request.id]);
  }
}

class TripService {
  static const String baseUrl = AppConfig.apiBaseUrl;

  /// True when the last fetch could not reach the backend and fell back to
  /// the locally saved trip data. Read by the trips list / trip details
  /// screens to show an offline banner and force read-only mode.
  static bool isOffline = false;

  // ------------------------------------------------------------
  // TRIP CHANGE SIGNALS (Phase 4 / M2)
  // ------------------------------------------------------------

  /// Bumped once after every write the backend CONFIRMED: generate,
  /// update, regenerate, swap, delete. Never for reads or failures. Home
  /// and My Trips listen and reload their lists quietly.
  static final ValueNotifier<int> tripsRevision = ValueNotifier<int>(0);

  /// Bumped when a write ended without a usable answer (client timeout,
  /// network failure, gateway 502/504): the backend may or may not have
  /// saved it. Listeners do one quiet read so the lists match the server.
  /// Nothing is retried and nothing claims the write failed.
  static final ValueNotifier<int> tripsResync = ValueNotifier<int>(0);

  /// Session generation (P1 account isolation). Bumped synchronously by
  /// [clearOfflineCache], which runs on logout, forced logout and account
  /// deletion. A request records the value when it starts; if it has
  /// changed by the time an answer arrives, the answer belongs to an
  /// earlier session and is dropped: it is not returned, does not change
  /// [isOffline], and is never written to the offline cache.
  static int _sessionEpoch = 0;

  /// Either signal, for screens that react to both the same way.
  static final Listenable tripChanges =
      Listenable.merge([tripsRevision, tripsResync]);

  /// Counts both signals. A shared getTrips() request is only reused by
  /// callers that arrive before the next change, so a read requested after
  /// a change never receives data fetched before it.
  static int _changeCount = 0;

  static void _markTripsChanged() {
    _changeCount++;
    tripsRevision.value++;
  }

  static void _requestTripsResync() {
    _changeCount++;
    tripsResync.value++;
  }

  /// Runs a write and, when it ends without a definite server answer,
  /// asks listeners to re-read. The error is rethrown unchanged.
  static Future<T> _resyncIfOutcomeUnknown<T>(Future<T> write) async {
    try {
      return await write;
    } catch (error) {
      if (_outcomeUnknown(error)) _requestTripsResync();
      rethrow;
    }
  }

  /// The request may have reached the backend, but no answer came back.
  static bool _outcomeUnknown(Object error) {
    if (error is AiRequestException) {
      return error.kind == AiErrorKind.timeout ||
          error.kind == AiErrorKind.network ||
          error.statusCode == 502 ||
          error.statusCode == 504;
    }
    return error is TimeoutException || isNetworkFailure(error);
  }

  static const String _tripsCacheKey = 'tripora.offline_trips_v1';
  static const String _tripCacheKeyPrefix = 'tripora.offline_trip_';

  /// One client timeout for every AI-backed trip request: generate,
  /// regenerate, swap and edit (a date change rebuilds the itinerary).
  ///
  /// Backend budgets (backend/services/itinerary_service.py):
  /// - generate / regenerate / date edit: GENERATION_BUDGET_SECONDS = 50,
  ///   which also covers the weather lookup.
  /// - swap: SWAP_BUDGET_SECONDS = 25 for the AI only. The weather lookup
  ///   (up to ~18 s uncached) and the cost conversion run outside it.
  ///
  /// Worst cases are therefore about 50-58 s. 60 s leaves the backend room
  /// to answer first, and a shorter swap-only value could cut off a
  /// legitimate swap whose weather is not cached.
  ///
  /// A timeout only stops waiting. The backend may still finish and save,
  /// so the request is never retried automatically.
  static const Duration aiRequestTimeout = Duration(seconds: 60);

  /// Kept for existing callers and tests; same value as [aiRequestTimeout].
  static const Duration generateRequestTimeout = aiRequestTimeout;

  /// Takes a closure so release builds do not even build the text (whole
  /// response bodies and itineraries).
  void _debugLog(String Function() message) {
    assert(() {
      debugPrint(message());
      return true;
    }());
  }

  /// Schedules trip reminders for a freshly fetched/updated TripModel.
  /// Wrapped in try/catch so a notification-scheduling failure (e.g.
  /// permission denied, platform channel error) never breaks the
  /// underlying trip fetch/update/delete flow.
  /// Schedules [trip]'s reminders for the session generation [epoch] (the
  /// value of [_sessionEpoch] when the operation started).
  ///
  /// - Skipped when the session has already changed (a late answer).
  /// - Runs one at a time ([_reminderQueue]), so an older operation always
  ///   finishes, including its clean-up below, before a newer one for the
  ///   same trip starts.
  /// - Scheduling can wait for the permission prompt; if the session ended
  ///   meanwhile, the reminders just created for this trip are cancelled
  ///   again, so a logout can never be outlived.
  Future<void> _scheduleReminders(TripModel trip, int epoch) {
    if (trip.id == null) {
      // No server-assigned id yet — nothing stable to key reminders on.
      // This shouldn't happen for trips returned by update/regenerate/get,
      // since those always come back from the backend with an id, but
      // guarding here avoids silently scheduling under a bogus "null" key.
      _debugLog(() => 'TripService: skipped scheduling, trip has no id yet');
      return Future<void>.value();
    }

    final run = _reminderQueue.then((_) => _scheduleRemindersNow(trip, epoch));
    _reminderQueue = run;
    return run;
  }

  /// Serializes reminder scheduling. Each step never throws.
  static Future<void> _reminderQueue = Future<void>.value();

  /// Replaceable in tests; production uses the notification plugin.
  @visibleForTesting
  static TripReminderOps reminderOps = const TripReminderOps();

  Future<void> _scheduleRemindersNow(TripModel trip, int epoch) async {
    if (epoch != _sessionEpoch) return;

    try {
      await reminderOps.scheduleForTrip(_TripModelReminderAdapter(trip));
    } catch (e) {
      _debugLog(() => 'TripService: failed to schedule reminders for trip: $e');
    }

    // The session ended while scheduling (e.g. during the permission
    // prompt). The logout's cancel-all may have run before these were
    // created, so remove them here.
    if (epoch != _sessionEpoch) {
      try {
        await reminderOps.cancelForTripId(trip.id!.toString());
      } catch (e) {
        _debugLog(() => 'TripService: failed to cancel stale reminders: $e');
      }
    }
  }

  /// Tells WeatherService the destination and dates the backend confirmed
  /// for [trip]; a change invalidates only that trip's cached forecast
  /// (Phase 4 / P2). Called only with server-confirmed trips.
  static void _noteWeatherInputs(TripModel trip) {
    final id = trip.id;
    if (id == null) return;
    WeatherService.noteTripDetails(
      id,
      destination: trip.destination,
      startDate: trip.startDate,
      endDate: trip.endDate,
    );
  }

  Future<void> _cancelReminders(int tripId) async {
    try {
      await reminderOps.cancelForTripId(tripId.toString());
    } catch (e) {
      _debugLog(() => 'TripService: failed to cancel reminders for trip: $e');
    }
  }

  // ============================================================
  // OFFLINE CACHE
  // ============================================================
  //
  // Trip data the user last saw is saved locally so the trips list and
  // trip details stay viewable (read-only) when the backend is
  // unreachable. Only genuine network failures fall back to this cache —
  // real HTTP errors (404/401/500) rethrow as before so a deleted or
  // unauthorized trip is never shown from a stale copy.

  /// Serializes trips the same way the details screen expects
  /// (`toDetailMap()` carries id + itinerary + estimatedCost), then
  /// round-trips them through [TripModel.fromJson] so dates, interests,
  /// and nested lists survive JSON exactly as the backend sends them.
  String _serializeTrips(List<TripModel> trips) {
    return jsonEncode(
      trips.map((trip) => trip.toDetailMap()).toList(),
    );
  }

  Future<void> _saveTripsCache(List<TripModel> trips, int epoch) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Checked right before every write: a logout in between stops it.
      if (epoch != _sessionEpoch) return;
      final serialized = _serializeTrips(trips);
      // Most reloads bring nothing new; then nothing is written.
      if (prefs.getString(_tripsCacheKey) == serialized) return;
      await prefs.setString(_tripsCacheKey, serialized);

      // Mirror each trip into its single-trip cache slot so a fresh trip
      // details view works offline even when only the list was fetched.
      for (final trip in trips) {
        if (trip.id != null) {
          if (epoch != _sessionEpoch) return;
          await prefs.setString(
            '$_tripCacheKeyPrefix${trip.id}',
            jsonEncode(trip.toDetailMap()),
          );
        }
      }
    } catch (e) {
      _debugLog(() => 'TripService: failed to save trips cache: $e');
    }
  }

  Future<List<TripModel>> _readTripsCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_tripsCacheKey);

      if (raw == null || raw.isEmpty) {
        return [];
      }

      final decoded = jsonDecode(raw);

      if (decoded is! List) {
        return [];
      }

      final trips = <TripModel>[];

      for (final item in decoded) {
        if (item is! Map) continue;

        try {
          trips.add(
            TripModel.fromJson(
              Map<String, dynamic>.from(item),
            ),
          );
        } catch (e) {
          _debugLog(() => 'TripService: skipped invalid cached trip: $e');
        }
      }

      return trips;
    } catch (e) {
      _debugLog(() => 'TripService: failed to read trips cache: $e');
      return [];
    }
  }

  Future<TripModel?> _readTripCache(int tripId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_tripCacheKeyPrefix$tripId');

      if (raw == null || raw.isEmpty) {
        return null;
      }

      final decoded = jsonDecode(raw);

      if (decoded is! Map) {
        return null;
      }

      return TripModel.fromJson(Map<String, dynamic>.from(decoded));
    } catch (e) {
      _debugLog(() => 'TripService: failed to read trip cache: $e');
      return null;
    }
  }

  /// Wipes every locally cached trip (list + per-trip slots). Called on
  /// logout, account deletion, and forced logged-out redirects so a new
  /// session never starts from another user's leftover data.
  static Future<void> clearOfflineCache() async {
    // Before any await: from here on no earlier request can deliver a
    // result or write to the cache, and the next getTrips() starts its own
    // request instead of joining the old session's one.
    _sessionEpoch++;
    _tripsInFlight = null;
    _tripsInFlightChange = -1;

    // The ended session's reminders must not fire after it (they show the
    // destination and dates). A failure never stops the rest of the
    // clean-up. A schedule still running cancels its own reminders when it
    // sees the new epoch (_scheduleRemindersNow).
    try {
      await reminderOps.cancelAllPending();
    } catch (e) {
      debugPrint('TripService: failed to cancel reminders: $e');
    }

    try {
      final prefs = await SharedPreferences.getInstance();

      await prefs.remove(_tripsCacheKey);

      for (final key in prefs.getKeys().toList()) {
        if (key.startsWith(_tripCacheKeyPrefix)) {
          await prefs.remove(key);
        }
      }

      isOffline = false;
    } catch (e) {
      debugPrint('TripService: failed to clear offline cache: $e');
    }
  }

  /// Throws [TripSessionChangedException] when [epoch] is from an earlier
  /// session (see [_sessionEpoch]).
  static void _throwIfSessionChanged(int epoch) {
    if (epoch != _sessionEpoch) throw const TripSessionChangedException();
  }

  /// Distinguishes "the backend could not be reached" from real HTTP
  /// responses. Web-safe: type names are matched from the error string so
  /// no dart:io import is needed.
  bool _isNetworkError(Object error) =>
      error is TimeoutException || isNetworkFailure(error);

  // ============================================================
  // DECODE RESPONSE
  // ============================================================

  dynamic _decodeResponse(http.Response response) {
    if (response.body.isEmpty) {
      return null;
    }

    try {
      return jsonDecode(response.body);
    } catch (_) {
      return null;
    }
  }

  // ============================================================
  // GENERATE TRIP
  // POST /api/trips/generate
  // ============================================================

  Future<Map<String, dynamic>> generateTrip(TripModel trip) async {
    final epoch = _sessionEpoch;
    final body = Map<String, dynamic>.from(trip.toJson())
      ..['preferredLanguage'] = AppPreferences.instance.language
      ..['preferredCurrency'] = AppPreferences.instance.currency;

    // A client timeout is reported as AiErrorKind.timeout, not as "AI
    // busy": the backend may simply be unreachable or slow.
    final http.Response response = await _resyncIfOutcomeUnknown(sendAiRequest(
      () => ApiClient.instance.post(
        Uri.parse('$baseUrl/api/trips/generate'),
        body: jsonEncode(body),
      ),
      timeout: aiRequestTimeout,
    ));

    final decoded = _decodeResponse(response);

    _debugLog(() => '====================================');
    _debugLog(() => 'POST /api/trips/generate');
    _debugLog(() => 'STATUS: ${response.statusCode}');
    _debugLog(() => 'BODY:');
    _debugLog(() => response.body);
    _debugLog(() => '====================================');

    // ----------------------------------------------------------
    // ANY FAILURE (401 / ai_busy / 429 / 4xx / 5xx)
    // ----------------------------------------------------------

    // Classified centrally; see core/network/ai_error.dart. ApiClient never
    // replays this POST after a token refresh, so a 401 here is reported as
    // "try again" while the session still exists.
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await throwAiFailure(response, decoded);
    }

    if (decoded is! Map<String, dynamic>) {
      throw const AiRequestException(
        AiErrorKind.unexpected,
        debugMessage: 'Failed to generate trip.',
      );
    }

    // This endpoint returns a raw decoded map rather than a TripModel
    // (unlike updateTrip/regenerateItinerary/getTrip below), so parse
    // the created trip here and resync its reminders right away —
    // otherwise a trip created from the planner would carry no
    // notifications until the next getTrips()/getTrip() lands.
    if (decoded['success'] == true) {
      final trip = decoded['trip'];

      if (trip is Map) {
        final created = TripModel.fromJson(Map<String, dynamic>.from(trip));
        unawaited(_scheduleReminders(created, epoch));
        _noteWeatherInputs(created);
      }

      // Confirmed created: lists elsewhere are now out of date.
      _markTripsChanged();
    }

    return decoded;
  }

  // ============================================================
  // UPDATE USER TRIP
  // PATCH /api/trips/<tripId>
  // ============================================================

  /// Every save sends the whole trip, but the backend only touches the
  /// budget when [budgetChanged] says the user set or removed it. [trip] may
  /// hold an older budget than the one another device has saved since.
  Future<TripModel> updateTrip({
    required int tripId,
    required TripModel trip,
    bool budgetChanged = false,
  }) async {
    final epoch = _sessionEpoch;
    final response = await _resyncIfOutcomeUnknown(sendAiRequest(
      () => ApiClient.instance.patch(
        Uri.parse('$baseUrl/api/trips/$tripId'),
        body: jsonEncode({...trip.toJson(), 'budgetChanged': budgetChanged}),
      ),
      timeout: aiRequestTimeout,
    ));

    final decoded = _decodeResponse(response);

    _debugLog(() => '====================================');
    _debugLog(() => 'PATCH /api/trips/$tripId');
    _debugLog(() => 'STATUS: ${response.statusCode}');
    _debugLog(() => 'BODY:');
    _debugLog(() => response.body);
    _debugLog(() => '====================================');

    // 401 / 404 / ai_busy / 429 / other 4xx / 5xx: classified centrally
    // (core/network/ai_error.dart) so no backend text reaches the UI.
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await throwAiFailure(response, decoded);
    }

    if (decoded is! Map<String, dynamic> || decoded['success'] != true) {
      throw const AiRequestException(
        AiErrorKind.unexpected,
        debugMessage: 'Failed to update trip.',
      );
    }

    final updatedTrip = decoded['trip'];

    if (updatedTrip is! Map) {
      throw const AiRequestException(
        AiErrorKind.unexpected,
        debugMessage: 'Backend response does not contain a valid trip.',
      );
    }

    final parsed = TripModel.fromJson(Map<String, dynamic>.from(updatedTrip));

    // Dates may have changed (or the trip may have just been confirmed),
    // so reschedule reminders against the latest start/end dates.
    unawaited(_scheduleReminders(parsed, epoch));

    // A server write confirmed we are online — freshen the local cache so
    // an offline view later shows this latest version.
    isOffline = false;
    unawaited(_saveTripCache(parsed, epoch));
    _noteWeatherInputs(parsed);

    // Confirmed saved: lists elsewhere are now out of date.
    _markTripsChanged();

    return parsed;
  }

  // ============================================================
  // REGENERATE USER TRIP ITINERARY
  // POST /api/trips/<tripId>/regenerate
  // ============================================================

  Future<TripModel> regenerateItinerary(int tripId) async {
    final epoch = _sessionEpoch;
    final response = await _resyncIfOutcomeUnknown(sendAiRequest(
      () => ApiClient.instance.post(
        Uri.parse('$baseUrl/api/trips/$tripId/regenerate'),
      ),
      timeout: aiRequestTimeout,
    ));

    final decoded = _decodeResponse(response);

    _debugLog(() => '====================================');
    _debugLog(() => 'POST /api/trips/$tripId/regenerate');
    _debugLog(() => 'STATUS: ${response.statusCode}');
    _debugLog(() => 'BODY:');
    _debugLog(() => response.body);
    _debugLog(() => '====================================');

    // 401 / 404 / ai_busy / 429 / other 4xx / 5xx: classified centrally
    // (core/network/ai_error.dart) so no backend text reaches the UI.
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await throwAiFailure(response, decoded);
    }

    if (decoded is! Map<String, dynamic> || decoded['success'] != true) {
      throw const AiRequestException(
        AiErrorKind.unexpected,
        debugMessage: 'Failed to regenerate itinerary.',
      );
    }

    final updatedTrip = decoded['trip'];

    if (updatedTrip is! Map) {
      throw const AiRequestException(
        AiErrorKind.unexpected,
        debugMessage: 'Backend response does not contain a valid trip.',
      );
    }

    final parsed = TripModel.fromJson(Map<String, dynamic>.from(updatedTrip));

    // Itinerary content changed but dates are unlikely to — rescheduling
    // is still cheap (cancel + re-add 3 local notifications) and keeps
    // this correct even if regeneration ever touches dates later.
    unawaited(_scheduleReminders(parsed, epoch));

    isOffline = false;
    unawaited(_saveTripCache(parsed, epoch));
    _noteWeatherInputs(parsed);

    // Confirmed saved: lists elsewhere are now out of date.
    _markTripsChanged();

    return parsed;
  }

  // ============================================================
  // SWAP A SINGLE TRIP ITINERARY ACTIVITY
  // POST /api/trips/<tripId>/swap-activity
  // ============================================================

  Future<TripModel> swapActivity({
    required int tripId,
    required int day,
    required String time,
  }) async {
    final epoch = _sessionEpoch;
    final response = await _resyncIfOutcomeUnknown(sendAiRequest(
      () => ApiClient.instance.post(
        Uri.parse('$baseUrl/api/trips/$tripId/swap-activity'),
        body: jsonEncode({'day': day, 'time': time}),
      ),
      timeout: aiRequestTimeout,
    ));

    final decoded = _decodeResponse(response);

    _debugLog(() => '====================================');
    _debugLog(() => 'POST /api/trips/$tripId/swap-activity');
    _debugLog(() => 'STATUS: ${response.statusCode}');
    _debugLog(() => 'BODY:');
    _debugLog(() => response.body);
    _debugLog(() => '====================================');

    // 401 / 404 / ai_busy / 429 / other 4xx / 5xx: classified centrally
    // (core/network/ai_error.dart) so no backend text reaches the UI.
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await throwAiFailure(response, decoded);
    }

    if (decoded is! Map<String, dynamic> || decoded['success'] != true) {
      throw const AiRequestException(
        AiErrorKind.unexpected,
        debugMessage: 'Failed to swap activity.',
      );
    }

    final updatedTrip = decoded['trip'];

    if (updatedTrip is! Map) {
      throw const AiRequestException(
        AiErrorKind.unexpected,
        debugMessage: 'Backend response does not contain a valid trip.',
      );
    }

    final parsed = TripModel.fromJson(Map<String, dynamic>.from(updatedTrip));

    // Itinerary content changed but dates are unlikely to — rescheduling
    // is still cheap (cancel + re-add 3 local notifications) and keeps
    // this correct even if a swap ever touches dates later.
    unawaited(_scheduleReminders(parsed, epoch));

    isOffline = false;
    unawaited(_saveTripCache(parsed, epoch));
    _noteWeatherInputs(parsed);

    // Confirmed saved: lists elsewhere are now out of date.
    _markTripsChanged();

    return parsed;
  }

  // ============================================================
  // GET ALL USER TRIPS
  // GET /api/trips
  // ============================================================

  /// The trip-list request currently in flight, shared by every caller
  /// that asks while it is running (Home and My Trips both load at start-
  /// up). Cleared as soon as it completes, so any later call - including a
  /// pull-to-refresh - always fetches fresh data.
  static Future<List<TripModel>>? _tripsInFlight;

  /// [_changeCount] when [_tripsInFlight] started.
  static int _tripsInFlightChange = -1;

  Future<List<TripModel>> getTrips() {
    // Each caller gets its own list, so one screen editing its copy (e.g.
    // removing a deleted trip) never changes another screen's data.
    // A request started before the latest trip change may not include it,
    // so it is only shared with callers from the same change window.
    final pending = _tripsInFlight;
    if (pending != null && _tripsInFlightChange == _changeCount) {
      // Same session too: clearOfflineCache() drops _tripsInFlight.
      return pending.then(List<TripModel>.of);
    }

    final request = _getTripsUnshared();
    _tripsInFlight = request;
    _tripsInFlightChange = _changeCount;
    request.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_tripsInFlight, request)) _tripsInFlight = null;
    });
    return request.then(List<TripModel>.of);
  }

  /// The trips saved on this device by the current session, for showing
  /// something at once while [getTrips] runs. Empty when there are none.
  Future<List<TripModel>> cachedTrips() async {
    final epoch = _sessionEpoch;
    final trips = await _readTripsCache();
    return epoch == _sessionEpoch ? trips : [];
  }

  Future<List<TripModel>> _getTripsUnshared() async {
    final epoch = _sessionEpoch;
    List<TripModel> trips;

    try {
      trips = await _fetchTripsFromNetwork(epoch);
    } catch (error) {
      _throwIfSessionChanged(epoch);
      // Only fall back to saved data when the backend itself could not
      // be reached. A real HTTP response (401 session, 404/500, validation)
      // is rethrown so screens never render a stale trip as if it were live.
      if (!_isNetworkError(error)) {
        rethrow;
      }

      final cached = await _readTripsCache();
      _throwIfSessionChanged(epoch);

      if (cached.isNotEmpty) {
        isOffline = true;
        return cached;
      }

      rethrow;
    }

    // An answer for an earlier session: never returned, never cached.
    _throwIfSessionChanged(epoch);

    isOffline = false;

    // Save the fresh list before returning so the next offline launch has
    // the latest version of every trip.
    unawaited(_saveTripsCache(trips, epoch));
    trips.forEach(_noteWeatherInputs);

    return trips;
  }

  Future<List<TripModel>> _fetchTripsFromNetwork(int epoch) async {
    final response = await ApiClient.instance.get(
      Uri.parse('$baseUrl/api/trips'),
    );

    _debugLog(() => '====================================');
    _debugLog(() => 'GET /api/trips');
    _debugLog(() => 'STATUS: ${response.statusCode}');
    _debugLog(() => 'BODY:');
    _debugLog(() => response.body);
    _debugLog(() => '====================================');

    final decoded = _decodeResponse(response);

    // ----------------------------------------------------------
    // UNAUTHORIZED
    // ----------------------------------------------------------

    if (response.statusCode == 401) {
      // ApiClient already tried to renew the session; reaching here means
      // it could not, so just surface a retryable auth error.
      throw Exception('Your session has expired. Please log in again.');
    }

    // ----------------------------------------------------------
    // SERVER ERROR
    // ----------------------------------------------------------

    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (decoded is Map) {
        throw Exception(
          decoded['message']?.toString() ?? 'Failed to fetch trips.',
        );
      }

      throw Exception('Failed to fetch trips.');
    }

    // ----------------------------------------------------------
    // VALIDATE RESPONSE
    // ----------------------------------------------------------

    if (decoded is! Map<String, dynamic>) {
      throw Exception('Invalid response from Tripora backend.');
    }

    if (decoded['success'] != true) {
      throw Exception(
        decoded['message']?.toString() ?? 'Failed to fetch trips.',
      );
    }

    final trips = decoded['trips'];

    if (trips is! List) {
      throw Exception('Backend response does not contain a valid trips list.');
    }

    // ----------------------------------------------------------
    // CONVERT TRIPS
    // ----------------------------------------------------------

    final parsedTrips = trips.map((trip) {
      if (trip is! Map) {
        throw Exception('Invalid trip data received from backend.');
      }

      final tripMap = Map<String, dynamic>.from(trip);

      _debugLog(() => '------------------------------------');
      _debugLog(() => 'TRIP ID: ${tripMap['id']}');
      _debugLog(() => 'DESTINATION: ${tripMap['destination']}');
      _debugLog(() =>
        'ITINERARY TYPE: '
            '${tripMap['itinerary']?.runtimeType}',
      );
      _debugLog(() =>
        'ITINERARY LENGTH: '
            '${tripMap['itinerary'] is List ? (tripMap['itinerary'] as List).length : 0}',
      );
      _debugLog(() => 'ITINERARY: ${tripMap['itinerary']}');
      _debugLog(() => '------------------------------------');

      return TripModel.fromJson(tripMap);
    }).toList();

    // Resync local reminders against the source of truth from the
    // backend. scheduleForTrip() cancels-then-reschedules per trip, so
    // this stays correct even after a reinstall or a fresh login on a
    // new device — and it's all local, no network cost, so looping
    // over a typical trip list is cheap.
    for (final trip in parsedTrips) {
      unawaited(_scheduleReminders(trip, epoch));
    }

    return parsedTrips;
  }

  // ============================================================
  // GET SINGLE USER TRIP
  // GET /api/trips/<tripId>
  // ============================================================

  Future<TripModel> getTrip(int tripId) async {
    final epoch = _sessionEpoch;
    TripModel trip;

    try {
      trip = await _fetchTripFromNetwork(tripId, epoch);
    } catch (error) {
      _throwIfSessionChanged(epoch);
      if (!_isNetworkError(error)) {
        rethrow;
      }

      final cached = await _readTripCache(tripId);
      _throwIfSessionChanged(epoch);

      if (cached != null) {
        isOffline = true;
        return cached;
      }

      rethrow;
    }

    _throwIfSessionChanged(epoch);

    isOffline = false;

    unawaited(_saveTripCache(trip, epoch));
    _noteWeatherInputs(trip);

    return trip;
  }

  Future<TripModel> _fetchTripFromNetwork(int tripId, int epoch) async {
    final response = await ApiClient.instance.get(
      Uri.parse('$baseUrl/api/trips/$tripId'),
    );

    _debugLog(() => '====================================');
    _debugLog(() => 'GET /api/trips/$tripId');
    _debugLog(() => 'STATUS: ${response.statusCode}');
    _debugLog(() => 'BODY:');
    _debugLog(() => response.body);
    _debugLog(() => '====================================');

    final decoded = _decodeResponse(response);

    // ----------------------------------------------------------
    // UNAUTHORIZED
    // ----------------------------------------------------------

    if (response.statusCode == 401) {
      // ApiClient already tried to renew the session; reaching here means
      // it could not, so just surface a retryable auth error.
      throw Exception('Your session has expired. Please log in again.');
    }

    // ----------------------------------------------------------
    // NOT FOUND
    // ----------------------------------------------------------

    if (response.statusCode == 404) {
      throw Exception('Trip not found.');
    }

    // ----------------------------------------------------------
    // SERVER ERROR
    // ----------------------------------------------------------

    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (decoded is Map) {
        throw Exception(
          decoded['message']?.toString() ?? 'Failed to fetch trip.',
        );
      }

      throw Exception('Failed to fetch trip.');
    }

    // ----------------------------------------------------------
    // VALIDATE RESPONSE
    // ----------------------------------------------------------

    if (decoded is! Map<String, dynamic>) {
      throw Exception('Invalid response from Tripora backend.');
    }

    if (decoded['success'] != true) {
      throw Exception(
        decoded['message']?.toString() ?? 'Failed to fetch trip.',
      );
    }

    // ----------------------------------------------------------
    // GET TRIP
    // ----------------------------------------------------------

    final trip = decoded['trip'];

    if (trip is! Map) {
      throw Exception('Backend response does not contain a valid trip.');
    }

    final tripMap = Map<String, dynamic>.from(trip);

    _debugLog(() => '====================================');
    _debugLog(() => 'SINGLE TRIP');
    _debugLog(() => 'TRIP ID: ${tripMap['id']}');
    _debugLog(() => 'DESTINATION: ${tripMap['destination']}');
    _debugLog(() =>
      'ITINERARY TYPE: '
          '${tripMap['itinerary']?.runtimeType}',
    );
    _debugLog(() =>
      'ITINERARY LENGTH: '
          '${tripMap['itinerary'] is List ? (tripMap['itinerary'] as List).length : 0}',
    );
    _debugLog(() => '====================================');

    final parsed = TripModel.fromJson(tripMap);

    unawaited(_scheduleReminders(parsed, epoch));

    return parsed;
  }

  // ============================================================
  // OFFLINE CACHE
  // ============================================================

  /// Saves a single freshly fetched trip into its dedicated cache slot and
  /// merges it into the cached trips list so both views stay consistent.
  Future<void> _saveTripCache(TripModel trip, int epoch) async {
    try {
      final prefs = await SharedPreferences.getInstance();

      if (epoch != _sessionEpoch) return;
      await prefs.setString(
        '$_tripCacheKeyPrefix${trip.id}',
        jsonEncode(trip.toDetailMap()),
      );

      final cached = await _readTripsCache();
      final upserted = <TripModel>[];
      var replaced = false;

      for (final item in cached) {
        if (item.id != null && item.id == trip.id) {
          upserted.add(trip);
          replaced = true;
        } else {
          upserted.add(item);
        }
      }

      if (!replaced) {
        upserted.add(trip);
      }

      if (epoch != _sessionEpoch) return;
      await prefs.setString(
        _tripsCacheKey,
        _serializeTrips(upserted),
      );
    } catch (e) {
      _debugLog(() => 'TripService: failed to save trip cache: $e');
    }
  }

  // ============================================================
  // DELETE USER TRIP
  // DELETE /api/trips/<tripId>
  // ============================================================

  Future<void> deleteTrip(int tripId) async {
    final response = await _resyncIfOutcomeUnknown(
      ApiClient.instance.delete(
        Uri.parse('$baseUrl/api/trips/$tripId'),
      ),
    );

    final decoded = _decodeResponse(response);

    _debugLog(() => '====================================');
    _debugLog(() => 'DELETE /api/trips/$tripId');
    _debugLog(() => 'STATUS: ${response.statusCode}');
    _debugLog(() => 'BODY:');
    _debugLog(() => response.body);
    _debugLog(() => '====================================');

    // ----------------------------------------------------------
    // UNAUTHORIZED
    // ----------------------------------------------------------

    if (response.statusCode == 401) {
      // ApiClient already tried to renew the session; reaching here means
      // it could not, so just surface a retryable auth error.
      throw Exception('Your session has expired. Please log in again.');
    }

    // ----------------------------------------------------------
    // NOT FOUND
    // ----------------------------------------------------------

    if (response.statusCode == 404) {
      throw Exception('Trip not found.');
    }

    // ----------------------------------------------------------
    // SERVER ERROR
    // ----------------------------------------------------------

    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (decoded is Map) {
        throw Exception(
          decoded['message']?.toString() ?? 'Failed to delete trip.',
        );
      }

      throw Exception('Failed to delete trip.');
    }

    // ----------------------------------------------------------
    // VALIDATE RESPONSE
    // ----------------------------------------------------------

    if (decoded is! Map<String, dynamic>) {
      throw Exception('Invalid response from Tripora backend.');
    }

    if (decoded['success'] != true) {
      throw Exception(
        decoded['message']?.toString() ?? 'Failed to delete trip.',
      );
    }

    // Trip is confirmed deleted server-side — clear its local reminders
    // so the user doesn't get notified about a trip they removed.
    await _cancelReminders(tripId);

    // Confirmed deleted: lists elsewhere are now out of date.
    _markTripsChanged();

    // Drop the deleted trip from the offline cache so a later offline
    // launch doesn't resurrect it.
    isOffline = false;

    try {
      final prefs = await SharedPreferences.getInstance();

      await prefs.remove('$_tripCacheKeyPrefix$tripId');

      final cached = await _readTripsCache();
      final remaining =
          cached.where((item) => item.id != tripId).toList();

      await prefs.setString(
        _tripsCacheKey,
        _serializeTrips(remaining),
      );
    } catch (e) {
      _debugLog(() => 'TripService: failed to prune deleted trip from cache: $e');
    }
  }
}

/// A trip read finished after the session it started in had ended (logout,
/// forced logout or account deletion). Its data is discarded; the screens
/// that asked for it are already gone. Never retried.
class TripSessionChangedException implements Exception {
  const TripSessionChangedException();

  @override
  String toString() => 'TripSessionChangedException';
}
