// TEST-ONLY flight search fixtures. Nothing under lib/ imports this file;
// the app never shows mock flights.
//
// The shapes mirror the `results` object of
// POST /api/travel/flights/search, as documented in
// lib/models/flight_offer.dart.

/// CURRENT shape, as produced by the Travelpayouts adapter in
/// backend/routes/travel.py (_flight_price_results_to_flights).
Map<String, dynamic> currentShapeResults() => {
  'flights': [
    {
      // The adapter builds `id` from flightNumber + departureTime.
      // It must never be shown as a flight number.
      'id': 'TK1979-2026-12-03',
      'airline': 'TK',
      'price': {'amount': 512.0, 'currency': 'USD'},
      'segments': [
        {
          'stops': 0,
          'departureAirport': {'code': 'IST'},
          'arrivalAirport': {'code': 'LHR'},
          'departureTime': '2026-12-03',
          'arrivalTime': '',
        },
      ],
      'legs': [],
    },
    {
      'id': '-2026-12-01',
      'airline': '',
      'price': {'amount': 389.5, 'currency': 'USD'},
      'segments': [
        {
          'stops': 1,
          'departureAirport': {'code': 'IST'},
          'arrivalAirport': {'code': 'LHR'},
          'departureTime': '2026-12-01',
          'arrivalTime': '',
        },
      ],
      'legs': [],
    },
    {
      'id': 'PC1-2026-12-02',
      'airline': 'PC',
      // The backend sends 0 when the provider gave no price.
      'price': {'amount': 0, 'currency': 'USD'},
      'segments': [
        {
          'stops': 2,
          'departureAirport': {'code': 'SAW'},
          'arrivalAirport': {'code': 'STN'},
          'departureTime': '2026-12-02',
          'arrivalTime': '',
        },
      ],
      'legs': [],
    },
  ],
  'count': 3,
  'estimated': false,
  'provider': 'travelpayouts',
  'disclaimer': 'Prices are live search results for display purposes only.',
};

/// RICHER future shape: a round trip with full legs and a verified link.
Map<String, dynamic> richOffer() => {
  'id': 'offer_0001',
  'airline': {'name': 'Lufthansa', 'iataCode': 'LH'},
  'price': {'amount': 742.3, 'currency': 'EUR'},
  'booking': {
    'url': 'https://www.example-airline.test/book?offer=0001',
    'provider': 'Lufthansa',
    'verified': true,
  },
  'segments': [
    {
      'stops': 1,
      'departureAirport': {
        'code': 'IST',
        'name': 'Istanbul Airport',
        'city': 'Istanbul',
      },
      'departureTime': '2026-12-01T22:10:00',
      'arrivalAirport': {
        'code': 'JFK',
        'name': 'John F. Kennedy International Airport',
        'city': 'New York',
      },
      'arrivalTime': '2026-12-02T09:40:00+00:00',
      'durationMinutes': 930,
      'legs': [
        {
          'airline': {'name': 'Lufthansa', 'iataCode': 'LH'},
          'flightNumber': 'lh1301',
          'originAirport': {'code': 'IST', 'city': 'Istanbul'},
          'destinationAirport': {
            'code': 'MUC',
            'name': 'Munich Airport',
            'city': 'Munich',
          },
          'departureTime': '2026-12-01T22:10:00',
          'arrivalTime': '2026-12-01T23:55:00',
          'durationMinutes': 225,
        },
        {
          'airline': {'name': 'Lufthansa', 'iataCode': 'LH'},
          'flightNumber': 'LH410',
          'originAirport': {'code': 'MUC', 'city': 'Munich'},
          'destinationAirport': {'code': 'JFK', 'city': 'New York'},
          'departureTime': '2026-12-02T01:25:00',
          'arrivalTime': '2026-12-02T09:40:00',
          'durationMinutes': 615,
        },
      ],
    },
    {
      'stops': 0,
      'departureAirport': {'code': 'JFK', 'city': 'New York'},
      'departureTime': '2026-12-10T18:00:00',
      'arrivalAirport': {'code': 'IST', 'city': 'Istanbul'},
      'arrivalTime': '2026-12-11T11:00:00',
      'durationMinutes': 600,
      'legs': [
        {
          'airline': 'LH',
          'flightNumber': 'LH9000',
          'originAirport': {'code': 'JFK'},
          'destinationAirport': {'code': 'IST'},
          'departureTime': '2026-12-10T18:00:00',
          'arrivalTime': '2026-12-11T11:00:00',
          'durationMinutes': 600,
        },
      ],
    },
  ],
};

/// The flat-legs shape of the backend's (currently unused) Duffel parser.
Map<String, dynamic> duffelFlatLegsOffer({int firstStops = 1}) => {
  'id': 'off_123',
  'airline': 'British Airways',
  'price': {'amount': 300, 'currency': 'GBP'},
  'segments': [
    {
      'index': 0,
      'stops': firstStops,
      'departureAirport': {'code': 'LHR', 'city': '', 'name': ''},
      'departureTime': '2026-12-05T07:00:00',
      'arrivalAirport': {'code': 'CDG', 'city': '', 'name': ''},
      'arrivalTime': '2026-12-05T12:00:00',
      'durationMinutes': 240,
    },
  ],
  'legs': [
    {
      'airline': 'British Airways',
      'flightNumber': 'BA1',
      'originAirport': {'code': 'LHR'},
      'destinationAirport': {'code': 'AMS'},
    },
    {
      'airline': 'British Airways',
      'flightNumber': 'BA2',
      'originAirport': {'code': 'AMS'},
      'destinationAirport': {'code': 'CDG'},
    },
  ],
};

