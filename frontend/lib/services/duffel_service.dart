import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/config/app_config.dart';
import '../core/network/api_client.dart';
import '../core/network/flight_error.dart';

/// Talks to the live travel-search endpoints.
///
/// All results are display-only search data -- no booking or checkout.
class DuffelService {
  static const String baseUrl = AppConfig.apiBaseUrl;

  /// Client-side limit for the two flight-search calls ([searchFlights],
  /// [searchFlightPrices]). Stay and car searches have no limit, as before.
  ///
  /// 30 s: a normal search answers in a few seconds. The backend gives each
  /// Travelpayouts call 20 s, so one slow provider call still comes back as
  /// its own (provider) error before the client gives up; only a backend
  /// that stalls longer than that is cut off here. When the limit is hit
  /// the client merely stops waiting: the server request is not cancelled,
  /// its late answer is dropped, and nothing is retried.
  static const Duration flightSearchTimeout = Duration(seconds: 30);

  /// Decodes a successful body. Empty or non-JSON success bodies are
  /// unexpected responses, never shown to the user.
  Map<String, dynamic> _decode(http.Response response) {
    if (response.body.trim().isEmpty) {
      throw const FlightSearchException(
        FlightErrorKind.unexpected,
        debugMessage: 'Tripora backend returned an empty response.',
      );
    }
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      return Map<String, dynamic>.from(decoded as Map);
    } catch (_) {
      throw const FlightSearchException(
        FlightErrorKind.unexpected,
        debugMessage: 'Invalid response from Tripora backend.',
      );
    }
  }

  /// Every failure is a [FlightSearchException] (core/network/
  /// flight_error.dart): network/timeout before a response, the HTTP status
  /// for non-2xx (the body is never decoded for display), or `unexpected`
  /// for a malformed success. Nothing is retried; the request and its
  /// parameters are unchanged.
  ///
  /// With [timeout], waiting stops after that long and the call fails as
  /// [FlightErrorKind.timeout] (via the `TimeoutException`). The underlying
  /// request is not aborted; its late response or error is ignored.
  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> payload, {
    Duration? timeout,
  }) async {
    final response = await sendFlightRequest(() {
      final request = ApiClient.instance.post(
        Uri.parse('$baseUrl$path'),
        body: jsonEncode(payload),
      );
      return timeout == null ? request : request.timeout(timeout);
    });

    if (response.statusCode < 200 || response.statusCode >= 300) {
      await throwFlightFailure(response);
    }

    final decoded = _decode(response);

    if (decoded['results'] is! Map) {
      throw const FlightSearchException(
        FlightErrorKind.unexpected,
        debugMessage: 'Backend returned an invalid travel search result.',
      );
    }
    return Map<String, dynamic>.from(decoded['results'] as Map);
  }

  // ============================================================
  // FLIGHTS
  // POST /api/travel/flights/search
  // ============================================================

  Future<Map<String, dynamic>> searchFlights({
    required String origin,
    required String destination,
    required String departDate,
    String? returnDate,
    int passengers = 1,
    String cabinClass = 'economy',
  }) async {
    return _post('/api/travel/flights/search', {
      'origin': origin,
      'destination': destination,
      'departDate': departDate,
      if (returnDate != null && returnDate.isNotEmpty) 'returnDate': returnDate,
      'passengers': passengers,
      'cabinClass': cabinClass,
    }, timeout: flightSearchTimeout);
  }

  // ============================================================
  // FLIGHT PRICES
  // POST /api/travel/flights/prices
  //
  // Open to any logged-in user.
  // ============================================================

  Future<Map<String, dynamic>> searchFlightPrices({
    required String origin,
    required String destination,
    required String departDate,
    String currency = 'USD',
  }) async {
    return _post('/api/travel/flights/prices', {
      'origin': origin,
      'destination': destination,
      'departDate': departDate,
      'currency': currency,
    }, timeout: flightSearchTimeout);
  }

  // ============================================================
  // STAYS
  // POST /api/travel/stays/search
  // ============================================================

  Future<Map<String, dynamic>> searchStays({
    required String location,
    required String checkIn,
    required String checkOut,
    int guests = 2,
    int rooms = 1,
  }) async {
    return _post('/api/travel/stays/search', {
      'location': location,
      'checkIn': checkIn,
      'checkOut': checkOut,
      'guests': guests,
      'rooms': rooms,
    });
  }

  // ============================================================
  // CARS
  // POST /api/travel/cars/search
  // ============================================================

  Future<Map<String, dynamic>> searchCars({
    required String pickup,
    required String dropoff,
    required String pickupDateTime,
    required String dropoffDateTime,
    int driverAge = 30,
  }) async {
    return _post('/api/travel/cars/search', {
      'pickup': pickup,
      'dropoff': dropoff,
      'pickupDateTime': pickupDateTime,
      'dropoffDateTime': dropoffDateTime,
      'driverAge': driverAge,
    });
  }
}
