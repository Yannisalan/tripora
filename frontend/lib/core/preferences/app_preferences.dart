import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/rates_service.dart';

/// App-wide user preferences (language + currency).
///
/// Singleton [ChangeNotifier]: any widget can listen to it (or read values
/// directly) and every change is applied instantly, persisted locally in
/// SharedPreferences, and made available for the backend sync in the caller
/// (e.g. ProfileScreen -> PATCH /api/auth/me).
///
/// Money formatting routes through [formatMoney] which converts the given
/// amount from its own currency into the user's preferred currency using the
/// cached USD rate table. If rates are unavailable it honestly fallbacks to
/// the source currency label rather than quietly producing a wrong number.
class AppPreferences extends ChangeNotifier {
  AppPreferences._();

  static final AppPreferences instance = AppPreferences._();

  // ============================================================
  // VOCABULARY (kept in sync with backend VALID_LANGUAGES /
  // VALID_CURRENCIES in routes/auth.py)
  // ============================================================

  static const List<String> validLanguages = [
    'en',
    'es',
    'fr',
    'de',
    'it',
    'pt',
  ];

  static const List<String> validCurrencies = [
    'USD',
    'EUR',
    'GBP',
    'CAD',
    'AUD',
    'AED',
    'JPY',
    'CHF',
    'INR',
    'CFA',
  ];

  static const Map<String, String> _symbols = {
    'USD': r'$',
    'EUR': '€',
    'GBP': '£',
    'CAD': r'CA$',
    'AUD': r'A$',
    'AED': 'AED ',
    'JPY': '¥',
    'CHF': 'CHF ',
    'INR': '₹',
    'CFA': 'CFA ',
  };

  static const String _languageKey = 'preferred_language';
  static const String _currencyKey = 'preferred_currency';
  static const String _themeModeKey = 'preferred_theme_mode';
  /// Versioned AI-consent key. Bump the suffix whenever the AI disclosure
  /// (`planner.aiDisclosureBody`) changes materially, so everyone is asked
  /// again. v2 (2026-11): Groq named as provider, United States processing,
  /// full list of data sent. The v1 key (`ai_consent_given`) is no longer
  /// read, so an earlier acceptance never counts as consent to v2.
  static const String aiConsentKey = 'ai_consent_v2';

  /// Key used by the first (pre-Groq) disclosure. Kept only so tests can
  /// prove it is ignored; never read or written by the app.
  static const String legacyAiConsentKey = 'ai_consent_given';

  // ============================================================
  // STATE
  // ============================================================

  String _language = 'en';
  String _currency = 'USD';
  ThemeMode _themeMode = ThemeMode.system;
  bool _aiConsentGiven = false;

  Map<String, double> _usdRates = const {};
  bool _ratesLoaded = false;
  bool _loadedFromStorage = false;

  String get language => _language;

  String get currency => _currency;

  ThemeMode get themeMode => _themeMode;

  Locale get locale => Locale(_language);

  bool get ratesLoaded => _ratesLoaded;

  /// Whether preferences were successfully restored from local storage.
  /// Used to avoid clobbering locally-chosen prefs from backend values.
  bool get loadedFromStorage => _loadedFromStorage;

  /// Whether the user has accepted the CURRENT version of the third-party AI
  /// disclosure ([aiConsentKey]). Persisted locally so the disclosure is
  /// shown once per version.
  bool get aiConsentGiven => _aiConsentGiven;

  static String symbolFor(String code) => _symbols[code] ?? '$code ';

  // ============================================================
  // PERSISTENCE
  // ============================================================

  /// Restores the persisted language/currency (called once at startup).
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();

    final storedLanguage = prefs.getString(_languageKey);
    final storedCurrency = prefs.getString(_currencyKey);
    final storedThemeMode = prefs.getString(_themeModeKey);

    _aiConsentGiven = prefs.getBool(aiConsentKey) ?? false;

    if (storedLanguage != null && validLanguages.contains(storedLanguage)) {
      _language = storedLanguage;
    }

    if (storedCurrency != null && validCurrencies.contains(storedCurrency)) {
      _currency = storedCurrency;
    }

    if (storedThemeMode != null) {
      _themeMode = _parseThemeMode(storedThemeMode);
    }

    _loadedFromStorage = storedLanguage != null || storedCurrency != null || storedThemeMode != null;

