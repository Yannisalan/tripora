/// Flight search result models.
///
/// These models only PARSE what the backend sends. They never invent a
/// value: a field that is missing, empty or malformed becomes `null` (or an
/// empty list), and the UI hides it or marks it as unavailable.
///
/// Two response shapes are accepted (both under `results.flights[]` of
/// `POST /api/travel/flights/search`):
///
/// 1. CURRENT shape (Travelpayouts adapter,
///    `backend/routes/travel.py::_flight_price_results_to_flights`):
///
///    ```json
///    {
///      "id": "<opaque>",
///      "airline": "TK",
///      "price": {"amount": 412.5, "currency": "USD"},
///      "segments": [{
///        "stops": 0,
///        "departureAirport": {"code": "IST"},
///        "arrivalAirport": {"code": "LHR"},
///        "departureTime": "2026-12-01",
///        "arrivalTime": ""
///      }],
///      "legs": []
///    }
///    ```
///
///    `id` is an opaque identifier. It is NEVER read as a flight number.
///
/// 2. RICHER shape (a defined contract for a future backend phase; nothing
///    serves it yet). Every field is optional:
///
///    ```json
///    {
///      "id": "<opaque>",
///      "airline": {"name": "Turkish Airlines", "iataCode": "TK"},
///      "flightNumber": "TK1979",
///      "price": {"amount": 412.5, "currency": "EUR"},
///      "booking": {
///        "url": "https://www.example-airline.com/...",
///        "provider": "Turkish Airlines",
///        "verified": true
///      },
///      "segments": [{
///        "stops": 1,
///        "departureAirport": {"code": "IST", "name": "Istanbul Airport",
///                             "city": "Istanbul"},
///        "departureTime": "2026-12-01T08:30:00",
///        "arrivalAirport": {"code": "LHR", "name": "Heathrow",
///                           "city": "London"},
///        "arrivalTime": "2026-12-01T14:05:00",
///        "durationMinutes": 395,
///        "legs": [{
///          "airline": {"name": "Turkish Airlines", "iataCode": "TK"},
///          "flightNumber": "TK1",
///          "originAirport": {"code": "IST"},
///          "destinationAirport": {"code": "MUC"},
///          "departureTime": "2026-12-01T08:30:00",
///          "arrivalTime": "2026-12-01T10:00:00",
///          "durationMinutes": 150
///        }]
///      }]
///    }
///    ```
///
///    Each `segments[]` entry is one journey direction (outbound, return).
///    Its `legs[]` are the individual flights. Times are the airport's LOCAL
///    wall-clock time; any UTC offset is ignored, never converted.
///
///    The flat top-level `legs[]` of the backend's Duffel parser
///    (`services/duffel_service.py::_parse_flight_offer`) is also accepted.
///    Its legs are assigned to journeys in order, and only when their count
///    matches the journeys' stop counts exactly.
library;

String? _text(Object? raw) {
  if (raw == null) return null;
  if (raw is! String && raw is! num) return null;
  final text = raw.toString().trim();
  return text.isEmpty ? null : text;
}

int? _wholeNumber(Object? raw) {
  if (raw is int) return raw;
  if (raw is num && raw.isFinite && raw == raw.roundToDouble()) {
    return raw.toInt();
  }
  return null;
}

List<Map<String, dynamic>> _maps(Object? raw) {
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList(growable: false);
}

// =============================================================================
// Value types
// =============================================================================

/// A positive amount in a named currency. A missing, zero or negative
/// amount, or a missing currency code, means "price unavailable" (`null`).
class FlightMoney {
  const FlightMoney({required this.amount, required this.currency});

  final double amount;

  /// ISO 4217 code, upper case.
  final String currency;

  static final RegExp _code = RegExp(r'^[A-Z]{3}$');

