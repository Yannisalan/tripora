import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../core/auth/login_gate.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/design/glass/glass_surface.dart';
import '../../core/design/glass/glass_tokens.dart';
import '../../core/utils/logger.dart';
import '../../core/network/ai_error.dart';
import '../../core/preferences/app_preferences.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/trip_dates.dart';
import '../../models/trip_model.dart';
import '../../services/trip_service.dart';
import '../../widgets/shimmer_loader.dart';
import '../trip_details.dart';

class TripsScreen extends StatefulWidget {
  const TripsScreen({super.key});

  @override
  State<TripsScreen> createState() => _TripsScreenState();
}

class _TripsScreenState extends State<TripsScreen> {
  final TripService _tripService = TripService();

  List<TripModel> _trips = [];

  bool _isLoading = true;

  /// Trips removed from the screen whose deletion the backend has not
  /// confirmed yet. Hidden from any list that loads meanwhile.
  final Set<int> _deletingTripIds = {};

  String? _errorMessage;

  /// Latest load started; an older load's answer is ignored.
  int _loadSeq = 0;

  /// A load that reports its result on screen (skeleton, error) is running.
  bool _visibleLoad = false;

  @override
  void initState() {
    super.initState();
    _loadTrips();
    // Phase 4 / M2: a trip created, edited, regenerated, swapped or
    // deleted anywhere (or a write with an unknown outcome) reloads this
    // list quietly. Tab switches alone never reload.
    TripService.tripChanges.addListener(_onTripsChanged);
  }

  @override
  void dispose() {
    TripService.tripChanges.removeListener(_onTripsChanged);
    super.dispose();
  }

  void _onTripsChanged() {
    if (!mounted) return;
    _loadTrips(quiet: true);
  }

  // ---------------------------------------------------------------------------
  // Data
  // ---------------------------------------------------------------------------

