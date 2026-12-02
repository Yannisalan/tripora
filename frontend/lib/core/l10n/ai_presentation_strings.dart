import 'package:flutter/widgets.dart';

import '../preferences/app_preferences.dart';

/// Localized text for status presentation (the spoken status names that
/// accompany status icons) and for the incomplete-itinerary notice.
///
/// Same shape and English fallback as [AppLocalizations]. Kept in its own
/// table so it can ship separately from the main string table.
class AiPresentationStrings {
  AiPresentationStrings._();

  static const String fallbackLanguage = 'en';

  /// The languages every key must translate.
  static const List<String> languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];

  static const Map<String, Map<String, String>> strings = {
    // Spoken before a status message so it never depends on colour.
    'status.error': {
      'en': 'Error',
      'es': 'Error',
      'fr': 'Erreur',
      'de': 'Fehler',
      'it': 'Errore',
      'pt': 'Erro',
    },
    'status.warning': {
      'en': 'Warning',
      'es': 'Aviso',
      'fr': 'Avertissement',
      'de': 'Warnung',
      'it': 'Avviso',
      'pt': 'Aviso',
    },
    'status.success': {
      'en': 'Success',
      'es': 'Listo',
      'fr': 'Succès',
      'de': 'Erfolgreich',
      'it': 'Fatto',
      'pt': 'Sucesso',
    },
    'status.info': {
      'en': 'Information',
      'es': 'Información',
      'fr': 'Information',
      'de': 'Hinweis',
      'it': 'Informazione',
      'pt': 'Informação',
    },
    'itinerary.incompleteTitle': {
      'en': "Some itinerary details can't be shown",
      'es': 'Algunos detalles del itinerario no se pueden mostrar',
      'fr': "Certains détails de l'itinéraire ne peuvent pas être affichés",
      'de': 'Einige Details des Reiseplans können nicht angezeigt werden',
      'it': "Alcuni dettagli dell'itinerario non possono essere mostrati",
      'pt': 'Alguns detalhes do roteiro não podem ser exibidos',
    },
    'itinerary.incompleteBody': {
      'en': 'Part of this itinerary is stored in a format Tripora cannot display. Everything that could be read is shown.',
      'es': 'Parte de este itinerario está guardada en un formato que Tripora no puede mostrar. Se muestra todo lo que se pudo leer.',
      'fr': "Une partie de cet itinéraire est enregistrée dans un format que Tripora ne peut pas afficher. Tout ce qui a pu être lu est affiché.",
      'de': 'Ein Teil dieses Reiseplans ist in einem Format gespeichert, das Tripora nicht anzeigen kann. Alles Lesbare wird angezeigt.',
      'it': "Parte di questo itinerario è salvata in un formato che Tripora non può mostrare. Viene mostrato tutto ciò che è stato possibile leggere.",
      'pt': 'Parte deste roteiro está salva em um formato que o Tripora não consegue exibir. Tudo o que pôde ser lido é mostrado.',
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

extension AiPresentationStringsX on BuildContext {
  /// Translates a `status.*` / `itinerary.*` key into the app language.
  String trPresentation(String key) =>
      AiPresentationStrings.resolve(key, AppPreferences.instance.language);
}
