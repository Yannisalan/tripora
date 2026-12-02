import 'dart:convert';

import 'package:add_2_calendar/add_2_calendar.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/design/glass/glass_background.dart';
import '../../core/preferences/app_preferences.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/trip_dates.dart';
import '../../core/utils/itinerary_integrity.dart';
import '../../core/l10n/ai_presentation_strings.dart';
import '../../widgets/status_message.dart';
import '../../routes/app_routes.dart';
import '../../data/destinations.dart';
import '../../models/trip_model.dart';
import '../trip_details.dart';

class ItineraryScreen extends StatelessWidget {
  final Map<String, dynamic> tripData;

  const ItineraryScreen({
    super.key,
    required this.tripData,
  });

  // ============================================================
  // SAFE VALUE HELPERS
  // ============================================================

  String _stringValue(dynamic value, [String fallback = '']) {
    if (value == null) {
      return fallback;
    }

    return value.toString();
  }

  int _intValue(dynamic value, [int fallback = 0]) {
    if (value is int) {
      return value;
    }

    if (value is num) {
      return value.toInt();
    }

    return int.tryParse(value?.toString() ?? '') ?? fallback;
  }

  // Date-only trip values keep their written calendar day (no timezone
  // shift); shared with the rest of the app (TripDates).
  DateTime? _dateValue(dynamic value) => TripDates.parseDate(value);

  // ============================================================
  // GET ACTUAL TRIP OBJECT
  // ============================================================

  Map<String, dynamic> get trip {
    final nestedTrip = tripData['trip'];

    if (nestedTrip is Map) {
      return Map<String, dynamic>.from(nestedTrip);
    }

    return tripData;
  }

  // ============================================================
  // DESTINATION
  // ============================================================

  String destination(BuildContext context) {
    return _stringValue(
      trip['destination'],
      context.tr('it.defaultDestination'),
    );
  }

  // ============================================================
  // START DATE
  // ============================================================

  DateTime get startDate {
    final date = _dateValue(
      trip['startDate'] ?? trip['start_date'],
    );

    return date ?? TripDates.today();
  }

  // ============================================================
  // END DATE
  // ============================================================

  DateTime get endDate {
    final date = _dateValue(
      trip['endDate'] ?? trip['end_date'],
    );

    return date ?? startDate;
  }

  // ============================================================
  // TRAVELERS
  // ============================================================

  int get travelers {
    return _intValue(
      trip['travelers'],
      1,
    );
  }

  // ============================================================
  // BUDGET
  // ============================================================

  String get budget {
    return _stringValue(
      trip['budget'],
    );
  }

  // ============================================================
  // TRAVEL STYLE
  // ============================================================

  String get travelStyle {
    return _stringValue(
      trip['travelStyle'] ?? trip['travel_style'],
    );
  }

  // ============================================================
  // INTERESTS
  // ============================================================

  Set<String> get interests {
    final value = trip['interests'];

    if (value is List) {
      return value
          .map((item) => item.toString())
          .where((item) => item.isNotEmpty)
          .toSet();
    }

    if (value is String && value.isNotEmpty) {
      try {
        final decoded = jsonDecode(value);

        if (decoded is List) {
          return decoded
              .map((item) => item.toString())
              .where((item) => item.isNotEmpty)
              .toSet();
        }
      } catch (_) {
        return {value};
      }
    }

    return {};
  }

  // ============================================================
  // ESTIMATED COST
  // ============================================================

  Map<String, dynamic>? get estimatedCost {
    dynamic value =
        trip['estimatedCost'] ?? trip['estimated_cost'];

    value ??= tripData['estimatedCost'];
    value ??= tripData['estimated_cost'];

    if (value is Map) {
      return Map<String, dynamic>.from(value);
    }

    return null;
  }

  // ============================================================
  // ITINERARY
  // ============================================================

