import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/l10n/weather_availability_strings.dart';
import '../../core/l10n/weather_strings.dart';
import '../../core/design/glass/glass_background.dart';
import '../../core/design/glass/glass_surface.dart';
import '../../core/design/glass/glass_tokens.dart';
import '../../core/preferences/app_preferences.dart';
import '../../core/theme/app_theme.dart';
import '../../models/trip_model.dart';
import '../../services/weather_service.dart';

/// Displays the OpenWeather forecast for a trip.
///
/// Fetches from `GET /api/trips/<id>/weather`.
/// The backend handles geocoding + forecast, so no API key is needed
/// in Flutter.
///
/// The forecast reaches about 5 days ahead. Trip days beyond it are shown
/// as "Forecast not available yet"; no weather is invented for them.
///
/// States:
/// loading
/// success (with an optional not-yet-available range for later days)
/// no-dates
/// no-destination
/// geocoding-failed
/// ambiguous-destination
/// country-only-destination (a city is needed)
/// forecast-not-yet-available
/// forecast-unavailable
/// trip-ended
/// network-error
/// manual-refresh
class TripWeatherScreen extends StatefulWidget {
  final TripModel trip;

  const TripWeatherScreen({
    super.key,
    required this.trip,
  });

  @override
  State<TripWeatherScreen> createState() => _TripWeatherScreenState();
}

class _TripWeatherScreenState extends State<TripWeatherScreen> {
  // ---------------------------------------------------------------------------
  // COLORS
  // ---------------------------------------------------------------------------

  static const Color _midnightDark = Color(0xFF070235);
  static const Color _white = Colors.white;
  static const Color _slate300 = Color(0xFFCBD5E1);

  // ---------------------------------------------------------------------------
  // STATE
  // ---------------------------------------------------------------------------

  bool _isLoading = true;
  String? _error;
  Map<String, dynamic>? _data;

  // ---------------------------------------------------------------------------
  // WEATHER ICONS
  // ---------------------------------------------------------------------------

  static const Map<String, IconData> _iconMap = {
    'clear': Icons.wb_sunny_outlined,
    'mostly_clear': Icons.wb_sunny_outlined,
    'partly_cloudy': Icons.cloud_outlined,
    'cloudy': Icons.cloud_outlined,
    'fog': Icons.foggy,
    'drizzle': Icons.grain_outlined,
    'rain': Icons.umbrella_outlined,
    'freezing_rain': Icons.ac_unit_outlined,
    'snow': Icons.ac_unit_outlined,
    'thunderstorm': Icons.thunderstorm_outlined,
    'unknown': Icons.help_outline,
  };

  // ---------------------------------------------------------------------------
  // LIFECYCLE
  // ---------------------------------------------------------------------------

  @override
  void initState() {
    super.initState();
    _load();
  }

  // ---------------------------------------------------------------------------
  // DATA LOADING
  // ---------------------------------------------------------------------------

