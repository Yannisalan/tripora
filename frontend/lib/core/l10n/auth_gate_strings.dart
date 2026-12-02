import 'package:flutter/widgets.dart';

import '../preferences/app_preferences.dart';

/// Localized text for sign-in gates on features that need an account but
/// have no sign-in prompt of their own (flight search).
///
/// Same shape and English fallback as [AppLocalizations]. Kept in its own
/// table so it can ship separately from the main string table.
class AuthGateStrings {
  AuthGateStrings._();

  static const String fallbackLanguage = 'en';

  /// The languages every key must translate.
  static const List<String> languages = ['en', 'es', 'fr', 'de', 'it', 'pt'];

  static const Map<String, Map<String, String>> strings = {
    'gate.flightsSignInRequired': {
      'en': 'Sign in to search flights',
      'es': 'Inicia sesión para buscar vuelos',
      'fr': 'Connectez-vous pour rechercher des vols',
      'de': 'Melde dich an, um Flüge zu suchen',
      'it': 'Accedi per cercare voli',
      'pt': 'Faça login para pesquisar voos',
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

extension AuthGateStringsX on BuildContext {
  /// Translates a `gate.*` key into the current app language.
  String trAuthGate(String key) =>
      AuthGateStrings.resolve(key, AppPreferences.instance.language);
}