  static FlightMoney? parse(Object? raw) {
    if (raw is! Map) return null;
    final amount = raw['amount'];
    final currency = _text(raw['currency'])?.toUpperCase();
    if (amount is! num || !amount.isFinite || amount <= 0) return null;
    if (currency == null || !_code.hasMatch(currency)) return null;
    return FlightMoney(amount: amount.toDouble(), currency: currency);
  }
}

/// An airport. Any of the three parts can be missing.
class FlightAirport {
  const FlightAirport({this.code, this.name, this.city});

  final String? code;
  final String? name;
  final String? city;

  bool get isEmpty => code == null && name == null && city == null;

  static FlightAirport? parse(Object? raw) {
    if (raw is! Map) return null;
    final airport = FlightAirport(
      code: _text(
        raw['code'] ?? raw['iataCode'] ?? raw['iata_code'],
      )?.toUpperCase(),
      name: _text(raw['name']),
      city: _text(raw['city'] ?? raw['cityName']),
    );
    return airport.isEmpty ? null : airport;
  }
}

/// An airline, known by name, IATA code or both.
class FlightAirline {
  const FlightAirline({this.name, this.code})
    : assert(name != null || code != null);

  final String? name;

  /// Two-character IATA designator, e.g. `TK`.
  final String? code;

  static final RegExp _iata = RegExp(r'^[A-Z0-9]{2}$');

  /// What to show as the airline's label: the name, else the code.
  String get label => name ?? code!;

  /// Up to two characters for a monogram badge: the IATA code, else the
  /// initials of the name.
  String get monogram {
    if (code != null) return code!;
    final words = name!
        .split(RegExp(r'[\s\-]+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.length >= 2) {
      return (words[0].substring(0, 1) + words[1].substring(0, 1))
          .toUpperCase();
    }
    final word = words.isEmpty ? name! : words.first;
    return word.substring(0, word.length < 2 ? word.length : 2).toUpperCase();
  }

  bool sameAs(FlightAirline other) =>
      (code != null && code == other.code) ||
      (code == null && other.code == null && name == other.name);

  /// Accepts `{"name", "iataCode"}` or a plain string. A plain string that
  /// looks like an IATA designator (`TK`) is kept as a code, not a name.
  static FlightAirline? parse(Object? raw) {
    if (raw is Map) {
      final name = _text(raw['name']);
      final code = _text(
        raw['iataCode'] ?? raw['iata_code'] ?? raw['code'],
      )?.toUpperCase();
      final validCode = code != null && _iata.hasMatch(code) ? code : null;
      if (name == null && validCode == null) return null;
      return FlightAirline(name: name, code: validCode);
    }
    if (raw is! String) return null;
    final text = _text(raw);
    if (text == null) return null;
    if (_iata.hasMatch(text)) return FlightAirline(code: text);
    return FlightAirline(name: text);
  }
}

/// A local wall-clock moment at an airport, or only a calendar date.
///
/// [value] is stored as a UTC `DateTime` purely so arithmetic between two
/// times at the SAME airport never crosses a daylight-saving gap. It is not
/// a UTC instant and is never converted.
class FlightTime {
  const FlightTime._(this.value, this.hasTime);

  /// Wall-clock fields (year...minute), held in a UTC DateTime.
  final DateTime value;

  /// False when the backend sent only a date (`2026-12-01`).
  final bool hasTime;

  static final RegExp _pattern = RegExp(
    r'^\s*(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2}))?)?',
  );

  static FlightTime? parse(Object? raw) {
    final text = _text(raw);
    if (text == null) return null;
    final m = _pattern.firstMatch(text);
    if (m == null) return null;

    final year = int.parse(m.group(1)!);
    final month = int.parse(m.group(2)!);
    final day = int.parse(m.group(3)!);
    final hasTime = m.group(4) != null;
    final hour = hasTime ? int.parse(m.group(4)!) : 0;
    final minute = hasTime ? int.parse(m.group(5)!) : 0;

    if (hour > 23 || minute > 59) return null;
    final value = DateTime.utc(year, month, day, hour, minute);
    // Reject impossible dates (2026-02-31 would silently roll over).
    if (value.year != year || value.month != month || value.day != day) {
      return null;
    }
    return FlightTime._(value, hasTime);
  }