  Future<void> _load({bool force = false}) async {
    if (mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }

    try {
      final data = await WeatherService.fetchWeather(
        widget.trip.id!,
        force: force,
      );

      if (!mounted) return;

      setState(() {
        _data = data;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '').trim();
        _isLoading = false;
      });
    }
  }

  // ---------------------------------------------------------------------------
  // BUILD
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
    final lang = AppPreferences.instance.language;

    return GlassBackground(
      child: Scaffold(
      backgroundColor: Colors.transparent,
      body: CustomScrollView(
        slivers: [
          _buildAppBar(context, lang),
          SliverToBoxAdapter(
            // Readable column on wide windows; unchanged on phones.
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 920),
                child: _buildBody(context, lang),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // APP BAR
  // ---------------------------------------------------------------------------

  Widget _buildAppBar(
    BuildContext context,
    String lang,
  ) {
    return SliverAppBar(
      expandedHeight: 140,
      pinned: true,
      backgroundColor: _midnightDark,
      leading: IconButton(
        icon: const Icon(
          Icons.arrow_back_ios_new,
          color: _white,
          size: 18,
        ),
        onPressed: () {
          Navigator.of(context).maybePop();
        },
      ),
      flexibleSpace: FlexibleSpaceBar(
        titlePadding: const EdgeInsetsDirectional.only(
          start: 20,
          bottom: 16,
        ),
        title: Text(
          context.tr('weather.title'),
          style: const TextStyle(
            fontFamily: 'Manrope',
            color: _white,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        background: Container(
          decoration: const BoxDecoration(
            color: _midnightDark,
          ),
          child: Align(
            alignment: Alignment.bottomLeft,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(
                start: 20,
                bottom: 48,
              ),
              child: Text(
                widget.trip.destination,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'Noto Serif',
                  color: Color(0xFF94A3B8),
                  fontSize: 13,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ),
          ),
        ),
      ),
      actions: [
        if (!_isLoading)
          IconButton(
            tooltip: context.tr('weather.refresh'),
            icon: const Icon(
              Icons.refresh,
              color: _slate300,
              size: 20,
            ),
            onPressed: () => _load(force: true),
          ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // BODY
  // ---------------------------------------------------------------------------

  Widget _buildBody(
    BuildContext context,
    String lang,
  ) {
    if (_isLoading) {
      return _buildLoading(context);
    }

    if (_error != null) {
      return _buildError(
        context,
        _error!,
        lang,
      );
    }

    if (_data == null) {
      return _buildError(
        context,
        context.tr('weather.unknownError'),
        lang,
      );
    }

    final available = _data!['available'] as bool? ?? false;

    if (!available) {
      final reason = _data!['reason'] as String? ?? 'unknown';

      final message = _data!['message'] as String? ?? '';

      return _buildUnavailable(
        context,
        reason,
        message,
        lang,
      );
    }

    return _buildForecast(
      context,
      lang,
    );
  }

  // ---------------------------------------------------------------------------
  // LOADING
  // ---------------------------------------------------------------------------

  Widget _buildLoading(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 80),
      child: Center(
        child: CircularProgressIndicator(
          color: context.appStatus.info,
          strokeWidth: 2.5,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // ERROR
  // ---------------------------------------------------------------------------

  Widget _buildError(
    BuildContext context,
    String message,
    String lang,
  ) {
    final colors = context.triporaColors;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        20,
        40,
        20,
        40,
      ),
      child: Column(
        children: [
          Icon(
            Icons.cloud_off_outlined,
            color: colors.textMuted,
            size: 56,
          ),
          const SizedBox(height: 16),
          Text(
            context.tr('weather.error'),
            style: TextStyle(
              fontFamily: 'Manrope',
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: colors.textMuted,
            ),
          ),
          const SizedBox(height: 20),
          _retryButton(
            context,
            lang,
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // UNAVAILABLE
  // ---------------------------------------------------------------------------

  Widget _buildUnavailable(
    BuildContext context,
    String reason,
    String message,
    String lang,
  ) {
    final colors = context.triporaColors;
    final appStatus = context.appStatus;

    IconData icon;
    Color iconColor;
    var text = message;

    switch (reason) {
      case 'missing_dates':
        icon = Icons.date_range_outlined;
        iconColor = appStatus.warning;
        break;

      case 'no_destination':
        icon = Icons.location_off_outlined;
        iconColor = colors.textMuted;
        break;

      case 'geocoding_failed':
        icon = Icons.location_off_outlined;
        iconColor = appStatus.warning;
        break;

      case 'trip_ended':
        icon = Icons.check_circle_outline;
        iconColor = appStatus.success;
        break;

      case 'ambiguous_destination':
        icon = Icons.location_searching;
        iconColor = appStatus.warning;
        text = context.trWeatherAvailability(
          'weatherAvailability.ambiguous',
        );
        break;

      case 'country_only_destination':
        icon = Icons.location_city_outlined;
        iconColor = appStatus.warning;
        text = context.trWeatherAvailability(
          'weatherAvailability.countryOnly',
        );
        break;

      case 'forecast_not_yet_available':
        icon = Icons.schedule_outlined;
        iconColor = colors.textMuted;
        text = '${context.trWeatherAvailability('weatherAvailability.notYet')}\n'
            '${context.trWeatherAvailability('weatherAvailability.notYetDetail')}';
        break;

      default:
        icon = Icons.cloud_off_outlined;
        iconColor = colors.textMuted;
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        20,
        40,
        20,
        40,
      ),
      child: Column(
        children: [
          Icon(
            icon,
            color: iconColor,
            size: 56,
          ),
          const SizedBox(height: 16),
          Text(
            text.isNotEmpty
                ? text
                : context.tr('weather.unavailable'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Manrope',
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 20),
          _retryButton(
            context,
            lang,
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // FORECAST
  // ---------------------------------------------------------------------------

  Widget _buildForecast(
    BuildContext context,
    String lang,
  ) {
    final colors = context.triporaColors;
    final appStatus = context.appStatus;

    final location =
        _data!['location'] as Map<String, dynamic>? ?? {};

    final dates =
        _data!['dates'] as Map<String, dynamic>? ?? {};

    final forecast =
        _data!['forecast'] as List? ?? [];

    final locName =
        location['name'] as String? ?? '';

    final locCountry =
        location['country'] as String? ?? '';

    final forecastStart =
        dates['forecastStart'] as String? ?? '';

    final forecastEnd =
        dates['forecastEnd'] as String? ?? '';

    final unavailableFrom =
        dates['unavailableFrom'] as String? ?? '';

    final unavailableTo =
        dates['unavailableTo'] as String? ?? '';

    final currency =
        AppPreferences.instance.currency;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        16,
        16,
        16,
        32,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // -------------------------------------------------------------------
          // LOCATION
          // -------------------------------------------------------------------

          if (locName.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 7,
              ),
              decoration: BoxDecoration(
                color: appStatus.info.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: appStatus.info.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.location_on_outlined,
                    size: 14,
                    color: appStatus.info,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      [
                        locName,
                        locCountry,
                      ].where((s) => s.isNotEmpty).join(', '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      // The info hue is kept on the icon and tint; the
                      // label uses primary text (info on its own 10% tint
                      // is 3.95:1 in light mode).
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: context.triporaColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          if (locName.isNotEmpty)
            const SizedBox(height: 12),

          // -------------------------------------------------------------------
          // DATE RANGE
          // -------------------------------------------------------------------

          if (forecastStart.isNotEmpty)
            Text(
              '${_formatDate(forecastStart, lang)} – '
              '${_formatDate(forecastEnd, lang)}',
              style: TextStyle(
                fontSize: 12,
                color: colors.textMuted,
                fontWeight: FontWeight.w500,
              ),
            ),

          const SizedBox(height: 20),

          // -------------------------------------------------------------------
          // FORECAST CARDS
          // -------------------------------------------------------------------

          if (forecast.isEmpty)
            _buildEmptyForecast(
              context,
              lang,
            )
          else
            ...forecast.map(
              (day) => _buildDayCard(
                context,
                day as Map<String, dynamic>,
                currency,
                lang,
              ),
            ),

          // Later trip days are beyond the forecast window.
          if (forecast.isNotEmpty && unavailableFrom.isNotEmpty)
            _buildNotYetAvailable(
              context,
              unavailableFrom,
              unavailableTo,
              lang,
            ),

          const SizedBox(height: 24),

          // -------------------------------------------------------------------
          // ATTRIBUTION
          // -------------------------------------------------------------------

          Center(
            child: Text(
              context.tr('weather.attribution'),
              style: TextStyle(
                fontSize: 11,
                color: colors.textMuted,
                fontFamily: 'Manrope',
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // DAY CARD
  // ---------------------------------------------------------------------------

  Widget _buildDayCard(
    BuildContext context,
    Map<String, dynamic> day,
    String currency,
    String lang,
  ) {
    final colors = context.triporaColors;
    final appStatus = context.appStatus;

    final dateStr =
        day['date'] as String? ?? '';

    final iconCode =
        day['icon'] as String? ?? 'unknown';

    final fallbackLabel =
        day['label'] as String? ?? '';

    final label = _weatherLabel(
      context,
      iconCode,
      fallbackLabel,
    );

    final tempMax =
        day['tempMax'];

    final tempMin =
        day['tempMin'];

    final precipProb =
        day['precipitationProbability'];

    final icon =
        _iconMap[iconCode] ??
            Icons.help_outline;

    Color accent;

    switch (iconCode) {
      case 'clear':
      case 'mostly_clear':
        accent = appStatus.warning;
        break;

      case 'rain':
      case 'drizzle':
      case 'freezing_rain':
        accent = appStatus.info;
        break;

      case 'snow':
        accent = appStatus.info;
        break;

      case 'thunderstorm':
        accent = appStatus.warning;
        break;

      default:
        accent = colors.textMuted;
    }

    return GlassSurface(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      borderRadius: BorderRadius.circular(GlassRadius.sm),
      child: Row(
        children: [
          // -------------------------------------------------------------------
          // DAY + DATE
          // -------------------------------------------------------------------

          SizedBox(
            width: 72,
            child: Column(
              crossAxisAlignment:
                  CrossAxisAlignment.start,
              children: [
                Text(
                  _dayName(
                    dateStr,
                    lang,
                  ),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
                Text(
                  _formatDate(
                    dateStr,
                    lang,
                  ),
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.textMuted,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(width: 12),

          // -------------------------------------------------------------------
          // WEATHER ICON
          // -------------------------------------------------------------------

          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              icon,
              size: 22,
              color: accent,
            ),
          ),

          const SizedBox(width: 14),

          // -------------------------------------------------------------------
          // WEATHER LABEL
          // -------------------------------------------------------------------

          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: colors.textMuted,
              ),
            ),
          ),

          // -------------------------------------------------------------------
          // TEMPERATURE + PRECIPITATION
          // -------------------------------------------------------------------

          Flexible(
            fit: FlexFit.loose,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Text(
                    '${_fmtTemp(tempMax)}°',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: colors.textPrimary,
                    ),
                  ),
                  Text(
                    ' / ${_fmtTemp(tempMin)}°',
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.textMuted,
                    ),
                  ),
                  if (precipProb != null) ...[
                    const SizedBox(width: 10),
                    Column(
                      children: [
                        Icon(
                          Icons.water_drop_outlined,
                          size: 14,
                          color: appStatus.info,
                        ),
                        Text(
                          '$precipProb%',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: appStatus.info,
                          ),
                        ),
                      ],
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

  // ---------------------------------------------------------------------------
  // EMPTY FORECAST
  // ---------------------------------------------------------------------------

  // ---------------------------------------------------------------------------
  // DAYS BEYOND THE FORECAST WINDOW
  // ---------------------------------------------------------------------------

  Widget _buildNotYetAvailable(
    BuildContext context,
    String from,
    String to,
    String lang,
  ) {
    final colors = context.triporaColors;
    final range = from == to || to.isEmpty
        ? _formatDate(from, lang)
        : '${_formatDate(from, lang)} – ${_formatDate(to, lang)}';

    return GlassSurface(
      key: const ValueKey('weather-not-yet-available'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      borderRadius: BorderRadius.circular(GlassRadius.sm),
      child: Row(
        children: [
          Icon(
            Icons.schedule_outlined,
            color: colors.textMuted,
            size: 28,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  range,
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.textMuted,
                  ),
                ),
                Text(
                  context.trWeatherAvailability('weatherAvailability.notYet'),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
                Text(
                  context.trWeatherAvailability(
                    'weatherAvailability.notYetDetail',
                  ),
                  style: TextStyle(
                    fontSize: 12,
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

  Widget _buildEmptyForecast(
    BuildContext context,
    String lang,
  ) {
    final colors = context.triporaColors;

    return Padding(
      padding: const EdgeInsets.only(top: 32),
      child: Column(
        children: [
          Icon(
            Icons.calendar_today_outlined,
            color: colors.textMuted,
            size: 44,
          ),
          const SizedBox(height: 12),
          Text(
            context.tr('weather.noForecast'),
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: colors.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // RETRY
  // ---------------------------------------------------------------------------

  Widget _retryButton(
    BuildContext context,
    String lang,
  ) {
    final appStatus = context.appStatus;

    return OutlinedButton.icon(
      onPressed: () => _load(force: true),
      icon: const Icon(
        Icons.refresh,
        size: 16,
      ),
      label: Text(
        context.tr('weather.retry'),
      ),
      style: OutlinedButton.styleFrom(
        foregroundColor: appStatus.info,
        side: BorderSide(
          color: appStatus.info,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: 20,
          vertical: 10,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // WEATHER LABEL LOCALIZATION
  // ---------------------------------------------------------------------------

  String _weatherLabel(
    BuildContext context,
    String iconCode,
    String fallback,
  ) {
    switch (iconCode) {
      case 'clear':
        return context.trWeather('weather.clear');

      case 'mostly_clear':
        return context.trWeather('weather.mostlyClear');

      case 'partly_cloudy':
        return context.trWeather('weather.partlyCloudy');

      case 'cloudy':
        return context.trWeather('weather.cloudy');

      case 'fog':
        return context.trWeather('weather.fog');

      case 'drizzle':
        return context.trWeather('weather.drizzle');

      case 'rain':
        return context.trWeather('weather.rain');

      case 'freezing_rain':
        return context.trWeather('weather.freezingRain');

      case 'snow':
        return context.trWeather('weather.snow');

      case 'thunderstorm':
        return context.trWeather('weather.thunderstorm');

      default:
        return fallback;
    }
  }

  // ---------------------------------------------------------------------------
  // HELPERS
  // ---------------------------------------------------------------------------

  static String _fmtTemp(dynamic value) {
    if (value == null) {
      return '--';
    }

    if (value is num) {
      return value.round().toString();
    }

    return value.toString();
  }

  static String _formatDate(
    String dateStr,
    String lang,
  ) {
    if (dateStr.isEmpty) {
      return '';
    }

    try {
      final date = DateTime.parse(dateStr);
      final locale = _localeTag(lang);

      return DateFormat(
        'd MMM',
        locale,
      ).format(date);
    } catch (_) {
      return dateStr;
    }
  }

  static String _dayName(
    String dateStr,
    String lang,
  ) {
    if (dateStr.isEmpty) {
      return '';
    }

    try {
      final date = DateTime.parse(dateStr);
      final locale = _localeTag(lang);

      return DateFormat.EEEE(
        locale,
      ).format(date);
    } catch (_) {
      return '';
    }
  }

  static String _localeTag(String lang) {
    const map = {
      'en': 'en',
      'es': 'es',
      'fr': 'fr',
      'de': 'de',
      'it': 'it',
      'pt': 'pt_BR',
    };

    return map[lang] ?? 'en';
  }
}