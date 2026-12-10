import 'translations.dart';

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

// Ethnologue 2025 total-speaker ordering, individual language varieties.
const walletLanguages = <String, String>{
  'en': 'English',
  'zh': '中文（普通话）',
  'hi': 'हिन्दी',
  'es': 'Español',
  'ar': 'العربية',
  'fr': 'Français',
  'bn': 'বাংলা',
  'pt': 'Português',
  'ru': 'Русский',
  'id': 'Bahasa Indonesia',
  'ur': 'اردو',
  'de': 'Deutsch',
  'ja': '日本語',
  'pcm': 'Naijá',
  'arz': 'العربية المصرية',
  'mr': 'मराठी',
  'vi': 'Tiếng Việt',
  'te': 'తెలుగు',
  'ha': 'Hausa',
  'tr': 'Türkçe',
  'pnb': 'پنجابی',
  'sw': 'Kiswahili',
  'tl': 'Tagalog',
  'ta': 'தமிழ்',
  'yue': '粵語',
};
// BIS Triennial Survey, April 2025, final detailed table 25.2.
const walletCurrencies = [
  'USD',
  'EUR',
  'JPY',
  'GBP',
  'CNY',
  'CHF',
  'AUD',
  'CAD',
  'HKD',
  'SGD',
  'INR',
  'KRW',
  'SEK',
  'NZD',
  'MXN',
  'NOK',
  'TWD',
  'BRL',
  'ZAR',
  'PLN',
  'DKK',
  'IDR',
  'TRY',
  'THB',
  'ILS',
];

Locale resolveWalletLocale(
  List<Locale>? preferred,
  Iterable<Locale> supported,
) {
  return Locale(
    walletDisplayLocale('system', preferred ?? const []).languageCode,
  );
}

Locale walletDisplayLocale(String language, List<Locale> preferred) {
  // Browsers can canonicalize tl to fil and pnb to lah before Flutter sees them.
  final candidates = preferred.map((locale) {
    final code = switch (locale.languageCode) {
      'fil' => 'tl',
      'lah' => 'pnb',
      _ => locale.languageCode,
    };
    if (code == locale.languageCode) return locale;
    return Locale.fromSubtags(
      languageCode: code,
      scriptCode: locale.scriptCode,
      countryCode: locale.countryCode,
    );
  });
  if (language == 'system') {
    return candidates
            .where((locale) => walletLanguages.containsKey(locale.languageCode))
            .firstOrNull ??
        const Locale('en');
  }
  return candidates
          .where((locale) => locale.languageCode == language)
          .firstOrNull ??
      Locale(language);
}

Locale platformLocale(Locale locale) => switch (locale.languageCode) {
  'pcm' || 'ha' => const Locale('en'),
  'arz' => const Locale('ar'),
  'pnb' => const Locale('ur'),
  'yue' => const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
  _ => locale,
};

// Keep the selected app locale for our text, with the closest available
// platform translations for built-in date pickers, selection and dialogs.
class WalletMaterialDelegate
    extends LocalizationsDelegate<MaterialLocalizations> {
  const WalletMaterialDelegate();
  @override
  bool isSupported(Locale locale) =>
      walletLanguages.containsKey(locale.languageCode);
  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      GlobalMaterialLocalizations.delegate.load(platformLocale(locale));
  @override
  bool shouldReload(WalletMaterialDelegate old) => false;
}

class WalletCupertinoDelegate
    extends LocalizationsDelegate<CupertinoLocalizations> {
  const WalletCupertinoDelegate();
  @override
  bool isSupported(Locale locale) =>
      walletLanguages.containsKey(locale.languageCode);
  @override
  Future<CupertinoLocalizations> load(Locale locale) =>
      GlobalCupertinoLocalizations.delegate.load(platformLocale(locale));
  @override
  bool shouldReload(WalletCupertinoDelegate old) => false;
}

class WalletWidgetsDelegate
    extends LocalizationsDelegate<WidgetsLocalizations> {
  const WalletWidgetsDelegate();
  @override
  bool isSupported(Locale locale) =>
      walletLanguages.containsKey(locale.languageCode);
  @override
  Future<WidgetsLocalizations> load(Locale locale) =>
      GlobalWidgetsLocalizations.delegate.load(platformLocale(locale));
  @override
  bool shouldReload(WalletWidgetsDelegate old) => false;
}

String localized(String language, String de, String en) {
  if (language == 'de') return de;
  return translations[language]?[en] ?? en;
}