  List<Map<String, dynamic>> get itinerary {
    dynamic value = trip['itinerary'];

    if (value is List) {
      return _parseItineraryList(value);
    }

    if (value is String && value.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(value);

        if (decoded is List) {
          return _parseItineraryList(decoded);
        }
      } catch (_) {
        return [];
      }
    }

    return [];
  }

  // ============================================================
  // PARSE ITINERARY
  // ============================================================

  List<Map<String, dynamic>> _parseItineraryList(List value) {
    final result = <Map<String, dynamic>>[];

    for (final item in value) {
      if (item is Map) {
        result.add(
          Map<String, dynamic>.from(item),
        );
      }
    }

    return result;
  }

  // ============================================================
  // NUMBER OF DAYS
  // ============================================================

  int get numberOfDays {
    // Calendar days, DST-safe (TripDates).
    final difference = TripDates.daysBetween(startDate, endDate);

    return difference >= 0 ? difference + 1 : 1;
  }

  // ============================================================
  // FORMAT DATE
  // ============================================================

  String _formatDate(
    String? dateString,
    BuildContext context,
  ) {
    if (dateString == null || dateString.isEmpty) {
      return '';
    }

    final date = DateTime.tryParse(dateString);

    if (date == null) {
      return dateString;
    }

    const monthKeys = [
      'january',
      'february',
      'march',
      'april',
      'may',
      'june',
      'july',
      'august',
      'september',
      'october',
      'november',
      'december',
    ];

    final month = context.tr(
      'date.${monthKeys[date.month - 1]}',
    );

    return '$month ${date.day}, ${date.year}';
  }

  // ============================================================
  // ACTIVITY ICON
  // ============================================================

  IconData _getActivityIcon(String? category) {
    switch (category?.toLowerCase()) {
      case 'food':
      case 'dining':
      case 'restaurant':
        return Icons.restaurant_outlined;

      case 'culture':
      case 'cultural':
        return Icons.museum_outlined;

      case 'sightseeing':
      case 'exploration':
        return Icons.explore_outlined;

      case 'history':
        return Icons.account_balance_outlined;

      case 'arts':
      case 'art':
        return Icons.palette_outlined;

      case 'shopping':
        return Icons.shopping_bag_outlined;

      case 'relaxation':
      case 'beach':
        return Icons.beach_access_outlined;

      case 'architecture':
        return Icons.architecture_outlined;

      case 'travel':
      case 'transportation':
        return Icons.flight_outlined;

      case 'nature':
        return Icons.park_outlined;

      case 'nightlife':
        return Icons.nightlife_outlined;

      case 'adventure':
        return Icons.hiking_outlined;

      default:
        return Icons.place_outlined;
    }
  }

  // ============================================================
  // BUILD
  // ============================================================

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppPreferences.instance,
      builder: (context, _) => _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return GlassBackground(
      child: Scaffold(
      backgroundColor: Colors.transparent,

      // ========================================================
      // APP BAR
      // ========================================================

      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: context.tr('common.back'),
          icon: Icon(
            Icons.arrow_back_rounded,
            color: scheme.primary,
          ),
          onPressed: () {
            Navigator.pop(context);
          },
        ),
        title: Text(
          context.tr('it.title'),
          style: TextStyle(
            fontFamily: 'Noto Serif',
            fontSize: 21,
            fontWeight: FontWeight.w700,
            color: context.headingColor,
          ),
        ),
      ),

      // ========================================================
      // BODY
      // ========================================================

      body: SingleChildScrollView(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: 1080,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                16,
                12,
                16,
                40,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildTripHeader(context),

                  if (estimatedCost != null) ...[
                    const SizedBox(height: 24),
                    _buildCostCard(context),
                  ],

                  const SizedBox(height: 48),

                  _buildSectionHeading(context),

                  const SizedBox(height: 28),

                  // Part of the stored itinerary cannot be read: say so,
                  // without inventing content or blaming the AI.
                  if (ItineraryIntegrity.inspect(trip['itinerary'])
                      .hasProblems) ...[
                    StatusMessage(
                      key: const Key('itinerary-incomplete-notice'),
                      kind: StatusKind.info,
                      title: context.trPresentation(
                        'itinerary.incompleteTitle',
                      ),
                      message: context.trPresentation(
                        'itinerary.incompleteBody',
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],

                  if (itinerary.isEmpty)
                    _buildEmptyItinerary(context),

                  ...itinerary.map(
                    (day) {
                      return Padding(
                        padding: const EdgeInsets.only(
                          bottom: 20,
                        ),
                        child: _buildDayCard(
                          context: context,
                          day: _intValue(
                            day['day'],
                            1,
                          ),
                          date: day['date']?.toString(),
                          title: _stringValue(
                            day['title'],
                            context.tr('it.travelDay'),
                          ),
                          activities: _parseActivities(
                            context,
                            day['activities'],
                          ),
                        ),
                      );
                    },
                  ),

                  const SizedBox(height: 24),

                  _buildActionButtons(context),
                ],
              ),
            ),
          ),
        ),
        ),
      ),
    );
  }

  // ============================================================
  // TRIP HEADER
  // ============================================================

  Widget _buildTripHeader(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(28),
      // Tripora 2.0 brand panel: midnight navy with soft-white text and
      // crimson accents in both modes (was a solid primary slab). The
      // hairline separates it from the navy page in dark mode.
      decoration: BoxDecoration(
        color: context.brandPanel,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: context.triporaColors.borderStrong),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 11,
              vertical: 7,
            ),
            decoration: BoxDecoration(
              color: context.onBrandPanel.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: context.onBrandPanel.withValues(alpha: 0.16),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.auto_awesome,
                  size: 14,
                  color: context.brandPanelAccent,
                ),
                const SizedBox(width: 7),
                Text(
                  context.tr('it.aiGenerated'),
                  style: TextStyle(
                    fontFamily: 'Manrope',
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.1,
                    color: context.onBrandPanel,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 22),

          Text(
            destination(context),
            style: TextStyle(
              fontFamily: 'Noto Serif',
              fontSize: 38,
              height: 1.08,
              fontWeight: FontWeight.w700,
              color: context.onBrandPanel,
            ),
          ),

          const SizedBox(height: 10),

          Text(
            '${_formatDate(_dateIso(startDate), context)} — '
            '${_formatDate(_dateIso(endDate), context)}',
            style: TextStyle(
              fontFamily: 'Manrope',
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: context.onBrandPanelSubtle,
            ),
          ),

          const SizedBox(height: 28),

          Wrap(
            spacing: 20,
            runSpacing: 14,
            children: [
              _buildHeaderInfo(
                context,
                Icons.calendar_today_outlined,
                '$numberOfDays ${context.tr('it.days')}',
              ),
              _buildHeaderInfo(
                context,
                Icons.people_outline,
                travelers == 1
                    ? '1 ${context.tr('it.travelerOne')}'
                    : '$travelers ${context.tr('it.travelerPlural')}',
              ),
              _buildHeaderInfo(
                context,
                Icons.account_balance_wallet_outlined,
                _localizedBudget(context),
              ),
              _buildHeaderInfo(
                context,
                Icons.explore_outlined,
                _localizedTravelStyle(context),
              ),
            ],
          ),

          if (interests.isNotEmpty) ...[
            const SizedBox(height: 24),

            Divider(
              color: context.onBrandPanel.withValues(alpha: 0.12),
              height: 1,
            ),

            const SizedBox(height: 18),

            Text(
              context.tr('it.interests'),
              style: TextStyle(
                fontFamily: 'Manrope',
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.2,
                color: context.onBrandPanelSubtle,
              ),
            ),

            const SizedBox(height: 10),

            Wrap(
              spacing: 7,
              runSpacing: 7,
              children: interests.map(
                (interest) {
                  return Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: context.onBrandPanel.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: context.onBrandPanel.withValues(alpha: 0.12),
                      ),
                    ),
                    child: Text(
                      _localizedInterest(
                        context,
                        interest,
                      ),
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: context.onBrandPanel,
                      ),
                    ),
                  );
                },
              ).toList(),
            ),
          ],
        ],
      ),
    );
  }

  // ============================================================
  // LOCALIZED PLANNER VALUES
  // ============================================================

  String _localizedBudget(BuildContext context) {
    switch (budget.toLowerCase()) {
      case 'moderate':
        return context.tr('planner.moderate');

      case 'high':
        return context.tr('planner.high');

      case 'luxury':
        return context.tr('planner.luxury');

      default:
        return budget;
    }
  }

  String _localizedTravelStyle(BuildContext context) {
    switch (travelStyle.toLowerCase()) {
      case 'balanced':
        return context.tr('planner.balanced');

      case 'relaxed':
        return context.tr('planner.relaxed');

      case 'adventure':
        return context.tr('planner.adventure');

      case 'luxury':
        return context.tr('planner.luxury');

      default:
        return travelStyle;
    }
  }

  String _localizedInterest(
    BuildContext context,
    String interest,
  ) {
    switch (interest.toLowerCase()) {
      case 'culture':
        return context.tr('planner.culture');

      case 'food':
        return context.tr('planner.food');

      case 'nature':
        return context.tr('planner.nature');

      case 'adventure':
        return context.tr('planner.adventure');

      case 'shopping':
        return context.tr('planner.shopping');

      case 'nightlife':
        return context.tr('planner.nightlife');

      case 'relaxation':
        return context.tr('planner.relaxation');

      default:
        return interest;
    }
  }

  // ============================================================
  // HEADER INFO
  // ============================================================

  Widget _buildHeaderInfo(
    BuildContext context,
    IconData icon,
    String text,
  ) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          icon,
          size: 16,
          color: context.brandPanelAccent,
        ),
        const SizedBox(width: 7),
        Text(
          text,
          style: TextStyle(
            fontFamily: 'Manrope',
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: context.onBrandPanel,
          ),
        ),
      ],
    );
  }

  // ============================================================
  // SECTION HEADING
  // ============================================================

  Widget _buildSectionHeading(BuildContext context) {
    final colors = context.triporaColors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr('it.yourItinerary'),
          style: TextStyle(
            fontFamily: 'Manrope',
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.4,
            color: context.appStatus.info,
          ),
        ),

        const SizedBox(height: 7),

        Text(
          context.tr('it.daysDesigned'),
          style: TextStyle(
            fontFamily: 'Noto Serif',
            fontSize: 31,
            height: 1.15,
            fontWeight: FontWeight.w700,
            color: context.headingColor,
          ),
        ),

        const SizedBox(height: 8),

        Text(
          context.tr('it.suggestedPlan'),
          style: TextStyle(
            fontFamily: 'Manrope',
            fontSize: 14,
            height: 1.5,
            color: colors.textSecondary,
          ),
        ),
      ],
    );
  }

  // ============================================================
  // EMPTY ITINERARY
  // ============================================================

  Widget _buildEmptyItinerary(BuildContext context) {
    final colors = context.triporaColors;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colors.border,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.surfaceInfo,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              Icons.event_note_outlined,
              color: context.appStatus.info,
            ),
          ),

          const SizedBox(width: 14),

          Expanded(
            child: Text(
              context.tr('it.noItinerary'),
              style: TextStyle(
                fontFamily: 'Manrope',
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // COST CARD
  // ============================================================

  Widget _buildCostCard(BuildContext context) {
    final cost = estimatedCost!;

    final currency = _stringValue(
      cost['currency'],
      'USD',
    );

    final total =
        cost['estimatedTotal'] ??
        cost['estimated_total'] ??
        0;

    final breakdown = cost['breakdown'];

    final Map<String, dynamic> costs =
        breakdown is Map
            ? Map<String, dynamic>.from(breakdown)
            : {};

    final prefs = AppPreferences.instance;

    final colors = context.triporaColors;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.surfaceAccent,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  Icons.account_balance_wallet_outlined,
                  size: 20,
                  color: context.appStatus.warning,
                ),
              ),

              const SizedBox(width: 12),

              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('it.estimatedCost'),
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                        color: colors.textMuted,
                      ),
                    ),

                    const SizedBox(height: 3),

                    Text(
                      context.tr('it.tripBudgetOverview'),
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 20),

          Text(
            prefs.formatMoney(
              total,
              from: currency,
            ),
            style: TextStyle(
              fontFamily: 'Noto Serif',
              fontSize: 34,
              fontWeight: FontWeight.w700,
              color: context.headingColor,
            ),
          ),

          const SizedBox(height: 6),

          Text(
            context.tr('it.approxCost'),
            style: TextStyle(
              fontFamily: 'Manrope',
              fontSize: 12,
              height: 1.5,
              color: colors.textMuted,
            ),
          ),

          if (costs.isNotEmpty) ...[
            const SizedBox(height: 20),

            Divider(
              color: colors.border,
            ),

            const SizedBox(height: 16),

            _buildCostRow(
              context,
              context.tr('it.accommodation'),
              costs['accommodation'],
              currency,
            ),

            _buildCostRow(
              context,
              context.tr('it.food'),
              costs['food'],
              currency,
            ),

            _buildCostRow(
              context,
              context.tr('it.transportation'),
              costs['transportation'],
              currency,
            ),

            _buildCostRow(
              context,
              context.tr('it.activities'),
              costs['activities'],
              currency,
            ),
          ],
        ],
      ),
    );
  }

  // ============================================================
  // COST ROW
  // ============================================================

  Widget _buildCostRow(
    BuildContext context,
    String label,
    dynamic value,
    String currency,
  ) {
    final colors = context.triporaColors;

    return Padding(
      padding: const EdgeInsets.only(
        bottom: 13,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontFamily: 'Manrope',
                fontSize: 13,
                color: colors.textSecondary,
              ),
            ),
          ),

          Text(
            AppPreferences.instance.formatMoney(
              value ?? 0,
              from: currency,
            ),
            style: TextStyle(
              fontFamily: 'Manrope',
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: colors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // DAY CARD
  // ============================================================

  Widget _buildDayCard({
    required BuildContext context,
    required int day,
    required String? date,
    required String title,
    required List<_Activity> activities,
  }) {
    final colors = context.triporaColors;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 50,
                height: 50,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.brandFill,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  '$day',
                  style: TextStyle(
                    fontFamily: 'Manrope',
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: context.onBrandFill,
                  ),
                ),
              ),

              const SizedBox(width: 15),

              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr(
                        'it.day',
                        params: {
                          'n': day
                              .toString()
                              .padLeft(2, '0'),
                        },
                      ),
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                        color: context.appStatus.info,
                      ),
                    ),

                    if (date != null && date.isNotEmpty) ...[
                      const SizedBox(height: 4),

                      Text(
                        _formatDate(date, context),
                        style: TextStyle(
                          fontFamily: 'Manrope',
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: colors.textMuted,
                        ),
                      ),
                    ],

                    const SizedBox(height: 5),

                    Text(
                      title,
                      style: TextStyle(
                        fontFamily: 'Noto Serif',
                        fontSize: 21,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 24),

          if (activities.isEmpty)
            Text(
              context.tr('it.noActivities'),
              style: TextStyle(
                fontFamily: 'Manrope',
                fontSize: 13,
                color: colors.textMuted,
              ),
            ),

          ...activities.asMap().entries.map(
            (entry) {
              final index = entry.key;
              final activity = entry.value;

              return _buildActivity(
                context,
                activity,
                isLast: index == activities.length - 1,
              );
            },
          ),
        ],
      ),
    );
  }

  // ============================================================
  // ACTIVITY
  // ============================================================

  Widget _buildActivity(
    BuildContext context,
    _Activity activity, {
    required bool isLast,
  }) {
    final colors = context.triporaColors;

    return Padding(
      padding: EdgeInsets.only(
        bottom: isLast ? 0 : 20,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.surfaceInfo,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              activity.icon,
              size: 19,
              color: context.appStatus.info,
            ),
          ),

          const SizedBox(width: 13),

          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (activity.time.isNotEmpty)
                  Text(
                    activity.time,
                    style: TextStyle(
                      fontFamily: 'Manrope',
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      color: context.appStatus.info,
                    ),
                  ),

                if (activity.time.isNotEmpty)
                  const SizedBox(height: 3),

                Text(
                  activity.title,
                  style: TextStyle(
                    fontFamily: 'Manrope',
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),

                if (activity.description.isNotEmpty) ...[
                  const SizedBox(height: 5),

                  Text(
                    activity.description,
                    style: TextStyle(
                      fontFamily: 'Manrope',
                      fontSize: 13,
                      height: 1.55,
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // ACTION BUTTONS
  // ============================================================

  /// The saved trip's id, when the itinerary carries a valid one.
  int? get _editableTripId {
    final raw = trip['id'] ?? trip['tripId'];
    final id = raw is int ? raw : int.tryParse(raw?.toString() ?? '');
    return id != null && id > 0 ? id : null;
  }

  /// Edits the trip that was just generated, in place: the itinerary is
  /// replaced by Trip Details for this trip, which opens its existing edit
  /// sheet (`PATCH /api/trips/<id>`). It never goes back to the planner,
  /// which can only create a new trip.
  void _editTrip(BuildContext context) {
    final model = TripModel.fromJson(trip);
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => TripDetailsScreen(
          trip: model,
          openEditOnStart: true,
        ),
      ),
    );
  }

  Widget _buildActionButtons(BuildContext context) {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;
    // Without a saved trip id there is nothing to edit: no button.
    final canEdit = _editableTripId != null;

    return Column(
      children: [
        if (canEdit) ...[
        SizedBox(
          width: double.infinity,
          height: 52,
          child: OutlinedButton.icon(
            key: const Key('itinerary-edit-trip'),
            onPressed: () => _editTrip(context),
            icon: const Icon(
              Icons.edit_outlined,
              size: 18,
            ),
            label: Text(
              context.tr('it.editTrip'),
              style: const TextStyle(
                fontFamily: 'Manrope',
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: scheme.primary,
              side: BorderSide(
                color: colors.borderStrong,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ),

        const SizedBox(height: 12),
        ],

        SizedBox(
          width: double.infinity,
          height: 52,
          child: FilledButton.icon(
            onPressed: () {
              _openFlightSearch(context);
            },
            icon: const Icon(
              Icons.flight_outlined,
              size: 18,
            ),
            label: Text(
              context.tr('flights.search'),
              style: const TextStyle(
                fontFamily: 'Manrope',
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            style: FilledButton.styleFrom(
              backgroundColor: context.brandFill,
              foregroundColor: context.onBrandFill,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ),

        // add_2_calendar has no web support, so hide the button on web.
        if (!kIsWeb) ...[
          const SizedBox(height: 12),

          SizedBox(
            width: double.infinity,
            height: 52,
            child: OutlinedButton.icon(
              onPressed: () {
                _addToCalendar(context);
              },
              icon: const Icon(
                Icons.event_outlined,
                size: 18,
              ),
              label: Text(
                context.tr('it.addToCalendar'),
                style: const TextStyle(
                  fontFamily: 'Manrope',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: scheme.primary,
                side: BorderSide(
                  color: colors.borderStrong,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  // ============================================================
  // OPEN FLIGHT SEARCH
  // ============================================================

  void _openFlightSearch(BuildContext context) {
    // The stored destination, never the translated "Your Destination"
    // fallback, normalized to the city the flight lookup can resolve.
    final d = flightSearchDestination(trip['destination']);
    final origin = _stringValue(trip['origin']);

    // The generated trip is already persisted server-side by
    // POST /api/trips/generate (it returns a trip with an id), so
    // opening the existing Flight Search screen simply reuses that
    // saved trip's data as prefill.
    Navigator.pushNamed(
      context,
      AppRoutes.travelFlights,
      arguments: <String, dynamic>{
        if (origin.isNotEmpty) 'origin': origin,
        if (d.isNotEmpty) 'destination': d,
        'departDate': _dateIso(startDate),
        'returnDate': _dateIso(endDate),
        'passengers': travelers,
      },
    );
  }

  // ============================================================
  // ADD TO CALENDAR
  // ============================================================

  Future<void> _addToCalendar(BuildContext context) async {
    // Not supported on web (button is hidden there too).
    if (kIsWeb) return;

    final messenger = ScaffoldMessenger.of(context);
    // Resolve before the async gap below so the BuildContext is not used
    // after the await.
    final addedMessage = context.tr('it.calendarAdded');
    final errorMessage = context.tr('it.calendarError');

    try {
      final event = Event(
        title: context.tr(
          'it.tripTo',
          params: {
            'destination': destination(context),
          },
        ),
        description: budget.isNotEmpty
            ? context.tr(
                'it.budgetValue',
                params: {
                  'budget': _localizedBudget(context),
                },
              )
            : null,
        location: destination(context),
        startDate: startDate,
        endDate: endDate,
        allDay: true,
      );

      final added = await Add2Calendar.addEvent2Cal(event);

      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              added ? addedMessage : errorMessage,
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
    } catch (_) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              errorMessage,
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
    }
  }

  // ============================================================
  // DATE ISO
  // ============================================================

  String _dateIso(DateTime date) {
    return '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
  }

  // ============================================================
  // PARSE ACTIVITIES
  // ============================================================

  List<_Activity> _parseActivities(
    BuildContext context,
    dynamic activities,
  ) {
    final result = <_Activity>[];

    if (activities is! List) {
      return result;
    }

    for (final activity in activities) {
      if (activity is! Map) {
        continue;
      }

      final category = activity['category']?.toString();

      result.add(
        _Activity(
          icon: _getActivityIcon(category),
          time: _stringValue(
            activity['time'],
          ),
          title: _stringValue(
            activity['title'],
            context.tr('it.activityFallback'),
          ),
          description: _stringValue(
            activity['description'],
          ),
        ),
      );
    }

    return result;
  }
}

// ================================================================
// ACTIVITY MODEL
// ================================================================

class _Activity {
  final IconData icon;
  final String time;
  final String title;
  final String description;

  const _Activity({
    required this.icon,
    required this.time,
    required this.title,
    required this.description,
  });
}

/// The destination to prefill in flight search for a trip destination.
///
/// The backend's location lookup only matches a city or airport name; a
/// trailing ", Country" makes it fail (see
/// backend/services/travelpayouts_service.py, resolve_city_to_iata). So:
/// 1. a catalogue destination ("Rio de Janeiro, Brazil") gives its city;
/// 2. other text with a comma gives the trimmed text before the first
///    comma;
/// 3. text without a comma is kept as is (trimmed);
/// 4. null, empty or whitespace-only gives '' (no prefill is sent).
String flightSearchDestination(Object? rawDestination) {
  final text = (rawDestination ?? '').toString().trim();
  if (text.isEmpty) return '';

  final lower = text.toLowerCase();
  for (final destination in destinations) {
    if (destination.fullName.toLowerCase() == lower) {
      return destination.city;
    }
  }

  final comma = text.indexOf(',');
  if (comma < 0) return text;
  return text.substring(0, comma).trim();
}
