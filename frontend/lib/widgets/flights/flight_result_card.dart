import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/design/glass/glass_surface.dart';
import '../../core/design/glass/glass_tokens.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/preferences/app_preferences.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/flight_format.dart';
import '../../models/flight_offer.dart';
import 'flight_badges.dart';
import 'flight_details_panel.dart';
import 'flight_semantics.dart';
import 'route_timeline.dart';

/// One flight search result: a summary that expands into the full route.
class FlightResultCard extends StatefulWidget {
  const FlightResultCard({super.key, required this.offer});

  final FlightOffer offer;

  @override
  State<FlightResultCard> createState() => _FlightResultCardState();
}

class _FlightResultCardState extends State<FlightResultCard> {
  bool _expanded = false;
  Timer? _revealTimer;

  /// Matches [_Reveal]'s animation, plus a frame of slack.
  static const _revealDelay = Duration(milliseconds: 240);
  static const _scrollDuration = Duration(milliseconds: 280);

  @override
  void dispose() {
    _revealTimer?.cancel();
    super.dispose();
  }

  /// The one way the card opens or closes: the summary tap, the
  /// Show/Hide details button and its semantics action all call this, so
  /// a tap can never toggle twice.
  void _toggle() {
    final opening = !_expanded;
    setState(() => _expanded = opening);
    _revealTimer?.cancel();
    if (!opening) return;
    // The open animation starts on the next frame; time the scroll from
    // there, so a slow frame cannot make it measure a half-open card.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_expanded) return;
      _revealTimer?.cancel();
      _revealTimer = Timer(_revealDelay, _bringIntoView);
    });
  }

  /// After opening, scroll just enough for the card's bottom (the new
  /// details) to clear the viewport bottom and any floating bottom bar, but
  /// never past the card's top, so the summary stays in view. Does nothing
  /// when it is already visible. Collapsing never scrolls.
  void _bringIntoView() {
    if (!mounted || !_expanded) return;
    final box = context.findRenderObject();
    final scrollable = Scrollable.maybeOf(context);
    if (box is! RenderBox || !box.attached || scrollable == null) return;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    final position = scrollable.position;

    final bottomInset = GlassNavMetrics.bottomClearance(context);
    final showBottom =
        viewport.getOffsetToReveal(box, 1.0).offset + bottomInset;
    final showTop = viewport.getOffsetToReveal(box, 0.0).offset;
    if (showBottom <= position.pixels + 1) return; // already visible

    final target = math
        .min(showBottom, showTop)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if (target <= position.pixels + 1) return;

    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      position.jumpTo(target);
    } else {
      position.animateTo(
        target,
        duration: _scrollDuration,
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final offer = widget.offer;
    final colors = context.triporaColors;
    final journeys = offer.journeys;
    final multi = journeys.length > 1;

    // A tap anywhere on the card toggles it, except inside the expanded
    // details (see [_Reveal]) and on its own buttons, which take the tap
    // themselves. Hidden from screen readers: they use the Show/Hide
    // details button, so the card summary gets no second tap action.
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: MouseRegion(
        cursor: journeys.isEmpty ? MouseCursor.defer : SystemMouseCursors.click,
        child: GestureDetector(
          key: const Key('flight-card-tap'),
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: journeys.isEmpty ? null : _toggle,
          child: GlassSurface(
            variant: GlassVariant.card,
            borderRadius: BorderRadius.circular(GlassRadius.md),
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // One screen-reader summary for the card. The visual header and
                // journey summaries below are excluded so nothing is read twice.
                Semantics(
                  key: const Key('flight-card-summary'),
                  container: true,
                  label: FlightSemantics.cardSummary(context, offer),
                  child: ExcludeSemantics(child: _Header(offer: offer)),
                ),
                const SizedBox(height: 18),
                Divider(height: 1, color: colors.border),
                const SizedBox(height: 18),
                if (journeys.isEmpty)
                  // Already part of the card summary.
                  ExcludeSemantics(
                    child: Text(
                      context.tr('flights.routeUnavailable'),
                      style: TextStyle(color: colors.textMuted, fontSize: 13),
                    ),
                  )
                else
                  // Each journey's details open directly under its own summary,
                  // so its one direction label ("OUTBOUND" / "RETURN") covers
                  // both. Nothing is labelled twice.
                  for (var i = 0; i < journeys.length; i++) ...[
                    if (multi) ExcludeSemantics(child: _JourneyLabel(index: i)),
                    ExcludeSemantics(
                      child: _JourneySummary(journey: journeys[i]),
                    ),
                    _Reveal(
                      open: _expanded,
                      child: _JourneyDetails(journey: journeys[i]),
                    ),
                    if (i < journeys.length - 1) const SizedBox(height: 16),
                  ],
                // Offer-wide: what these results do not include, then booking.
                _Reveal(
                  open: _expanded,
                  child: Column(
                    key: const Key('flight-details'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (journeys.any((j) => !j.hasLegDetails)) ...[
                        const SizedBox(height: 16),
                        FlightMissingDetails(offer: offer),
                      ],
                      if (offer.booking != null) ...[
                        const SizedBox(height: 16),
                        _BookingButton(link: offer.booking!),
                      ],
                    ],
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  // Merged so the state and hint sit on the button's own node.
                  child: MergeSemantics(
                    child: Semantics(
                      expanded: _expanded,
                      hint: context.tr(
                        _expanded
                            ? 'flights.a11yHideHint'
                            : 'flights.a11yShowHint',
                      ),
                      child: TextButton.icon(
                        key: const Key('flight-details-toggle'),
                        onPressed: journeys.isEmpty ? null : _toggle,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          foregroundColor: Theme.of(
                            context,
                          ).colorScheme.primary,
                        ),
                        icon: Icon(
                          _expanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 20,
                        ),
                        label: Text(
                          context.tr(
                            _expanded
                                ? 'flights.hideDetails'
                                : 'flights.showDetails',
                          ),
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// =============================================================================
// Header: airline, flight number, price
// =============================================================================

class _Header extends StatelessWidget {
  const _Header({required this.offer});

  final FlightOffer offer;

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final airline = offer.displayAirline;
    final number = offer.displayFlightNumber;
    final price = offer.price;
    // With only an IATA code known, the badge already shows it: no second
    // "TK" label next to it. Screen readers get it from the badge.
    final name = airline?.name;
    final codeOnly = airline != null && name == null;

    final priceStyle = GoogleFonts.manrope(
      fontSize: 18,
      fontWeight: FontWeight.w800,
      color: context.headingColor,
    );
    final priceText = price == null
        ? null
        : FlightFormat.displayPrice(context, price);

    final badge = AirlineBadge(
      airline: airline,
      semanticsLabel: codeOnly
          ? context.tr(
              'flights.airlineCodeLabel',
              params: {'code': airline.code!},
            )
          : null,
    );
    final nameStyle = TextStyle(
      color: airline == null ? colors.textMuted : context.headingColor,
      fontSize: 15,
      fontWeight: FontWeight.w800,
    );
    final nameColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (airline == null || name != null)
          Text(
            name ?? context.tr('flights.airlineUnavailable'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            key: const Key('flight-airline-name'),
            style: nameStyle,
          ),
        if (number != null) ...[
          if (!codeOnly) const SizedBox(height: 2),
          Text(
            context.tr('flights.flightNumber', params: {'n': number}),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.textMuted, fontSize: 12),
          ),
        ],
      ],
    );
    Widget unavailable() => Text(
      context.tr('flights.priceUnavailable'),
      textAlign: TextAlign.end,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: colors.textMuted,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
    );
    // Last-resort scale-down only; the layout below avoids needing it.
    Widget priceWidget() => FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerRight,
      child: Text(
        priceText!,
        key: const Key('flight-price'),
        maxLines: 1,
        style: priceStyle,
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        // The price may take up to 45% of the row (35% on the narrowest
        // phones, so a one-word airline name is not broken mid-word). When
        // it needs more at full size (e.g. "€12,345.67 EUR" at 320 px), it
        // moves to its own line instead of shrinking to an unreadable
        // size. It is never truncated.
        final share =
            constraints.maxWidth * (constraints.maxWidth < 300 ? 0.35 : 0.45);
        double measure(String text, TextStyle style) {
          final painter = TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: 1,
          )..layout();
          final width = painter.width;
          painter.dispose();
          return width;
        }

        // The airline label's longest word must fit beside the price, or
        // it would break mid-word ("Fluggesellsch-aft" at 320 px).
        final label = airline == null
            ? context.tr('flights.airlineUnavailable')
            : name;
        var wordTooWide = false;
        if (label != null) {
          final room = constraints.maxWidth - 42 - 12 - 12 - share;
          final longest = label
              .split(RegExp(r'\s+'))
              .map((w) => measure(w, nameStyle))
              .fold<double>(0, (a, b) => a > b ? a : b);
          wordTooWide = longest > room;
        }
        final priceTooWide =
            priceText != null && measure(priceText, priceStyle) > share;
        if (priceTooWide || wordTooWide) {
          return Column(
            key: const Key('flight-header-stacked'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  badge,
                  const SizedBox(width: 12),
                  Expanded(child: nameColumn),
                ],
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: priceText != null ? priceWidget() : unavailable(),
              ),
            ],
          );
        }
        return Row(
          children: [
            badge,
            const SizedBox(width: 12),
            Expanded(child: nameColumn),
            const SizedBox(width: 12),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: share),
              child: priceText != null ? priceWidget() : unavailable(),
            ),
          ],
        );
      },
    );
  }
}

/// Animated show/hide used for every expandable part of the card.
class _Reveal extends StatelessWidget {
  const _Reveal({required this.open, required this.child});

  final bool open;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      // Open details absorb taps (an empty handler wins over the card's),
      // so reading or touching them never collapses the card. Their own
      // buttons, e.g. the booking link, still get their taps.
      child: open
          ? GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: () {},
              child: MouseRegion(
                cursor: SystemMouseCursors.basic,
                child: child,
              ),
            )
          : const SizedBox(width: double.infinity),
    );
  }
}

