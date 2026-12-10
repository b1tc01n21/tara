import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/localization.dart';
import 'package:tara_mobile/privacy_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('every selectable language can open platform dialogs', () async {
    for (final code in walletLanguages.keys) {
      final locale = Locale(code);
      final material = await const WalletMaterialDelegate().load(locale);
      final cupertino = await const WalletCupertinoDelegate().load(locale);
      final widgets = await const WalletWidgetsDelegate().load(locale);
      expect(material.cancelButtonLabel, isNotEmpty, reason: code);
      expect(cupertino.copyButtonLabel, isNotEmpty, reason: code);
      expect(
        widgets.textDirection,
        ['ar', 'arz', 'ur', 'pnb'].contains(code)
            ? TextDirection.rtl
            : TextDirection.ltr,
        reason: code,
      );
    }
  });
  test('system locale uses a supported language or English', () {
    const supported = [Locale('en'), Locale('de')];
    expect(
      resolveWalletLocale([const Locale('de', 'DE')], supported),
      const Locale('de'),
    );
    expect(
      resolveWalletLocale([const Locale('fi'), const Locale('fr')], supported),
      const Locale('fr'),
    );
    expect(
      resolveWalletLocale([const Locale('fi')], supported),
      const Locale('en'),
    );
    expect(resolveWalletLocale(null, supported), const Locale('en'));
    expect(
      walletDisplayLocale('system', [const Locale('fil', 'PH')]),
      const Locale('tl', 'PH'),
    );
  });
  testWidgets(
    'icon selection reads native state and changes only after native success',
    (tester) async {
      var current = 'weather';
      var fail = false;
      final choices = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(AppIcons.channel, (call) async {
            if (call.method == 'getIcon') return current;
            if (call.method == 'setIcon') {
              choices.add(call.arguments as String);
              if (fail) throw PlatformException(code: 'icon_failed');
              current = call.arguments as String;
              return null;
            }
            throw MissingPluginException();
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(AppIcons.channel, null),
      );
      await tester.pumpWidget(const MaterialApp(home: PrivacyPage()));
      await tester.pumpAndSettle();
      Finder choice(String name) => find.byKey(ValueKey('app-icon-$name'));
      expect(tester.widget<ListTile>(choice('weather')).trailing, isNotNull);
      await tester.tap(choice('calculator'));
      await tester.pumpAndSettle();
      expect(choices, ['calculator']);
      expect(current, 'calculator');
      expect(tester.widget<ListTile>(choice('calculator')).trailing, isNotNull);
      fail = true;
      await tester.tap(choice('weather'));
      await tester.pumpAndSettle();
      expect(current, 'calculator');
      expect(tester.widget<ListTile>(choice('calculator')).trailing, isNotNull);
      expect(find.text('Could not change the app icon.'), findsOneWidget);
      fail = false;
      await tester.tap(choice('original'));
      await tester.pumpAndSettle();
      expect(current, 'original');
      expect(tester.takeException(), isNull);
    },
  );
}
