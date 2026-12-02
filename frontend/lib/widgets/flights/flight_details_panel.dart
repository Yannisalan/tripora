import 'package:flutter/material.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/flight_format.dart';
import '../../models/flight_offer.dart';

/// The bordered container every expanded section of a flight card uses,
/// so journey details and the "not available" list read as distinct
/// blocks.
class FlightDetailsSection extends StatelessWidget {
  const FlightDetailsSection({super.key, this.heading, required this.child});

  final String? heading;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceSecondary.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (heading != null) ...[
            Semantics(
              header: true,
              child: Text(
                heading!.toUpperCase(),
                style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1,
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          child,
        ],
      ),
    );
  }
}

/// Expanded facts for a journey WITHOUT segments: only what the collapsed
/// summary does not already show. The summary has codes, cities, the short
/// date, stops, times and duration; this adds the full date with weekday
/// and year, and airport names when they were sent.
class JourneyFacts extends StatelessWidget {
  const JourneyFacts({super.key, required this.journey});

  final FlightJourney journey;

  static bool _hasNames(FlightJourney j) =>
      j.departureAirport?.name != null || j.arrivalAirport?.name != null;

  /// Whether there is anything to add to the summary.
  static bool hasContent(FlightJourney j) =>
      j.departureTime != null || _hasNames(j);

  @override
  Widget build(BuildContext context) {
    final locale = FlightFormat.localeOf(context);
    final date = FlightFormat.longDate(journey.departureTime, locale);
    return Column(
      key: const Key('flight-journey-facts'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (date != null)
          _InfoRow(
            icon: Icons.event_outlined,
            label: context.tr('flights.infoDate'),
            value: date,
          ),
        if (_hasNames(journey))
          _InfoRow(
            icon: Icons.alt_route_rounded,
            label: context.tr('flights.infoRoute'),
            value: _route(journey),
          ),
      ],
    );
  }

  /// "Istanbul Airport (IST) → Heathrow (LHR)": the airport name when sent,
  /// else the city, else the code.
  static String _route(FlightJourney j) {
    String part(FlightAirport? a) {
      if (a == null) return '—';
      final place = a.name ?? a.city;
      if (a.code != null && place != null) return '$place (${a.code})';
      return a.code ?? place ?? '—';
    }

    return '${part(j.departureAirport)} → ${part(j.arrivalAirport)}';
  }
}

/// What these search results do not include, for an offer with at least
/// one journey without segments. Each item is listed only when that field
/// is really missing; the section is hidden when nothing is.
class FlightMissingDetails extends StatelessWidget {
  const FlightMissingDetails({super.key, required this.offer});

  final FlightOffer offer;

  /// Translation keys of the missing items, in display order.
  static List<String> missingKeys(FlightOffer offer) {
    final journeys = [
      for (final j in offer.journeys)
        if (!j.hasLegDetails) j,
    ];
    if (journeys.isEmpty) return const [];
    final depMissing = journeys.any((j) => j.departureTime?.hasTime != true);
    final arrMissing = journeys.any((j) => j.arrivalTime?.hasTime != true);
    // A direct flight has no connections; an unknown stop count might.
    final mayConnect = journeys.any((j) => j.stops != 0);
    return [
      if (depMissing && arrMissing)
        'flights.missingTimes'
      else if (depMissing)
        'flights.missingDepartureTime'
      else if (arrMissing)
        'flights.missingArrivalTime',
      if (journeys.any((j) => j.durationMinutes == null))
        'flights.missingDuration',
      if (offer.displayAirline == null) 'flights.missingAirline',
      if (offer.displayFlightNumber == null) 'flights.missingFlightNumber',
      if (journeys.any((j) => j.stops == null)) 'flights.missingStops',
      if (mayConnect) 'flights.missingConnections',
      if (mayConnect) 'flights.missingLegDetails',
      if (offer.price == null) 'flights.missingPrice',
    ];
  }

  @override
  Widget build(BuildContext context) {
    final keys = missingKeys(offer);
    if (keys.isEmpty) return const SizedBox.shrink();
    final colors = context.triporaColors;

    return FlightDetailsSection(
      key: const Key('flight-missing-details'),
      heading: context.tr('flights.notInResults'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final key in keys)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.remove_circle_outline_rounded,
                      size: 15,
                      color: colors.textMuted,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.tr(key),
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 13,
                        height: 1.35,
                      ),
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

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(icon, size: 16, color: colors.textMuted),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: context.tr(
                        'flights.infoLabel',
                        params: {'label': label},
                      ),
                      style: TextStyle(color: colors.textMuted),
                    ),
                    TextSpan(
                      text: value,
                      style: TextStyle(
                        color: context.headingColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                style: const TextStyle(fontSize: 13, height: 1.35),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