/// The expanded part of one journey, in its own bordered section right
/// under the journey summary: the segment timeline when segments exist,
/// otherwise only the facts the summary does not already show.
class _JourneyDetails extends StatelessWidget {
  const _JourneyDetails({required this.journey});

  final FlightJourney journey;

  @override
  Widget build(BuildContext context) {
    final Widget? body = journey.hasLegDetails
        ? RouteTimeline(journey: journey)
        : JourneyFacts.hasContent(journey)
        ? JourneyFacts(journey: journey)
        : null;
    if (body == null) return const SizedBox(width: double.infinity);
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: FlightDetailsSection(
        key: const Key('flight-journey-details'),
        child: body,
      ),
    );
  }
}

class _JourneyLabel extends StatelessWidget {
  const _JourneyLabel({required this.index});

  final int index;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        context
            .tr(index == 0 ? 'flights.outbound' : 'flights.returnJourney')
            .toUpperCase(),
        style: TextStyle(
          color: context.triporaColors.textMuted,
          fontSize: 10,
          fontWeight: FontWeight.w800,
          letterSpacing: 1,
        ),
      ),
    );
  }
}

// =============================================================================
// Journey summary: departure -- stops/duration -- arrival
// =============================================================================

class _JourneySummary extends StatelessWidget {
  const _JourneySummary({required this.journey});

