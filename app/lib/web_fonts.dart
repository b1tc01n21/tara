import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// CanvasKit needs bundled faces even when the OS has these scripts installed.
// The CJK and symbols files include the glyphs in the app and Flutter UI text.
const webFontFamilies = [
  'NotoSans',
  'NotoSansArabic',
  'NotoSansBengali',
  'NotoSansDevanagari',
  'NotoSansTamil',
  'NotoSansTelugu',
  'NotoSansCJKsc',
  'NotoSansSymbols2',
];

const webBoldFontFamily = 'Roboto Bold';

Future<void> loadWebFonts() async {
  const assets = 'assets/web_fonts';
  Future<void> load(String family, String file) {
    final loader = FontLoader(family)
      ..addFont(rootBundle.load('$assets/$file'));
    return loader.load();
  }

  await Future.wait([
    for (final family in webFontFamilies) load(family, '$family.woff2'),
    load(webBoldFontFamily, 'Roboto-Bold.ttf'),
  ]);
}

const hexLitLicenseAsset = 'web/vendor/tara-worker/hex_lit-MITNFA.txt';

const webLicenseAssets = {
  hexLitLicenseAsset: ['hex_lit'],
  'assets/web_fonts/OFL.txt': webFontFamilies,
  'assets/web_fonts/Roboto_LICENSE.txt': [webBoldFontFamily],
};

Future<LicenseEntry> _assetLicense(String path) async =>
    LicenseEntryWithLineBreaks(
      webLicenseAssets[path]!,
      await rootBundle.loadString(path),
    );

Future<LicenseEntry> hexLitLicense() => _assetLicense(hexLitLicenseAsset);

void registerWebLicenses() {
  LicenseRegistry.addLicense(() async* {
    for (final path in webLicenseAssets.keys) {
      yield await _assetLicense(path);
    }
  });
}
