import 'package:flutter/material.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/preferences/app_preferences.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/flight_format.dart';
import '../../models/flight_offer.dart';
import 'flight_badges.dart';

/// Airport label parts: "IST" and "Istanbul Airport, Istanbul".
/// Missing parts are left out; a fully unknown airport reads
/// "Airport unavailable".
({String code, String? detail}) airportLabel(
  BuildContext context,
  FlightAirport? airport,
) {
  if (airport == null) {
    return (code: context.tr('flights.airportUnavailable'), detail: null);
  }
  final parts = <String>[
    if (airport.name != null) airport.name!,
    if (airport.city != null &&
        !(airport.name?.toLowerCase().contains(airport.city!.toLowerCase()) ??
            false))
      airport.city!,
  ];
  return (
    code: airport.code ?? parts.first,
    detail: airport.code == null
        ? (parts.length > 1 ? parts.sublist(1).join(', ') : null)
        : (parts.isEmpty ? null : parts.join(', ')),
  );
}

/// The vertical departure -> flights/layovers -> arrival timeline of one
/// journey WITH segments, shown when a flight card is expanded. Journeys
/// without segments use [JourneyFacts] and the missing-details list
/// instead (flight_details_panel.dart).
class RouteTimeline extends StatelessWidget {
  const RouteTimeline({super.key, required this.journey});

  final FlightJourney journey;

  bool get _legTimesMissing => journey.legs.any(
    (l) => l.departureTime?.hasTime != true || l.arrivalTime?.hasTime != true,
  );

  @override
  Widget build(BuildContext context) {
    assert(journey.hasLegDetails, 'RouteTimeline needs flight segments');
    final language = AppPreferences.instance.language;
    final rows = <Widget>[];
    final legs = journey.legs;
    final layovers = journey.layovers;
    for (var i = 0; i < legs.length; i++) {
      final leg = legs[i];
      rows
        ..add(
          _StopRow(airport: leg.origin, time: leg.departureTime, first: i == 0),
        )
        ..add(_LegRow(leg: leg, language: language))
        ..add(
          _StopRow(
            airport: leg.destination,
            time: leg.arrivalTime,
            last: i == legs.length - 1,
          ),
        );
      if (i < layovers.length) {
        rows.add(_LayoverRow(layover: layovers[i], language: language));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...rows,
        if (_legTimesMissing) ...[
          const SizedBox(height: 10),
          Text(
            context.tr('flights.someTimesUnavailable'),
            style: TextStyle(
              color: context.triporaColors.textMuted,
              fontSize: 12,
              height: 1.4,
            ),
          ),
        ],
      ],
    );
  }
}

// =============================================================================
// Rows
// =============================================================================

const double _railWidth = 28;

/// A row with the timeline rail on the left.
class _RailRow extends StatelessWidget {
  const _RailRow({
    required this.child,
    this.dot = false,
    this.dashed = false,
    this.lineAbove = true,
    this.lineBelow = true,
  });

  final Widget child;
  final bool dot;
  final bool dashed;
  final bool lineAbove;
  final bool lineBelow;

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final lineColor = dashed ? colors.borderStrong : colors.border;

    Widget segment(bool visible, {double? height}) => Container(
      width: 2,
      height: height,
      color: visible ? lineColor : Colors.transparent,
    );

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: _railWidth,
            child: Column(
              children: [
                if (dot) ...[
                  segment(lineAbove, height: 4),
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: context.brandFill,
                    ),
                  ),
                  Expanded(child: segment(lineBelow)),
                ] else
                  Expanded(child: segment(true)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: child,
            ),
          ),
        ],
      ),
    );
  }
}

class _StopRow extends StatelessWidget {
  const _StopRow({
    required this.airport,
    required this.time,
    this.first = false,
    this.last = false,
  });

  final FlightAirport? airport;
  final FlightTime? time;
  final bool first;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final locale = FlightFormat.localeOf(context);
    final label = airportLabel(context, airport);
    final clock = FlightFormat.time(time, locale);
    final day = FlightFormat.date(time, locale);