/// A single direct fare with a five-digit price (thousands separators).
Map<String, dynamic> longPriceOffer() => {
  'id': 'x3',
  'airline': 'TK',
  'price': {'amount': 12345.67, 'currency': 'USD'},
  'segments': [
    {
      'stops': 0,
      'departureAirport': {'code': 'IST'},
      'arrivalAirport': {'code': 'LHR'},
      'departureTime': '2026-12-03',
      'arrivalTime': '',
    },
  ],
  'legs': [],
};

/// Richer shape: a London connection that changes airport (LHR -> LGW).
Map<String, dynamic> airportChangeOffer() => {
  'id': 'offer_lhr_lgw',
  'airline': {'name': 'Example Air', 'iataCode': 'EX'},
  'price': {'amount': 455.0, 'currency': 'USD'},
  'segments': [
    {
      'stops': 1,
      'departureAirport': {'code': 'IST'},
      'arrivalAirport': {'code': 'EDI'},
      'legs': [
        {
          'airline': {'name': 'Example Air', 'iataCode': 'EX'},
          'flightNumber': 'EX100',
          'originAirport': {'code': 'IST'},
          'destinationAirport': {'code': 'LHR', 'city': 'London'},
          'departureTime': '2026-12-01T10:00:00',
          'arrivalTime': '2026-12-01T14:00:00',
        },
        {
          'airline': {'name': 'Example Air', 'iataCode': 'EX'},
          'flightNumber': 'EX200',
          'originAirport': {'code': 'LGW', 'city': 'London'},
          'destinationAirport': {'code': 'EDI'},
          'departureTime': '2026-12-01T16:00:00',
          'arrivalTime': '2026-12-01T17:30:00',
        },
      ],
    },
  ],
};

/// Partial details, no segments: a direct fare with times, duration,
/// airline name and flight number.
Map<String, dynamic> partialDirectOffer() => {
  'id': 'x2',
  'airline': {'name': 'Aerolíneas Argentinas', 'iataCode': 'AR'},
  'flightNumber': 'AR1132',
  'price': {'amount': 210.0, 'currency': 'USD'},
  'segments': [
    {
      'stops': 0,
      'durationMinutes': 75,
      'departureAirport': {'code': 'AEP', 'city': 'Buenos Aires'},
      'departureTime': '2026-12-04T06:05:00',
      'arrivalAirport': {'code': 'MVD', 'city': 'Montevideo'},
      'arrivalTime': '2026-12-04T07:20:00',
    },
  ],
};

/// Partial details, no segments: one stop, times known, airline known,
/// but no flight number and no connecting airports.
Map<String, dynamic> partialConnectingOffer() => {
  'id': 'x4',
  'airline': {'name': 'Example Air', 'iataCode': 'EX'},
  'price': {'amount': 300.0, 'currency': 'USD'},
  'segments': [
    {
      'stops': 1,
      'departureAirport': {'code': 'IST'},
      'departureTime': '2026-12-05T09:00:00',
      'arrivalAirport': {'code': 'EDI'},
      'arrivalTime': '2026-12-05T15:30:00',
    },
  ],
};

/// Outbound with segments, return without: timeline AND details panel.
Map<String, dynamic> mixedOffer() {
  final offer = richOffer();
  final segments = offer['segments'] as List;
  final back = Map<String, dynamic>.from(segments[1] as Map)..remove('legs');
  offer['segments'] = [segments[0], back];
  return offer;
}

/// QA probe set for the layout probes: every presentation case at once.
/// Sparse (code-only airline, missing airline, missing price), full
/// segments with an overnight layover, an airport change, a mixed round
/// trip with a long verified booking domain, and long airline/airport
/// names. TEST-ONLY.
const probeBookingHost =
    'reservations.booking-partner-for-international-travel.example.com';

Map<String, dynamic> probeResults() {
  final mixed = mixedOffer()
    ..['id'] = 'probe-mixed'
    ..['booking'] = {
      'url': 'https://$probeBookingHost/very/long/path?with=query',
      'provider': 'An Unusually Long Booking Partner Name Ltd',
      'verified': true,
    };
  final longNames = partialDirectOffer()
    ..['id'] = 'probe-long'
    ..['airline'] = {
      'name': 'Aerolíneas Argentinas Sociedad Anónima Internacional',
      'iataCode': 'AR',
    };
  final seg =
      Map<String, dynamic>.from((longNames['segments'] as List)[0] as Map)
        ..['departureAirport'] = {
          'code': 'AEP',
          'name': 'Aeroparque Internacional Jorge Newbery',
          'city': 'Ciudad Autónoma de Buenos Aires',
        }
        ..['arrivalAirport'] = {
          'code': 'MVD',
          'name':
              'Aeropuerto Internacional de Carrasco General Cesáreo L. Berisso',
          'city': 'Montevideo',
        };
  longNames['segments'] = [seg];
  return {
    'flights': [
      ...(currentShapeResults()['flights'] as List),
      richOffer(),
      airportChangeOffer(),
      mixed,
      longNames,
    ],
    'disclaimer': 'QA FIXTURE DATA - not real flights.',
  };
}
