import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/preferences/app_preferences.dart';
import '../../core/utils/flight_format.dart';
import '../../models/flight_offer.dart';
import 'flight_badges.dart';

/// Screen-reader text for flight results.
///
/// Only information that was actually provided is spoken. Missing values
/// are left out of the summary (the expanded "not available" list names
/// them), except the price, which is always stated or marked unavailable.
class FlightSemantics {
  FlightSemantics._();

  /// One concise summary for a whole card, e.g. "Lufthansa, Outbound,
  /// Istanbul (IST) to New York (JFK), departs Tuesday, December 1, 2026
  /// at 10:10 PM, arrives ..., 1 stop, travel time 15h 30m, €742.30".
  static String cardSummary(BuildContext context, FlightOffer offer) {
    final locale = FlightFormat.localeOf(context);
    final language = AppPreferences.instance.language;
    final parts = <String>[];

    final airline = offer.displayAirline;
    if (airline != null) {
      parts.add(
        airline.name ??
            context.tr(
              'flights.airlineCodeLabel',
              params: {'code': airline.code!},
            ),
      );
    }
    final number = offer.displayFlightNumber;
    if (number != null) {
      parts.add(context.tr('flights.flightNumber', params: {'n': number}));
    }

    final multi = offer.journeys.length > 1;
    if (offer.journeys.isEmpty) {
      parts.add(context.tr('flights.routeUnavailable'));
    }
    for (var i = 0; i < offer.journeys.length; i++) {
      final j = offer.journeys[i];
      if (multi) {
        parts.add(
          context.tr(i == 0 ? 'flights.outbound' : 'flights.returnJourney'),
        );
      }
      final from = _airport(j.departureAirport);
      final to = _airport(j.arrivalAirport);
      if (from != null || to != null) {
        final unknown = context.tr('flights.airportUnavailable');
        parts.add(
          context.tr(
            'flights.a11yRoute',
            params: {'from': from ?? unknown, 'to': to ?? unknown},
          ),
        );
      }
      final departs = _when(context, j.departureTime, locale);
      if (departs != null) {
        parts.add(context.tr('flights.a11yDeparts', params: {'when': departs}));
      }
      final arrives = _when(context, j.arrivalTime, locale);
      if (arrives != null) {
        parts.add(context.tr('flights.a11yArrives', params: {'when': arrives}));
      }
      if (j.stops != null) parts.add(StopsChip.label(context, j.stops));
      final duration = FlightFormat.duration(j.durationMinutes, language);
      if (duration != null) {
        parts.add(context.tr('flights.a11yDuration', params: {'d': duration}));
      }
    }

    parts.add(
      offer.price == null
          ? context.tr('flights.priceUnavailable')
          : FlightFormat.displayPrice(context, offer.price!),
    );
    return parts.join(', ');
  }

  /// "Istanbul (IST)", "IST" or "Istanbul"; null when nothing is known.
  static String? _airport(FlightAirport? a) {
    if (a == null) return null;
    final place = a.city ?? a.name;
    if (a.code != null && place != null) return '$place (${a.code})';
    return a.code ?? place;
  }

  /// "Tuesday, December 1, 2026 at 10:10 PM", or just the date when only
  /// the date is known.
  static String? _when(BuildContext context, FlightTime? t, String locale) {
    final date = FlightFormat.longDate(t, locale);
    if (date == null) return null;
    final time = FlightFormat.time(t, locale);
    if (time == null) return date;
    return context.tr('flights.a11yAt', params: {'date': date, 'time': time});
  }

  /// Sends a polite screen-reader announcement for [context]'s view.
  static void announce(BuildContext context, String message) {
    final view = View.maybeOf(context);
    if (view == null) return;
    SemanticsService.sendAnnouncement(
      view,
      message,
      Directionality.of(context),
    );
  }
}
