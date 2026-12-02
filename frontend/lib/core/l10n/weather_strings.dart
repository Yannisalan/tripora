import 'package:flutter/widgets.dart';

import '../preferences/app_preferences.dart';

/// Localized forecast condition labels for the trip weather screen, one per
/// backend icon code (clear, mostly_clear, ... thunderstorm).
///
/// Same shape and English fallback as [AppLocalizations]. Kept in its own
/// table so it can ship separately from the main string table.
class WeatherStrings {
  WeatherStrings._();

  static const String fallbackLanguage = 'en';

  /// The languages every key must translate.
  static const List<String> languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];

  static const Map<String, Map<String, String>> strings = {
    'weather.clear': {
      'en': 'Clear',
      'es': 'Despejado',
      'fr': 'Ciel dégagé',
      'de': 'Klar',
      'it': 'Sereno',
      'pt': 'Céu limpo',
    },
    'weather.mostlyClear': {
      'en': 'Mostly clear',
      'es': 'Mayormente despejado',
      'fr': 'Plutôt dégagé',
      'de': 'Überwiegend klar',
      'it': 'Prevalentemente sereno',
      'pt': 'Predominantemente limpo',
    },
    'weather.partlyCloudy': {
      'en': 'Partly cloudy',
      'es': 'Parcialmente nublado',
      'fr': 'Partiellement nuageux',
      'de': 'Teilweise bewölkt',
      'it': 'Parzialmente nuvoloso',
      'pt': 'Parcialmente nublado',
    },
    'weather.cloudy': {
      'en': 'Cloudy',
      'es': 'Nublado',
      'fr': 'Nuageux',
      'de': 'Bewölkt',
      'it': 'Nuvoloso',
      'pt': 'Nublado',
    },
    'weather.fog': {
      'en': 'Fog',
      'es': 'Niebla',
      'fr': 'Brouillard',
      'de': 'Nebel',
      'it': 'Nebbia',
      'pt': 'Nevoeiro',
    },
    'weather.drizzle': {
      'en': 'Drizzle',
      'es': 'Llovizna',
      'fr': 'Bruine',
      'de': 'Nieselregen',
      'it': 'Pioviggine',
      'pt': 'Garoa',
    },
    'weather.rain': {
      'en': 'Rain',
      'es': 'Lluvia',
      'fr': 'Pluie',
      'de': 'Regen',
      'it': 'Pioggia',
      'pt': 'Chuva',
    },
    'weather.freezingRain': {
      'en': 'Freezing rain',
      'es': 'Lluvia helada',
      'fr': 'Pluie verglaçante',
      'de': 'Gefrierender Regen',
      'it': 'Pioggia gelata',
      'pt': 'Chuva congelante',
    },
    'weather.snow': {
      'en': 'Snow',
      'es': 'Nieve',
      'fr': 'Neige',
      'de': 'Schnee',
      'it': 'Neve',
      'pt': 'Neve',
    },
    'weather.thunderstorm': {
      'en': 'Thunderstorm',
      'es': 'Tormenta',
      'fr': 'Orage',
      'de': 'Gewitter',
      'it': 'Temporale',
      'pt': 'Tempestade',
    },
  };

  /// Returns [key] in [language], falling back to English, then to [key].
  static String resolve(String key, String language) {
    final table = strings[key];
    if (table == null) {
      return key;
    }
    return table[language] ?? table[fallbackLanguage] ?? key;
  }
}

extension WeatherStringsX on BuildContext {
  /// Translates a forecast condition `weather.*` key into the current app
  /// language.
  String trWeather(String key) =>
      WeatherStrings.resolve(key, AppPreferences.instance.language);
}