  /// Loads the trip list. A [quiet] load (after a trip change elsewhere)
  /// keeps the current list on screen, with no skeleton, and keeps it if
  /// the reload fails or only offline data is available. If a visible load
  /// is still running, a quiet load takes over its role and stays visible.
  /// The first load shows the trips saved on this device until the backend
  /// answers.
  Future<void> _loadTrips({bool quiet = false}) async {
    if (!mounted) return;

    final seq = ++_loadSeq;
    final silent = quiet && !_visibleLoad;

    if (!silent) {
      _visibleLoad = true;
      if (_trips.isEmpty) _showCachedTrips(seq);
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      final trips = await _tripService.getTrips();

      if (!mounted || seq != _loadSeq) return;

      // Offline fallback data can be older than what is on screen.
      if (silent && TripService.isOffline) return;

      setState(() {
        _trips = _withoutDeleting(trips);
        _visibleLoad = false;
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (error) {
      appLog('TRIPS SCREEN ERROR: $error');

      if (!mounted || seq != _loadSeq || silent) return;

      setState(() {
        _visibleLoad = false;
        _isLoading = false;
        _errorMessage = _extractErrorMessage(error);
      });
    }
  }

  /// Replaces the skeleton with the saved trips while load [seq] is running.
  Future<void> _showCachedTrips(int seq) async {
    final cached = _withoutDeleting(await _tripService.cachedTrips());
    if (!mounted || seq != _loadSeq || !_isLoading || cached.isEmpty) return;
    setState(() {
      _trips = cached;
      _isLoading = false;
    });
  }

  List<TripModel> _withoutDeleting(List<TripModel> trips) =>
      trips.where((trip) => !_deletingTripIds.contains(trip.id)).toList();

  String _extractErrorMessage(Object error) {
    final message = error.toString();

    if (message.startsWith('Exception: ')) {
      return message.replaceFirst('Exception: ', '');
    }

    return message;
  }

  bool get _isAuthError {
    final message = _errorMessage?.toLowerCase() ?? '';

    return message.contains('not logged in') ||
        message.contains('session has expired') ||
        message.contains('log in');
  }

  // ---------------------------------------------------------------------------
  // Trip actions
  // ---------------------------------------------------------------------------

  Future<void> _deleteTrip(TripModel trip) async {
    if (TripService.isOffline) {
      return;
    }

    final tripId = trip.id;

    if (tripId == null) {
      _showMessage(
        context.tr('trips.deleteUnable'),
        isError: true,
      );
      return;
    }

    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = dialogContext.triporaColors;

        return AlertDialog(
          scrollable: true,
          backgroundColor: colors.surface,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Text(
            dialogContext.tr('trips.deleteTitle'),
            style: GoogleFonts.notoSerif(
              fontSize: 22,
              fontWeight: FontWeight.w600,
              color: dialogContext.headingColor,
            ),
          ),
          content: Text(
            dialogContext.tr(
              'trips.deleteConfirmation',
              params: {
                'destination': trip.destination,
              },
            ),
            style: TextStyle(
              fontSize: 14,
              height: 1.5,
              color: colors.textSecondary,
            ),
          ),
          actionsPadding: const EdgeInsets.fromLTRB(
            20,
            0,
            20,
            16,
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(dialogContext).pop(false);
              },
              style: TextButton.styleFrom(
                foregroundColor: dialogContext.headingColor,
              ),
              child: Text(
                dialogContext.tr('trips.cancel'),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.red.shade700,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: () {
                Navigator.of(dialogContext).pop(true);
              },
              child: Text(
                dialogContext.tr('trips.delete'),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        );
      },
    );

    if (shouldDelete != true || !mounted) {
      return;
    }

    // Already being deleted (the dialog was opened twice).
    if (!_deletingTripIds.add(tripId)) return;

    // Optimistic: the card goes now, and comes back if the backend refuses.
    final index = _trips.indexWhere((item) => item.id == tripId);
    setState(() => _trips = _withoutDeleting(_trips));

    try {
      await _tripService.deleteTrip(tripId);

      _deletingTripIds.remove(tripId);
      if (!mounted) return;

      // A list requested before the deletion must not bring the card back.
      setState(() => _trips.removeWhere((item) => item.id == tripId));

      _showMessage(
        context.tr('trips.deleted'),
      );
    } catch (error) {
      appLog('DELETE TRIP ERROR: $error');

      _deletingTripIds.remove(tripId);
      if (!mounted) return;

      if (index >= 0 && !_trips.any((item) => item.id == tripId)) {
        setState(
          () => _trips.insert(index.clamp(0, _trips.length), trip),
        );
      }

      _showMessage(
        isNetworkFailure(error)
            ? context.aiErrorMessage(error)
            : _extractErrorMessage(error),
        isError: true,
      );

      // The backend may know better (deleted on another device, or the
      // answer was lost): show what it has.
      _loadTrips(quiet: true);
    }
  }

  void _showMessage(
    String message, {
    bool isError = false,
  }) {
    if (!mounted) return;

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
          backgroundColor: isError
              ? context.appStatus.error
              : Theme.of(context).colorScheme.primary,
        ),
      );
  }

  Future<void> _openTrip(TripModel trip) async {
    if (!mounted) return;

    HapticFeedback.lightImpact();

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TripDetailsScreen(trip: trip),
      ),
    );

    if (!mounted) return;

