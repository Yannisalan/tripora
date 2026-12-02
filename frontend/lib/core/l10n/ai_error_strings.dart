/// Localized user-facing messages for failed AI requests (generate,
/// regenerate, swap and itinerary-rebuilding edits).
///
/// Kept in its own table so these messages can ship separately from the
/// main [AppLocalizations] string table. Lookups use the same language
/// codes and the same English fallback.
///
/// The "AI busy" message is not duplicated here: it stays the existing
/// `planner.aiBusy` key in [AppLocalizations].
library;

class AiErrorStrings {
  AiErrorStrings._();

  static const String fallbackLanguage = 'en';

  /// The languages every key must translate.
  static const List<String> languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];

  static const Map<String, Map<String, String>> strings = {
    'aiError.rateLimited': {
      'en': 'Too many requests right now. Please wait a moment and try again.',
      'es': 'Demasiadas solicitudes en este momento. Espera un momento y vuelve a intentarlo.',
      'fr': 'Trop de demandes pour le moment. Patientez un instant et réessayez.',
      'de': 'Gerade gibt es zu viele Anfragen. Bitte warte einen Moment und versuche es erneut.',
      'it': 'Troppe richieste in questo momento. Attendi un attimo e riprova.',
      'pt': 'Muitas solicitações no momento. Aguarde um instante e tente novamente.',
    },
    'aiError.network': {
      'en': "Couldn't connect to Tripora. Check your internet connection and try again.",
      'es': 'No se pudo conectar con Tripora. Comprueba tu conexión a internet y vuelve a intentarlo.',
      'fr': 'Impossible de se connecter à Tripora. Vérifiez votre connexion Internet et réessayez.',
      'de': 'Keine Verbindung zu Tripora. Prüfe deine Internetverbindung und versuche es erneut.',
      'it': 'Impossibile connettersi a Tripora. Controlla la connessione a internet e riprova.',
      'pt': 'Não foi possível conectar ao Tripora. Verifique sua conexão com a internet e tente novamente.',
    },
    'aiError.timeout': {
      'en': 'This is taking longer than expected. Please try again.',
      'es': 'Esto está tardando más de lo esperado. Vuelve a intentarlo.',
      'fr': 'Cela prend plus de temps que prévu. Réessayez.',
      'de': 'Das dauert länger als erwartet. Bitte versuche es erneut.',
      'it': 'Ci sta mettendo più del previsto. Riprova.',
      'pt': 'Isso está demorando mais do que o esperado. Tente novamente.',
    },
    'aiError.authRetry': {
      'en': "We couldn't confirm your sign-in. Please try again.",
      'es': 'No pudimos confirmar tu inicio de sesión. Vuelve a intentarlo.',
      'fr': "Nous n'avons pas pu confirmer votre connexion. Réessayez.",
      'de': 'Wir konnten deine Anmeldung nicht bestätigen. Bitte versuche es erneut.',
      'it': 'Non siamo riusciti a confermare il tuo accesso. Riprova.',
      'pt': 'Não foi possível confirmar seu login. Tente novamente.',
    },
    'aiError.sessionExpired': {
      'en': 'Your session has expired. Please sign in again.',
      'es': 'Tu sesión ha caducado. Vuelve a iniciar sesión.',
      'fr': 'Votre session a expiré. Veuillez vous reconnecter.',
      'de': 'Deine Sitzung ist abgelaufen. Bitte melde dich erneut an.',
      'it': 'La sessione è scaduta. Accedi di nuovo.',
      'pt': 'Sua sessão expirou. Faça login novamente.',
    },
    'aiError.server': {
      'en': 'Tripora is having trouble right now. Please try again shortly.',
      'es': 'Tripora tiene problemas en este momento. Vuelve a intentarlo en breve.',
      'fr': 'Tripora rencontre un problème pour le moment. Réessayez dans un instant.',
      'de': 'Tripora hat gerade Probleme. Bitte versuche es gleich noch einmal.',
      'it': 'Tripora sta riscontrando problemi. Riprova tra poco.',
      'pt': 'O Tripora está com problemas no momento. Tente novamente em breve.',
    },
    'aiError.invalidRequest': {
      'en': "We couldn't process this request. Check your trip details and try again.",
      'es': 'No pudimos procesar esta solicitud. Revisa los datos del viaje y vuelve a intentarlo.',
      'fr': "Nous n'avons pas pu traiter cette demande. Vérifiez les détails du voyage et réessayez.",
      'de': 'Diese Anfrage konnte nicht verarbeitet werden. Prüfe deine Reisedaten und versuche es erneut.',
      'it': 'Non siamo riusciti a elaborare la richiesta. Controlla i dettagli del viaggio e riprova.',
      'pt': 'Não foi possível processar esta solicitação. Verifique os detalhes da viagem e tente novamente.',
    },
    'aiError.unexpected': {
      'en': 'Something went wrong. Please try again.',
      'es': 'Algo salió mal. Vuelve a intentarlo.',
      'fr': 'Une erreur est survenue. Réessayez.',
      'de': 'Etwas ist schiefgelaufen. Bitte versuche es erneut.',
      'it': 'Qualcosa è andato storto. Riprova.',
      'pt': 'Algo deu errado. Tente novamente.',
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
