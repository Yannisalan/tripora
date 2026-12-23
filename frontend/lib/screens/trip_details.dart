import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/design/glass/glass_background.dart';
import '../../core/preferences/app_preferences.dart';
import '../../core/utils/logger.dart';
import '../../core/theme/app_theme.dart';
import '../../models/trip_model.dart';
import '../../services/trip_service.dart';
import '../../widgets/shimmer_loader.dart';
import 'expenses/expense_tracker_screen.dart';
import 'planner/planner_screen.dart' show ensureAiConsent;
import 'weather/trip_weather_screen.dart';
import '../widgets/adaptive_grid.dart';
import '../core/design/glass/glass_tokens.dart';
import '../core/utils/trip_dates.dart';
import '../core/network/ai_error.dart';
import '../core/l10n/ai_recovery_strings.dart';
import '../core/l10n/ai_loading_strings.dart';
import '../widgets/ai_loading.dart';
import '../widgets/status_message.dart';
import '../core/l10n/ai_presentation_strings.dart';
import '../core/utils/itinerary_integrity.dart';

class TripDetailsScreen extends StatefulWidget {
  final TripModel trip;

  /// Opens the existing edit sheet once, right after the first frame. Used
  /// by the itinerary screen's "Edit trip"; every other entry point leaves
  /// it off, so ordinary visits are unchanged.
  final bool openEditOnStart;

  const TripDetailsScreen({
    super.key,
    required this.trip,
    this.openEditOnStart = false,
  });

  @override
  State<TripDetailsScreen> createState() => _TripDetailsScreenState();
}

class _TripDetailsScreenState extends State<TripDetailsScreen> {
  final TripService _tripService = TripService();

  late TripModel _trip;

  bool _isLoading = false;
  bool _isSaving = false;
  bool _isRegenerating = false;

  String? _swappingKey;

  String? _errorMessage;

  /// Bumped every time an AI mutation (regenerate, swap, edit) applies its
  /// returned trip. A trip load that started before the bump carries older
  /// data and is dropped instead of overwriting the newer trip.
  int _tripRevision = 0;

  /// The last AI operation that failed and can be retried from the banner.
  /// Cleared when it is retried, dismissed or succeeds.
  _FailedAiOperation? _failedOperation;

  /// Values entered in the edit sheet that have not been saved yet. Kept
  /// after a failed save so nothing has to be typed again; cleared after a
  /// successful save or an intentional dismissal.
  _EditDraft? _editDraft;

  /// True while the edit sheet is on screen.
  bool _editSheetOpen = false;

  /// True while the save in flight changed the dates, so the backend is
  /// rebuilding the itinerary with the AI (not an ordinary save).
  bool _saveUsesAi = false;

  /// One AI mutation at a time on this trip: regenerate, swap and edit each
  /// replace the whole trip, so running two could let the older response
  /// overwrite the newer one. Scoped to this screen only.
  bool get _isMutating =>
      _isSaving ||
      _isRegenerating ||
      _swappingKey != null ||
      _isSavingBudget;

  /// A budget set in the expense tracker is still being saved. Every trip
  /// save sends the whole trip, so none may start meanwhile.
  bool _isSavingBudget = false;

  Future<void> _trackBudgetSave(Future<BudgetChange?> save) async {
    setState(() => _isSavingBudget = true);
    final saved = await save;
    if (!mounted) return;

    setState(() {
      _isSavingBudget = false;
      // Otherwise the next edit would send the old budget back.
      if (saved != null) {
        _applyMutationResult(_trip.withBudget(saved.budget));
      }
    });

    // Unknown whether it was saved: read what the backend has.
    if (saved == null) await _loadTripDetails();
  }

  /// What part of the current itinerary cannot be displayed (structure
  /// only; never inferred from the dates).
  ItineraryIntegrity get _itineraryIntegrity =>
      ItineraryIntegrity.inspect(_trip.itinerary);

  /// Applies a trip returned by an AI mutation. Call inside setState.
  void _applyMutationResult(TripModel trip) {
    _trip = trip;
    _tripRevision++;
  }

  static const List<String> _availableInterests = [
    'Culture',
    'Food',
    'Nature',
    'Adventure',
    'Shopping',
    'Nightlife',
    'Relaxation',
  ];

