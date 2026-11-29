import 'dart:ui' show Locale;

/// The language MyMausApp shows its own words in. Bots' messages and names
/// come from the computer and are never translated.
enum AppLanguage {
  ko,
  en;

  Locale get locale => Locale(name);
}

/// The language picked in settings, or else Korean on a phone whose first
/// language is Korean and English everywhere else. Set at start and whenever
/// either changes; tests keep Korean unless they set it.
AppLanguage appLanguage = AppLanguage.ko;

/// This app's own wording in [appLanguage]: [ko] or [en].
String tr(String ko, String en) => appLanguage == AppLanguage.en ? en : ko;

AppLanguage phoneLanguage(List<Locale>? locales) =>
    locales?.firstOrNull?.languageCode == 'ko'
    ? AppLanguage.ko
    : AppLanguage.en;

/// The language picked in settings: the phone's, or one of the app's own.
enum LanguageChoice {
  phone(null),
  ko(AppLanguage.ko),
  en(AppLanguage.en);

  const LanguageChoice(this.language);

  /// Null follows the phone.
  final AppLanguage? language;

  /// Each language is named in itself, so it can be found from the other one.
  String get label => switch (this) {
    LanguageChoice.phone => tr('기기 언어', 'Phone language'),
    LanguageChoice.ko => '한국어',
    LanguageChoice.en => 'English',
  };
}