  /// Calendar days from [other]'s date to this date (wall-clock dates).
  int calendarDaysSince(FlightTime other) {
    final a = DateTime.utc(value.year, value.month, value.day);
    final b = DateTime.utc(
      other.value.year,
      other.value.month,
      other.value.day,
    );
    return a.difference(b).inDays;
  }
}

/// A verified booking link. Only `https` URLs explicitly marked
/// `verified: true` by the backend are accepted.
class FlightBookingLink {
  const FlightBookingLink({required this.url, this.provider});

  final Uri url;
  final String? provider;

  /// A readable public host: ASCII labels (punycode `xn--` allowed), at
  /// least one dot, a letter-only (or punycode) last label, no IP address.
  static final RegExp _domain = RegExp(
    r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:[a-z]{2,63}|xn--[a-z0-9-]{1,59})$',
  );

  /// The host to show the user, e.g. `example-airline.com`: lower case,
  /// without a trailing dot and without ONE leading `www.`. Subdomains are
  /// kept on purpose (`book.example.com` is not shortened), since the full
  /// host is what tells the user which site opens.
  String get displayDomain => displayDomainOf(url)!;

  /// [displayDomain] for [uri], or null when its host is not a readable
  /// public domain name (IP address, `localhost`, single-label or
  /// non-ASCII host).
  static String? displayDomainOf(Uri uri) {
    var host = uri.host.toLowerCase();
    if (host.endsWith('.')) host = host.substring(0, host.length - 1);
    if (host.length > 253 || !_domain.hasMatch(host)) return null;
    if (host.startsWith('www.') && host.indexOf('.', 4) != -1) {
      host = host.substring(4);
    }
    return host;
  }

  /// Accepts only links the backend marked `verified: true`, with an
  /// `https` URL, a host, no credentials, and a readable public domain
  /// name to show. Anything else is not shown at all (never as a link).
  static FlightBookingLink? parse(Object? raw) {
    if (raw is! Map || raw['verified'] != true) return null;
    final text = _text(raw['url']);
    if (text == null) return null;
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        displayDomainOf(uri) == null) {
      return null;
    }
    return FlightBookingLink(url: uri, provider: _text(raw['provider']));
  }
}

// =============================================================================
// Legs, layovers and journeys
// =============================================================================

/// One individual flight inside a journey.
class FlightLeg {
  const FlightLeg({
    this.airline,
    this.flightNumber,
    this.origin,
    this.destination,
    this.departureTime,
    this.arrivalTime,
    this.durationMinutes,
  });

  final FlightAirline? airline;
  final String? flightNumber;
  final FlightAirport? origin;
  final FlightAirport? destination;
  final FlightTime? departureTime;
  final FlightTime? arrivalTime;
  final int? durationMinutes;

  static FlightLeg parse(Map<String, dynamic> json) {
    final duration = _wholeNumber(json['durationMinutes']);
    return FlightLeg(
      airline: FlightAirline.parse(json['airline']),
      flightNumber: _text(json['flightNumber'])?.toUpperCase(),
      origin: FlightAirport.parse(json['originAirport']),
      destination: FlightAirport.parse(json['destinationAirport']),
      departureTime: FlightTime.parse(json['departureTime']),
      arrivalTime: FlightTime.parse(json['arrivalTime']),
      durationMinutes: duration != null && duration > 0 ? duration : null,
    );
  }
}

/// A connection between two legs.
class FlightLayover {
  const FlightLayover({
    this.arrivalAirport,
    this.departureAirport,
    this.minutes,
    this.airportChange = false,
    this.overnight = false,
  });

  /// Where the previous flight lands.
  final FlightAirport? arrivalAirport;

