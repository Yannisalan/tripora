import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../core/auth/login_gate.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/l10n/flight_error_strings.dart';
import '../../core/network/flight_error.dart';
import '../../routes/app_routes.dart';
import '../../widgets/status_message.dart';
import '../../core/design/glass/glass_surface.dart';
import '../../core/design/glass/glass_tokens.dart';
import '../../core/preferences/app_preferences.dart';
import '../../core/theme/app_theme.dart';
import '../../models/flight_offer.dart';
import '../../services/duffel_service.dart';
import '../../widgets/flights/flight_result_card.dart';
import '../../widgets/flights/flight_results_toolbar.dart';
import '../../widgets/flights/flight_semantics.dart';
import '../../widgets/flights/flight_states.dart';

/// Flight search screen (live results, display only).
class FlightSearchScreen extends StatefulWidget {
  /// Optional prefill: `{origin, destination, departDate, returnDate,
  /// passengers}` (destination/date format `yyyy-MM-dd`, passengers int).
  final Map<String, dynamic>? prefill;

  const FlightSearchScreen({super.key, this.prefill});

  @override
  State<FlightSearchScreen> createState() => _FlightSearchScreenState();
}

class _FlightSearchScreenState extends State<FlightSearchScreen> {
  /// The return-date, passenger and cabin controls are hidden because the
  /// backend validates but does not use them yet (it searches one-way,
  /// single-adult prices). Their state and itinerary prefill are kept so
  /// they can be shown again once the backend supports them.
  static const bool _showUnsupportedControls = false;

  final DuffelService _service = DuffelService();
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _origin;
  late final TextEditingController _destination;
  late final TextEditingController _depart;
  late final TextEditingController _returnCtrl;

  // These are canonical values used by the flight API.
  late int _passengers;
  String _cabin = 'economy';
  String _dateMode = 'date';

  @override
  void initState() {
    super.initState();

    final p = widget.prefill ?? const <String, dynamic>{};

    _origin = TextEditingController(
      text: (p['origin'] ?? '').toString(),
    );

    _destination = TextEditingController(
      text: (p['destination'] ?? '').toString(),
    );

    _depart = TextEditingController(
      text: (p['departDate'] ?? '').toString(),
    );

    _returnCtrl = TextEditingController(
      text: (p['returnDate'] ?? '').toString(),
    );

    final passengers = p['passengers'];

    _passengers = (passengers is num &&
            passengers >= 1 &&
            passengers <= 9)
        ? passengers.toInt()
        : 1;
  }

  bool _busy = false;
  bool _searched = false;
  /// Localized message of the last failed search (never backend text).
  String? _error;

  /// Kind of the last failure; decides the action (retry / sign in / none).
  FlightErrorKind? _errorKind;
  List<FlightOffer> _offers = const [];
  String? _disclaimer;
  FlightSort _sort = FlightSort.price;
  bool _directOnly = false;

  /// Identifies the newest search. An answer (or failure) for an older one
  /// is ignored, so it can never overwrite newer results or state.
  int _searchSeq = 0;

  @override
  void dispose() {
    _origin.dispose();
    _destination.dispose();
    _depart.dispose();
    _returnCtrl.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Search
  // ---------------------------------------------------------------------------

  Future<void> _search() async {
    // One request at a time: a second tap while a search runs (e.g. a
    // double-tapped Retry) never sends another request.
    if (_busy) return;
    if (!_formKey.currentState!.validate()) return;

    // Drop focus first. Otherwise, when the focused Retry button is
    // removed, focus falls back to the date field and its text is shown
    // selected (seen on web), and the mobile keyboard can stay open.
    FocusManager.instance.primaryFocus?.unfocus();

    HapticFeedback.lightImpact();

    final seq = ++_searchSeq;
    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final results = await _service.searchFlights(
        origin: _origin.text.trim().toUpperCase(),
        destination: _destination.text.trim().toUpperCase(),
        departDate: _depart.text.trim(),
        // A hidden return date must not be sent: the backend would still
        // validate it, and the user could not see or fix the error.
        returnDate:
            _showUnsupportedControls ? _returnCtrl.text.trim() : null,
        passengers: _passengers,
        cabinClass: _cabin,
      );

      if (!mounted || seq != _searchSeq) return;

      final parsed = FlightSearchResult.parse(results);

      setState(() {
        _offers = parsed.offers;
        _searched = true;
        _disclaimer = parsed.disclaimer;
        _busy = false;
        _errorKind = null;
      });
      _announceResults();
    } catch (e) {
      // Classified centrally (core/network/flight_error.dart). Only the
      // localized message is shown or announced: never backend text,
      // HTML pages, URLs or socket/TLS details. A timeout (DuffelService.
      // flightSearchTimeout) lands here too; it is never retried.
      if (!mounted || seq != _searchSeq) return;
      _fail(classifyFlightError(e), context.flightErrorMessage(e));
    }
  }