    // The list stays on screen while it is refreshed.
    _loadTrips(quiet: true);
  }

  void _openPlanner() {
    if (!mounted) return;

    HapticFeedback.lightImpact();

    Navigator.pushNamed(
      context,
      '/planner',
    );
  }

  // ---------------------------------------------------------------------------
  // Formatting
  // ---------------------------------------------------------------------------

  String _formatDate(DateTime date) {
    const months = [
      'jan',
      'feb',
      'mar',
      'apr',
      'may',
      'jun',
      'jul',
      'aug',
      'sep',
      'oct',
      'nov',
      'dec',
    ];

    final month = context.tr(
      'date.monthShort.${months[date.month - 1]}',
    );

    return '$month ${date.day}, ${date.year}';
  }

  // ---------------------------------------------------------------------------
  // Trip status
  // ---------------------------------------------------------------------------

  ({
    String label,
    IconData icon,
    Color color,
  }) _tripStatus(TripModel trip) {
    final colors = context.triporaColors;

    // Compare calendar days, not instants: a trip starting tomorrow is
    // "tomorrow" all day today. (Previously the days-until-departure value
    // was fed into the trip COUNT string "{n} upcoming trips", which made a
    // trip 58 days away read "58 upcoming trips".)
    final today = TripDates.today();
    final start = TripDates.calendarDate(trip.startDate);
    final end = TripDates.calendarDate(trip.endDate);

    if (today.isBefore(start)) {
      final daysUntil = TripDates.daysBetween(today, start);

      final label = daysUntil == 1
          ? context.tr('trips.startsTomorrow')
          : context.tr(
              'trips.startsInDays',
              params: {'n': daysUntil.toString()},
            );

      return (
        label: label,
        icon: Icons.event_outlined,
        color: context.appStatus.info,
      );
    }

    if (today == start) {
      return (
        label: context.tr('trips.startingToday'),
        icon: Icons.event_outlined,
        color: context.appStatus.info,
      );
    }

    if (today.isAfter(end)) {
      return (
        label: context.tr('trips.completed'),
        icon: Icons.check_circle_outline,
        color: colors.textMuted,
      );
    }

    return (
      label: context.tr('trips.inProgress'),
      icon: Icons.flight_takeoff_rounded,
      color: context.appStatus.success,
    );
  }

  Widget _statusPill(TripModel trip) {
    final status = _tripStatus(trip);

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 10,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: status.color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: status.color.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            status.icon,
            size: 13,
            color: status.color,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              status.label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: status.color,
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.1,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Main build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppPreferences.instance,
      builder: (context, _) {
        return _buildScaffold(context);
      },
    );
  }

  Widget _buildScaffold(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: _buildAppBar(context),
      body: _buildBody(context),
    );
  }

  PreferredSizeWidget _buildAppBar(
    BuildContext context,
  ) {
    return AppBar(
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      titleSpacing: 20,
      title: Text(
        context.tr('trips.title'),
        style: GoogleFonts.manrope(
          color: context.headingColor,
          fontSize: 20,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.4,
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    if (_isLoading) {
      return const TripsScreenShimmer();
    }

    if (_errorMessage != null) {
      return _buildErrorState(context);
    }

    if (_trips.isEmpty) {
      return _buildEmptyState(context);
    }

    return RefreshIndicator(
      color: scheme.primary,
      backgroundColor: colors.surface,
      onRefresh: _loadTrips,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;

          final layout = TriporaBreakpoints.sizeFor(width);
          final isMobile = layout == TriporaLayoutSize.compact;
          final isTablet = layout == TriporaLayoutSize.medium;

          final horizontalPadding = isMobile
              ? 16.0
              : isTablet
                  ? 24.0
                  : 40.0;

          const maxContentWidth = 1280.0;

          return ListView(
            physics:
                const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.only(
              left: horizontalPadding,
              right: horizontalPadding,
              top: isMobile ? 24 : 36,
              bottom: (isMobile ? 24 : 36) +
                    GlassNavMetrics.bottomClearance(context),
            ),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: maxContentWidth,
                  ),
                  child: Column(
                    crossAxisAlignment:
                        CrossAxisAlignment.start,
                    children: [
                      if (TripService.isOffline) ...[
                        _buildOfflineBanner(context),
                        SizedBox(
                          height: isMobile ? 20 : 28,
                        ),
                      ],
                      _buildIntro(
                        context,
                        isMobile,
                      ),
                      SizedBox(
                        height: isMobile ? 28 : 36,
                      ),
                      _buildTripsGrid(
                        isMobile,
                        isTablet,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Offline banner
  // ---------------------------------------------------------------------------

  Widget _buildOfflineBanner(
    BuildContext context,
  ) {
    final colors = context.triporaColors;

    return GlassSurface(
      variant: GlassVariant.card,
      width: double.infinity,
      borderRadius: BorderRadius.circular(GlassRadius.md),
      padding: const EdgeInsets.symmetric(
        horizontal: 16,
        vertical: 14,
      ),
      child: Row(
        children: [
          Icon(
            Icons.cloud_off_outlined,
            size: 20,
            color: context.appStatus.info,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment:
                  CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('common.offline'),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: context.headingColor,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  context.tr('trips.offlineBanner'),
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: colors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Intro
  // ---------------------------------------------------------------------------

  Widget _buildIntro(
    BuildContext context,
    bool isMobile,
  ) {
    final colors = context.triporaColors;

    // Pass the number under both names so the {n} / {count}
    // placeholder in the translation is always replaced.
    final journeyText = _trips.length == 1
        ? context.tr('trips.journeyOne', params: {'n': '1'})
        : context.tr(
            'trips.journeyMany',
            params: {
              'n': _trips.length.toString(),
              'count': _trips.length.toString(),
            },
          );

    return GlassSurface(
      variant: GlassVariant.card,
      width: double.infinity,
      borderRadius: BorderRadius.circular(GlassRadius.lg),
      padding: EdgeInsets.all(
        isMobile ? 24 : 32,
      ),
      child: Column(
        crossAxisAlignment:
            CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 7,
            ),
            decoration: BoxDecoration(
              color: colors.surfaceSecondary,
              borderRadius:
                  BorderRadius.circular(999),
              border: Border.all(
                color: colors.border,
              ),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.luggage_outlined,
                    size: 14,
                    color: context.appStatus.info,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    context.tr(
                      'trips.journeysBadge',
                    ),
                    style: TextStyle(
                      color: context.headingColor,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                    ),
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 20),

          Text(
            context.tr('trips.archiveTitle'),
            style: GoogleFonts.notoSerif(
              color: context.headingColor,
              fontSize: isMobile ? 32 : 40,
              height: 1.08,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.8,
            ),
          ),

          const SizedBox(height: 12),

          Text(
            journeyText,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 15,
              height: 1.5,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Trips grid
  // ---------------------------------------------------------------------------

  Widget _buildTripsGrid(
    bool isMobile,
    bool isTablet,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // One column until the cards have room for their metric rows:
        // below ~700 px of content (viewports under 768 px) two columns
        // squeezed names onto two lines and stacked every metric.
        final columns = isMobile || constraints.maxWidth < 700
            ? 1
            : isTablet
                ? 2
                : 3;
        final cardWidth =
            (constraints.maxWidth - 16 * (columns - 1)) / columns;

        return Wrap(
          spacing: 16,
          runSpacing: 16,
          children: _trips.map((trip) {
            return SizedBox(
              width: cardWidth,
              child: _buildTripCard(trip),
            );
          }).toList(),
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Error state
  // ---------------------------------------------------------------------------

  Widget _buildErrorState(
    BuildContext context,
  ) {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    final authError = _isAuthError;

    final errorText =
        _errorMessage?.toLowerCase() ?? '';

    final description = authError
        ? context.tr('trips.sessionExpired')
        : errorText.contains('connection')
            ? context.tr('trips.connectionError')
            : context.tr('trips.genericError');

    return RefreshIndicator(
      color: scheme.primary,
      backgroundColor: colors.surface,
      onRefresh: _loadTrips,
      child: ListView(
        physics:
            const AlwaysScrollableScrollPhysics(),
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              minHeight:
                  MediaQuery.sizeOf(context).height *
                      0.72,
            ),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: ConstrainedBox(
                  constraints:
                      const BoxConstraints(
                    maxWidth: 500,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment:
                        MainAxisAlignment.center,
                    children: [
                      _statusIcon(
                        authError
                            ? Icons.lock_outline_rounded
                            : Icons.cloud_off_outlined,
                        authError
                            ? context.appStatus.info
                            : context.appStatus.error,
                      ),

                      const SizedBox(height: 24),

                      Text(
                        authError
                            ? context.tr(
                                'trips.signInRequired',
                              )
                            : context.tr(
                                'trips.loadError',
                              ),
                        textAlign: TextAlign.center,
                        style:
                            GoogleFonts.notoSerif(
                          fontSize: 28,
                          fontWeight:
                              FontWeight.w600,
                          color: context.headingColor,
                        ),
                      ),

                      const SizedBox(height: 12),

                      Text(
                        description,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.6,
                          color: colors.textMuted,
                        ),
                      ),

                      const SizedBox(height: 28),

                      _primaryButton(
                        label: authError
                            ? context.tr(
                                'trips.signIn',
                              )
                            : context.tr(
                                'trips.tryAgain',
                              ),
                        icon: authError
                            ? Icons.login_outlined
                            : Icons.refresh_outlined,
                        onPressed: authError
                            ? () {
                                // Send guests to Login and return them to
                                // the My Trips tab afterwards.
                                LoginGate.openTab(
                                  context,
                                  tabIndex: LoginGate.tripsTab,
                                );
                              }
                            : _loadTrips,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Empty state
  // ---------------------------------------------------------------------------

  Widget _buildEmptyState(
    BuildContext context,
  ) {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    return RefreshIndicator(
      color: scheme.primary,
      backgroundColor: colors.surface,
      onRefresh: _loadTrips,
      child: ListView(
        physics:
            const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height:
                MediaQuery.of(context).size.height *
                    0.72,
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: ConstrainedBox(
                  constraints:
                      const BoxConstraints(
                    maxWidth: 560,
                  ),
                  child: GlassSurface(
                    variant: GlassVariant.card,
                    borderRadius:
                        BorderRadius.circular(GlassRadius.lg),
                    padding:
                        const EdgeInsets.all(32),
                    child: Column(
                      mainAxisAlignment:
                          MainAxisAlignment.center,
                      children: [
                        Container(
                          width: 76,
                          height: 76,
                          decoration: BoxDecoration(
                            color: context.brandFill,
                            borderRadius:
                                BorderRadius.circular(
                              20,
                            ),
                          ),
                          child: Icon(
                            Icons
                                .flight_takeoff_outlined,
                            size: 34,
                            color: context.onBrandFill,
                          ),
                        ),

                        const SizedBox(height: 26),

                        Text(
                          context.tr(
                            'trips.emptyTitle',
                          ),
                          textAlign:
                              TextAlign.center,
                          style:
                              GoogleFonts.notoSerif(
                            fontSize: 28,
                            height: 1.15,
                            fontWeight:
                                FontWeight.w600,
                            color: context.headingColor,
                          ),
                        ),

                        const SizedBox(height: 12),

                        Text(
                          context.tr(
                            'trips.emptyDescription',
                          ),
                          textAlign:
                              TextAlign.center,
                          style: TextStyle(
                            fontSize: 14,
                            height: 1.6,
                            color: colors.textMuted,
                          ),
                        ),

                        const SizedBox(height: 28),

                        _primaryButton(
                          label: context.tr(
                            'trips.planTrip',
                          ),
                          icon:
                              Icons.add_rounded,
                          onPressed:
                              _openPlanner,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Trip card
  // ---------------------------------------------------------------------------

  Widget _buildTripCard(
    TripModel trip,
  ) {
    final colors = context.triporaColors;

    return GlassSurface(
      variant: GlassVariant.card,
      borderRadius:
          BorderRadius.circular(GlassRadius.md),
      padding:
          const EdgeInsets.all(20),
      onTap: () => _openTrip(trip),
      child: Column(
            crossAxisAlignment:
                CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment:
                    CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration:
                        BoxDecoration(
                      color: context.brandFill,
                      borderRadius:
                          BorderRadius.circular(
                        12,
                      ),
                    ),
                    child: Icon(
                      Icons.location_on_outlined,
                      color: context.onBrandFill,
                      size: 21,
                    ),
                  ),

                  const SizedBox(width: 14),

                  Expanded(
                    child: Column(
                      crossAxisAlignment:
                          CrossAxisAlignment
                              .start,
                      children: [
                        Text(
                          context.tr(
                            'trips.destination',
                          ),
                          style:
                              TextStyle(
                            fontSize: 9,
                            fontWeight:
                                FontWeight.w800,
                            letterSpacing: 1.1,
                            color: colors.textMuted,
                          ),
                        ),

                        const SizedBox(
                          height: 5,
                        ),

                        Text(
                          trip.destination,
                          maxLines: 2,
                          overflow:
                              TextOverflow.ellipsis,
                          style:
                              GoogleFonts.notoSerif(
                            fontSize: 22,
                            height: 1.2,
                            fontWeight:
                                FontWeight.w600,
                            color:
                                context.headingColor,
                            letterSpacing:
                                -0.3,
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(width: 8),

                  PopupMenuButton<String>(
                      tooltip: context.tr(
                        'trips.options',
                      ),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        color: colors.textMuted,
                      ),
                      onSelected: (value) {
                        switch (value) {
                          case 'view':
                            _openTrip(trip);
                            break;
                          case 'delete':
                            _deleteTrip(trip);
                            break;
                        }
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: 'view',
                          child: Row(
                            children: [
                              const Icon(
                                Icons
                                    .visibility_outlined,
                              ),
                              const SizedBox(
                                width: 12,
                              ),
                              Text(
                                context.tr(
                                  'trips.view',
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (!TripService.isOffline)
                          PopupMenuItem(
                            value: 'delete',
                          child: Row(
                            children: [
                              const Icon(
                                Icons
                                    .delete_outline,
                              ),
                              const SizedBox(
                                width: 12,
                              ),
                              Text(
                                context.tr(
                                  'trips.delete',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                ],
              ),

              const SizedBox(height: 18),

              Row(
                children: [
                  Flexible(child: _statusPill(trip)),
                ],
              ),

              const SizedBox(height: 20),

              Divider(
                height: 1,
                color: colors.border,
              ),

              const SizedBox(height: 18),

              Wrap(
                spacing: 22,
                runSpacing: 14,
                children: [
                  _metric(
                    Icons.calendar_today_outlined,
                    context.tr('trips.dates'),
                    '${_formatDate(trip.startDate)} – '
                        '${_formatDate(trip.endDate)}',
                  ),
                  _metric(
                    Icons.people_outline,
                    // Column label (the count is the value below it);
                    // 'trips.travelers' is the "{n} travelers" phrase.
                    context.tr('details.travelers'),
                    '${trip.travelers}',
                  ),
                  _metric(
                    Icons
                        .account_balance_wallet_outlined,
                    context.tr('trips.budget'),
                    trip.budget,
                  ),
                  _metric(
                    Icons.explore_outlined,
                    context.tr('trips.style'),
                    trip.travelStyle,
                  ),
                ],
              ),

              const SizedBox(height: 20),

              Divider(
                height: 1,
                color: colors.border,
              ),

              const SizedBox(height: 16),

              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: context.brandFill,
                      borderRadius:
                          BorderRadius.circular(
                        999,
                      ),
                    ),
                    child: Text(
                      // The phrase carries the number ("8 days"); it
                      // was previously prefixed a second time, giving
                      // "8 {n} days".
                      trip.numberOfDays == 1
                          ? context.tr('details.dayCount', params: {'n': '1'})
                          : context.tr(
                              'trips.days',
                              params: {'n': '${trip.numberOfDays}'},
                            ),
                      style:
                          TextStyle(
                        color: context.onBrandFill,
                        fontSize: 10,
                        fontWeight:
                            FontWeight.w800,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),

                  const SizedBox(width: 12),

                  Expanded(
                    child: Text(
                      context.tr(
                        'trips.savedItinerary',
                      ),
                      style:
                          TextStyle(
                        fontSize: 9,
                        fontWeight:
                            FontWeight.w800,
                        letterSpacing: 1,
                        color: colors.textMuted,
                      ),
                    ),
                  ),

                  Icon(
                    Icons.arrow_outward_rounded,
                    size: 18,
                    color: colors.textMuted,
                  ),
                ],
              ),
            ],
          ),
    );
  }

  // ---------------------------------------------------------------------------
  // Metric
  // ---------------------------------------------------------------------------

  Widget _metric(
    IconData icon,
    String label,
    String value,
  ) {
    final colors = context.triporaColors;

    return ConstrainedBox(
      constraints:
          const BoxConstraints(
        minWidth: 130,
      ),
      child: Row(
        mainAxisSize:
            MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 16,
            color: colors.textMuted,
          ),

          const SizedBox(width: 8),

          // Flexible: on a narrow card the metric wraps inside its slot
          // instead of overflowing it.
          Flexible(
            child: Column(
            crossAxisAlignment:
                CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style:
                    TextStyle(
                  fontSize: 9,
                  fontWeight:
                      FontWeight.w800,
                  letterSpacing: 1,
                  color: colors.textMuted,
                ),
              ),

              const SizedBox(height: 3),

              Text(
                value,
                maxLines: 2,
                overflow:
                    TextOverflow.ellipsis,
                style:
                    TextStyle(
                  fontSize: 13,
                  fontWeight:
                      FontWeight.w600,
                  color: context.headingColor,
                ),
              ),
            ],
          ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Status icon
  // ---------------------------------------------------------------------------

  Widget _statusIcon(
    IconData icon,
    Color color,
  ) {
    return Container(
      width: 76,
      height: 76,
      decoration: BoxDecoration(
        color: color.withValues(
          alpha: 0.08,
        ),
        shape: BoxShape.circle,
        border: Border.all(
          color: color.withValues(
            alpha: 0.15,
          ),
        ),
      ),
      child: Icon(
        icon,
        size: 34,
        color: color,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Primary button
  // ---------------------------------------------------------------------------

  Widget _primaryButton({
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      height: 48,
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(
          icon,
          size: 17,
        ),
        label: Text(label),
        style: ElevatedButton.styleFrom(
          backgroundColor: context.brandFill,
          foregroundColor: context.onBrandFill,
          elevation: 0,
          padding:
              const EdgeInsets.symmetric(
            horizontal: 22,
          ),
          shape:
              RoundedRectangleBorder(
            borderRadius:
                BorderRadius.circular(8),
          ),
          textStyle:
              const TextStyle(
            fontSize: 13,
            fontWeight:
                FontWeight.w700,
            letterSpacing: 0.1,
          ),
        ),
      ),
    );
  }
}