  /// Where the next flight leaves from.
  final FlightAirport? departureAirport;

  /// The wait, in minutes. Only for a connection at ONE airport (both codes
  /// known and equal) where both flights have a full, valid time; both
  /// times are then in the same local time zone, so the difference is
  /// real. Null otherwise: an airport change, an unknown airport, or a
  /// missing, date-only or invalid time.
  final int? minutes;

  /// The next flight leaves from a different airport (both codes known and
  /// different, e.g. LHR -> LGW). Not a normal layover: no wait is
  /// calculated across two airports.
  final bool airportChange;

  /// Same-airport connection whose local calendar date changes. Only set
  /// when [minutes] is known.
  final bool overnight;

  /// The connection airport to name: the arrival airport, or the departure
  /// airport when the arrival one is unknown.
  FlightAirport? get airport => arrivalAirport ?? departureAirport;

  /// IATA codes are compared trimmed and upper-cased.
  static String? _key(FlightAirport? a) {
    final code = a?.code?.trim().toUpperCase();
    return code == null || code.isEmpty ? null : code;
  }

  static FlightLayover between(FlightLeg previous, FlightLeg next) {
    final arrive = previous.destination;
    final depart = next.origin;
    final a = _key(arrive);
    final d = _key(depart);
    final sameAirport = a != null && a == d;
    final change = a != null && d != null && a != d;

    int? minutes;
    var overnight = false;
    final arrTime = previous.arrivalTime;
    final depTime = next.departureTime;
    if (sameAirport &&
        arrTime != null &&
        depTime != null &&
        arrTime.hasTime &&
        depTime.hasTime) {
      final gap = depTime.value.difference(arrTime.value).inMinutes;
      if (gap >= 0) {
        minutes = gap;
        overnight = depTime.calendarDaysSince(arrTime) > 0;
      }
    }

    return FlightLayover(
      arrivalAirport: arrive,
      departureAirport: depart,
      minutes: minutes,
      airportChange: change,
      overnight: overnight,
    );
  }
}

/// One journey direction (outbound or return), with its legs if known.
class FlightJourney {
  const FlightJourney({
    this.departureAirport,
    this.arrivalAirport,
    this.departureTime,
    this.arrivalTime,
    this.durationMinutes,
    this.statedStops,
    this.legs = const [],
  });

  final FlightAirport? departureAirport;
  final FlightAirport? arrivalAirport;
  final FlightTime? departureTime;
  final FlightTime? arrivalTime;

  /// Total journey duration, only when the backend states it. It is never
  /// derived from departure/arrival times: those are in different time
  /// zones.
  final int? durationMinutes;

  /// The stop count the backend stated (used when legs are unknown).
  final int? statedStops;
  final List<FlightLeg> legs;

  /// Number of stops: from the legs when known, else the stated count.
  int? get stops => legs.isNotEmpty ? legs.length - 1 : statedStops;

  bool get hasLegDetails => legs.isNotEmpty;

  /// Whether the arrival is on a later calendar day than the departure.
  int? get arrivalDayOffset {
    final dep = departureTime;
    final arr = arrivalTime;
    if (dep == null || arr == null) return null;
    final days = arr.calendarDaysSince(dep);
    return days > 0 ? days : null;
  }

  /// Connections between consecutive legs. Empty when legs are unknown.
  List<FlightLayover> get layovers {
    if (legs.length < 2) return const [];
    return [
      for (var i = 0; i < legs.length - 1; i++)
        FlightLayover.between(legs[i], legs[i + 1]),
    ];
  }

