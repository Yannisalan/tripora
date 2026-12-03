import 'package:flutter/widgets.dart';

import '../preferences/app_preferences.dart';

/// Localized text for weather that cannot be shown: trip dates beyond the
/// forecast window ("not available yet"), destinations that match more
/// than one place, and country-only destinations (a city is needed).
///
/// The forecast provider (OpenWeather, free plan) reaches about 5 days
/// ahead, so a trip can be partly or wholly outside the forecast window.
/// Those dates are labelled as unavailable; no weather is invented for them.
///
/// Same shape and English fallback as [AppLocalizations]. Kept in its own
/// table so it can ship separately from the main string table.
class WeatherAvailabilityStrings {
  WeatherAvailabilityStrings._();

  static const String fallbackLanguage = 'en';

  /// The languages every key must translate.
  static const List<String> languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];

  static const Map<String, Map<String, String>> strings = {
    'weatherAvailability.notYet': {
      'en': 'Forecast not available yet',
      'es': 'Pronóstico aún no disponible',
      'fr': 'Prévisions pas encore disponibles',
      'de': 'Vorhersage noch nicht verfügbar',
      'it': 'Previsioni non ancora disponibili',
      'pt': 'Previsão ainda não disponível',
    },
    'weatherAvailability.notYetDetail': {
      'en': 'Forecasts appear about 5 days before your travel dates.',
      'es': 'Los pronósticos aparecen unos 5 días antes de tus fechas de viaje.',
      'fr': 'Les prévisions apparaissent environ 5 jours avant vos dates de voyage.',
      'de': 'Vorhersagen erscheinen etwa 5 Tage vor deinen Reisedaten.',
      'it': 'Le previsioni compaiono circa 5 giorni prima delle date del viaggio.',
      'pt': 'As previsões aparecem cerca de 5 dias antes das datas da sua viagem.',
    },
    'weatherAvailability.ambiguous': {
      'en': 'Several places match this destination. Add the country to the destination (for example "Paris, France") to see the weather.',
      'es': 'Varios lugares coinciden con este destino. Añade el país al destino (por ejemplo, "París, Francia") para ver el tiempo.',
      'fr': 'Plusieurs lieux correspondent à cette destination. Ajoutez le pays à la destination (par exemple « Paris, France ») pour voir la météo.',
      'de': 'Mehrere Orte passen zu diesem Reiseziel. Füge das Land zum Reiseziel hinzu (zum Beispiel „Paris, Frankreich“), um das Wetter zu sehen.',
      'it': 'Più luoghi corrispondono a questa destinazione. Aggiungi il paese alla destinazione (ad esempio "Parigi, Francia") per vedere il meteo.',
      'pt': 'Vários lugares correspondem a este destino. Adicione o país ao destino (por exemplo, "Paris, França") para ver o tempo.',
    },
    'weatherAvailability.countryOnly': {
      'en': 'Add a city to this destination to see the weather (for example "Tokyo, Japan" instead of "Japan").',
      'es': 'Añade una ciudad a este destino para ver el tiempo (por ejemplo, "Tokio, Japón" en lugar de "Japón").',
      'fr': 'Ajoutez une ville à cette destination pour voir la météo (par exemple « Tokyo, Japon » au lieu de « Japon »).',
      'de': 'Füge diesem Reiseziel eine Stadt hinzu, um das Wetter zu sehen (zum Beispiel „Tokio, Japan“ statt „Japan“).',
      'it': 'Aggiungi una città a questa destinazione per vedere il meteo (ad esempio "Tokyo, Giappone" invece di "Giappone").',
      'pt': 'Adicione uma cidade a este destino para ver o tempo (por exemplo, "Tóquio, Japão" em vez de "Japão").',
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

extension WeatherAvailabilityStringsX on BuildContext {
  /// Translates a `weatherAvailability.*` key into the current app language.
  String trWeatherAvailability(String key) =>
      WeatherAvailabilityStrings.resolve(
        key,
        AppPreferences.instance.language,
      );
}
