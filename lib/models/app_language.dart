import 'dart:ui' show Locale;

enum AppLanguage {
  system,
  chinese,
  english,
  japanese,
  korean,
  german,
  french,
  spanish,
  italian,
  portuguese,
  russian,
  esperanto,
}

extension AppLanguageLocale on AppLanguage {
  /// Effective application locale; `null` follows the system locale.
  Locale? get locale => switch (this) {
    AppLanguage.system => null,
    AppLanguage.chinese => const Locale('zh', 'CN'),
    AppLanguage.english => const Locale('en'),
    AppLanguage.japanese => const Locale('ja'),
    AppLanguage.korean => const Locale('ko'),
    AppLanguage.german => const Locale('de'),
    AppLanguage.french => const Locale('fr'),
    AppLanguage.spanish => const Locale('es'),
    AppLanguage.italian => const Locale('it'),
    AppLanguage.portuguese => const Locale('pt'),
    AppLanguage.russian => const Locale('ru'),
    AppLanguage.esperanto => const Locale('eo'),
  };
}
