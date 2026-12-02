import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../../models/flight_offer.dart';
import '../l10n/app_localizations.dart';
import '../preferences/app_preferences.dart';

/// Display formatting for flight times and durations.
///
/// Flight times are airport-local wall-clock values ([FlightTime]). They
/// are formatted field by field and never shifted into the viewer's time
/// zone.
class FlightFormat {
  FlightFormat._();

  /// The intl locale to format dates with, or null when intl has no date
  /// symbols for [locale].
  ///
  /// The app registers GlobalMaterialLocalizations, which loads date
  /// symbols for all six app languages, so null is only expected for an
  /// unsupported locale or when no localization delegates are present
  /// (plain widget tests). US English is built into intl and always works.
  static String? dateLocale(String locale) {
    if (locale == 'en' ||
        locale.startsWith('en-') ||
        locale.startsWith('en_')) {
      return 'en_US';
    }
    try {
      final verified = Intl.verifiedLocale(
        locale,
        DateFormat.localeExists,
        onFailure: (_) => '',
      );
      return (verified == null || verified.isEmpty) ? null : verified;
    } catch (_) {
      return null;
    }
  }

  /// The current app locale for [context], as a locale tag.
  static String localeOf(BuildContext context) =>
      Localizations.localeOf(context).toLanguageTag();

  static String _two(int n) => n.toString().padLeft(2, '0');

  /// "8:30 AM" / "08:30". Null when only the date is known. Without date
  /// symbols it falls back to a language-neutral 24-hour "08:30", never to
  /// English words in another language's UI.
  static String? time(FlightTime? t, String locale) {
    if (t == null || !t.hasTime) return null;
    final loc = dateLocale(locale);
    if (loc == null) return '${_two(t.value.hour)}:${_two(t.value.minute)}';
    return DateFormat.jm(loc).format(t.value);
  }

  /// "Tue, Dec 1" / "mar. 1 déc.". Without date symbols it falls back to
  /// a language-neutral ISO date "2026-12-01".
  static String? date(FlightTime? t, String locale) {
    if (t == null) return null;
    final loc = dateLocale(locale);
    if (loc == null) {
      final v = t.value;
      return '${v.year}-${_two(v.month)}-${_two(v.day)}';
    }
    return DateFormat.MMMEd(loc).format(t.value);
  }

  /// The intl locale for number formatting (falls back to US English).
  /// Number symbols are built into intl for every locale, so no loading is
  /// needed.
  static String numberLocale(String locale) {
    try {
      return Intl.verifiedLocale(
            locale,
            NumberFormat.localeExists,
            onFailure: (_) => 'en_US',
          ) ??
          'en_US';
    } catch (_) {
      return 'en_US';
    }
  }

  /// A flight price with locale-aware grouping ("$12,345.67",
  /// "12 345,67 €").
  ///
  /// [converted] is the amount already converted into [targetCurrency] (the
  /// user's preference), or null when it could not be converted. Then the
  /// ORIGINAL amount is shown with its OWN currency, never with the user's
  /// symbol. The ISO code is added whenever the shown currency is not the
  /// user's preference ("$742.30 USD"), unless the symbol is already the
  /// code ("CHF 742.30").
  static String price(
    FlightMoney price, {
    required String locale,
    required String targetCurrency,
    required double? converted,
    required String Function(String code) symbolFor,
  }) {
    final target = targetCurrency.toUpperCase();
    final code = converted != null ? target : price.currency;
    final amount = converted ?? price.amount;
    final symbol = symbolFor(code);
    final text = NumberFormat.currency(
      locale: numberLocale(locale),
      name: code,
      symbol: symbol,
    ).format(amount).trim();
    final needsCode = code != target && symbol.trim().toUpperCase() != code;
    return needsCode ? '$text $code' : text;
  }

  /// "Tuesday, December 1, 2026" / "mardi 1 décembre 2026". Without date
  /// symbols it falls back to the language-neutral "2026-12-01".
  static String? longDate(FlightTime? t, String locale) {
    if (t == null) return null;
    final loc = dateLocale(locale);
    if (loc == null) {
      final v = t.value;
      return '${v.year}-${_two(v.month)}-${_two(v.day)}';
    }
    return DateFormat.yMMMMEEEEd(loc).format(t.value);
  }

  /// A flight price as shown to the user: converted into their currency
  /// when rates allow it, else the original amount in its own currency
  /// (see [price]).
  static String displayPrice(BuildContext context, FlightMoney money) {
    final prefs = AppPreferences.instance;
    final converted = prefs.canConvert(money.currency)
        ? prefs.convert(money.amount, from: money.currency)
        : null;
    return price(
      money,
      locale: localeOf(context),
      targetCurrency: prefs.currency,
      converted: converted,
      symbolFor: AppPreferences.symbolFor,
    );
  }

  /// "2h 35m" in the given app language. Null for a missing or
  /// non-positive value.
  static String? duration(int? minutes, String language) {
    if (minutes == null || minutes <= 0) return null;
    final h = minutes ~/ 60;
    final m = minutes % 60;
    if (h == 0) {
      return AppLocalizations.resolve(
        'flights.durationM',
        language,
        params: {'m': '$m'},
      );
    }
    if (m == 0) {
      return AppLocalizations.resolve(
        'flights.durationH',
        language,
        params: {'h': '$h'},
      );
    }
    return AppLocalizations.resolve(
      'flights.durationHM',
      language,
      params: {'h': '$h', 'm': '$m'},
    );
  }
}
