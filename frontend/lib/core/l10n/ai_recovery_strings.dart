import 'package:flutter/widgets.dart';

import '../preferences/app_preferences.dart';

/// Localized text for recovering from failed AI operations in Trip details
/// (failed regeneration banner, failed edit inside the edit sheet, actions
/// locked while another AI update runs).
///
/// Same shape and English fallback as [AppLocalizations] and
/// `AiErrorStrings`. Kept in its own table so it can ship separately from
/// the main string table.
class AiRecoveryStrings {
  AiRecoveryStrings._();

  static const String fallbackLanguage = 'en';

  /// The languages every key must translate.
  static const List<String> languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];

  static const Map<String, Map<String, String>> strings = {
    'recovery.regenerateFailed': {
      'en': "The itinerary wasn't regenerated. Your current itinerary is unchanged.",
      'es': 'No se regeneró el itinerario. Tu itinerario actual no ha cambiado.',
      'fr': "L'itinéraire n'a pas été régénéré. Votre itinéraire actuel est inchangé.",
      'de': 'Der Reiseplan wurde nicht neu erstellt. Dein aktueller Reiseplan ist unverändert.',
      'it': "L'itinerario non è stato rigenerato. Il tuo itinerario attuale non è cambiato.",
      'pt': 'O roteiro não foi regenerado. Seu roteiro atual não foi alterado.',
    },
    'recovery.editFailed': {
      'en': "Your changes weren't saved. They are still here, so you can try again.",
      'es': 'Tus cambios no se guardaron. Siguen aquí, así que puedes volver a intentarlo.',
      'fr': "Vos modifications n'ont pas été enregistrées. Elles sont toujours là, vous pouvez réessayer.",
      'de': 'Deine Änderungen wurden nicht gespeichert. Sie sind noch da, du kannst es erneut versuchen.',
      'it': 'Le modifiche non sono state salvate. Sono ancora qui, quindi puoi riprovare.',
      'pt': 'Suas alterações não foram salvas. Elas continuam aqui, então você pode tentar novamente.',
    },
    'recovery.editFailedClosed': {
      'en': "Your trip changes weren't saved. Open them again to retry.",
      'es': 'Los cambios del viaje no se guardaron. Ábrelos de nuevo para volver a intentarlo.',
      'fr': "Les modifications du voyage n'ont pas été enregistrées. Rouvrez-les pour réessayer.",
      'de': 'Deine Reiseänderungen wurden nicht gespeichert. Öffne sie erneut, um es noch einmal zu versuchen.',
      'it': 'Le modifiche al viaggio non sono state salvate. Riaprile per riprovare.',
      'pt': 'As alterações da viagem não foram salvas. Abra-as novamente para tentar de novo.',
    },
    // Timeouts: the client stopped waiting, but the backend may still have
    // finished. These never claim that nothing changed.
    'recovery.regenerateTimedOut': {
      'en': 'We stopped waiting for the new itinerary. It may still be completed, so refresh the trip before trying again.',
      'es': 'Dejamos de esperar el nuevo itinerario. Puede que aún se complete, así que actualiza el viaje antes de volver a intentarlo.',
      'fr': "Nous avons cessé d'attendre le nouvel itinéraire. Il peut encore aboutir : actualisez le voyage avant de réessayer.",
      'de': 'Wir haben aufgehört, auf den neuen Reiseplan zu warten. Er kann trotzdem noch fertig werden, also aktualisiere die Reise, bevor du es erneut versuchst.',
      'it': "Abbiamo smesso di attendere il nuovo itinerario. Potrebbe ancora essere completato, quindi aggiorna il viaggio prima di riprovare.",
      'pt': 'Paramos de esperar pelo novo roteiro. Ele ainda pode ser concluído, então atualize a viagem antes de tentar novamente.',
    },
    'recovery.editTimedOut': {
      'en': 'We stopped waiting for a reply. Your changes may still have been saved. They are kept here in case you need to save again.',
      'es': 'Dejamos de esperar una respuesta. Puede que tus cambios se hayan guardado. Se conservan aquí por si necesitas guardarlos de nuevo.',
      'fr': "Nous avons cessé d'attendre une réponse. Vos modifications ont peut-être été enregistrées. Elles sont conservées ici si vous devez les enregistrer à nouveau.",
      'de': 'Wir haben aufgehört, auf eine Antwort zu warten. Deine Änderungen wurden möglicherweise trotzdem gespeichert. Sie bleiben hier, falls du sie erneut speichern musst.',
      'it': 'Abbiamo smesso di attendere una risposta. Le modifiche potrebbero essere state salvate comunque. Restano qui nel caso tu debba salvarle di nuovo.',
      'pt': 'Paramos de esperar uma resposta. Suas alterações podem ter sido salvas mesmo assim. Elas ficam aqui caso você precise salvar de novo.',
    },
    'recovery.editTimedOutClosed': {
      'en': 'We stopped waiting for your trip changes. They may still have been saved, so refresh the trip to check.',
      'es': 'Dejamos de esperar los cambios del viaje. Puede que se hayan guardado, así que actualiza el viaje para comprobarlo.',
      'fr': "Nous avons cessé d'attendre vos modifications. Elles ont peut-être été enregistrées : actualisez le voyage pour vérifier.",
      'de': 'Wir haben aufgehört, auf deine Reiseänderungen zu warten. Sie wurden möglicherweise gespeichert, also aktualisiere die Reise, um es zu prüfen.',
      'it': 'Abbiamo smesso di attendere le modifiche al viaggio. Potrebbero essere state salvate, quindi aggiorna il viaggio per verificarlo.',
      'pt': 'Paramos de esperar pelas alterações da viagem. Elas podem ter sido salvas, então atualize a viagem para conferir.',
    },
    'recovery.generateTimedOut': {
      'en': 'Your trip may still be created. Check My Trips before trying again.',
      'es': 'Puede que tu viaje aún se cree. Revisa Mis Viajes antes de volver a intentarlo.',
      'fr': 'Votre voyage est peut-être encore en cours de création. Vérifiez Mes Voyages avant de réessayer.',
      'de': 'Deine Reise wird möglicherweise noch erstellt. Prüfe Meine Reisen, bevor du es erneut versuchst.',
      'it': 'Il tuo viaggio potrebbe essere ancora in fase di creazione. Controlla I Miei Viaggi prima di riprovare.',
      'pt': 'Sua viagem ainda pode ser criada. Confira Minhas Viagens antes de tentar novamente.',
    },
    'recovery.reviewChanges': {
      'en': 'Review changes',
      'es': 'Revisar cambios',
      'fr': 'Revoir les modifications',
      'de': 'Änderungen prüfen',
      'it': 'Rivedi le modifiche',
      'pt': 'Revisar alterações',
    },
    'recovery.dismiss': {
      'en': 'Dismiss',
      'es': 'Descartar',
      'fr': 'Ignorer',
      'de': 'Ausblenden',
      'it': 'Ignora',
      'pt': 'Dispensar',
    },
    'recovery.updateInProgress': {
      'en': 'Please wait, another trip update is in progress.',
      'es': 'Espera, hay otra actualización del viaje en curso.',
      'fr': 'Patientez, une autre mise à jour du voyage est en cours.',
      'de': 'Bitte warte, eine andere Aktualisierung der Reise läuft gerade.',
      'it': "Attendi, è in corso un altro aggiornamento del viaggio.",
      'pt': 'Aguarde, outra atualização da viagem está em andamento.',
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

extension AiRecoveryStringsX on BuildContext {
  /// Translates an `recovery.*` key into the current app language.
  String trRecovery(String key) =>
      AiRecoveryStrings.resolve(key, AppPreferences.instance.language);
}