  @override
  void initState() {
    super.initState();

    _trip = widget.trip;
    _loadTripDetails();

    // initState runs once per screen, so the sheet opens at most once and
    // never again on rebuilds. Same sheet, locks and recovery as the Edit
    // button.
    if (widget.openEditOnStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showEditTripSheet();
      });
    }
  }

  Future<void> _loadTripDetails() async {
    final tripId = widget.trip.id;

    if (tripId == null) {
      return;
    }

    if (!mounted) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    // An AI mutation that lands while this load is in flight is newer than
    // what this load returns.
    final revision = _tripRevision;

    try {
      final freshTrip = await _tripService.getTrip(tripId);

      if (!mounted) return;

      if (revision != _tripRevision) {
        setState(() => _isLoading = false);
        return;
      }

      setState(() {
        _trip = freshTrip;
        _isLoading = false;
      });
    } catch (error) {
      appLog('TRIP DETAILS ERROR: $error');

      if (!mounted) return;

      if (revision != _tripRevision) {
        setState(() => _isLoading = false);
        return;
      }

      setState(() {
        _isLoading = false;
        _errorMessage = _extractErrorMessage(error);
      });
    }
  }

  String _extractErrorMessage(Object error) {
    // AI calls (regenerate, swap, date edits) and any network failure or
    // timeout get the central localized message; raw text can contain the
    // API URL.
    if (classifyAiError(error) != AiErrorKind.unexpected ||
        error is AiRequestException) {
      return context.aiErrorMessage(error);
    }

    // Non-AI trip loading keeps its hand-written service messages
    // ("Trip not found." etc.); anything else gets the safe fallback.
    final message = error.toString();

    if (message.startsWith('Exception: ')) {
      return message.replaceFirst('Exception: ', '');
    }

    return context.aiErrorMessage(error);
  }

  /// "1 day" / "8 days": the translated phrase carries the number.
  String _durationText() {
    final n = _trip.numberOfDays;
    return n == 1
        ? context.tr('details.dayCount', params: {'n': '1'})
        : context.tr('details.days', params: {'n': '$n'});
  }

  String _formatDate(DateTime date) {
    final locale = Localizations.localeOf(context).toLanguageTag();

    return DateFormat(
      'MMM d, yyyy',
      locale,
    ).format(date);
  }

  String _getString(Map<String, dynamic> data, String key) {
    final value = data[key];

    if (value == null) {
      return '';
    }

    return value.toString();
  }

  int? _getInt(Map<String, dynamic> data, String key) {
    final value = data[key];

    if (value is int) {
      return value;
    }

    return int.tryParse(value?.toString() ?? '');
  }

  String _interestLabel(String interest) {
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

  String _budgetLabel(String budget) {
    switch (budget.toLowerCase()) {
      case 'budget':
        return context.tr('planner.budget');
      case 'moderate':
        return context.tr('planner.moderate');
      case 'luxury':
        return context.tr('planner.luxury');
      default:
        return budget;
    }
  }

  String _travelStyleLabel(String style) {
    switch (style.toLowerCase()) {
      case 'relaxed':
        return context.tr('planner.relaxed');
      case 'balanced':
        return context.tr('planner.balanced');
      case 'packed':
        return context.tr('planner.packed');
      default:
        return style;
    }
  }

  // Trip progress based on the actual trip dates.
  //
  // Before the trip starts -> 0%
  // First day -> 0%
  // During the trip -> proportional progress
  // Last day -> 100%
  // After the trip -> 100%
  double _getTripProgress() {
    // Local calendar days, DST-safe (shared with Home and My Trips).
    final today = TripDates.today();
    final start = TripDates.calendarDate(_trip.startDate);
    final end = TripDates.calendarDate(_trip.endDate);

    if (today.isBefore(start)) {
      return 0.0;
    }

    if (!today.isBefore(end)) {
      return 1.0;
    }

    final totalTravelDays = TripDates.daysBetween(start, end);

    if (totalTravelDays <= 0) {
      return 1.0;
    }

    final elapsedDays = TripDates.daysBetween(start, today);

    return (elapsedDays / totalTravelDays).clamp(0.0, 1.0);
  }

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
    return GlassBackground(
      child: Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 8,
        title: Text(
          context.tr('details.title'),
          style: TextStyle(
            fontFamily: 'Noto Serif',
            fontSize: 22,
            fontWeight: FontWeight.w600,
            color: context.headingColor,
          ),
        ),
        actions: [
          if (!_isLoading && _errorMessage == null)
            IconButton(
              key: const Key('trip-action-edit'),
              tooltip: _isMutating
                  ? context.trRecovery('recovery.updateInProgress')
                  : context.tr('details.editTrip'),
              icon: const Icon(Icons.edit_outlined),
              onPressed: _isMutating || TripService.isOffline
                  ? null
                  : _showEditTripSheet,
            ),
          if (!_isLoading && _errorMessage == null)
            IconButton(
              key: const Key('trip-action-regenerate'),
              tooltip: _isMutating
                  ? context.trRecovery('recovery.updateInProgress')
                  : context.tr('details.regenerateItinerary'),
              icon: const Icon(Icons.auto_awesome_outlined),
              color: context.appStatus.info,
              onPressed: _isMutating || TripService.isOffline
                  ? null
                  : _regenerateItinerary,
            ),
          if (!_isLoading && _errorMessage == null)
            IconButton(
              tooltip: context.tr('common.refresh'),
              icon: const Icon(Icons.refresh_outlined),
              onPressed: _loadTripDetails,
            ),
          const SizedBox(width: 6),
        ],
      ),
      body: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    if (_isLoading && _trip.destination.isEmpty) {
      return const TripDetailsShimmer();
    }

    if (_errorMessage != null && _trip.destination.isEmpty) {
      return _buildErrorState();
    }

    return Stack(
      children: [
        RefreshIndicator(
          color: scheme.primary,
          onRefresh: _loadTripDetails,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 40),
            children: [
              if (TripService.isOffline) ...[
                _buildOfflineBanner(),
                const SizedBox(height: 14),
              ],
              _buildHeroSection(),
              LayoutBuilder(
                builder: (context, constraints) {
                  final layout =
                      TriporaBreakpoints.sizeFor(constraints.maxWidth);
                  final horizontalPadding =
                      layout == TriporaLayoutSize.expanded
                          ? 40.0
                          : layout == TriporaLayoutSize.medium
                              ? 24.0
                              : 16.0;

                  final maxWidth = constraints.maxWidth > 1280
                      ? 1100.0
                      : double.infinity;

                  return Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: maxWidth,
                      ),
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          horizontalPadding,
                          24,
                          horizontalPadding,
                          0,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_errorMessage != null) ...[
                              _buildInlineErrorBanner(),
                              const SizedBox(height: 18),
                            ],
                            if (_failedOperation != null) ...[
                              _buildAiFailureBanner(),
                              const SizedBox(height: 18),
                            ],
                            _buildTripOverview(),
                            const SizedBox(height: 24),
                            _buildStatsRow(),
                            const SizedBox(height: 24),
                            _buildCommandDeck(),
                            const SizedBox(height: 24),
                            _buildEstimatedCost(),
                            if (_trip.estimatedCost != null &&
                                _trip.estimatedCost!.isNotEmpty)
                              const SizedBox(height: 24),
                            _buildInterests(),
                            if (_trip.interests.isNotEmpty)
                              const SizedBox(height: 32),
                            _buildItineraryHeader(),
                            const SizedBox(height: 18),
                            if (_itineraryIntegrity.hasProblems) ...[
                              _buildIncompleteItineraryNotice(),
                              const SizedBox(height: 18),
                            ],
                            if (_trip.itinerary.isEmpty)
                              _buildEmptyItinerary()
                            else
                              ..._trip.itinerary.map((day) {
                                if (day is! Map) {
                                  return const SizedBox.shrink();
                                }

                                try {
                                  return _buildDayCard(
                                    Map<String, dynamic>.from(day),
                                  );
                                } catch (error) {
                                  appLog('INVALID DAY DATA: $error');
                                  return const SizedBox.shrink();
                                }
                              }),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        if (_isLoading)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(
              minHeight: 2,
              color: colors.appStatus.info,
              backgroundColor: Colors.transparent,
            ),
          ),
        if (_isSaving || _isRegenerating)
          Positioned.fill(
            child: ColoredBox(
              color: Color(0x66070235),
              child: Center(
                child: Container(
                  margin: const EdgeInsets.all(24),
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: colors.border),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x241E1B4B),
                        blurRadius: 30,
                        offset: Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          color: colors.appStatus.info.withValues(alpha: 0.1),
                          shape: BoxShape.circle,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: colors.appStatus.info,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        _isRegenerating
                            ? context.tr(
                                'details.regeneratingItinerary',
                              )
                            : _saveUsesAi
                                ? context.trAiLoading(
                                    'aiLoading.rebuildingTitle',
                                  )
                                : context.tr(
                                    'details.savingTrip',
                                  ),
                        style: TextStyle(
                          fontFamily: 'Noto Serif',
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                          color: context.headingColor,
                        ),
                      ),
                      const SizedBox(height: 6),
                      // AI work gets the same honest "about a minute" hint
                      // (and reassurance) as planner generation; an
                      // ordinary save keeps its own short description.
                      if (_isRegenerating || _saveUsesAi)
                        AiWaitHint(
                          message: context.trAiLoading(
                            _isRegenerating
                                ? 'aiLoading.regenerateHint'
                                : 'aiLoading.editHint',
                          ),
                        )
                      else
                        Text(
                          context.tr(
                            'details.savingDescription',
                          ),
                          textAlign: TextAlign.center,
                          style: aiWaitHintStyle(context),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _regenerateItinerary() async {
    final tripId = _trip.id;

    if (tripId == null || _isMutating || TripService.isOffline) {
      return;
    }

    final shouldRegenerate = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = dialogContext.triporaColors;
        final scheme = Theme.of(dialogContext).colorScheme;

        return AlertDialog(
          scrollable: true,
          backgroundColor: colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Text(
            context.tr('details.regenerateQuestion'),
            style: TextStyle(
              fontFamily: 'Noto Serif',
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
          content: Text(
            context.tr('details.regenerateDescription'),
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
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(
                context.tr('common.cancel'),
              ),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: colors.appStatus.info,
                foregroundColor: scheme.onPrimary,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              icon: const Icon(
                Icons.auto_awesome_outlined,
                size: 18,
              ),
              label: Text(
                context.tr('details.regenerate'),
              ),
            ),
          ],
        );
      },
    );

    if (shouldRegenerate != true || !mounted) {
      return;
    }

    // Regenerating sends trip details to the AI provider.
    if (!await ensureAiConsent(context) || !mounted) {
      return;
    }

    await _runRegeneration(tripId);
  }

  /// Sends one regeneration request for [tripId]. Used by the first attempt
  /// and by Retry, which repeats it with the same trip id. Never retries on
  /// its own and never creates a trip.
  Future<void> _runRegeneration(int tripId) async {
    if (_isMutating || TripService.isOffline) {
      return;
    }

    setState(() {
      _isRegenerating = true;
      _failedOperation = null;
    });

    // Spoken once. Success and failure are spoken by their SnackBars.
    AiAnnouncer.announce(
      context,
      context.trAiLoading('aiLoading.announceRegenerateStart'),
    );

    try {
      final updatedTrip =
          await _tripService.regenerateItinerary(tripId);

      if (!mounted) return;

      setState(() {
        _applyMutationResult(updatedTrip);
        _isRegenerating = false;
      });

      _showMessage(
        context.tr('details.itineraryRegenerated'),
      );
    } catch (error) {
      if (!mounted) return;

      // AI operation: central localized message only. The current trip
      // stays on screen and every action stays available.
      final message = context.aiErrorMessage(error);

      setState(() {
        _isRegenerating = false;
        _failedOperation = _FailedAiOperation.regenerate(
          tripId: tripId,
          message: message,
          timedOut: classifyAiError(error) == AiErrorKind.timeout,
        );
      });

      _showMessage(
        message,
        isError: true,
      );
    }
  }

  /// Retry from the failure banner. Regeneration is sent again for the same
  /// trip (the confirmation was already given; AI consent is still
  /// checked). A failed edit reopens the sheet with the unsaved values.
  Future<void> _retryFailedOperation() async {
    final failed = _failedOperation;

    if (failed == null || _isMutating || TripService.isOffline) {
      return;
    }

    switch (failed.kind) {
      case _AiOperationKind.regenerate:
        if (!await ensureAiConsent(context) || !mounted) {
          return;
        }
        await _runRegeneration(failed.tripId);
      case _AiOperationKind.edit:
        await _showEditTripSheet();
    }
  }

  void _dismissFailedOperation() {
    setState(() {
      if (_failedOperation?.kind == _AiOperationKind.edit) {
        // Dismissing the banner discards the unsaved edit on purpose.
        _editDraft = null;
      }
      _failedOperation = null;
    });
  }

  Future<void> _swapActivity(
    int dayNumber,
    String time,
  ) async {
    final tripId = _trip.id;

    if (tripId == null || _isMutating || TripService.isOffline) {
      return;
    }

    // Swapping sends trip details and planned activities to the AI.
    if (!await ensureAiConsent(context) || !mounted || _isMutating) {
      return;
    }

    final swappingKey = '$dayNumber|$time';

    setState(() {
      _swappingKey = swappingKey;
    });

    AiAnnouncer.announce(
      context,
      context.trAiLoading('aiLoading.announceSwapStart'),
    );

    try {
      final updatedTrip = await _tripService.swapActivity(
        tripId: tripId,
        day: dayNumber,
        time: time,
      );

      if (!mounted) return;

      setState(() {
        _applyMutationResult(updatedTrip);
        _swappingKey = null;
      });

      _showMessage(
        context.tr('details.swapSuccess'),
      );
    } catch (error) {
      if (!mounted) return;

      // AI operation: central localized message only.
      final message = context.aiErrorMessage(error);

      setState(() {
        _swappingKey = null;
      });

      _showMessage(
        message,
        isError: true,
      );
    }
  }

  Future<void> _showEditTripSheet() async {
    final tripId = _trip.id;

    if (tripId == null ||
        _isMutating ||
        _editSheetOpen ||
        TripService.isOffline) {
      return;
    }

    const budgetOptions = [
      'Budget',
      'Moderate',
      'Luxury',
    ];

    // Unsaved values from a failed save win over the stored trip, so the
    // user never has to type them again.
    final draft = _editDraft ??
        _EditDraft.fromTrip(
          _trip,
          budgetOptions: budgetOptions,
        );
    _editDraft = draft;

    final destinationController = TextEditingController(
      text: draft.destination,
    );

    DateTime startDate = draft.startDate;
    DateTime endDate = draft.endDate;
    int travelers = draft.travelers;
    String budget = draft.budget;
    String travelStyle = draft.travelStyle;
    final selectedInterests = draft.interests.toSet();

    void syncDraft() {
      draft
        ..destination = destinationController.text
        ..startDate = startDate
        ..endDate = endDate
        ..travelers = travelers
        ..budget = budget
        ..travelStyle = travelStyle
        ..interests = selectedInterests.toSet();
    }

    // A failed edit reopened from the banner shows its error in the sheet.
    String? sheetError = _failedOperation?.kind == _AiOperationKind.edit
        ? _failedOperation!.message
        : null;
    bool sheetTimedOut = _failedOperation?.kind == _AiOperationKind.edit &&
        _failedOperation!.timedOut;
    bool sheetSaving = false;
    bool sheetSavingAi = false;
    bool saved = false;

    setState(() {
      _editSheetOpen = true;
      if (_failedOperation?.kind == _AiOperationKind.edit) {
        _failedOperation = null;
      }
    });

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        // The sheet owns the controller: it is disposed when the sheet's
        // route is gone (after its exit animation), not when this method
        // resumes, because a save can rebuild the sheet while it closes.
        return _ControllerOwner(
          controller: destinationController,
          child: StatefulBuilder(
          builder: (context, setSheetState) {
            final colors = context.triporaColors;
            final scheme = Theme.of(context).colorScheme;

            Future<void> pickDate({
              required bool isStartDate,
            }) async {
              final pickedDate = await showDatePicker(
                context: context,
                initialDate: isStartDate ? startDate : endDate,
                firstDate: DateTime(2000),
                lastDate: DateTime(DateTime.now().year + 3),
              );

              if (pickedDate == null) {
                return;
              }

              setSheetState(() {
                if (isStartDate) {
                  startDate = pickedDate;

                  if (endDate.isBefore(startDate)) {
                    endDate = startDate;
                  }
                } else {
                  endDate = pickedDate.isBefore(startDate)
                      ? startDate
                      : pickedDate;
                }
              });
            }

            Future<void> submit() async {
              if (sheetSaving) {
                return;
              }

              final destination =
                  destinationController.text.trim();

              if (destination.isEmpty) {
                _showMessage(
                  context.tr('details.destinationRequired'),
                  isError: true,
                );
                return;
              }

              syncDraft();

              final updatedTrip = TripModel(
                id: _trip.id,
                destination: destination,
                startDate: startDate,
                endDate: endDate,
                travelers: travelers,
                budget: budget,
                travelStyle: travelStyle,
                interests: selectedInterests.toList(),
                // Carried along unchanged. The backend only updates the
                // budget when a save is marked as changing it, which edits
                // made here are not.
                budgetAmount: _trip.budgetAmount,
                budgetCurrency: _trip.budgetCurrency,
                itinerary: _trip.itinerary,
                estimatedCost: _trip.estimatedCost,
                createdAt: _trip.createdAt,
              );

              // New dates make the backend rebuild the itinerary with the
              // AI. Declining keeps the sheet open with every value intact.
              final datesChanged =
                  !DateUtils.isSameDay(updatedTrip.startDate, _trip.startDate) ||
                  !DateUtils.isSameDay(updatedTrip.endDate, _trip.endDate);
              if (datesChanged &&
                  (!await ensureAiConsent(this.context) || !mounted)) {
                return;
              }

              if (!_editSheetOpen || _isMutating) {
                return;
              }

              setSheetState(() {
                sheetSaving = true;
                sheetSavingAi = datesChanged;
                sheetError = null;
                sheetTimedOut = false;
              });

              if (datesChanged) {
                // Only date changes call the AI; ordinary saves stay quiet
                // and are confirmed by their SnackBar.
                AiAnnouncer.announce(
                  this.context,
                  this.context.trAiLoading('aiLoading.announceEditStart'),
                );
              }

              final failure = await _saveTripEdits(
                tripId,
                updatedTrip,
                usesAi: datesChanged,
              );

              if (failure == null) {
                saved = true;
                if (_editSheetOpen && sheetContext.mounted) {
                  Navigator.of(sheetContext).pop();
                }
                return;
              }

              if (_editSheetOpen && context.mounted) {
                setSheetState(() {
                  sheetSaving = false;
                  sheetSavingAi = false;
                  sheetError = failure.message;
                  sheetTimedOut = failure.timedOut;
                });
              }
            }

            // While a save is in flight the sheet cannot be closed with
            // back or a barrier tap, so its result always lands in it.
            return PopScope(
              canPop: !sheetSaving,
              child: Container(
              key: const Key('edit-trip-sheet'),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
              ),
              child: SafeArea(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    12,
                    20,
                    MediaQuery.of(context).viewInsets.bottom + 20,
                  ),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Center(
                          child: Container(
                            width: 42,
                            height: 4,
                            decoration: BoxDecoration(
                              color: colors.borderStrong,
                              borderRadius:
                                  BorderRadius.circular(99),
                            ),
                          ),
                        ),
                        const SizedBox(height: 22),
                        Text(
                          context.tr('details.editJourney'),
                          style: TextStyle(
                            fontFamily: 'Noto Serif',
                            fontSize: 26,
                            fontWeight: FontWeight.w600,
                            color: context.headingColor,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          context.tr(
                            'details.editJourneyDescription',
                          ),
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.5,
                            color: colors.textMuted,
                          ),
                        ),
                        const SizedBox(height: 22),

                        _sheetLabel(
                          context.tr('planner.destination')
                              .toUpperCase(),
                        ),
                        const SizedBox(height: 7),

                        TextField(
                          controller: destinationController,
                          decoration: _inputDecoration(
                            context.tr(
                              'details.destinationHint',
                            ),
                            Icons.location_on_outlined,
                          ),
                        ),

                        const SizedBox(height: 18),

                        _sheetLabel(
                          context.tr('planner.dates')
                              .toUpperCase(),
                        ),
                        const SizedBox(height: 7),

                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => pickDate(
                                  isStartDate: true,
                                ),
                                icon: const Icon(
                                  Icons.calendar_month_outlined,
                                  size: 18,
                                ),
                                label: Text(
                                  _formatDate(startDate),
                                ),
                                style: _outlinedButtonStyle(),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => pickDate(
                                  isStartDate: false,
                                ),
                                icon: const Icon(
                                  Icons.event_outlined,
                                  size: 18,
                                ),
                                label: Text(
                                  _formatDate(endDate),
                                ),
                                style: _outlinedButtonStyle(),
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 18),

                        _sheetLabel(
                          context.tr('planner.travelers')
                              .toUpperCase(),
                        ),
                        const SizedBox(height: 7),

                        Container(
                          height: 52,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                          ),
                          decoration: BoxDecoration(
                            color: colors.backgroundColor,
                            borderRadius:
                                BorderRadius.circular(8),
                            border:
                                Border.all(color: colors.border),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.people_outline,
                                color: colors.textMuted,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  context.tr(
                                    'planner.travelers',
                                  ),
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: colors.textPrimary,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: context.tr(
                                  'details.removeTraveler',
                                ),
                                onPressed: travelers > 1
                                    ? () {
                                        setSheetState(() {
                                          travelers--;
                                        });
                                      }
                                    : null,
                                icon: const Icon(
                                  Icons.remove_circle_outline,
                                ),
                              ),
                              Text(
                                '$travelers',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              IconButton(
                                tooltip: context.tr(
                                  'details.addTraveler',
                                ),
                                onPressed: () {
                                  setSheetState(() {
                                    travelers++;
                                  });
                                },
                                icon: const Icon(
                                  Icons.add_circle_outline,
                                ),
                              ),
                            ],
                          ),
                        ),

                        const SizedBox(height: 18),

                        _sheetLabel(
                          context.tr('planner.budget')
                              .toUpperCase(),
                        ),
                        const SizedBox(height: 7),

                        DropdownButtonFormField<String>(
                          isExpanded: true,
                          initialValue: budget,
                          decoration: _inputDecoration(
                            context.tr('planner.budget'),
                            Icons
                                .account_balance_wallet_outlined,
                          ),
                          items: budgetOptions.map((option) {
                            return DropdownMenuItem<String>(
                              value: option,
                              child: Text(
                                _budgetLabel(option),
                              ),
                            );
                          }).toList(),
                          onChanged: (value) {
                            if (value != null) {
                              setSheetState(() {
                                budget = value;
                              });
                            }
                          },
                        ),

                        const SizedBox(height: 18),

                        _sheetLabel(
                          context.tr('planner.travelStyle')
                              .toUpperCase(),
                        ),
                        const SizedBox(height: 9),

                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            'Relaxed',
                            'Balanced',
                            'Packed',
                          ].map((style) {
                            final selected =
                                travelStyle == style;

                            return ChoiceChip(
                              label: Text(
                                _travelStyleLabel(style),
                              ),
                              selected: selected,
                              onSelected: (_) {
                                setSheetState(() {
                                  travelStyle = style;
                                });
                              },
                              selectedColor: scheme.primary,
                              backgroundColor: colors.surfaceSecondary,
                              labelStyle: TextStyle(
                                color: selected
                                    ? scheme.onPrimary
                                    : context.headingColor,
                                fontWeight:
                                    FontWeight.w600,
                              ),
                              side: BorderSide(
                                color: selected
                                    ? scheme.primary
                                    : colors.border,
                              ),
                            );
                          }).toList(),
                        ),

                        const SizedBox(height: 18),

                        _sheetLabel(
                          context.tr('planner.interests')
                              .toUpperCase(),
                        ),
                        const SizedBox(height: 9),

                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: _availableInterests.map(
                            (interest) {
                              final selected =
                                  selectedInterests
                                      .contains(interest);

                              return FilterChip(
                                label: Text(
                                  _interestLabel(interest),
                                ),
                                selected: selected,
                                onSelected: (value) {
                                  setSheetState(() {
                                    if (value) {
                                      selectedInterests
                                          .add(interest);
                                    } else {
                                      selectedInterests
                                          .remove(interest);
                                    }
                                  });
                                },
                                selectedColor: colors.appStatus.info,
                                backgroundColor: colors.surfaceSecondary,
                                labelStyle: TextStyle(
                                  color: selected
                                      ? scheme.onPrimary
                                      : context.headingColor,
                                  fontWeight:
                                      FontWeight.w600,
                                ),
                                checkmarkColor:
                                    scheme.onPrimary,
                                side: BorderSide(
                                  color: selected
                                      ? colors.appStatus.info
                                      : colors.border,
                                ),
                              );
                            },
                          ).toList(),
                        ),

                        const SizedBox(height: 24),

                        if (sheetError != null) ...[
                          _buildEditErrorBox(
                            sheetError!,
                            timedOut: sheetTimedOut,
                          ),
                          const SizedBox(height: 14),
                        ],

                        SizedBox(
                          width: double.infinity,
                          height: 48,
                          child: FilledButton.icon(
                            key: const Key('edit-trip-save'),
                            onPressed: sheetSaving ? null : submit,
                            icon: sheetSaving
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: context.onBrandFill,
                                    ),
                                  )
                                : const Icon(
                                    Icons.save_outlined,
                                    size: 19,
                                  ),
                            label: Text(
                              !sheetSaving
                                  ? context.tr('details.saveChanges')
                                  : sheetSavingAi
                                      ? context.trAiLoading(
                                          'aiLoading.rebuildingTitle',
                                        )
                                      : context.tr('details.savingTrip'),
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            style: FilledButton.styleFrom(
                              backgroundColor: context.brandFill,
                              foregroundColor: context.onBrandFill,
                              shape: RoundedRectangleBorder(
                                borderRadius:
                                    BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        ),

                        // Date changes rebuild the itinerary with the AI:
                        // say so, with the same hint as other AI waits.
                        if (sheetSaving && sheetSavingAi) ...[
                          const SizedBox(height: 12),
                          AiWaitHint(
                            key: const Key('edit-trip-ai-hint'),
                            message: context.trAiLoading(
                              'aiLoading.editHint',
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              ),
            );
          },
          ),
        );
      },
    );

    syncDraft();

    if (!mounted) {
      return;
    }

    setState(() {
      _editSheetOpen = false;

      if (saved) {
        _editDraft = null;
      } else if (sheetError != null) {
        // Closed after a failed save: keep the values and offer them again
        // from the banner instead of silently dropping them.
        _failedOperation = _FailedAiOperation.edit(
          message: sheetError!,
          timedOut: sheetTimedOut,
        );
      } else if (!_isSaving) {
        // Intentional dismissal without a failure discards the draft.
        _editDraft = null;
      }
    });
  }

  /// Sends the edited trip. Returns null on success, or the localized error
  /// message (and whether the client timed out) on failure. The stored trip
  /// is only replaced by the server's response to a successful save, never
  /// by the unsaved values.
  Future<({String message, bool timedOut})?> _saveTripEdits(
    int tripId,
    TripModel updatedTrip, {
    required bool usesAi,
  }) async {
    setState(() {
      _isSaving = true;
      _saveUsesAi = usesAi;
    });

    try {
      final savedTrip = await _tripService.updateTrip(
        tripId: tripId,
        trip: updatedTrip,
      );

      if (!mounted) return null;

      setState(() {
        _applyMutationResult(savedTrip);
        _isSaving = false;
        _saveUsesAi = false;
        _editDraft = null;
      });

      _showMessage(
        context.tr('details.tripUpdated'),
      );

      return null;
    } catch (error) {
      // AI operation (date edits rebuild the itinerary): central localized
      // message only.
      final message = aiErrorMessage(error);
      // A timeout only stops waiting; the save may still have happened.
      final timedOut = classifyAiError(error) == AiErrorKind.timeout;

      if (!mounted) return (message: message, timedOut: timedOut);

      setState(() {
        _isSaving = false;
        _saveUsesAi = false;
        if (!_editSheetOpen) {
          // The sheet is gone (closed by drag while saving): report here.
          // Nothing else shows this failure, so the banner speaks it.
          _failedOperation = _FailedAiOperation.edit(
            message: message,
            timedOut: timedOut,
            announce: true,
          );
        }
      });

      return (message: message, timedOut: timedOut);
    }
  }

  InputDecoration _inputDecoration(
    String label,
    IconData icon,
  ) {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(
        icon,
        color: colors.textMuted,
      ),
      filled: true,
      fillColor: colors.surface,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(
          color: context.inputBorder,
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(
          color: context.inputBorder,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(
          color: scheme.primary,
          width: 1.5,
        ),
      ),
    );
  }

  ButtonStyle _outlinedButtonStyle() {
    final colors = context.triporaColors;

    return OutlinedButton.styleFrom(
      foregroundColor: context.headingColor,
      minimumSize: const Size(0, 52),
      side: BorderSide(
        color: colors.border,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  Widget _sheetLabel(String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.2,
        color: context.triporaColors.textMuted,
      ),
    );
  }

  void _showMessage(
    String message, {
    bool isError = false,
  }) {
    if (!mounted) return;

    final statusColors =
        Theme.of(context).extension<AppStatusColors>();

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        // Icon + spoken status name: success and error never rely on
        // colour alone.
        statusSnackBar(
          context,
          kind: isError ? StatusKind.error : StatusKind.success,
          message: message,
          backgroundColor: isError
              ? statusColors?.error ??
                  Theme.of(context).colorScheme.error
              : statusColors?.success ??
                  context.triporaColors.appStatus.success,
        ),
      );
  }

  Widget _buildErrorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: 440,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  color: context.appStatus.error
                      .withValues(alpha: 0.08),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.error_outline,
                  size: 36,
                  color: context.appStatus.error,
                ),
              ),
              const SizedBox(height: 24),
              Text(
                context.tr('details.loadError'),
                textAlign: TextAlign.center,
style: TextStyle(
                fontFamily: 'Noto Serif',
                fontSize: 26,
                fontWeight: FontWeight.w600,
                color: context.triporaColors.textPrimary,
              ),
              ),
              const SizedBox(height: 10),
              Text(
                _errorMessage ??
                    context.tr(
                      'details.somethingWentWrong',
                    ),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.6,
                  color: context.triporaColors.textMuted,
                ),
              ),
              const SizedBox(height: 26),
              FilledButton.icon(
                onPressed: _loadTripDetails,
                icon: const Icon(
                  Icons.refresh_outlined,
                ),
                label: Text(
                  context.tr('common.tryAgain'),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: context.brandFill,
                  foregroundColor: context.onBrandFill,
                  minimumSize: const Size(
                    140,
                    48,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Failed AI operation: the trip stays on screen, the reason is shown
  /// (central localized message) with an explicit Retry and a Dismiss.
  Widget _buildAiFailureBanner() {
    final failed = _failedOperation!;
    final isEdit = failed.kind == _AiOperationKind.edit;
    final canRetry = !_isMutating && !TripService.isOffline;

    // Live region only when nothing else reports this failure. A failed
    // regeneration already shows a SnackBar (a live region), and a failed
    // edit was already spoken inside the sheet; a second live region would
    // read the same failure twice.
    return StatusMessage(
      key: const Key('ai-failure-banner'),
      // A timeout is not known to have failed: warning, not error.
      kind: failed.timedOut ? StatusKind.warning : StatusKind.error,
      liveRegion: failed.announce,
      title: context.trRecovery(
        isEdit
            ? (failed.timedOut
                ? 'recovery.editTimedOutClosed'
                : 'recovery.editFailedClosed')
            : (failed.timedOut
                ? 'recovery.regenerateTimedOut'
                : 'recovery.regenerateFailed'),
      ),
      message: failed.message,
      messageKey: const Key('ai-failure-message'),
      actions: [
        TextButton(
          key: const Key('ai-failure-dismiss'),
          onPressed: _dismissFailedOperation,
          child: Text(context.trRecovery('recovery.dismiss')),
        ),
        FilledButton.icon(
          key: const Key('ai-failure-retry'),
          onPressed: canRetry ? _retryFailedOperation : null,
          style: FilledButton.styleFrom(
            backgroundColor: context.brandFill,
            foregroundColor: context.onBrandFill,
          ),
          icon: Icon(
            isEdit ? Icons.edit_outlined : Icons.refresh_outlined,
            size: 18,
          ),
          label: Text(
            isEdit
                ? context.trRecovery('recovery.reviewChanges')
                : context.tr('common.tryAgain'),
          ),
        ),
      ],
    );
  }

  /// Failed save inside the edit sheet: the values stay in the form. It is
  /// the only report of this failure, so it is a live region.
  Widget _buildEditErrorBox(String message, {bool timedOut = false}) {
    return StatusMessage(
      key: const Key('edit-trip-error'),
      kind: timedOut ? StatusKind.warning : StatusKind.error,
      liveRegion: true,
      title: context.trRecovery(
        timedOut ? 'recovery.editTimedOut' : 'recovery.editFailed',
      ),
      message: message,
    );
  }

  /// Subtle notice when part of the stored itinerary cannot be read. It
  /// never says the AI failed, and nothing is shown in place of the
  /// unreadable entries.
  Widget _buildIncompleteItineraryNotice() {
    return StatusMessage(
      key: const Key('itinerary-incomplete-notice'),
      kind: StatusKind.info,
      title: context.trPresentation('itinerary.incompleteTitle'),
      message: context.trPresentation('itinerary.incompleteBody'),
    );
  }

  Widget _buildInlineErrorBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.appStatus.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: context.appStatus.warning.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        crossAxisAlignment:
            CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.warning_amber_outlined,
            color: context.appStatus.warning,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              context.tr(
                'details.refreshError',
                params: {
                  'error': _errorMessage ?? '',
                },
              ),
              // Warning hue stays on the icon and tint; the message uses
              // primary text (the fixed dark amber was ~3:1 in dark mode).
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: context.triporaColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOfflineBanner() {
    final colors = context.triporaColors;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: const EdgeInsets.symmetric(
        horizontal: 16,
        vertical: 14,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colors.border,
        ),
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
              crossAxisAlignment: CrossAxisAlignment.start,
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
                  context.tr('details.offlineBanner'),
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

  Widget _buildHeroSection() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(
        20,
        30,
        20,
        30,
      ),
      // Tripora 2.0 brand panel (same as the Itinerary header): midnight
      // navy in both modes, soft-white text, crimson accents. Was the old
      // hardcoded indigo #070235.
      decoration: BoxDecoration(
        color: context.brandPanel,
        border: Border(
          bottom: BorderSide(color: context.triporaColors.borderStrong),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxWidth = constraints.maxWidth > 1100
              ? 1100.0
              : double.infinity;

          return Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: maxWidth,
              ),
              child: Column(
                crossAxisAlignment:
                    CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Container(
                        padding:
                            const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: context.onBrandPanel
                              .withValues(alpha: 0.10),
                          borderRadius:
                              BorderRadius.circular(999),
                          border: Border.all(
                            color: context.onBrandPanel
                                .withValues(alpha: 0.16),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.auto_awesome,
                              size: 13,
                              color: context.brandPanelAccent,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                              context.tr(
                                'details.aiTravelPlan',
                              ),
                              style: TextStyle(
                                color: context.onBrandPanel,
                                fontSize: 10,
                                fontWeight:
                                    FontWeight.w700,
                                letterSpacing: 1.1,
                              ),
                            ),
                            ),
                          ],
                        ),
                      ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _buildStatusPill(),
                  const SizedBox(height: 20),
                  Text(
                    _trip.destination,
                    style: TextStyle(
                      fontFamily: 'Noto Serif',
                      color: context.onBrandPanel,
                      fontSize: 36,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Icon(
                        Icons.calendar_today_outlined,
                        size: 16,
                        color: context.onBrandPanelSubtle,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          '${_formatDate(_trip.startDate)} – '
                          '${_formatDate(_trip.endDate)}',
                          style: TextStyle(
                            color: context.onBrandPanelSubtle,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _heroMetric(
                        '${_trip.numberOfDays}',
                        // Plain unit word under the number.
                        _trip.numberOfDays == 1
                            ? context.tr('details.day')
                            : context.tr('common.daysWord'),
                      ),
                      _heroMetric(
                        '${_trip.travelers}',
                        _trip.travelers == 1
                            ? context.tr('details.traveler')
                            : context.tr('details.travelers'),
                      ),
                      _heroMetric(
                        _trip.budget.isEmpty
                            ? '—'
                            : _budgetLabel(_trip.budget)
                                .toUpperCase(),
                        context
                            .tr('planner.budget')
                            .toUpperCase(),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildStatusPill() {
    // The pill sits on the trip hero, which is dark (photo + scrim) in both
    // themes, so it always takes the dark-theme status colors.
    // Same calendar-day countdown as Home and My Trips (TripDates). It
    // used to subtract the current TIME, which dropped a day ("Starts in
    // 3 days" while Home said 4).
    final today = TripDates.today();
    final start = TripDates.calendarDate(_trip.startDate);
    final end = TripDates.calendarDate(_trip.endDate);

    String label;
    IconData icon;
    Color color;

    if (today.isBefore(start)) {
      final daysUntil = TripDates.daysBetween(today, start);

      // Pass the number under every name a translation might use
      // ({days}, {n} or {count}) so the placeholder is always replaced.
      label = daysUntil == 1
          ? context.tr('trips.startsTomorrow')
          : context.tr(
              'details.upcomingIn',
              params: {
                'days': '$daysUntil',
                'n': '$daysUntil',
                'count': '$daysUntil',
              },
            );

      icon = Icons.event_outlined;
      color = AppStatusColors.dark.info;
    } else if (today == start) {
      label = context.tr('details.startingToday');
      icon = Icons.event_outlined;
      color = AppStatusColors.dark.info;
    } else if (today.isAfter(end)) {
      label = context.tr('details.tripCompleted');
      icon = Icons.check_circle_outline;
      color = TriporaColors.dark.textMuted;
    } else {
      label = context.tr('details.tripInProgress');
      icon = Icons.flight_takeoff_rounded;
      color = AppStatusColors.dark.success;
    }

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 7,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: color.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 14,
            color: color,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _heroMetric(
    String value,
    String label,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 9,
      ),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.1),
        ),
      ),
      child: RichText(
        text: TextSpan(
          children: [
            TextSpan(
              text: '$value ',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            TextSpan(
              text: label,
              style: const TextStyle(
                color: Color(0xFF94A3B8),
                fontSize: 9,
                fontWeight: FontWeight.w700,
                letterSpacing: 1,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTripOverview() {
    return _sectionCard(
      child: Column(
        crossAxisAlignment:
            CrossAxisAlignment.start,
        children: [
          _sectionEyebrow(
            context.tr('details.tripOverview'),
          ),
          const SizedBox(height: 18),
          LayoutBuilder(
            builder: (context, constraints) {
              final columns =
                  constraints.maxWidth >= 650 ? 4 : 2;

              final items = [
                _overviewItem(
                  Icons.calendar_month_outlined,
                  context.tr('details.duration'),
                  _durationText(),
                ),
                _overviewItem(
                  Icons.people_outline,
                  context.tr('details.travelers'),
                  '${_trip.travelers}',
                ),
                _overviewItem(
                  Icons.account_balance_wallet_outlined,
                  context.tr('details.budget'),
                  _trip.budget.isNotEmpty
                      ? _budgetLabel(_trip.budget)
                      : context.tr('details.notSpecified'),
                ),
                _overviewItem(
                  Icons.explore_outlined,
                  context.tr('details.style'),
                  _trip.travelStyle.isNotEmpty
                      ? _travelStyleLabel(
                          _trip.travelStyle,
                        )
                      : context.tr('details.notSpecified'),
                ),
              ];

              return AdaptiveGrid(
                columns: columns,
                spacing: 16,
                runSpacing: 18,
                minChildAspectRatio:
                    columns == 4 ? 2.8 : 3.4,
                children: items,
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _overviewItem(
    IconData icon,
    String label,
    String value,
  ) {
    return Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: context.triporaColors.surfaceSecondary,
            borderRadius:
                BorderRadius.circular(10),
          ),
          child: Icon(
            icon,
            size: 19,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisAlignment:
                MainAxisAlignment.center,
            crossAxisAlignment:
                CrossAxisAlignment.start,
            children: [
              Text(
                label.toUpperCase(),
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                  color: context.triporaColors.textMuted,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                value,
                maxLines: 1,
                overflow:
                    TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: context.triporaColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStatsRow() {
    // Progress is based on the actual trip dates,
    // not the number of itinerary activities.
    final tripProgress = _getTripProgress();

    return LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow =
            constraints.maxWidth < 500;

        final tiles = [
          _statTile(
            label: context.tr('details.budget'),
            value: _trip.budget.isEmpty
                ? '—'
                : _budgetLabel(_trip.budget),
            icon: Icons.account_balance_wallet_outlined,
          ),
          _statTile(
            label: context.tr('details.planComplete'),
            value:
                '${(tripProgress * 100).round()}%',
            icon: Icons.map_outlined,
            progress: tripProgress,
          ),
          _statTile(
            label: context.tr('details.duration'),
            value: _durationText(),
            icon: Icons.schedule_outlined,
          ),
        ];

        if (isNarrow) {
          return Column(
            children: tiles
                .map(
                  (tile) => Padding(
                    padding:
                        const EdgeInsets.only(
                      bottom: 12,
                    ),
                    child: tile,
                  ),
                )
                .toList(),
          );
        }

        // IntrinsicHeight gives the Row a bounded height inside the
        // scrollable (which otherwise passes unbounded heights), so
        // CrossAxisAlignment.stretch can equalize the three cards'
        // heights without stretching them to an infinite height.
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment:
                CrossAxisAlignment.stretch,
            children: tiles
                .map(
                  (tile) => Expanded(
                    child: Padding(
                      padding:
                          const EdgeInsets.symmetric(
                        horizontal: 6,
                      ),
                      child: tile,
                    ),
                  ),
                )
                .toList(),
          ),
        );
      },
    );
  }

  Widget _statTile({
    required String label,
    required String value,
    required IconData icon,
    double? progress,
  }) {
    final colors = context.triporaColors;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius:
            BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment:
            CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                icon,
                size: 15,
                color: colors.textMuted,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: colors.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: context.headingColor,
            ),
          ),
          if (progress != null) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius:
                  BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 5,
                backgroundColor: colors.surfaceSecondary,
                color: colors.appStatus.info,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCommandDeck() {
    final totalActivities =
        _trip.itinerary.fold<int>(
      0,
      (sum, day) {
        if (day is! Map) return sum;

        final acts = day['activities'];

        return sum +
            (acts is List ? acts.length : 0);
      },
    );

    // Pass the number under every name a translation might use, then also
    // replace a literal {n} in case tr() left one behind.
    final activitiesPlanned = context
        .tr(
          'details.activitiesPlanned',
          params: {
            'n': '$totalActivities',
            'count': '$totalActivities',
          },
        )
        .replaceFirst(
          '{n}',
          '$totalActivities',
        );

    final items = <_DeckItem>[
      _DeckItem(
        Icons.local_activity_outlined,
        context.tr('details.activities'),
        activitiesPlanned,
        _showActivitiesSheet,
      ),
      _DeckItem(
        Icons.account_balance_wallet_outlined,
        context.tr('details.expenses'),
        context.tr('details.trackSpending'),
        TripService.isOffline || _isSaving || _isSavingBudget
            ? null
            : _openExpenseTracker,
      ),
      _DeckItem(
        Icons.cloud_outlined,
        context.tr('details.weather'),
        context.tr('details.weatherForecast'),
        _openWeather,
      ),
    ];

    return Column(
      crossAxisAlignment:
          CrossAxisAlignment.start,
      children: [
        _sectionEyebrow(
          context.tr('details.commandDeck'),
        ),
        const SizedBox(height: 12),
        AdaptiveGrid(
          columns: 3,
          minChildAspectRatio: 0.9,
          children: items
              .map(
                (item) => _deckTile(item),
              )
              .toList(),
        ),
      ],
    );
  }

  Widget _deckTile(_DeckItem item) {
    final colors = context.triporaColors;

    return Material(
      color: colors.surface,
      borderRadius:
          BorderRadius.circular(14),
      child: InkWell(
        borderRadius:
            BorderRadius.circular(14),
        onTap: item.onTap,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius:
                BorderRadius.circular(14),
            border: Border.all(
              color: colors.border,
            ),
          ),
          child: Column(
            crossAxisAlignment:
                CrossAxisAlignment.start,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: colors.surfaceSecondary,
                  borderRadius:
                      BorderRadius.circular(9),
                ),
                child: Icon(
                  item.icon,
                  size: 17,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
              const Spacer(),
              Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                item.subtitle,
                maxLines: 1,
                overflow:
                    TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  color: colors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openWeather() {
    final tripId = _trip.id;

    if (tripId == null) {
      _showMessage(
        context.tr('details.weatherUnavailable'),
      );
      return;
    }

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TripWeatherScreen(
          trip: _trip,
        ),
      ),
    );
  }

  void _openExpenseTracker() {
    // Not while the trip is being saved: the tracker would send the old trip
    // back with a new budget.
    if (TripService.isOffline || _isSaving || _isSavingBudget) {
      return;
    }

    final tripId = _trip.id;

    if (tripId == null) {
      _showMessage(
        context.tr('details.expensesUnavailable'),
      );
      return;
    }

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ExpenseTrackerScreen(
          trip: _trip,
          onBudgetSave: _trackBudgetSave,
        ),
      ),
    );
  }

  void _showActivitiesSheet() {
    final dayEntries =
        <MapEntry<int, List<Map<String, dynamic>>>>[];

    for (final rawDay in _trip.itinerary) {
      if (rawDay is! Map) continue;

      Map<String, dynamic> day;

      try {
        day = Map<String, dynamic>.from(rawDay);
      } catch (_) {
        continue;
      }

      final dayNumber =
          _getInt(day, 'day') ??
              (dayEntries.length + 1);

      final rawActivities =
          day['activities'];

      final activities =
          <Map<String, dynamic>>[];

      if (rawActivities is List) {
        for (final activity in rawActivities) {
          if (activity is Map) {
            try {
              activities.add(
                Map<String, dynamic>.from(
                  activity,
                ),
              );
            } catch (_) {}
          }
        }
      }

      if (activities.isNotEmpty) {
        dayEntries.add(
          MapEntry(
            dayNumber,
            activities,
          ),
        );
      }
    }

    // Desktop (expanded): a side panel next to the trip, which keeps the
    // trip visible. Phones and tablets: the original draggable bottom
    // sheet. Both show the same content and close the same way.
    final sidePanel =
        TriporaBreakpoints.of(context) == TriporaLayoutSize.expanded;

    Widget buildPanel(
      BuildContext context,
      ScrollController? scrollController,
    ) {
            return Container(
              decoration:
                  BoxDecoration(
                color: context.triporaColors.surface,
                borderRadius: sidePanel
                    ? const BorderRadius.horizontal(
                        left: Radius.circular(24),
                      )
                    : const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
              ),
              child: Column(
                children: [
                  const SizedBox(height: 12),
                  if (!sidePanel)
                  Container(
                    width: 42,
                    height: 4,
                    decoration:
                        BoxDecoration(
                      color: context.triporaColors.borderStrong,
                      borderRadius:
                          BorderRadius.circular(99),
                    ),
                  ),
                  Padding(
                    padding:
                        const EdgeInsets.fromLTRB(
                      20,
                      18,
                      20,
                      6,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            context.tr(
                              'details.allActivities',
                            ),
                            style:
                                TextStyle(
                              fontFamily:
                                  'Noto Serif',
                              fontSize: 22,
                              fontWeight:
                                  FontWeight.w600,
                              color: context.headingColor,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: context.tr(
                            'common.close',
                          ),
                          icon: const Icon(
                            Icons.close,
                          ),
                          onPressed: () =>
                              Navigator.pop(
                            context,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: dayEntries.isEmpty
                        ? Center(
                            child: Padding(
                              padding:
                                  const EdgeInsets.all(
                                24,
                              ),
                              child: Text(
                                context.tr(
                                  'details.noActivities',
                                ),
                                style: TextStyle(
                                  color: context
                                      .triporaColors
                                      .textMuted,
                                ),
                              ),
                            ),
                          )
                        : ListView.builder(
                            controller:
                                scrollController,
                            padding:
                                const EdgeInsets.fromLTRB(
                              20,
                              8,
                              20,
                              24,
                            ),
                            itemCount:
                                dayEntries.length,
                            itemBuilder:
                                (context, index) {
                              final entry =
                                  dayEntries[index];

                              return Padding(
                                padding:
                                    const EdgeInsets.only(
                                  bottom: 20,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      context.tr(
                                        'details.dayNumber',
                                        params: {
                                          'day':
                                              '${entry.key}',
                                          'n':
                                              '${entry.key}',
                                        },
                                      ),
                                      style:
                                          TextStyle(
                                        fontSize: 10,
                                        fontWeight:
                                            FontWeight.w700,
                                        letterSpacing:
                                            1.1,
                                        color: context
                                            .appStatus
                                            .info,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    ...entry.value.map(
                                      (activity) {
                                        final title =
                                            _getString(
                                          activity,
                                          'title',
                                        );

                                        final time =
                                            _getString(
                                          activity,
                                          'time',
                                        );

                                        final category =
                                            _getString(
                                          activity,
                                          'category',
                                        );

                                        return Container(
                                          margin:
                                              const EdgeInsets.only(
                                            bottom: 8,
                                          ),
                                          padding:
                                              const EdgeInsets.all(
                                            12,
                                          ),
                                          decoration:
                                              BoxDecoration(
                                            color: context
                                                .triporaColors
                                                .backgroundColor,
                                            borderRadius:
                                                BorderRadius
                                                    .circular(
                                              12,
                                            ),
                                            border:
                                                Border.all(
                                              color: context
                                                  .triporaColors
                                                  .border,
                                            ),
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(
                                                _getTimeIconData(
                                                  time,
                                                ),
                                                size: 16,
                                                color: context
                                                    .appStatus
                                                    .info,
                                              ),
                                              const SizedBox(
                                                width: 10,
                                              ),
                                              Expanded(
                                                child:
                                                    Text(
                                                  title.isEmpty
                                                      ? context.tr(
                                                          'details.activity',
                                                        )
                                                      : title,
                                                  style:
                                                      TextStyle(
                                                    fontSize:
                                                        13,
                                                    fontWeight:
                                                        FontWeight.w600,
                                                    color:
                                                        context
                                                            .triporaColors
                                                            .textPrimary,
                                                  ),
                                                ),
                                              ),
                                              if (category
                                                  .isNotEmpty)
                                                Text(
                                                  category,
                                                  style:
                                                      TextStyle(
                                                    fontSize:
                                                        10,
                                                    fontWeight:
                                                        FontWeight.w700,
                                                    color:
                                                        context
                                                            .triporaColors
                                                            .textMuted,
                                                  ),
                                                ),
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            );
    }

    if (sidePanel) {
      showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel:
            MaterialLocalizations.of(context).modalBarrierDismissLabel,
        barrierColor: Colors.black.withValues(alpha: 0.35),
        transitionDuration:
            GlassMotion.resolve(context, GlassMotion.base),
        pageBuilder: (dialogContext, _, _) {
          return Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              width: 460,
              height: double.infinity,
              child: Material(
                type: MaterialType.transparency,
                child: SafeArea(
                  left: false,
                  child: buildPanel(dialogContext, null),
                ),
              ),
            ),
          );
        },
        transitionBuilder: (context, animation, _, child) {
          return SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(1, 0),
              end: Offset.zero,
            ).animate(
              CurvedAnimation(
                parent: animation,
                curve: GlassMotion.standard,
              ),
            ),
            child: child,
          );
        },
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return DraggableScrollableSheet(
          initialChildSize: 0.7,
          minChildSize: 0.4,
          maxChildSize: 0.92,
          expand: false,
          builder: (
            context,
            scrollController,
          ) {
            return buildPanel(context, scrollController);
          },
        );
      },
    );
  }

  Widget _buildEstimatedCost() {
    final cost = _trip.estimatedCost;

    if (cost == null || cost.isEmpty) {
      return const SizedBox.shrink();
    }

    final breakdown = cost['breakdown'];

    final currency =
        cost['currency']?.toString() ?? 'USD';

    final total =
        cost['estimatedTotal'] ??
            cost['estimated_total'] ??
            0;

    final prefs = AppPreferences.instance;

    if (breakdown is! Map) {
      return _sectionCard(
        child: _costHeader(
          currency,
          prefs.formatMoney(
            total,
            from: currency,
          ),
        ),
      );
    }

    final accommodation =
        prefs.formatMoney(
      breakdown['accommodation'] ?? 0,
      from: currency,
    );

    final food = prefs.formatMoney(
      breakdown['food'] ?? 0,
      from: currency,
    );

    final activities =
        prefs.formatMoney(
      breakdown['activities'] ?? 0,
      from: currency,
    );

    final transportation =
        prefs.formatMoney(
      breakdown['transportation'] ?? 0,
      from: currency,
    );

    return _sectionCard(
      child: Column(
        crossAxisAlignment:
            CrossAxisAlignment.start,
        children: [
          _sectionEyebrow(
            context.tr('details.estimatedCost'),
          ),
          const SizedBox(height: 8),
          _costHeader(
            currency,
            prefs.formatMoney(
              total,
              from: currency,
            ),
          ),
          const SizedBox(height: 20),
          Divider(color: context.triporaColors.border),
          const SizedBox(height: 16),
          _buildCostRow(
            Icons.hotel_outlined,
            context.tr('it.accommodation'),
            accommodation,
          ),
          _buildCostRow(
            Icons.restaurant_outlined,
            context.tr('it.food'),
            food,
          ),
          _buildCostRow(
            Icons.local_activity_outlined,
            context.tr('it.activities'),
            activities,
          ),
          _buildCostRow(
            Icons.directions_car_outlined,
            context.tr('it.transportation'),
            transportation,
          ),
        ],
      ),
    );
  }

  Widget _costHeader(
    String currency,
    String formattedTotal,
  ) {
    return Row(
      crossAxisAlignment:
          CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Text(
            context.tr(
              'details.projectedTripSpend',
            ),
            style: TextStyle(
              fontSize: 14,
              color: context.triporaColors.textMuted,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(
              formattedTotal,
              style: TextStyle(
                fontFamily: 'Manrope',
                fontSize: 26,
                fontWeight: FontWeight.w700,
                color: context.headingColor,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCostRow(
    IconData icon,
    String label,
    String value,
  ) {
    return Padding(
      padding:
          const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          Icon(
            icon,
            size: 19,
            color: context.triporaColors.textMuted,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                color: context.triporaColors.textSecondary,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: context.triporaColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInterests() {
    if (_trip.interests.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment:
          CrossAxisAlignment.start,
      children: [
        _sectionEyebrow(
          context.tr('details.travelInterests'),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _trip.interests.map(
            (interest) {
              return Container(
                padding:
                    const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: context.triporaColors.surfaceSecondary,
                  borderRadius:
                      BorderRadius.circular(999),
                  border:
                      Border.all(color: context.triporaColors.border),
                ),
                child: Text(
                  _interestLabel(interest),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: context.headingColor,
                  ),
                ),
              );
            },
          ).toList(),
        ),
      ],
    );
  }

  Widget _buildItineraryHeader() {
    return Row(
      crossAxisAlignment:
          CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment:
                CrossAxisAlignment.start,
            children: [
              Text(
                context
                    .tr('details.yourItinerary')
                    .toUpperCase(),
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.4,
                  color: context.triporaColors.textMuted,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                context.tr(
                  'details.dayByDayJourney',
                ),
                style: TextStyle(
                  fontFamily: 'Noto Serif',
                  fontSize: 27,
                  fontWeight: FontWeight.w600,
                  color: context.triporaColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
        if (_trip.itinerary.isNotEmpty)
          Container(
            padding:
                const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 6,
            ),
            decoration: BoxDecoration(
              color: context.appStatus.info.withValues(
                alpha: 0.08,
              ),
              borderRadius:
                  BorderRadius.circular(999),
            ),
            child: Text(
              _trip.itinerary.length == 1
                  ? context.tr('details.dayCount', params: {'n': '1'})
                  : context.tr(
                      'details.dayCountMany',
                      params: {
                        'count':
                            '${_trip.itinerary.length}',
                        'n':
                            '${_trip.itinerary.length}',
                      },
                    ),
              style: TextStyle(
                color: context.appStatus.info,
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildEmptyItinerary() {
    return _sectionCard(
      child: Column(
        children: [
          Icon(
            Icons.map_outlined,
            size: 32,
            color: context.triporaColors.textMuted,
          ),
          const SizedBox(height: 12),
          Text(
            context.tr(
              'details.noItinerary',
            ),
            style: const TextStyle(
              fontFamily: 'Noto Serif',
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            context.tr(
              'details.regenerateForPlan',
            ),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: context.triporaColors.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDayCard(
    Map<String, dynamic> day,
  ) {
    final dayNumber = _getInt(day, 'day');
    final title = _getString(day, 'title');
    final date = _getString(day, 'date');
    final rawActivities = day['activities'];

    final List<Map<String, dynamic>> activities =
        [];

    if (rawActivities is List) {
      for (final activity in rawActivities) {
        if (activity is Map) {
          try {
            activities.add(
              Map<String, dynamic>.from(
                activity,
              ),
            );
          } catch (error) {
            appLog(
              'INVALID ACTIVITY DATA: $error',
            );
          }
        }
      }
    }

    return Container(
      margin:
          const EdgeInsets.only(bottom: 18),
      decoration: BoxDecoration(
        color: context.triporaColors.surface,
        borderRadius:
            BorderRadius.circular(16),
        border: Border.all(
          color: context.triporaColors.border,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x071E1B4B),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding:
            const EdgeInsets.fromLTRB(
          18,
          20,
          18,
          8,
        ),
        child: Column(
          crossAxisAlignment:
              CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment:
                  CrossAxisAlignment.start,
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: context.brandFill,
                    borderRadius:
                        BorderRadius.circular(
                      12,
                    ),
                  ),
                  alignment:
                      Alignment.center,
                  child: Text(
                    dayNumber?.toString() ?? '?',
                    style:
                        TextStyle(
                      color: context.onBrandFill,
                      fontSize: 15,
                      fontWeight:
                          FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment:
                        CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.tr(
                          'details.dayNumber',
                          params: {
                            'day':
                                '${dayNumber ?? ''}',
                            'n':
                                '${dayNumber ?? ''}',
                          },
                        ),
                        style:
                            TextStyle(
                          fontSize: 10,
                          fontWeight:
                              FontWeight.w700,
                          letterSpacing: 1.2,
                          color: context.appStatus.info,
                        ),
                      ),
                      const SizedBox(height: 4),
                      if (title.isNotEmpty)
                        Text(
                          title,
                          style:
                              TextStyle(
                            fontFamily:
                                'Noto Serif',
                            fontSize: 20,
                            fontWeight:
                                FontWeight.w600,
                            color: context.triporaColors.textPrimary,
                          ),
                        ),
                      if (date.isNotEmpty)
                        Padding(
                          padding:
                              const EdgeInsets.only(
                            top: 5,
                          ),
                          child: Text(
                            _formatItineraryDate(
                              date,
                            ),
                            style:
                                TextStyle(
                              fontSize: 12,
                              color: context.triporaColors.textMuted,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            if (activities.isEmpty)
              Padding(
                padding:
                    const EdgeInsets.fromLTRB(
                  4,
                  0,
                  4,
                  14,
                ),
                child: Text(
                  context.tr(
                    'details.noActivitiesForDay',
                  ),
                  style:
                      TextStyle(
                    fontSize: 13,
                    color: context.triporaColors.textMuted,
                  ),
                ),
              )
            else
              _buildTimeline(activities, dayNumber: dayNumber),
          ],
        ),
      ),
    );
  }

  Widget _buildTimeline(
    List<Map<String, dynamic>> activities, {
    required int? dayNumber,
  }) {
    return Column(
      children: List.generate(
        activities.length,
        (index) {
          final activity =
              activities[index];

          return _buildTimelineActivity(
            activity,
            dayNumber: dayNumber,
            isLast:
                index == activities.length - 1,
          );
        },
      ),
    );
  }

  Widget _buildTimelineActivity(
    Map<String, dynamic> activity, {
    required int? dayNumber,
    required bool isLast,
  }) {
    final time =
        _getString(activity, 'time');

    final title =
        _getString(activity, 'title');

    final description =
        _getString(activity, 'description');

    final category =
        _getString(activity, 'category');

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment:
            CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 32,
            child: Column(
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: context.triporaColors.surface,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: context.appStatus.info,
                      width: 2,
                    ),
                  ),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 2,
                      color: context.triporaColors.border,
                      margin:
                          const EdgeInsets.only(
                        top: 4,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Container(
              margin:
                  const EdgeInsets.only(
                bottom: 18,
              ),
              padding:
                  const EdgeInsets.fromLTRB(
                14,
                13,
                14,
                14,
              ),
              decoration: BoxDecoration(
                color: context.triporaColors.backgroundColor,
                borderRadius:
                    BorderRadius.circular(
                  12,
                ),
                border: Border.all(
                  color: context.triporaColors.border,
                ),
              ),
              child: Column(
                crossAxisAlignment:
                    CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        _getTimeIconData(time),
                        size: 17,
                        color: context.appStatus.info,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          time.isEmpty
                              ? context
                                  .tr(
                                    'details.activity',
                                  )
                                  .toUpperCase()
                              : time.toUpperCase(),
                          style:
                              TextStyle(
                            fontSize: 10,
                            fontWeight:
                                FontWeight.w700,
                            letterSpacing: 0.8,
                            color: context
                                .triporaColors.textMuted,
                          ),
                        ),
                      ),
                      if (category.isNotEmpty)
                        Container(
                          padding:
                              const EdgeInsets
                                  .symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration:
                              BoxDecoration(
                            color: context
                                .triporaColors.surface,
                            borderRadius:
                                BorderRadius
                                    .circular(
                              999,
                            ),
                            border:
                                Border.all(
                              color: context
                                  .triporaColors.border,
                            ),
                          ),
                          child: Text(
                            category,
                            style:
                                TextStyle(
                              fontSize: 9,
                              fontWeight:
                                  FontWeight.w700,
                              color:
                                  context.headingColor,
                            ),
                          ),
                        ),
                      if (dayNumber != null && time.isNotEmpty)
                        IconButton(
                          onPressed:
                              _isMutating || TripService.isOffline
                                  ? null
                                  : () => _swapActivity(
                                        dayNumber,
                                        time,
                                      ),
                          icon: _swappingKey ==
                                  '$dayNumber|$time'
                              ? SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: context.appStatus.info,
                                  ),
                                )
                              : Icon(
                                  Icons.swap_horiz,
                                  size: 18,
                                  color: context.appStatus.info,
                                ),
                          tooltip: _swappingKey == '$dayNumber|$time'
                              ? context.trAiLoading(
                                  'aiLoading.swapInProgress',
                                )
                              : _isMutating
                                  ? context.trRecovery(
                                      'recovery.updateInProgress',
                                    )
                                  : context.tr(
                                      'details.swapActivity',
                                    ),
                          visualDensity:
                              VisualDensity.compact,
                          padding:
                              const EdgeInsets.all(6),
                          constraints:
                              const BoxConstraints(),
                          alignment:
                              Alignment.centerRight,
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    title.isEmpty
                        ? context.tr(
                            'details.activity',
                          )
                        : title,
                    style:
                        TextStyle(
                      fontFamily:
                          'Noto Serif',
                      fontSize: 17,
                      fontWeight:
                          FontWeight.w600,
                      color: context
                          .triporaColors.textPrimary,
                    ),
                  ),
                  if (description
                      .isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      description,
                      style:
                          TextStyle(
                        fontSize: 13,
                        height: 1.5,
                        color: context
                            .triporaColors.textSecondary,
                      ),
                    ),
                  ],
                  // Visible, localized progress next to the activity being
                  // replaced. The current activity stays until the new one
                  // arrives. Not a live region: the start was announced.
                  if (_swappingKey == '$dayNumber|$time') ...[
                    const SizedBox(height: 8),
                    Text(
                      context.trAiLoading('aiLoading.swapInProgress'),
                      key: const Key('swap-in-progress'),
                      style: aiWaitHintStyle(context).copyWith(
                        color: context.appStatus.info,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  IconData _getTimeIconData(String time) {
    final lowerTime =
        time.toLowerCase();

    if (lowerTime.contains('morning')) {
      return Icons.wb_sunny_outlined;
    }

    if (lowerTime.contains('afternoon')) {
      return Icons.wb_sunny;
    }

    if (lowerTime.contains('evening')) {
      return Icons.nightlight_outlined;
    }

    return Icons.access_time;
  }

  String _formatItineraryDate(
    String dateString,
  ) {
    final parsed =
        DateTime.tryParse(dateString);

    if (parsed == null) {
      return dateString;
    }

    return _formatDate(parsed);
  }

  Widget _sectionCard({
    required Widget child,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: context.triporaColors.surface,
        borderRadius:
            BorderRadius.circular(16),
        border: Border.all(
          color: context.triporaColors.border,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x071E1B4B),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: child,
    );
  }

  Widget _sectionEyebrow(String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.3,
        color: context.triporaColors.textMuted,
      ),
    );
  }
}

class _DeckItem {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  _DeckItem(
    this.icon,
    this.title,
    this.subtitle,
    this.onTap,
  );
}

enum _AiOperationKind { regenerate, edit }

/// A failed AI operation the banner can retry.
class _FailedAiOperation {
  const _FailedAiOperation.regenerate({
    required this.tripId,
    required this.message,
    this.timedOut = false,
  })  : kind = _AiOperationKind.regenerate,
        announce = false;

  const _FailedAiOperation.edit({
    required this.message,
    this.timedOut = false,
    this.announce = false,
  })  : kind = _AiOperationKind.edit,
        tripId = 0;

  final _AiOperationKind kind;

  /// The trip the failed regeneration was for; Retry sends it again.
  final int tripId;

  /// Localized message from the central AI error classifier.
  final String message;

  /// The client stopped waiting; the backend may still have finished, so
  /// the banner must not claim nothing changed.
  final bool timedOut;

  /// The banner is the only place this failure is reported, so it is a
  /// live region (screen readers speak it once).
  final bool announce;
}

/// Unsaved edit-sheet values.
class _EditDraft {
  _EditDraft({
    required this.destination,
    required this.startDate,
    required this.endDate,
    required this.travelers,
    required this.budget,
    required this.travelStyle,
    required this.interests,
  });

  factory _EditDraft.fromTrip(
    TripModel trip, {
    required List<String> budgetOptions,
  }) {
    return _EditDraft(
      destination: trip.destination,
      startDate: trip.startDate,
      endDate: trip.endDate,
      travelers: trip.travelers,
      budget: budgetOptions.contains(trip.budget) ? trip.budget : 'Moderate',
      travelStyle: trip.travelStyle.isEmpty ? 'Balanced' : trip.travelStyle,
      interests: trip.interests.toSet(),
    );
  }

  String destination;
  DateTime startDate;
  DateTime endDate;
  int travelers;
  String budget;
  String travelStyle;
  Set<String> interests;
}

/// Disposes [controller] when this widget leaves the tree.
class _ControllerOwner extends StatefulWidget {
  const _ControllerOwner({
    required this.controller,
    required this.child,
  });

  final TextEditingController controller;
  final Widget child;

  @override
  State<_ControllerOwner> createState() => _ControllerOwnerState();
}

class _ControllerOwnerState extends State<_ControllerOwner> {
  @override
  void dispose() {
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