    return _RailRow(
      dot: true,
      lineAbove: !first,
      lineBelow: !last,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // An unknown time is left blank here and stated once in
                // the note under the timeline.
                if (clock != null)
                  Text(
                    clock,
                    style: TextStyle(
                      color: context.headingColor,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                if (day != null)
                  Text(
                    day,
                    style: TextStyle(color: colors.textMuted, fontSize: 11),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label.code,
                  style: TextStyle(
                    color: context.headingColor,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (label.detail != null)
                  Text(
                    label.detail!,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LegRow extends StatelessWidget {
  const _LegRow({required this.leg, required this.language});

  final FlightLeg leg;
  final String language;

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final duration = FlightFormat.duration(leg.durationMinutes, language);
    final legAirline = leg.airline;
    // The badge shows the code. Name the airline in text only when its
    // name is known, or when nothing else (no flight number) follows.
    final String? airline = legAirline == null
        ? context.tr('flights.airlineUnavailable')
        : legAirline.name ??
              (leg.flightNumber == null ? legAirline.code : null);
    final parts = <String>[
      if (leg.flightNumber != null) leg.flightNumber!,
      if (duration != null)
        context.tr('flights.flightTime', params: {'d': duration}),
    ];

    return _RailRow(
      child: Row(
        children: [
          // Decorative here: the row's text label names the airline.
          AirlineBadge(airline: legAirline, size: 26),
          const SizedBox(width: 10),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  if (airline != null)
                    TextSpan(
                      text: airline,
                      style: TextStyle(
                        color: context.headingColor,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  TextSpan(
                    text: [
                      if (airline != null && parts.isNotEmpty) '',
                      ...parts,
                    ].join(' · '),
                  ),
                ],
              ),
              // One spoken phrase: "Lufthansa, LH1301, Flight time 3h
              // 45m"; a code-only airline is named "Airline LH".
              semanticsLabel: [
                airline ??
                    context.tr(
                      'flights.airlineCodeLabel',
                      params: {'code': legAirline!.code!},
                    ),
                ...parts,
              ].join(', '),
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}

class _LayoverRow extends StatelessWidget {
  const _LayoverRow({required this.layover, required this.language});

  final FlightLayover layover;
  final String language;

  @override
  Widget build(BuildContext context) {
    if (layover.airportChange) return _airportChange(context);

    final colors = context.triporaColors;
    final place = layover.airport == null
        ? null
        : (layover.airport!.city ??
              layover.airport!.code ??
              layover.airport!.name);
    final duration = FlightFormat.duration(layover.minutes, language);
    final parts = [
      place == null
          ? context.tr('flights.layover')
          : context.tr('flights.layoverIn', params: {'p': place}),
      duration ?? context.tr('flights.layoverTimeUnavailable'),
      if (layover.overnight) context.tr('flights.overnight'),
    ];

    return _RailRow(
      dashed: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: colors.surfaceSecondary,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(Icons.schedule_rounded, size: 15, color: colors.textMuted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                parts.join(' · '),
                semanticsLabel: parts.join(', '),
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A change of airport between two flights: both codes, no wait time
  /// (it cannot be calculated across two airports), warning colour.
  Widget _airportChange(BuildContext context) {
    final colors = context.triporaColors;
    final warning = context.appStatus.warning;
    String name(FlightAirport? a) =>
        a?.code ?? a?.name ?? context.tr('flights.airportUnavailable');
    final from = name(layover.arrivalAirport);
    final to = name(layover.departureAirport);

    return _RailRow(
      dashed: true,
      child: Container(
        key: const Key('flight-airport-change'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: warning.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: warning.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            Icon(Icons.swap_horiz_rounded, size: 16, color: warning),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                context.tr(
                  'flights.airportChange',
                  params: {'from': from, 'to': to},
                ),
                semanticsLabel: context.tr(
                  'flights.airportChangeSemantics',
                  params: {'from': from, 'to': to},
                ),
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
