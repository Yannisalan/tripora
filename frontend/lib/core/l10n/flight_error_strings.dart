import 'package:flutter/widgets.dart';

import '../preferences/app_preferences.dart';

/// Localized user-facing messages for failed flight searches.
///
/// The flight strings live in [AppLocalizations], but that file belongs to
/// the uncommitted flight work and must not change. These messages follow
/// the same shape and English fallback, in their own table.
class FlightErrorStrings {
  FlightErrorStrings._();

  static const String fallbackLanguage = 'en';

  /// The languages every key must translate.
  static const List<String> languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];

  static const Map<String, Map<String, String>> strings = {
    'flightError.network': {
      'en': "Couldn't connect to Tripora. Check your internet connection and search again.",
      'es': 'No se pudo conectar con Tripora. Comprueba tu conexión a internet y vuelve a buscar.',
      'fr': 'Impossible de se connecter à Tripora. Vérifiez votre connexion Internet et relancez la recherche.',
      'de': 'Keine Verbindung zu Tripora. Prüfe deine Internetverbindung und suche erneut.',
      'it': 'Impossibile connettersi a Tripora. Controlla la connessione a internet e cerca di nuovo.',
      'pt': 'Não foi possível conectar ao Tripora. Verifique sua conexão com a internet e pesquise novamente.',
    },
    'flightError.timeout': {
      'en': 'The flight search took too long to answer. Please search again.',
      'es': 'La búsqueda de vuelos tardó demasiado en responder. Vuelve a buscar.',
      'fr': 'La recherche de vols a mis trop de temps à répondre. Relancez la recherche.',
      'de': 'Die Flugsuche hat zu lange gebraucht. Bitte suche erneut.',
      'it': 'La ricerca dei voli ha impiegato troppo tempo a rispondere. Cerca di nuovo.',
      'pt': 'A busca de voos demorou demais para responder. Pesquise novamente.',
    },
    'flightError.sessionExpired': {
      'en': 'Your session has expired. Sign in again to search flights.',
      'es': 'Tu sesión ha caducado. Vuelve a iniciar sesión para buscar vuelos.',
      'fr': 'Votre session a expiré. Reconnectez-vous pour rechercher des vols.',
      'de': 'Deine Sitzung ist abgelaufen. Melde dich erneut an, um Flüge zu suchen.',
      'it': 'La sessione è scaduta. Accedi di nuovo per cercare voli.',
      'pt': 'Sua sessão expirou. Faça login novamente para pesquisar voos.',
    },
    'flightError.authRetry': {
      'en': "We couldn't confirm your sign-in. Please search again.",
      'es': 'No pudimos confirmar tu inicio de sesión. Vuelve a buscar.',
      'fr': "Nous n'avons pas pu confirmer votre connexion. Relancez la recherche.",
      'de': 'Wir konnten deine Anmeldung nicht bestätigen. Bitte suche erneut.',
      'it': 'Non siamo riusciti a confermare il tuo accesso. Cerca di nuovo.',
      'pt': 'Não foi possível confirmar seu login. Pesquise novamente.',
    },
    'flightError.invalidInput': {
      'en': "We couldn't search with these details. Check the cities or airport codes and the date, then search again.",
      'es': 'No pudimos buscar con estos datos. Revisa las ciudades o los códigos de aeropuerto y la fecha, y vuelve a buscar.',
      'fr': "Nous n'avons pas pu lancer la recherche avec ces informations. Vérifiez les villes ou codes d'aéroport et la date, puis relancez.",
      'de': 'Mit diesen Angaben konnten wir nicht suchen. Prüfe die Städte oder Flughafencodes und das Datum und suche dann erneut.',
      'it': 'Non siamo riusciti a cercare con questi dati. Controlla le città o i codici aeroportuali e la data, poi cerca di nuovo.',
      'pt': 'Não foi possível pesquisar com esses dados. Verifique as cidades ou os códigos de aeroporto e a data e pesquise novamente.',
    },
    'flightError.rateLimited': {
      'en': 'Too many searches in a short time. Please wait a moment and search again.',
      'es': 'Demasiadas búsquedas en poco tiempo. Espera un momento y vuelve a buscar.',
      'fr': 'Trop de recherches en peu de temps. Patientez un instant et relancez la recherche.',
      'de': 'Zu viele Suchen in kurzer Zeit. Bitte warte einen Moment und suche erneut.',
      'it': 'Troppe ricerche in poco tempo. Attendi un attimo e cerca di nuovo.',
      'pt': 'Muitas pesquisas em pouco tempo. Aguarde um instante e pesquise novamente.',
    },
    'flightError.provider': {
      'en': 'Flight prices are temporarily unavailable. Please try again in a few minutes.',
      'es': 'Los precios de vuelos no están disponibles por el momento. Inténtalo de nuevo en unos minutos.',
      'fr': 'Les prix des vols sont temporairement indisponibles. Réessayez dans quelques minutes.',
      'de': 'Flugpreise sind vorübergehend nicht verfügbar. Bitte versuche es in ein paar Minuten erneut.',
      'it': 'I prezzi dei voli non sono al momento disponibili. Riprova tra qualche minuto.',
      'pt': 'Os preços de voos estão temporariamente indisponíveis. Tente novamente em alguns minutos.',
    },
    'flightError.unexpected': {
      'en': 'Something went wrong with the flight search. Please search again.',
      'es': 'Algo salió mal en la búsqueda de vuelos. Vuelve a buscar.',
      'fr': 'Un problème est survenu lors de la recherche de vols. Relancez la recherche.',
      'de': 'Bei der Flugsuche ist etwas schiefgelaufen. Bitte suche erneut.',
      'it': 'Qualcosa è andato storto nella ricerca dei voli. Cerca di nuovo.',
      'pt': 'Algo deu errado na busca de voos. Pesquise novamente.',
    },
    'flightError.previousResults': {
      'en': 'Your earlier results are still shown below.',
      'es': 'Tus resultados anteriores siguen abajo.',
      'fr': 'Vos résultats précédents restent affichés ci-dessous.',
      'de': 'Deine vorherigen Ergebnisse werden weiterhin unten angezeigt.',
      'it': 'I risultati precedenti sono ancora mostrati qui sotto.',
      'pt': 'Seus resultados anteriores continuam abaixo.',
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

extension FlightErrorStringsX on BuildContext {
  /// Translates a `flightError.*` key into the current app language.
  String trFlightError(String key) =>
      FlightErrorStrings.resolve(key, AppPreferences.instance.language);
}