  void _fail(FlightErrorKind kind, String message) {
    if (!mounted) return;

    // Earlier results (_offers) are kept: if there are any, they stay on
    // screen under the error.
    setState(() {
      _busy = false;
      _error = message;
      _errorKind = kind;
    });
    FlightSemantics.announce(
      context,
      context.tr('flights.a11yError', params: {'message': message}),
    );
  }

  // ---------------------------------------------------------------------------
  // Screen-reader announcements (one per user-visible change, never per card)
  // ---------------------------------------------------------------------------

  List<FlightOffer> _visibleOffers() => sortAndFilterFlights(
        _offers,
        sort: _sort,
        directOnly: _directOnly,
        priceInCommonCurrency: (p) =>
            AppPreferences.instance.convert(p.amount, from: p.currency),
      );

  /// What the results list shows now: "3 flights found", "No flights
  /// found", "No direct flights" or "1 of 3 flights shown".
  void _announceResults() {
    final visible = _visibleOffers().length;
    final String message;
    if (_offers.isEmpty) {
      message = context.tr('flights.noFlights');
    } else if (_directOnly && visible == 0) {
      message = context.tr('flights.noDirectFlights');
    } else if (_directOnly && visible != _offers.length) {
      message = context.tr(
        'flights.showingOf',
        params: {'shown': '$visible', 'n': '${_offers.length}'},
      );
    } else if (visible == 1) {
      message = context.tr('flights.a11yFoundOne');
    } else {
      message = context.tr(
        'flights.a11yFoundMany',
        params: {'n': '$visible'},
      );
    }
    FlightSemantics.announce(context, message);
  }

  void _setSort(FlightSort value) {
    if (value == _sort) return;
    setState(() => _sort = value);
    FlightSemantics.announce(
      context,
      context.tr(
        'flights.a11ySortedBy',
        params: {
          'option': context.tr(
            value == FlightSort.price
                ? 'flights.sortPrice'
                : 'flights.sortDeparture',
          ),
        },
      ),
    );
  }