    notifyListeners();
  }

  static ThemeMode _parseThemeMode(String value) {
    switch (value) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }

  static String _themeModeToString(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return 'light';
      case ThemeMode.dark:
        return 'dark';
      case ThemeMode.system:
        return 'system';
    }
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();

    await prefs.setString(_languageKey, _language);
    await prefs.setString(_currencyKey, _currency);
    await prefs.setString(_themeModeKey, _themeModeToString(_themeMode));
    await prefs.setBool(aiConsentKey, _aiConsentGiven);
  }

  // ============================================================
  // SETTERS (instant application + local persistence)
  // ============================================================

  /// Applies [newLanguage] immediately, notifies listeners, and persists it.
  /// Invalid codes are ignored so a stale SharedPreferences value can never
  /// leave the app in a broken state.
  Future<void> setLanguage(String newLanguage) async {
    if (!validLanguages.contains(newLanguage) || newLanguage == _language) {
      return;
    }

    _language = newLanguage;
    notifyListeners();
    await _persist();
  }

  /// Applies [newCurrency] immediately, notifies listeners, and persists it.
  Future<void> setCurrency(String newCurrency) async {
    if (!validCurrencies.contains(newCurrency) || newCurrency == _currency) {
      return;
    }

    _currency = newCurrency;
    notifyListeners();
    await _persist();

    // Refresh the conversion table in the background so amounts in the new
    // currency render as soon as possible.
    unawaited(ensureRates());
  }

  /// Applies [newMode] immediately, notifies listeners, and persists it.
  Future<void> setThemeMode(ThemeMode newMode) async {
    if (newMode == _themeMode) return;

    _themeMode = newMode;
    notifyListeners();
    await _persist();
  }

  /// Records that the user has seen and accepted the current third-party AI
  /// disclosure. Persisted under [aiConsentKey]; re-prompted only when that
  /// key's version changes.
  Future<void> setAiConsentGiven(bool given) async {
    if (given == _aiConsentGiven) return;

    _aiConsentGiven = given;
    notifyListeners();
    await _persist();
  }

  // ============================================================
  // RATES
  // ============================================================

  /// Loads (or refreshes) the USD rate table. Best-effort: failure never
  /// throws — the UI simply keeps rendering amounts in their source currency.
  Future<void> ensureRates({bool force = false}) async {
    try {
      final rates = await RatesService.fetchUsdRates(force: force);
      // Listeners rebuild the whole app, so only tell them about new rates.
      if (_ratesLoaded && identical(rates, _usdRates)) return;
      _usdRates = rates;
      _ratesLoaded = true;
    } catch (error) {
      debugPrint('RATES FETCH ERROR: $error');
      return;
    }

    notifyListeners();
  }

  double? _usdRateFor(String code) {
    if (code == 'USD') {
      return 1.0;
    }

    return _usdRates[code];
  }

  /// Whether [convert] can really convert [from] into [to] (default: current
  /// preference) with the rates loaded now. Read-only: it uses the same
  /// rate lookup and condition as [convert] and [formatMoney], and changes
  /// neither. Lets a caller show an unconvertible amount in its own
  /// currency instead.
  bool canConvert(String from, {String? to}) {
    final source = from.toUpperCase();
    final target = (to ?? _currency).toUpperCase();
    if (source == target) return true;
    final fromRate = _usdRateFor(source);
    final toRate = _usdRateFor(target);
    return fromRate != null && toRate != null && fromRate > 0;
  }

  /// Converts [value] from [from] currency into [to] (default: current
  /// preference). Returns the original value when no rate data is available.
  double convert(num value, {required String from, String? to}) {
    final target = (to ?? _currency).toUpperCase();
    final fromRate = _usdRateFor(from.toUpperCase());
    final toRate = _usdRateFor(target);

    if (fromRate == null || toRate == null || fromRate <= 0) {
      return value.toDouble();
    }

    return value.toDouble() * toRate / fromRate;
  }

  /// Formats [value] as a money string in the user's preferred currency,
  /// converting it from [from]. When conversion is impossible it shows the
  /// amount with an explicit source-code suffix so the number is never
  /// silently mislabelled.
  String formatMoney(
    num value, {
    required String from,
    String? to,
    int decimals = 2,
  }) {
    final target = (to ?? _currency).toUpperCase();
    final source = from.toUpperCase();

    final fromRate = _usdRateFor(source);
    final toRate = _usdRateFor(target);

    final String formatted;
    final String suffix;

    if (fromRate != null && toRate != null && fromRate > 0) {
      final converted = value.toDouble() * toRate / fromRate;
      formatted = converted.toStringAsFixed(decimals);
      suffix = '';
    } else {
      formatted = value.toDouble().toStringAsFixed(decimals);
      suffix = (source == target) ? '' : ' $source';
    }

    return '${symbolFor(target)}$formatted$suffix';
  }
}