  static FlightJourney parse(
    Map<String, dynamic> json, {
    List<FlightLeg>? legsOverride,
  }) {
    final stops = _wholeNumber(json['stops']);
    final duration = _wholeNumber(json['durationMinutes']);
    final ownLegs = _maps(json['legs']).map(FlightLeg.parse).toList();
    final legs = ownLegs.isNotEmpty ? ownLegs : (legsOverride ?? const []);
    final departureAirport = FlightAirport.parse(json['departureAirport']);
    final arrivalAirport = FlightAirport.parse(json['arrivalAirport']);

    // Journey-level times win when they include a time of day. Otherwise
    // the time comes only from the segment that defines that end of the
    // journey: the FIRST segment's departure, the LAST segment's arrival
    // (never a middle one), and never from a segment whose airport
    // contradicts the journey's. See [_pickTime]. Nothing is computed, and
    // durations are not derived (the two ends are in different time zones).
    final departureTime = _pickTime(
      FlightTime.parse(json['departureTime']),
      legs.isEmpty ? null : legs.first.departureTime,
      segmentFits:
          legs.isNotEmpty &&
          _sameOrUnknown(departureAirport, legs.first.origin),
    );
    final arrivalTime = _pickTime(
      FlightTime.parse(json['arrivalTime']),
      legs.isEmpty ? null : legs.last.arrivalTime,
      segmentFits:
          legs.isNotEmpty &&
          _sameOrUnknown(arrivalAirport, legs.last.destination),
    );

    return FlightJourney(
      departureAirport: departureAirport,
      arrivalAirport: arrivalAirport,
      departureTime: departureTime,
      arrivalTime: arrivalTime,
      durationMinutes: duration != null && duration > 0 ? duration : null,
      statedStops: stops != null && stops >= 0 ? stops : null,
      legs: legs,
    );
  }

  /// The journey's time at one end, given the journey's own value and the
  /// defining segment's value:
  /// - journey has a full date and time: kept;
  /// - journey has only a date: the segment's full date and time when it
  ///   fits (same airport, same calendar date), else the journey's date;
  /// - journey missing or invalid: the segment's value when it fits.
  static FlightTime? _pickTime(
    FlightTime? journey,
    FlightTime? segment, {
    required bool segmentFits,
  }) {
    if (journey != null && journey.hasTime) return journey;
    if (!segmentFits || segment == null) return journey;
    if (journey == null) return segment;
    final sameDay = segment.calendarDaysSince(journey) == 0;
    return segment.hasTime && sameDay ? segment : journey;
  }

  /// False only when both airport codes are known and differ (the segment
  /// does not belong to this end of the journey).
  static bool _sameOrUnknown(FlightAirport? journey, FlightAirport? segment) {
    final a = journey?.code?.trim().toUpperCase();
    final b = segment?.code?.trim().toUpperCase();
    return a == null || b == null || a == b;
  }
}

// =============================================================================
// Offer and result set
// =============================================================================

class FlightOffer {
  const FlightOffer({
    this.id,
    this.airline,
    this.flightNumber,
    this.price,
    this.journeys = const [],
    this.booking,
  });

  /// Opaque identifier. Not a flight number; never displayed as one.
  final String? id;
  final FlightAirline? airline;

  /// Only from an explicit `flightNumber` field.
  final String? flightNumber;
  final FlightMoney? price;
  final List<FlightJourney> journeys;
  final FlightBookingLink? booking;

  FlightJourney? get outbound => journeys.isEmpty ? null : journeys.first;

  List<FlightLeg> get allLegs => [for (final j in journeys) ...j.legs];

  /// The airline to show in the card header: the stated one, else the
  /// airline every known leg shares.
  FlightAirline? get displayAirline {
    if (airline != null) return airline;
    final legs = allLegs;
    if (legs.isEmpty || legs.any((l) => l.airline == null)) return null;
    final first = legs.first.airline!;
    return legs.every((l) => l.airline!.sameAs(first)) ? first : null;
  }

  /// The flight number to show in the header: the stated one, else the
  /// number of the only leg.
  String? get displayFlightNumber {
    if (flightNumber != null) return flightNumber;
    final legs = allLegs;
    return legs.length == 1 ? legs.single.flightNumber : null;
  }

  /// True only when every journey is known to have zero stops.
  bool get isDirect =>
      journeys.isNotEmpty && journeys.every((j) => j.stops == 0);

