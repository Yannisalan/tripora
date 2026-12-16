import 'package:flutter/widgets.dart';

import '../preferences/app_preferences.dart';

/// Localized text for the "send a new code" action on the e-mail
/// verification screen (errors, long waits, in-flight label).
///
/// Same shape and English fallback as [AppLocalizations]. Kept in its own
/// table so it can ship separately from the main string table. Existing
/// `verify.*` keys (button label, countdown, "code sent") stay in
/// [AppLocalizations].
class VerifyResendStrings {
  VerifyResendStrings._();

  static const String fallbackLanguage = 'en';

  /// The languages every key must translate.
  static const List<String> languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];

  static const Map<String, Map<String, String>> strings = {
    'verifyResend.sending': {
      'en': 'Sending…',
      'es': 'Enviando…',
      'fr': 'Envoi…',
      'de': 'Wird gesendet…',
      'it': 'Invio in corso…',
      'pt': 'Enviando…',
    },
    'verifyResend.inMinutes': {
      'en': 'Send a new code in {m} min',
      'es': 'Enviar un código nuevo en {m} min',
      'fr': 'Envoyer un nouveau code dans {m} min',
      'de': 'Neuen Code in {m} Min. senden',
      'it': 'Invia un nuovo codice tra {m} min',
      'pt': 'Enviar um novo código em {m} min',
    },
    'verifyResend.network': {
      'en': "Couldn't reach Tripora. Check your connection and try again.",
      'es': 'No se pudo conectar con Tripora. Comprueba tu conexión e inténtalo de nuevo.',
      'fr': 'Impossible de joindre Tripora. Vérifiez votre connexion et réessayez.',
      'de': 'Tripora ist nicht erreichbar. Prüfe deine Verbindung und versuche es erneut.',
      'it': 'Impossibile raggiungere Tripora. Controlla la connessione e riprova.',
      'pt': 'Não foi possível conectar ao Tripora. Verifique sua conexão e tente novamente.',
    },
    'verifyResend.tooMany': {
      'en': 'Too many codes were requested. Please wait before asking for another one.',
      'es': 'Se han solicitado demasiados códigos. Espera antes de pedir otro.',
      'fr': 'Trop de codes ont été demandés. Patientez avant d’en demander un autre.',
      'de': 'Es wurden zu viele Codes angefordert. Bitte warte, bevor du einen neuen anforderst.',
      'it': 'Sono stati richiesti troppi codici. Attendi prima di chiederne un altro.',
      'pt': 'Foram solicitados códigos demais. Aguarde antes de pedir outro.',
    },
    'verifyResend.failed': {
      'en': "We couldn't send a new code right now. Please try again in a moment.",
      'es': 'No pudimos enviar un código nuevo ahora. Inténtalo de nuevo en un momento.',
      'fr': 'Nous n’avons pas pu envoyer de nouveau code pour le moment. Réessayez dans un instant.',
      'de': 'Wir konnten gerade keinen neuen Code senden. Bitte versuche es gleich noch einmal.',
      'it': 'Non è stato possibile inviare un nuovo codice. Riprova tra poco.',
      'pt': 'Não conseguimos enviar um novo código agora. Tente novamente em instantes.',
    },
    'verifyResend.signInAgain': {
      'en': 'Your session has ended. Sign in again to get a new code.',
      'es': 'Tu sesión ha finalizado. Vuelve a iniciar sesión para recibir un código nuevo.',
      'fr': 'Votre session a expiré. Reconnectez-vous pour recevoir un nouveau code.',
      'de': 'Deine Sitzung ist abgelaufen. Melde dich erneut an, um einen neuen Code zu erhalten.',
      'it': 'La sessione è scaduta. Accedi di nuovo per ricevere un nuovo codice.',
      'pt': 'Sua sessão terminou. Entre novamente para receber um novo código.',
    },
  };

  /// Returns [key] in [language], falling back to English, then to [key],
  /// with `{name}` placeholders replaced from [params].
  static String resolve(
    String key,
    String language, {
    Map<String, String> params = const {},
  }) {
    final table = strings[key];
    var text = table == null
        ? key
        : (table[language] ?? table[fallbackLanguage] ?? key);
    params.forEach((name, value) {
      text = text.replaceAll('{$name}', value);
    });
    return text;
  }
}

extension VerifyResendStringsX on BuildContext {
  /// Translates a `verifyResend.*` key into the current app language.
  String trResend(String key, {Map<String, String> params = const {}}) =>
      VerifyResendStrings.resolve(
        key,
        AppPreferences.instance.language,
        params: params,
      );
}
