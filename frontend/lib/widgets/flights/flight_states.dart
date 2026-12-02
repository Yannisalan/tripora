import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../core/design/glass/glass_loading.dart';
import '../../core/design/glass/glass_surface.dart';
import '../../core/design/glass/glass_tokens.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/theme/app_theme.dart';

/// Placeholder cards shaped like flight results, shown while searching.
class FlightResultsSkeleton extends StatelessWidget {
  const FlightResultsSkeleton({super.key, this.count = 3});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: context.tr('flights.searchingForFlights'),
      child: ExcludeSemantics(
        child: Column(
          key: const Key('flight-results-skeleton'),
          children: [
            for (var i = 0; i < count; i++)
              GlassSurface(
                variant: GlassVariant.card,
                margin: const EdgeInsets.only(bottom: 16),
                borderRadius: BorderRadius.circular(GlassRadius.md),
                padding: const EdgeInsets.all(20),
                child: const Column(
                  children: [
                    Row(
                      children: [
                        GlassSkeleton(width: 42, height: 42),
                        SizedBox(width: 12),
                        Expanded(child: GlassSkeleton(height: 16)),
                        SizedBox(width: 40),
                        GlassSkeleton(width: 72, height: 20),
                      ],
                    ),
                    SizedBox(height: 22),
                    Row(
                      children: [
                        GlassSkeleton(width: 56, height: 22),
                        Spacer(),
                        GlassSkeleton(width: 64, height: 14),
                        Spacer(),
                        GlassSkeleton(width: 56, height: 22),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A centred icon + title + message card, with an optional action.
/// Used for "no flights", "no direct flights" and search errors.
class FlightMessageState extends StatelessWidget {
  const FlightMessageState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.isError = false,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final errorColor = context.appStatus.error;

    // Not a live region: the search screen announces errors itself, so a
    // live region here would read the error twice.
    return Semantics(
      container: true,
      child: GlassSurface(
        variant: GlassVariant.card,
        width: double.infinity,
        padding: const EdgeInsets.all(28),
        child: Column(
          children: [
            Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                color: isError
                    ? errorColor.withValues(alpha: 0.10)
                    : context.brandFill,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(
                icon,
                size: 27,
                color: isError ? errorColor : context.onBrandFill,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              textAlign: TextAlign.center,
              style: GoogleFonts.notoSerif(
                fontSize: 23,
                fontWeight: FontWeight.w600,
                color: context.headingColor,
              ),
            ),
            const SizedBox(height: 7),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: isError ? errorColor : colors.textMuted,
                fontSize: 13,
                height: 1.5,
              ),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 18),
              SizedBox(
                height: 48,
                child: ElevatedButton.icon(
                  key: const Key('flight-state-action'),
                  onPressed: onAction,
                  icon: Icon(
                    isError ? Icons.refresh_rounded : Icons.tune_rounded,
                    size: 18,
                  ),
                  label: Text(actionLabel!),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: context.brandFill,
                    foregroundColor: context.onBrandFill,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
