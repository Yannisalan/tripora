// Flight models, client-side sort/filter, formatting and the new
// localization keys (Phase 1, frontend only).
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/core/utils/flight_format.dart';
import 'package:frontend/models/flight_offer.dart';

import 'fixtures/flight_fixtures.dart';

FlightOffer _offer(Map<String, dynamic> json) => FlightOffer.parse(json);

void main() {
  group('current Travelpayouts shape', () {
    final result = FlightSearchResult.parse(currentShapeResults());
    final tk = result.offers[0];
    final unnamed = result.offers[1];
    final unpriced = result.offers[2];

    test('parses every offer and the disclaimer', () {
      expect(result.offers, hasLength(3));
      expect(result.disclaimer, startsWith('Prices are live'));
    });

    test('a two-character airline string is kept as an IATA code', () {
      expect(tk.airline!.code, 'TK');
      expect(tk.airline!.name, isNull);
      expect(tk.airline!.label, 'TK');
      expect(tk.airline!.monogram, 'TK');
    });

    test('the id is never read as a flight number', () {
      expect(tk.id, 'TK1979-2026-12-03');
      expect(tk.flightNumber, isNull);
      expect(tk.displayFlightNumber, isNull);
    });

    test('date-only departure, missing arrival time, no legs', () {
      final j = tk.outbound!;
      expect(j.departureAirport!.code, 'IST');
      expect(j.arrivalAirport!.code, 'LHR');
      expect(j.departureTime!.hasTime, isFalse);
      expect(j.departureTime!.value, DateTime.utc(2026, 12, 3));
      expect(j.arrivalTime, isNull);
      expect(j.durationMinutes, isNull);
      expect(j.hasLegDetails, isFalse);
      expect(j.layovers, isEmpty);
      expect(j.arrivalDayOffset, isNull);
      expect(j.stops, 0);
      expect(tk.isDirect, isTrue);
    });

    test('empty airline and zero price become unavailable, not invented', () {
      expect(unnamed.airline, isNull);
      expect(unnamed.displayAirline, isNull);
      expect(unnamed.outbound!.stops, 1);
      expect(unnamed.isDirect, isFalse);
      expect(unpriced.price, isNull);
    });
  });

  group('richer future shape', () {
    final offer = _offer(richOffer());
    final out = offer.journeys[0];
    final back = offer.journeys[1];

    test('airline, price and both journeys', () {
      expect(offer.airline!.name, 'Lufthansa');
      expect(offer.airline!.code, 'LH');
      expect(offer.price!.amount, 742.3);
      expect(offer.price!.currency, 'EUR');
      expect(offer.journeys, hasLength(2));
      expect(out.departureAirport!.name, 'Istanbul Airport');
      expect(out.arrivalAirport!.city, 'New York');
      expect(out.durationMinutes, 930);
    });

    test('legs drive stops; flight numbers are upper-cased', () {
      expect(out.stops, 1);
      expect(out.legs.map((l) => l.flightNumber), ['LH1301', 'LH410']);
      expect(back.stops, 0);
      expect(offer.isDirect, isFalse);
    });

    test('layover airport and duration across midnight', () {
      final layovers = out.layovers;
      expect(layovers, hasLength(1));
      expect(layovers.single.airport!.code, 'MUC');
      expect(layovers.single.airport!.city, 'Munich');
      expect(layovers.single.minutes, 90);
      // 23:55 -> 01:25 at Munich: the local date changes.
      expect(layovers.single.overnight, isTrue);
      expect(layovers.single.airportChange, isFalse);
    });

    test('a UTC offset is ignored, never converted', () {
      expect(out.arrivalTime!.value, DateTime.utc(2026, 12, 2, 9, 40));
      expect(out.arrivalDayOffset, 1);
    });

    test('multi-leg offers show no single flight number', () {
      expect(offer.displayFlightNumber, isNull);
      expect(offer.displayAirline!.code, 'LH');
    });

    test('verified https booking link is accepted', () {
      expect(offer.booking!.url.host, 'www.example-airline.test');
      expect(offer.booking!.provider, 'Lufthansa');
    });

    test('single-leg offer exposes that leg number', () {
      final single = _offer({
        ...richOffer(),
        'airline': null,
        'segments': [richOffer()['segments'][1]],
      });
      expect(single.displayFlightNumber, 'LH9000');
      expect(single.displayAirline!.code, 'LH');
    });
  });

  group('layovers: airport change and overnight', () {
    FlightJourney twoLegs({
      String? arrCode = 'LHR',
      String? depCode = 'LHR',
      Object? arr = '2026-12-01T14:00:00',
      Object? dep = '2026-12-01T16:00:00',
    }) => FlightJourney.parse({
      'stops': 1,
      'legs': [
        {
          'originAirport': {'code': 'IST'},
          if (arrCode != null) 'destinationAirport': {'code': arrCode},
          'departureTime': '2026-12-01T10:00:00',
          'arrivalTime': arr,
        },
        {
          if (depCode != null) 'originAirport': {'code': depCode},
          'destinationAirport': {'code': 'JFK'},
          'departureTime': dep,
          'arrivalTime': '2026-12-02T08:00:00',
        },
      ],
    });

    test('same airport: normal layover with its duration', () {
      final l = twoLegs().layovers.single;
      expect(l.airportChange, isFalse);
      expect(l.minutes, 120);
      expect(l.overnight, isFalse);
      expect(l.airport!.code, 'LHR');
    });

    test('different airports: airport change, no duration', () {
      final l = twoLegs(depCode: 'LGW').layovers.single;
      expect(l.airportChange, isTrue);
      expect(l.arrivalAirport!.code, 'LHR');
      expect(l.departureAirport!.code, 'LGW');
      // 14:00 -> 16:00 would be "2h"; it must not be calculated.
      expect(l.minutes, isNull);
      expect(l.overnight, isFalse);
    });

    test('airport change across midnight is not "overnight"', () {
      final l = twoLegs(
        depCode: 'LGW',
        arr: '2026-12-01T23:00:00',
        dep: '2026-12-02T07:00:00',
      ).layovers.single;
      expect(l.airportChange, isTrue);
      expect(l.overnight, isFalse);
      expect(l.minutes, isNull);
    });

    test('airport codes are compared case-insensitively', () {
      final l = twoLegs(arrCode: 'lhr', depCode: ' LHR ').layovers.single;
      expect(l.airportChange, isFalse);
      expect(l.minutes, 120);
    });

    test('overnight connection at the same airport', () {
      final l = twoLegs(
        arr: '2026-12-01T23:30:00',
        dep: '2026-12-02T06:15:00',
      ).layovers.single;
      expect(l.minutes, 405);
      expect(l.overnight, isTrue);
      expect(l.airportChange, isFalse);
    });

    test('missing arrival time: no duration, not overnight', () {
      final l = twoLegs(arr: null).layovers.single;
      expect(l.minutes, isNull);
      expect(l.overnight, isFalse);
      expect(l.airportChange, isFalse);
    });

    test('missing departure time: no duration, not overnight', () {
      final l = twoLegs(dep: '').layovers.single;
      expect(l.minutes, isNull);
      expect(l.overnight, isFalse);
    });

    test('invalid or date-only timestamps: no duration, not overnight', () {
      for (final pair in [
        ['2026-02-31T14:00:00', '2026-12-01T16:00:00'],
        ['2026-12-01T14:00:00', '2026-12-01T25:00:00'],
        ['not a time', '2026-12-01T16:00:00'],
        ['2026-12-01', '2026-12-02'],
        [42, '2026-12-01T16:00:00'],
      ]) {
        final l = twoLegs(arr: pair[0], dep: pair[1]).layovers.single;
        expect(l.minutes, isNull, reason: '$pair');
        expect(l.overnight, isFalse, reason: '$pair');
      }
    });

    test('next flight leaving before the arrival: no duration', () {
      final l = twoLegs(
        arr: '2026-12-01T16:00:00',
        dep: '2026-12-01T14:00:00',
      ).layovers.single;
      expect(l.minutes, isNull);
      expect(l.overnight, isFalse);
    });

    test('an unknown airport code: neither change nor duration', () {
      for (final l in [
        twoLegs(depCode: null).layovers.single,
        twoLegs(arrCode: null).layovers.single,
      ]) {
        expect(l.airportChange, isFalse);
        expect(l.minutes, isNull);
        expect(l.overnight, isFalse);
      }
    });

    test('airport-change fixture parses as a change', () {
      final j = FlightOffer.parse(airportChangeOffer()).outbound!;
      expect(j.stops, 1);
      final l = j.layovers.single;
      expect(l.airportChange, isTrue);
      expect(l.minutes, isNull);
    });

    test('current Travelpayouts response: no layovers at all', () {
      final offers = FlightSearchResult.parse(currentShapeResults()).offers;
      for (final o in offers) {
        expect(o.outbound!.layovers, isEmpty);
      }
    });
  });

  group('journey times from segments', () {
    Map<String, dynamic> leg(
      String from,
      String to, {
      Object? dep,
      Object? arr,
    }) => {
      'originAirport': {'code': from},
      'destinationAirport': {'code': to},
      'departureTime': dep,
      'arrivalTime': arr,
    };

    FlightJourney journey({
      Object? dep,
      Object? arr,
      String from = 'IST',
      String to = 'JFK',
      List<Map<String, dynamic>>? legs,
    }) => FlightJourney.parse({
      'departureAirport': {'code': from},
      'arrivalAirport': {'code': to},
      'departureTime': dep,
      'arrivalTime': arr,
      'legs':
          legs ??
          [
            leg(
              'IST',
              'MUC',
              dep: '2026-12-01T22:10:00',
              arr: '2026-12-01T23:55:00',
            ),
            leg(
              'MUC',
              'JFK',
              dep: '2026-12-02T01:25:00',
              arr: '2026-12-02T09:40:00',
            ),
          ],
    });

    DateTime at(int d, int h, int m) => DateTime.utc(2026, 12, d, h, m);

    test('journey-level times present: kept, never overwritten', () {
      final j = journey(dep: '2026-12-01T22:00:00', arr: '2026-12-02T09:30:00');
      expect(j.departureTime!.value, at(1, 22, 0));
      expect(j.arrivalTime!.value, at(2, 9, 30));
    });

    test('journey departure missing: first segment departure', () {
      final j = journey(arr: '2026-12-02T09:30:00');
      expect(j.departureTime!.value, at(1, 22, 10));
      expect(j.arrivalTime!.value, at(2, 9, 30));
    });

    test('journey arrival missing: last segment arrival', () {
      final j = journey(dep: '2026-12-01T22:00:00');
      expect(j.departureTime!.value, at(1, 22, 0));
      expect(j.arrivalTime!.value, at(2, 9, 40));
      expect(j.arrivalDayOffset, 1);
    });

    test('both missing: both derived', () {
      final j = journey();
      expect(j.departureTime!.value, at(1, 22, 10));
      expect(j.arrivalTime!.value, at(2, 9, 40));
    });

    test('invalid journey value counts as missing', () {
      final j = journey(dep: '2026-02-31T10:00:00', arr: 'soon');
      expect(j.departureTime!.value, at(1, 22, 10));
      expect(j.arrivalTime!.value, at(2, 9, 40));
    });

    test('first segment departure missing: departure stays unavailable', () {
      final j = journey(
        legs: [
          leg('IST', 'MUC', arr: '2026-12-01T23:55:00'),
          leg(
            'MUC',
            'JFK',
            dep: '2026-12-02T01:25:00',
            arr: '2026-12-02T09:40:00',
          ),
        ],
      );
      // Not taken from the second segment.
      expect(j.departureTime, isNull);
      expect(j.arrivalTime!.value, at(2, 9, 40));
    });

    test('last segment arrival missing: arrival stays unavailable', () {
      final j = journey(
        legs: [
          leg(
            'IST',
            'MUC',
            dep: '2026-12-01T22:10:00',
            arr: '2026-12-01T23:55:00',
          ),
          leg('MUC', 'JFK', dep: '2026-12-02T01:25:00', arr: '25:99'),
        ],
      );
      // Not taken from the first segment's arrival.
      expect(j.arrivalTime, isNull);
      expect(j.departureTime!.value, at(1, 22, 10));
    });

    test('partial segment data fabricates nothing', () {
      final j = journey(legs: [leg('IST', 'MUC'), leg('MUC', 'JFK')]);
      expect(j.departureTime, isNull);
      expect(j.arrivalTime, isNull);
      expect(j.durationMinutes, isNull); // never derived
      expect(j.arrivalDayOffset, isNull);
    });

    test('date-only journey departure + full first-segment time', () {
      final j = journey(dep: '2026-12-01', arr: '2026-12-02T09:30:00');
      expect(j.departureTime!.hasTime, isTrue);
      expect(j.departureTime!.value, at(1, 22, 10));
      // Arrival handled independently: full journey value kept.
      expect(j.arrivalTime!.value, at(2, 9, 30));
    });

    test('date-only journey arrival + full last-segment time', () {
      final j = journey(dep: '2026-12-01T22:00:00', arr: '2026-12-02');
      expect(j.arrivalTime!.hasTime, isTrue);
      expect(j.arrivalTime!.value, at(2, 9, 40));
      expect(j.departureTime!.value, at(1, 22, 0));
    });

    test('date-only journey + date-only segment: journey date kept', () {
      final j = journey(
        dep: '2026-12-01',
        arr: '2026-12-02',
        legs: [leg('IST', 'JFK', dep: '2026-12-01', arr: '2026-12-02')],
      );
      expect(j.departureTime!.hasTime, isFalse);
      expect(j.departureTime!.value, DateTime.utc(2026, 12, 1));
      expect(j.arrivalTime!.hasTime, isFalse);
      expect(j.arrivalTime!.value, DateTime.utc(2026, 12, 2));
    });

    test('date-only journey + missing segment time: journey date kept', () {
      final j = journey(
        dep: '2026-12-01',
        arr: '2026-12-02',
        legs: [leg('IST', 'MUC'), leg('MUC', 'JFK')],
      );
      expect(j.departureTime!.hasTime, isFalse);
      expect(j.departureTime!.value, DateTime.utc(2026, 12, 1));
      expect(j.arrivalTime!.hasTime, isFalse);
      expect(j.arrivalTime!.value, DateTime.utc(2026, 12, 2));
    });

    test('date-only journey + contradictory segment airport: date kept', () {
      final j = journey(
        from: 'SAW',
        to: 'EWR',
        dep: '2026-12-01',
        arr: '2026-12-02',
      );
      expect(j.departureTime!.hasTime, isFalse);
      expect(j.arrivalTime!.hasTime, isFalse);
    });

    test('date-only journey + segment on another date: date kept', () {
      final j = journey(dep: '2026-11-30', arr: '2026-12-03');
      expect(j.departureTime!.hasTime, isFalse);
      expect(j.departureTime!.value, DateTime.utc(2026, 11, 30));
      expect(j.arrivalTime!.hasTime, isFalse);
      expect(j.arrivalTime!.value, DateTime.utc(2026, 12, 3));
    });

    test('date-only journey never filled from a middle segment', () {
      final j = journey(
        dep: '2026-12-01',
        arr: '2026-12-02',
        legs: [
          leg('IST', 'MUC', arr: '2026-12-01T23:55:00'),
          leg(
            'MUC',
            'FRA',
            dep: '2026-12-02T01:25:00',
            arr: '2026-12-02T02:30:00',
          ),
          leg('FRA', 'JFK', dep: '2026-12-02T05:00:00'),
        ],
      );
      expect(j.departureTime!.hasTime, isFalse);
      expect(j.arrivalTime!.hasTime, isFalse);
    });

    test('date-only segment time stays date-only', () {
      final j = journey(
        legs: [leg('IST', 'JFK', dep: '2026-12-01', arr: '2026-12-02')],
      );
      expect(j.departureTime!.hasTime, isFalse);
      expect(j.arrivalTime!.hasTime, isFalse);
    });

    test('a segment from a different airport is not used', () {
      final j = journey(from: 'SAW', to: 'EWR');
      expect(j.departureTime, isNull);
      expect(j.arrivalTime, isNull);
    });

    test('airport codes compared case-insensitively', () {
      final j = journey(from: 'ist', to: 'jfk');
      expect(j.departureTime!.value, at(1, 22, 10));
      expect(j.arrivalTime!.value, at(2, 9, 40));
    });

    test('unknown journey airports still take the defining segment', () {
      final j = FlightJourney.parse({
        'legs': [
          leg(
            'IST',
            'JFK',
            dep: '2026-12-01T22:10:00',
            arr: '2026-12-02T09:40:00',
          ),
        ],
      });
      expect(j.departureTime!.value, at(1, 22, 10));
      expect(j.arrivalTime!.value, at(2, 9, 40));
    });

    test('journeys without segments are unchanged', () {
      final offers = FlightSearchResult.parse(currentShapeResults()).offers;
      final j = offers[0].outbound!;
      expect(j.departureTime!.hasTime, isFalse);
      expect(j.departureTime!.value, DateTime.utc(2026, 12, 3));
      expect(j.arrivalTime, isNull);
    });

    test('departure sort uses the derived time', () {
      final derived = FlightOffer.parse(airportChangeOffer()); // 10:00
      final stated = FlightOffer.parse({
        'id': 'later',
        'segments': [
          {'departureTime': '2026-12-01T12:00:00'},
        ],
      });
      final sorted = sortAndFilterFlights([
        stated,
        derived,
      ], sort: FlightSort.departure);
      expect(sorted.first.id, 'offer_lhr_lgw');
    });
  });

  group('booking links', () {
    FlightBookingLink? link(Object? booking) =>
        _offer({...richOffer(), 'booking': booking}).booking;

    test('rejected unless verified, https and without credentials', () {
      expect(link(null), isNull);
      expect(link({'url': 'https://a.test/x'}), isNull);
      expect(link({'url': 'https://a.test/x', 'verified': 'true'}), isNull);
      expect(link({'url': 'http://a.test/x', 'verified': true}), isNull);
      expect(link({'url': 'javascript:alert(1)', 'verified': true}), isNull);
      expect(
        link({'url': 'https://user:pw@a.test/x', 'verified': true}),
        isNull,
      );
      expect(link({'url': 'https:///nohost', 'verified': true}), isNull);
      expect(link({'url': 'https://a.test/x', 'verified': true}), isNotNull);
    });
  });

  group('flat Duffel legs', () {
    test('assigned to the journey when the stop count matches', () {
      final offer = _offer(duffelFlatLegsOffer());
      final j = offer.outbound!;
      expect(j.legs.map((l) => l.flightNumber), ['BA1', 'BA2']);
      expect(j.layovers.single.airport!.code, 'AMS');
      // Legs without times: the layover length is unknown.
      expect(j.layovers.single.minutes, isNull);
      expect(offer.airline!.name, 'British Airways');
    });

    test('ignored when the counts do not add up', () {
      final offer = _offer(duffelFlatLegsOffer(firstStops: 0));
      expect(offer.outbound!.legs, isEmpty);
      expect(offer.outbound!.stops, 0);
    });

    test('empty airport strings become null', () {
      final a = _offer(duffelFlatLegsOffer()).outbound!.departureAirport!;
      expect(a.code, 'LHR');
      expect(a.city, isNull);
      expect(a.name, isNull);
    });
  });

  group('defensive parsing', () {
    test('malformed values are dropped', () {
      final offer = _offer({
        'airline': 42,
        'price': {'amount': '12', 'currency': 'USD'},
        'segments': [
          'junk',
          {
            'stops': -1,
            'durationMinutes': 12.5,
            'departureTime': '2026-02-31T10:00:00',
            'arrivalTime': '2026-12-01T25:00:00',
          },
        ],
      });
      expect(offer.airline, isNull);
      expect(offer.price, isNull);
      expect(offer.journeys, hasLength(1));
      final j = offer.journeys.single;
      expect(j.stops, isNull);
      expect(j.durationMinutes, isNull);
      expect(j.departureTime, isNull);
      expect(j.arrivalTime, isNull);
      expect(offer.isDirect, isFalse);
    });

    test('a results map without flights is an empty list', () {
      expect(FlightSearchResult.parse({}).offers, isEmpty);
      expect(FlightSearchResult.parse({'flights': 'x'}).offers, isEmpty);
    });

    test('monogram from a multi-word name', () {
      expect(FlightAirline.parse('Pegasus Airlines')!.monogram, 'PA');
      expect(FlightAirline.parse('Ryanair')!.monogram, 'RY');
    });
  });

  group('sortAndFilterFlights', () {
    final offers = FlightSearchResult.parse(currentShapeResults()).offers;

    test('price ascending, unpriced last', () {
      final sorted = sortAndFilterFlights(offers, sort: FlightSort.price);
      expect(sorted.map((o) => o.id), [
        '-2026-12-01',
        'TK1979-2026-12-03',
        'PC1-2026-12-02',
      ]);
    });

    test('earliest departure first', () {
      final sorted = sortAndFilterFlights(offers, sort: FlightSort.departure);
      expect(sorted.map((o) => o.id), [
        '-2026-12-01',
        'PC1-2026-12-02',
        'TK1979-2026-12-03',
      ]);
    });

    test('direct only keeps known zero-stop offers', () {
      final direct = sortAndFilterFlights(
        offers,
        sort: FlightSort.price,
        directOnly: true,
      );
      expect(direct.map((o) => o.id), ['TK1979-2026-12-03']);
    });

    test('prices in different currencies use the converter', () {
      final mixed = [
        _offer({
          'id': 'eur',
          'price': {'amount': 100, 'currency': 'EUR'},
        }),
        _offer({
          'id': 'usd',
          'price': {'amount': 105, 'currency': 'USD'},
        }),
      ];
      final sorted = sortAndFilterFlights(
        mixed,
        sort: FlightSort.price,
        priceInCommonCurrency: (p) =>
            p.currency == 'EUR' ? p.amount * 1.1 : p.amount,
      );
      expect(sorted.map((o) => o.id), ['usd', 'eur']);
    });

    test('does not modify the input list', () {
      final copy = [...offers];
      sortAndFilterFlights(offers, sort: FlightSort.departure);
      expect(offers, copy);
    });
  });

  group('FlightFormat', () {
    final t = FlightTime.parse('2026-12-01T08:30:00')!;
    final d = FlightTime.parse('2026-12-01')!;

    test('time only when a time is known', () {
      // intl may use a narrow no-break space before AM/PM.
      expect(FlightFormat.time(t, 'en')!.replaceAll(' ', ' '), '8:30 AM');
      expect(FlightFormat.time(d, 'en'), isNull);
      expect(FlightFormat.time(null, 'en'), isNull);
    });

    test('date in English', () {
      expect(FlightFormat.date(d, 'en'), 'Tue, Dec 1');
    });

    test('without date symbols the fallback is language-neutral', () {
      // No delegates in a plain unit test: no symbols for French loaded.
      expect(FlightFormat.dateLocale('xx'), isNull);
      expect(FlightFormat.dateLocale('fr'), isNull);
      expect(FlightFormat.date(d, 'fr'), '2026-12-01');
      expect(FlightFormat.time(t, 'fr'), '08:30');
      expect(FlightFormat.date(d, 'en-US'), 'Tue, Dec 1');
    });

    test('durations are localized', () {
      expect(FlightFormat.duration(155, 'en'), '2h 35m');
      expect(FlightFormat.duration(120, 'en'), '2h');
      expect(FlightFormat.duration(45, 'en'), '45m');
      expect(FlightFormat.duration(155, 'de'), '2 Std. 35 Min.');
      expect(FlightFormat.duration(0, 'en'), isNull);
      expect(FlightFormat.duration(null, 'en'), isNull);
    });
  });

  group('FlightFormat.price', () {
    // intl uses no-break spaces in some locales; compare with plain ones.
    String plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');
    String fmt(
      double amount,
      String currency, {
      required String target,
      double? converted,
      String locale = 'en',
    }) => plain(
      FlightFormat.price(
        FlightMoney(amount: amount, currency: currency),
        locale: locale,
        targetCurrency: target,
        converted: converted,
        symbolFor: AppPreferences.symbolFor,
      ),
    );

    test('successful conversion shows the user currency, no code', () {
      expect(fmt(742.30, 'USD', target: 'EUR', converted: 683.12), '€683.12');
      expect(fmt(742.30, 'USD', target: 'GBP', converted: 590.5), '£590.50');
    });

    test('failed conversion shows the original amount and currency', () {
      // Never "€742.30" or "€742.30 USD".
      expect(fmt(742.30, 'USD', target: 'EUR'), r'$742.30 USD');
      expect(fmt(742.30, 'EUR', target: 'USD'), '€742.30 EUR');
      expect(fmt(742.30, 'USD', target: 'CAD'), r'$742.30 USD');
    });

    test('same currency as the preference needs no code', () {
      expect(fmt(742.30, 'USD', target: 'USD', converted: 742.30), r'$742.30');
    });

    test('a symbol that is already the code is not repeated', () {
      expect(fmt(742.30, 'CHF', target: 'USD'), 'CHF 742.30');
      // XOF (CFA franc) has no minor unit in ISO 4217.
      expect(fmt(742.30, 'XOF', target: 'EUR'), 'XOF 742');
    });

    test('thousands separators, locale-aware', () {
      expect(fmt(12345.67, 'USD', target: 'EUR'), r'$12,345.67 USD');
      expect(
        fmt(12345.67, 'USD', target: 'USD', converted: 12345.67),
        r'$12,345.67',
      );
      expect(
        fmt(12345.67, 'USD', target: 'EUR', converted: 12345.67, locale: 'fr'),
        '12 345,67 €',
      );
      expect(
        fmt(12345.67, 'USD', target: 'EUR', converted: 12345.67, locale: 'de'),
        '12.345,67 €',
      );
    });

    test('currency decimal rules (JPY has none)', () {
      expect(fmt(800, 'USD', target: 'JPY', converted: 110000.4), '¥110,000');
    });

    test('unknown locale falls back to English grouping', () {
      expect(
        fmt(1234.5, 'USD', target: 'USD', converted: 1234.5, locale: 'xx'),
        r'$1,234.50',
      );
    });
  });

  group('localization', () {
    const languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];
    const keys = {
      'flights.oneStop': <String>[],
      'flights.stops': ['{n}'],
      'flights.stopsUnknown': <String>[],
      'flights.airlineUnavailable': <String>[],
      'flights.flightNumber': ['{n}'],
      'flights.priceUnavailable': <String>[],
      'flights.airportUnavailable': <String>[],
      'flights.routeUnavailable': <String>[],
      'flights.durationHM': ['{h}', '{m}'],
      'flights.durationH': ['{h}'],
      'flights.durationM': ['{m}'],
      'flights.flightTime': ['{d}'],
      'flights.showDetails': <String>[],
      'flights.hideDetails': <String>[],
      'flights.outbound': <String>[],
      'flights.returnJourney': <String>[],
      'flights.layover': <String>[],
      'flights.layoverIn': ['{p}'],
      'flights.layoverTimeUnavailable': <String>[],
      'flights.arrivesDaysLater': ['{n}'],
      'flights.openBookingPage': <String>[],
      'flights.continueTo': ['{p}'],
      'flights.bookingOpenFailed': <String>[],
      'flights.sortBy': <String>[],
      'flights.sortPrice': <String>[],
      'flights.sortDeparture': <String>[],
      'flights.directOnly': <String>[],
      'flights.noDirectFlights': <String>[],
      'flights.noDirectFlightsDescription': <String>[],
      'flights.showAllFlights': <String>[],
      'flights.showingOf': ['{shown}', '{n}'],
      'flights.searchFailed': <String>[],
      'flights.timesUnavailable': <String>[],
      'flights.departureTimeUnavailable': <String>[],
      'flights.arrivalTimeUnavailable': <String>[],
      'flights.someTimesUnavailable': <String>[],
      'flights.airlineCodeLabel': ['{code}'],
      'flights.airportChange': ['{from}', '{to}'],
      'flights.airportChangeSemantics': ['{from}', '{to}'],
      'flights.overnight': <String>[],
      'flights.notInResults': <String>[],
      'flights.infoLabel': ['{label}'],
      'flights.infoRoute': <String>[],
      'flights.missingTimes': <String>[],
      'flights.missingDepartureTime': <String>[],
      'flights.missingArrivalTime': <String>[],
      'flights.missingDuration': <String>[],
      'flights.missingAirline': <String>[],
      'flights.missingFlightNumber': <String>[],
      'flights.missingStops': <String>[],
      'flights.missingConnections': <String>[],
      'flights.missingLegDetails': <String>[],
      'flights.missingPrice': <String>[],
    };

    test('every key exists in all six languages with its placeholders', () {
      final english = <String, String>{};
      for (final entry in keys.entries) {
        for (final lang in languages) {
          final value = AppLocalizations.resolve(entry.key, lang);
          expect(value, isNot(entry.key), reason: '${entry.key} missing');
          for (final ph in entry.value) {
            expect(value, contains(ph), reason: '${entry.key}/$lang');
          }
          if (lang == 'en') {
            english[entry.key] = value;
          } else if (entry.value.isEmpty && value.length > 3) {
            // Not silently falling back to English.
            expect(
              value,
              isNot(english[entry.key]),
              reason: '${entry.key}/$lang equals English',
            );
          }
        }
      }
    });
  });
}