  void _setDirectOnly(bool value) {
    if (value == _directOnly) return;
    setState(() => _directOnly = value);
    if (value) {
      _announceResults();
    } else {
      FlightSemantics.announce(
        context,
        context.tr(
          'flights.a11yShowingAll',
          params: {'n': '${_offers.length}'},
        ),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Main build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppPreferences.instance,
      builder: (context, _) => _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: _buildAppBar(),
      body: LayoutBuilder(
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

          return SingleChildScrollView(
            padding: EdgeInsets.only(
              left: horizontalPadding,
              right: horizontalPadding,
              top: isMobile ? 24 : 36,
              bottom: (isMobile ? 24 : 36) +
                    GlassNavMetrics.bottomClearance(context),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  // Readable line lengths on desktop; phones and tablets
                  // are narrower than this, so they are unaffected.
                  maxWidth: 960,
                ),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildIntro(isMobile),

                      SizedBox(
                        height: isMobile ? 24 : 32,
                      ),

                      _buildForm(isMobile),

                      const SizedBox(height: 28),

                      if (_busy)
                        const FlightResultsSkeleton()
                      else if (_error != null && _searched) ...[
                        // A later search failed: say so, and keep the
                        // earlier results instead of erasing them.
                        _buildErrorOverResults(),
                        const SizedBox(height: 20),
                        _buildResults(),
                      ] else if (_error != null)
                        FlightMessageState(
                          key: const Key('flight-error-state'),
                          icon: Icons.cloud_off_rounded,
                          title: context.tr('flights.searchFailed'),
                          message: _error!,
                          actionLabel: _errorActionLabel(),
                          onAction: _errorAction(),
                          isError: true,
                        )
                      else if (_searched)
                        _buildResults(),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Search errors
  // ---------------------------------------------------------------------------

  /// Invalid input: the user corrects the form, so no button. Expired
  /// session: the existing Login flow. Anything else: search again (only
  /// when the user taps; never automatically).
  String? _errorActionLabel() {
    switch (_errorKind) {
      case FlightErrorKind.invalidInput:
        return null;
      case FlightErrorKind.sessionExpired:
        return context.tr('home.signIn');
      default:
        return context.tr('common.retry');
    }
  }

  VoidCallback? _errorAction() {
    switch (_errorKind) {
      case FlightErrorKind.invalidInput:
        return null;
      case FlightErrorKind.sessionExpired:
        return _signIn;
      default:
        return _search;
    }
  }

  void _signIn() {
    // Same LoginGate flow as every other account feature: back to this
    // tab, or to this route, after login.
    final routeName = ModalRoute.of(context)?.settings.name;
    if (routeName == AppRoutes.travelFlights) {
      LoginGate.open(
        context,
        route: AppRoutes.travelFlights,
        arguments: widget.prefill,
      );
    } else {
      LoginGate.openTab(context, tabIndex: LoginGate.flightsTab);
    }
  }

  Widget _buildErrorOverResults() {
    final label = _errorActionLabel();
    final action = _errorAction();
    return StatusMessage(
      key: const Key('flight-error-over-results'),
      kind: StatusKind.error,
      title: context.tr('flights.searchFailed'),
      message:
          '${_error!}\n${context.trFlightError('flightError.previousResults')}',
      actions: [
        if (label != null && action != null)
          TextButton(
            key: const Key('flight-error-over-results-action'),
            onPressed: action,
            child: Text(label),
          ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // App bar
  // ---------------------------------------------------------------------------

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      titleSpacing: 20,
      title: Text(
        context.tr('flights.title'),
        style: GoogleFonts.manrope(
          color: context.headingColor,
          fontSize: 20,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.4,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Intro
  // ---------------------------------------------------------------------------

  Widget _buildIntro(bool isMobile) {
    final colors = context.triporaColors;

    return GlassSurface(
      variant: GlassVariant.card,
      width: double.infinity,
      borderRadius: BorderRadius.circular(GlassRadius.lg),
      padding: EdgeInsets.all(
        isMobile ? 24 : 32,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 7,
            ),
            decoration: BoxDecoration(
              color: colors.surfaceSecondary,
              borderRadius: BorderRadius.circular(999),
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
                    Icons.flight_takeoff_rounded,
                    size: 14,
                    color: context.appStatus.info,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    context.tr('flights.flightSearch').toUpperCase(),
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
            context.tr('flights.findNextFlight'),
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
            context.tr('flights.description'),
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
  // Search form
  // ---------------------------------------------------------------------------

  Widget _buildForm(bool isMobile) {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    return GlassSurface(
      variant: GlassVariant.card,
      width: double.infinity,
      borderRadius: BorderRadius.circular(GlassRadius.md),
      padding: EdgeInsets.all(
        isMobile ? 20 : 28,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionLabel(
            context.tr('flights.route'),
          ),

          const SizedBox(height: 14),

          if (isMobile) ...[
            _buildTextField(
              controller: _origin,
              label: context.tr('flights.from'),
              hint: context.tr('flights.fromHint'),
              icon: Icons.flight_takeoff_rounded,
              validator: _locationValidator,
            ),

            const SizedBox(height: 14),

            _buildTextField(
              controller: _destination,
              label: context.tr('flights.to'),
              hint: context.tr('flights.toHint'),
              icon: Icons.location_on_outlined,
              validator: _locationValidator,
            ),
          ] else
            Row(
              children: [
                Expanded(
                  child: _buildTextField(
                    controller: _origin,
                    label: context.tr('flights.from'),
                    hint: context.tr('flights.fromHint'),
                    icon: Icons.flight_takeoff_rounded,
                    validator: _locationValidator,
                  ),
                ),

                const SizedBox(width: 14),

                Expanded(
                  child: _buildTextField(
                    controller: _destination,
                    label: context.tr('flights.to'),
                    hint: context.tr('flights.toHint'),
                    icon: Icons.location_on_outlined,
                    validator: _locationValidator,
                  ),
                ),
              ],
            ),

          const SizedBox(height: 24),

          _sectionLabel(
            context.tr('flights.dates'),
          ),

          const SizedBox(height: 14),

          _buildDateModeSelector(),

          const SizedBox(height: 14),

          if (!_showUnsupportedControls)
            _buildDateField(
              controller: _depart,
              label: context.tr('flights.departDate'),
              icon: Icons.calendar_today_outlined,
              onTap: _pickDepart,
              validator: (v) =>
                  (v == null || v.trim().isEmpty)
                      ? context.tr('flights.required')
                      : null,
            )
          else if (isMobile) ...[
            _buildDateField(
              controller: _depart,
              label: context.tr('flights.departDate'),
              icon: Icons.calendar_today_outlined,
              onTap: _pickDepart,
              validator: (v) =>
                  (v == null || v.trim().isEmpty)
                      ? context.tr('flights.required')
                      : null,
            ),

            const SizedBox(height: 14),

            _buildDateField(
              controller: _returnCtrl,
              label: context.tr('flights.returnDate'),
              icon: Icons.calendar_today_outlined,
              onTap: () => _pickDate(_returnCtrl),
            ),
          ] else
            Row(
              children: [
                Expanded(
                  child: _buildDateField(
                    controller: _depart,
                    label: context.tr('flights.departDate'),
                    icon: Icons.calendar_today_outlined,
                    onTap: _pickDepart,
                    validator: (v) =>
                        (v == null || v.trim().isEmpty)
                            ? context.tr('flights.required')
                            : null,
                  ),
                ),

                const SizedBox(width: 14),

                Expanded(
                  child: _buildDateField(
                    controller: _returnCtrl,
                    label: context.tr('flights.returnDate'),
                    icon: Icons.calendar_today_outlined,
                    onTap: () => _pickDate(_returnCtrl),
                  ),
                ),
              ],
            ),

          if (_showUnsupportedControls) ...[
            const SizedBox(height: 24),

            _sectionLabel(
              context.tr('flights.travelDetails'),
            ),

            const SizedBox(height: 14),

            if (isMobile) ...[
              _buildPassengerDropdown(),
              const SizedBox(height: 14),
              _buildCabinDropdown(),
            ] else
              Row(
                children: [
                  Expanded(
                    child: _buildPassengerDropdown(),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: _buildCabinDropdown(),
                  ),
                ],
              ),
          ],

          const SizedBox(height: 24),

          SizedBox(
            height: 50,
            child: ElevatedButton.icon(
              onPressed: _busy ? null : _search,
              icon: _busy
                  ? SizedBox(
                      width: 17,
                      height: 17,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: scheme.onPrimary,
                      ),
                    )
                  : const Icon(
                      Icons.search_rounded,
                      size: 18,
                    ),
              label: Text(
                _busy
                    ? context.tr('flights.searching')
                    : context.tr('flights.search'),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: context.brandFill,
                foregroundColor: context.onBrandFill,
                disabledBackgroundColor: colors.borderStrong,
                disabledForegroundColor: scheme.onPrimary,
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
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Form components
  // ---------------------------------------------------------------------------

  Widget _sectionLabel(String label) {
    final colors = context.triporaColors;

    return Text(
      label,
      style: TextStyle(
        color: colors.textMuted,
        fontSize: 9,
        fontWeight: FontWeight.w800,
        letterSpacing: 1.1,
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    required String? Function(String?) validator,
  }) {
    return TextFormField(
      controller: controller,
      textCapitalization: TextCapitalization.words,
      decoration: _inputDecoration(
        label: label,
        hint: hint,
        icon: icon,
      ),
      validator: validator,
    );
  }

  Widget _buildDateField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    required VoidCallback onTap,
    String? Function(String?)? validator,
  }) {
    return TextFormField(
      controller: controller,
      readOnly: true,
      onTap: onTap,
      decoration: _inputDecoration(
        label: label,
        hint: null,
        icon: icon,
      ),
      validator: validator,
    );
  }

  InputDecoration _inputDecoration({
    required String label,
    required String? hint,
    required IconData icon,
  }) {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: Icon(
        icon,
        size: 19,
        color: colors.textMuted,
      ),
      filled: true,
      fillColor: colors.surface.withValues(alpha: 0.35),
      contentPadding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: 15,
      ),
      labelStyle: TextStyle(
        color: colors.textMuted,
        fontSize: 13,
      ),
      hintStyle: TextStyle(
        color: colors.textMuted,
        fontSize: 13,
      ),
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
          width: 1.4,
        ),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(8),
        ),
        borderSide: BorderSide(
          color: scheme.error,
        ),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(8),
        ),
        borderSide: BorderSide(
          color: scheme.error,
          width: 1.4,
        ),
      ),
    );
  }

  Widget _buildDateModeSelector() {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    // Below ~380 px the icons (and the selected tick) pushed the labels
    // onto two lines ("Exact / date"). The selection styling is unchanged.
    final narrow = MediaQuery.sizeOf(context).width < 380;

    return SegmentedButton<String>(
      showSelectedIcon: !narrow,
      segments: [
        ButtonSegment(
          value: 'date',
          label: Text(
            context.tr('flights.exactDate'),
          ),
          icon: narrow
              ? null
              : const Icon(
                  Icons.calendar_today_outlined,
                  size: 16,
                ),
        ),
        ButtonSegment(
          value: 'month',
          label: Text(
            context.tr('flights.wholeMonth'),
          ),
          icon: narrow
              ? null
              : const Icon(
                  Icons.date_range_outlined,
                  size: 16,
                ),
        ),
      ],
      selected: {_dateMode},
      onSelectionChanged: (selection) {
        setState(() {
          _dateMode = selection.first;
          _depart.clear();
        });
      },
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) {
            if (states.contains(WidgetState.selected)) {
              return scheme.onPrimary;
            }

            return scheme.primary;
          },
        ),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) {
            if (states.contains(WidgetState.selected)) {
              return scheme.primary;
            }

            return colors.surface;
          },
        ),
        side: WidgetStateProperty.all(
          BorderSide(
            color: colors.borderStrong,
          ),
        ),
      ),
    );
  }

  Widget _buildPassengerDropdown() {
    return DropdownButtonFormField<int>(
      initialValue: _passengers,
      isExpanded: true,
      decoration: _inputDecoration(
        label: context.tr('flights.passengers'),
        hint: null,
        icon: Icons.groups_outlined,
      ),
      items: [
        for (var i = 1; i <= 9; i++)
          DropdownMenuItem(
            value: i,
            child: Text('$i'),
          ),
      ],
      onChanged: (v) {
        if (v != null) {
          setState(() => _passengers = v);
        }
      },
    );
  }

  Widget _buildCabinDropdown() {
    return DropdownButtonFormField<String>(
      initialValue: _cabin,
      isExpanded: true,
      decoration: _inputDecoration(
        label: context.tr('flights.cabin'),
        hint: null,
        icon: Icons.airline_seat_recline_extra,
      ),
      items: [
        DropdownMenuItem(
          value: 'economy',
          child: Text(
            context.tr('flights.economy'),
          ),
        ),
        DropdownMenuItem(
          value: 'premium_economy',
          child: Text(
            context.tr('flights.premiumEconomy'),
          ),
        ),
        DropdownMenuItem(
          value: 'business',
          child: Text(
            context.tr('flights.business'),
          ),
        ),
        DropdownMenuItem(
          value: 'first',
          child: Text(
            context.tr('flights.first'),
          ),
        ),
      ],
      onChanged: (v) {
        if (v != null) {
          setState(() => _cabin = v);
        }
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Results
  // ---------------------------------------------------------------------------

  Widget _buildResults() {
    final colors = context.triporaColors;
    final visible = _visibleOffers();
    // The phrase carries the number ("3 flights").
    final resultText = context.tr(
      visible.length == 1 ? 'flights.result' : 'flights.results',
      params: {'n': '${visible.length}'},
    );
    // The direct-only filter removed every result: no "0 flights" count,
    // the empty state below explains it and offers "Show all flights".
    final filteredOutAll = _directOnly && visible.isEmpty && _offers.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!filteredOutAll) ...[
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context
                        .tr('flights.availableFlights')
                        .toUpperCase(),
                    style: TextStyle(
                      color: colors.textMuted,
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.1,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    resultText,
                    style: GoogleFonts.notoSerif(
                      color: context.headingColor,
                      fontSize: 27,
                      height: 1.15,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.4,
                    ),
                  ),
                  if (_directOnly && visible.length != _offers.length) ...[
                    const SizedBox(height: 4),
                    Text(
                      context.tr(
                        'flights.showingOf',
                        params: {
                          'shown': '${visible.length}',
                          'n': '${_offers.length}',
                        },
                      ),
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),

        const SizedBox(height: 16),
        ],

        if (_offers.isNotEmpty) ...[
          FlightResultsToolbar(
            sort: _sort,
            directOnly: _directOnly,
            onSortChanged: _setSort,
            onDirectOnlyChanged: _setDirectOnly,
          ),
          const SizedBox(height: 16),
        ],

        if (_offers.isEmpty)
          FlightMessageState(
            key: const Key('flight-empty-state'),
            icon: Icons.search_off_rounded,
            title: context.tr('flights.noFlights'),
            message: context.tr('flights.noFlightsDescription'),
          )
        else if (visible.isEmpty)
          FlightMessageState(
            key: const Key('flight-no-direct-state'),
            icon: Icons.filter_alt_off_rounded,
            title: context.tr('flights.noDirectFlights'),
            message: context.tr('flights.noDirectFlightsDescription'),
            actionLabel: context.tr('flights.showAllFlights'),
            onAction: () => _setDirectOnly(false),
          )
        else
          // ObjectKey keeps each card's expanded state with its flight
          // when the list is re-sorted or filtered.
          for (final offer in visible)
            FlightResultCard(key: ObjectKey(offer), offer: offer),

        if (_disclaimer != null) ...[
          const SizedBox(height: 16),
          GlassSurface(
            variant: GlassVariant.card,
            padding: const EdgeInsets.all(14),
            borderRadius: BorderRadius.circular(GlassRadius.sm),
            elevation: 0,
            child: Text(
              _disclaimer!,
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: colors.textMuted,
              ),
            ),
          ),
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Validation
  // ---------------------------------------------------------------------------

  String? _locationValidator(String? value) {
    if (value == null || value.trim().isEmpty) {
      return context.tr('flights.locationRequired');
    }

    return null;
  }

  // ---------------------------------------------------------------------------
  // Date pickers
  // ---------------------------------------------------------------------------

  Future<void> _pickDate(
    TextEditingController controller,
  ) async {
    final now = DateTime.now();

    final picked = await showDatePicker(
      context: context,
      initialDate: controller.text.isNotEmpty
          ? (DateTime.tryParse(controller.text) ?? now)
          : now,
      firstDate: now,
      lastDate: now.add(
        const Duration(days: 365),
      ),
      builder: (context, child) {
        final colors = context.triporaColors;
        final scheme = Theme.of(context).colorScheme;

        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: scheme.copyWith(
                  primary: scheme.primary,
                  surface: colors.surface,
                ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null) {
      controller.text =
          '${picked.year.toString().padLeft(4, '0')}-'
          '${picked.month.toString().padLeft(2, '0')}-'
          '${picked.day.toString().padLeft(2, '0')}';
    }
  }

  Future<void> _pickDepart() {
    if (_dateMode == 'month') {
      return _pickMonth(_depart);
    }

    return _pickDate(_depart);
  }

  Future<void> _pickMonth(
    TextEditingController controller,
  ) async {
    final now = DateTime.now();

    final picked = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: DateTime(
        now.year,
        now.month,
      ),
      lastDate: now.add(
        const Duration(days: 365),
      ),
      helpText: context.tr(
        'flights.selectTravelMonth',
      ),
      builder: (context, child) {
        final colors = context.triporaColors;
        final scheme = Theme.of(context).colorScheme;

        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: scheme.copyWith(
                  primary: scheme.primary,
                  surface: colors.surface,
                ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null) {
      controller.text =
          '${picked.year.toString().padLeft(4, '0')}-'
          '${picked.month.toString().padLeft(2, '0')}';
    }
  }
}