  static FlightOffer parse(Map<String, dynamic> json) {
    final segmentMaps = _maps(json['segments']);
    final flatLegs = _maps(json['legs']).map(FlightLeg.parse).toList();
    final assigned = _assignFlatLegs(segmentMaps, flatLegs);

    return FlightOffer(
      id: _text(json['id']),
      airline: FlightAirline.parse(json['airline']),
      flightNumber: _text(json['flightNumber'])?.toUpperCase(),
      price: FlightMoney.parse(json['price']),
      journeys: [
        for (var i = 0; i < segmentMaps.length; i++)
          FlightJourney.parse(segmentMaps[i], legsOverride: assigned?[i]),
      ],
      booking: FlightBookingLink.parse(json['booking']),
    );
  }

  /// Splits the flat Duffel-parser legs across journeys using each
  /// journey's stop count. Returns null when the counts do not add up, so
  /// legs are never attached to the wrong journey.
  static List<List<FlightLeg>>? _assignFlatLegs(
    List<Map<String, dynamic>> segments,
    List<FlightLeg> legs,
  ) {
    if (legs.isEmpty || segments.isEmpty) return null;
    final sizes = <int>[];
    for (final s in segments) {
      final stops = _wholeNumber(s['stops']);
      if (stops == null || stops < 0) return null;
      sizes.add(stops + 1);
    }
    if (sizes.fold<int>(0, (a, b) => a + b) != legs.length) return null;
    final result = <List<FlightLeg>>[];
    var start = 0;
    for (final size in sizes) {
      result.add(legs.sublist(start, start + size));
      start += size;
    }
    return result;
  }
}

/// The `results` object of a flight search.
class FlightSearchResult {
  const FlightSearchResult({required this.offers, this.disclaimer});

  final List<FlightOffer> offers;
  final String? disclaimer;

  static FlightSearchResult parse(Map<String, dynamic> results) {
    return FlightSearchResult(
      offers: _maps(results['flights']).map(FlightOffer.parse).toList(),
      disclaimer: _text(results['disclaimer']),
    );
  }
}

// =============================================================================
// Client-side sorting and filtering
// =============================================================================

enum FlightSort { price, departure }

/// Returns a new list: optionally only direct offers, sorted by [sort].
///
/// Offers missing the sort key go last, in their original order. Prices in
/// different currencies are compared through [priceInCommonCurrency].
List<FlightOffer> sortAndFilterFlights(
  List<FlightOffer> offers, {
  required FlightSort sort,
  bool directOnly = false,
  double Function(FlightMoney price)? priceInCommonCurrency,
}) {
  final indexed = <(int, FlightOffer)>[
    for (var i = 0; i < offers.length; i++)
      if (!directOnly || offers[i].isDirect) (i, offers[i]),
  ];

  double? priceKey(FlightOffer o) {
    final p = o.price;
    if (p == null) return null;
    return priceInCommonCurrency?.call(p) ?? p.amount;
  }

  DateTime? departureKey(FlightOffer o) => o.outbound?.departureTime?.value;

  int compareNullable(Comparable<dynamic>? a, Comparable<dynamic>? b) {
    if (a == null && b == null) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    return a.compareTo(b);
  }

  indexed.sort((x, y) {
    final a = x.$2;
    final b = y.$2;
    int primary;
    int secondary;
    switch (sort) {
      case FlightSort.price:
        primary = compareNullable(priceKey(a), priceKey(b));
        secondary = compareNullable(departureKey(a), departureKey(b));
      case FlightSort.departure:
        primary = compareNullable(departureKey(a), departureKey(b));
        secondary = compareNullable(priceKey(a), priceKey(b));
    }
    if (primary != 0) return primary;
    if (secondary != 0) return secondary;
    return x.$1.compareTo(y.$1); // stable
  });

  return [for (final e in indexed) e.$2];
}
