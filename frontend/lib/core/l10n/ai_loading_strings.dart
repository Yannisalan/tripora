import 'package:flutter/widgets.dart';

import '../preferences/app_preferences.dart';

/// Localized text for AI loading feedback: the "this can take about a
/// minute" hints, the longer-wait reassurance, the AI rebuild wording for
/// date edits, the swap progress label and screen-reader announcements.
///
/// Same shape and English fallback as [AppLocalizations]. Kept in its own
/// table so it can ship separately from the main string table.
class AiLoadingStrings {
  AiLoadingStrings._();

  static const String fallbackLanguage = 'en';

  /// The languages every key must translate.
  static const List<String> languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];

  static const Map<String, Map<String, String>> strings = {
    'aiLoading.generateHint': {
      'en': "Tripora's AI is planning your trip day by day. This can take about a minute.",
      'es': 'La IA de Tripora está planificando tu viaje día a día. Puede tardar alrededor de un minuto.',
      'fr': "L'IA de Tripora planifie votre voyage jour après jour. Cela peut prendre environ une minute.",
      'de': 'Die KI von Tripora plant deine Reise Tag für Tag. Das kann etwa eine Minute dauern.',
      'it': "L'IA di Tripora sta pianificando il tuo viaggio giorno per giorno. Può richiedere circa un minuto.",
      'pt': 'A IA do Tripora está planejando sua viagem dia a dia. Isso pode levar cerca de um minuto.',
    },
    'aiLoading.regenerateHint': {
      'en': "Tripora's AI is rebuilding your itinerary. This can take about a minute.",
      'es': 'La IA de Tripora está rehaciendo tu itinerario. Puede tardar alrededor de un minuto.',
      'fr': "L'IA de Tripora reconstruit votre itinéraire. Cela peut prendre environ une minute.",
      'de': 'Die KI von Tripora erstellt deinen Reiseplan neu. Das kann etwa eine Minute dauern.',
      'it': "L'IA di Tripora sta ricostruendo il tuo itinerario. Può richiedere circa un minuto.",
      'pt': 'A IA do Tripora está refazendo seu roteiro. Isso pode levar cerca de um minuto.',
    },
    'aiLoading.editHint': {
      'en': "New dates mean Tripora's AI rebuilds your itinerary. This can take about a minute.",
      'es': 'Con fechas nuevas, la IA de Tripora rehace tu itinerario. Puede tardar alrededor de un minuto.',
      'fr': "Avec de nouvelles dates, l'IA de Tripora reconstruit votre itinéraire. Cela peut prendre environ une minute.",
      'de': 'Neue Daten bedeuten, dass die KI von Tripora deinen Reiseplan neu erstellt. Das kann etwa eine Minute dauern.',
      'it': "Con nuove date, l'IA di Tripora ricostruisce il tuo itinerario. Può richiedere circa un minuto.",
      'pt': 'Com novas datas, a IA do Tripora refaz seu roteiro. Isso pode levar cerca de um minuto.',
    },
    'aiLoading.stillWorking': {
      'en': 'Still working. Longer trips can take a little more time.',
      'es': 'Seguimos trabajando. Los viajes más largos pueden tardar un poco más.',
      'fr': 'Toujours en cours. Les voyages plus longs peuvent prendre un peu plus de temps.',
      'de': 'Wird noch bearbeitet. Längere Reisen können etwas mehr Zeit brauchen.',
      'it': 'Ancora in corso. I viaggi più lunghi possono richiedere un po’ più di tempo.',
      'pt': 'Ainda trabalhando. Viagens mais longas podem levar um pouco mais de tempo.',
    },
    'aiLoading.rebuildingTitle': {
      'en': 'Rebuilding your itinerary...',
      'es': 'Rehaciendo tu itinerario...',
      'fr': 'Reconstruction de votre itinéraire...',
      'de': 'Reiseplan wird neu erstellt...',
      'it': 'Ricostruzione dell’itinerario...',
      'pt': 'Refazendo seu roteiro...',
    },
    'aiLoading.swapInProgress': {
      'en': 'Finding a new activity with AI...',
      'es': 'Buscando una nueva actividad con IA...',
      'fr': "Recherche d'une nouvelle activité avec l'IA...",
      'de': 'Neue Aktivität wird mit KI gesucht...',
      'it': 'Ricerca di una nuova attività con l’IA...',
      'pt': 'Buscando uma nova atividade com IA...',
    },
    'aiLoading.announceGenerateStart': {
      'en': 'Creating your itinerary with AI. This can take about a minute.',
      'es': 'Creando tu itinerario con IA. Puede tardar alrededor de un minuto.',
      'fr': "Création de votre itinéraire avec l'IA. Cela peut prendre environ une minute.",
      'de': 'Dein Reiseplan wird mit KI erstellt. Das kann etwa eine Minute dauern.',
      'it': "Creazione dell’itinerario con l’IA. Può richiedere circa un minuto.",
      'pt': 'Criando seu roteiro com IA. Isso pode levar cerca de um minuto.',
    },
    'aiLoading.announceGenerateDone': {
      'en': 'Your itinerary is ready.',
      'es': 'Tu itinerario está listo.',
      'fr': 'Votre itinéraire est prêt.',
      'de': 'Dein Reiseplan ist fertig.',
      'it': 'Il tuo itinerario è pronto.',
      'pt': 'Seu roteiro está pronto.',
    },
    'aiLoading.announceRegenerateStart': {
      'en': 'Regenerating your itinerary with AI. This can take about a minute.',
      'es': 'Regenerando tu itinerario con IA. Puede tardar alrededor de un minuto.',
      'fr': "Régénération de votre itinéraire avec l'IA. Cela peut prendre environ une minute.",
      'de': 'Dein Reiseplan wird mit KI neu erstellt. Das kann etwa eine Minute dauern.',
      'it': "Rigenerazione dell’itinerario con l’IA. Può richiedere circa un minuto.",
      'pt': 'Regenerando seu roteiro com IA. Isso pode levar cerca de um minuto.',
    },
    'aiLoading.announceEditStart': {
      'en': 'Saving your changes. The AI is rebuilding your itinerary for the new dates, which can take about a minute.',
      'es': 'Guardando tus cambios. La IA está rehaciendo tu itinerario para las nuevas fechas, lo que puede tardar alrededor de un minuto.',
      'fr': "Enregistrement de vos modifications. L'IA reconstruit votre itinéraire pour les nouvelles dates, ce qui peut prendre environ une minute.",
      'de': 'Deine Änderungen werden gespeichert. Die KI erstellt deinen Reiseplan für die neuen Daten neu, das kann etwa eine Minute dauern.',
      'it': "Salvataggio delle modifiche. L’IA sta ricostruendo l’itinerario per le nuove date, operazione che può richiedere circa un minuto.",
      'pt': 'Salvando suas alterações. A IA está refazendo seu roteiro para as novas datas, o que pode levar cerca de um minuto.',
    },
    'aiLoading.announceSwapStart': {
      'en': 'Finding a new activity with AI.',
      'es': 'Buscando una nueva actividad con IA.',
      'fr': "Recherche d'une nouvelle activité avec l'IA.",
      'de': 'Neue Aktivität wird mit KI gesucht.',
      'it': 'Ricerca di una nuova attività con l’IA.',
      'pt': 'Buscando uma nova atividade com IA.',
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

extension AiLoadingStringsX on BuildContext {
  /// Translates an `aiLoading.*` key into the current app language.
  String trAiLoading(String key) =>
      AiLoadingStrings.resolve(key, AppPreferences.instance.language);
}