  final FlightJourney journey;

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final duration = FlightFormat.duration(
      journey.durationMinutes,
      AppPreferences.instance.language,
    );
    // Missing times are stated once per journey, not under each airport.
    final depMissing = journey.departureTime?.hasTime != true;
    final arrMissing = journey.arrivalTime?.hasTime != true;
    final missingKey = depMissing && arrMissing
        ? 'flights.timesUnavailable'
        : depMissing
        ? 'flights.departureTimeUnavailable'
        : arrMissing
        ? 'flights.arrivalTimeUnavailable'
        : null;

    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 3,
          child: _Endpoint(
            airport: journey.departureAirport,
            time: journey.departureTime,
          ),
        ),
        Expanded(
          flex: 3,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Column(
              children: [
                StopsChip(stops: journey.stops),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: Divider(color: colors.border)),
                    const SizedBox(width: 6),
                    Icon(
                      Icons.flight_rounded,
                      size: 15,
                      color: context.appStatus.info,
                    ),
                    const SizedBox(width: 6),
                    Expanded(child: Divider(color: colors.border)),
                  ],
                ),
                if (duration != null) ...[
                  const SizedBox(height: 4),
                  // Wraps rather than truncating ("15 Std. 30 Min." on a
                  // 320 px card).
                  Text(
                    duration,
                    key: const Key('flight-summary-duration'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        Expanded(
          flex: 3,
          child: _Endpoint(
            airport: journey.arrivalAirport,
            time: journey.arrivalTime,
            dayOffset: journey.arrivalDayOffset,
            alignEnd: true,
          ),
        ),
      ],
    );

    if (missingKey == null) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        const SizedBox(height: 10),
        Row(
          children: [
            Icon(Icons.schedule_rounded, size: 14, color: colors.textMuted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                context.tr(missingKey),
                style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 12,
                  height: 1.3,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _Endpoint extends StatelessWidget {
  const _Endpoint({
    required this.airport,
    required this.time,
    this.dayOffset,
    this.alignEnd = false,
  });

  final FlightAirport? airport;
  final FlightTime? time;
  final int? dayOffset;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final locale = FlightFormat.localeOf(context);
    final clock = FlightFormat.time(time, locale);
    final day = FlightFormat.date(time, locale);
    final code = airport?.code;
    final place = airport?.city ?? (code == null ? airport?.name : null);
    final align = alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    final textAlign = alignEnd ? TextAlign.end : TextAlign.start;

    return Column(
      crossAxisAlignment: align,
      children: [
        Text(
          code ?? place ?? '—',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: textAlign,
          semanticsLabel: code == null && place == null
              ? context.tr('flights.airportUnavailable')
              : null,
          style: GoogleFonts.manrope(
            fontSize: code == null ? 15 : 20,
            fontWeight: FontWeight.w800,
            color: context.headingColor,
          ),
        ),
        if (code != null && place != null)
          Text(
            place,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: textAlign,
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
        const SizedBox(height: 4),
        // An unknown time is not repeated here; the journey summary states
        // it once below the route.
        if (clock != null || dayOffset != null)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (clock != null)
                Flexible(
                  child: Text(
                    clock,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: textAlign,
                    style: TextStyle(
                      color: context.headingColor,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              if (dayOffset != null) ...[
                const SizedBox(width: 4),
                Text(
                  '+$dayOffset',
                  semanticsLabel: context.tr(
                    'flights.arrivesDaysLater',
                    params: {'n': '$dayOffset'},
                  ),
                  style: TextStyle(
                    color: context.appStatus.warning,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ],
          ),
        if (day != null)
          Text(
            day,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: textAlign,
            style: TextStyle(color: colors.textMuted, fontSize: 11),
          ),
      ],
    );
  }
}

// =============================================================================
// Booking link
// =============================================================================

class _BookingButton extends StatelessWidget {
  const _BookingButton({required this.link});

  final FlightBookingLink link;

  Future<void> _open(BuildContext context) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final failed = context.tr('flights.bookingOpenFailed');
    var ok = false;
    try {
      ok = await launchUrl(link.url, mode: LaunchMode.externalApplication);
    } catch (_) {
      ok = false;
    }
    if (!ok) {
      messenger?.showSnackBar(SnackBar(content: Text(failed)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = link.provider;
    final colors = context.triporaColors;
    final primary = Theme.of(context).colorScheme.primary;
    final domain = link.displayDomain;
    final title = provider == null
        ? context.tr('flights.openBookingPage')
        : context.tr('flights.continueTo', params: {'p': provider});

    // Spoken as "<title>, <domain>" with the Step 4 hint ("Opens an
    // external website or app"); the visible "Opens outside Tripora" text
    // is left out of the label so the hint is not repeated.
    return MergeSemantics(
      child: Semantics(
        hint: context.tr('flights.a11yOpensExternal'),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: OutlinedButton(
            key: const Key('flight-booking-link'),
            onPressed: () => _open(context),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              alignment: Alignment.centerLeft,
              // The default outline was barely visible on light glass.
              side: BorderSide(color: colors.borderStrong),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.open_in_new_rounded, size: 18, color: primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: primary,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      // The full host, never cut off: hiding its end could
                      // hide which site really opens. Long hosts wrap.
                      Text.rich(
                        key: const Key('flight-booking-domain'),
                        TextSpan(
                          children: [
                            TextSpan(
                              text: domain,
                              style: TextStyle(
                                color: context.headingColor,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            TextSpan(
                              text:
                                  ' · ${context.tr('flights.bookingOpensOutside')}',
                            ),
                          ],
                        ),
                        semanticsLabel: domain,
                        softWrap: true,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
