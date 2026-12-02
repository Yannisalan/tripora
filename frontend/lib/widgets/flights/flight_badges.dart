import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/theme/app_theme.dart';
import '../../models/flight_offer.dart';

/// A square monogram tile for an airline (IATA code or name initials).
///
/// Falls back to a plane icon when the airline is unknown. No logos are
/// loaded: there is no verified logo source yet.
class AirlineBadge extends StatelessWidget {
  const AirlineBadge({
    super.key,
    required this.airline,
    this.size = 42,
    this.semanticsLabel,
  });

  final FlightAirline? airline;
  final double size;

  /// Announced instead of the monogram when no visible label names the
  /// airline (only its code is known). Otherwise the badge is decorative.
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final a = airline;
    final badge = ExcludeSemantics(
      child: Container(
        key: const Key('airline-badge'),
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: context.brandFill,
          borderRadius: BorderRadius.circular(size * 0.24),
        ),
        child: a == null
            ? Icon(
                Icons.flight_takeoff_rounded,
                color: context.onBrandFill,
                size: size * 0.45,
              )
            : Text(
                a.monogram,
                maxLines: 1,
                style: GoogleFonts.manrope(
                  color: context.onBrandFill,
                  fontSize: size * 0.36,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.4,
                ),
              ),
      ),
    );
    final label = semanticsLabel;
    if (label == null) return badge;
    return Semantics(label: label, image: true, child: badge);
  }
}

/// "Direct", "1 stop", "2 stops", or "Stops unavailable".
class StopsChip extends StatelessWidget {
  const StopsChip({super.key, required this.stops});

  final int? stops;

  static String label(BuildContext context, int? stops) {
    if (stops == null) return context.tr('flights.stopsUnknown');
    if (stops == 0) return context.tr('flights.direct');
    if (stops == 1) return context.tr('flights.oneStop');
    return context.tr('flights.stops', params: {'n': '$stops'});
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final direct = stops == 0;
    final fg = direct ? colors.appStatus.success : colors.textMuted;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: direct
            ? colors.appStatus.success.withValues(alpha: 0.12)
            : colors.surfaceSecondary,
        borderRadius: BorderRadius.circular(999),
      ),
      // Scales down a little rather than truncating ("2 STOPPS" in a narrow
      // summary column).
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          label(context, stops).toUpperCase(),
          key: const Key('flight-stops-label'),
          maxLines: 1,
          style: TextStyle(
            color: fg,
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.6,
          ),
        ),
      ),
    );
  }
}
