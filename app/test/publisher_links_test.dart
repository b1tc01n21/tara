import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/localization.dart';
import 'package:tara_mobile/publisher_links.dart';
import 'package:tara_mobile/translations.dart';
import 'package:tara_mobile/ui.dart' show mint, muted;

void main() {
  testWidgets('license links use the displayed language for both actions', (
    tester,
  ) async {
    const english = 'Tor website';
    const german = 'Tor-Website';
    const copyLabel = 'Copy .onion address';
    const host =
        'http://gxlnrd3syk7b6pohku6zvq4ipsr44law2xgjqn6cxcou5movtom52bid.onion';
    final opened = <String>[];
    final copied = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    const support = MethodChannel('local.tara.wallet/support');
    messenger.setMockMethodCallHandler(support, (call) async {
      expect(call.method, 'openPublisherLink');
      opened.add(call.arguments as String);
      return true;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(support, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      tester.platformDispatcher.clearLocalesTestValue();
    });
    final language = ValueNotifier('system');
    addTearDown(language.dispose);
    tester.platformDispatcher.localesTestValue = const [
      Locale('xx'),
      Locale('arz', 'EG'),
    ];
    await tester.pumpWidget(
      ValueListenableBuilder<String>(
        valueListenable: language,
        builder: (_, selected, _) => MaterialApp(
          locale: selected == 'system' ? null : Locale(selected),
          supportedLocales: walletLanguages.keys.map((code) => Locale(code)),
          localeListResolutionCallback: (preferred, _) =>
              walletDisplayLocale(selected, preferred ?? const []),
          localizationsDelegates: const [
            WalletMaterialDelegate(),
            WalletCupertinoDelegate(),
            WalletWidgetsDelegate(),
          ],
          home: const Scaffold(
            body: TooltipVisibility(visible: false, child: PublisherLinks()),
          ),
        ),
      ),
    );

    Future<void> check(String code) async {
      await tester.pumpAndSettle();
      final label = localized(code, german, english);
      if (code != 'en' && code != 'de') {
        expect(translations[code], contains(english));
        expect(translations[code], contains(copyLabel));
      }
      final before = opened.length;
      await tester.tap(find.widgetWithText(TextButton, label));
      await tester.tap(
        find.byTooltip(localized(code, '.onion-Adresse kopieren', copyLabel)),
      );
      await tester.pump();
      expect(opened.length, before + 1);
      expect(copied.length, opened.length);
      expect(opened.last, '$host/$code/tara/#licenses');
      expect(copied.last, opened.last);
      if (code == 'de' || code == 'arz') {
        final textBounds = tester.getRect(find.text(label));
        final iconBounds = tester.getRect(find.byIcon(Icons.copy_rounded));
        final gap = code == 'de'
            ? iconBounds.left - textBounds.right
            : textBounds.left - iconBounds.right;
        expect(gap, inInclusiveRange(0, 7));
      }
    }

    await check('arz');
    tester.platformDispatcher.localesTestValue = const [Locale('fil', 'PH')];
    await check('tl');
    tester.platformDispatcher.localesTestValue = const [Locale('lah', 'PK')];
    await check('pnb');
    tester.platformDispatcher.localesTestValue = const [Locale('xx')];
    await check('en');
    expect(walletLanguages.length, 25);
    for (final code in walletLanguages.keys) {
      language.value = code;
      await check(code);
    }

    language.value = 'de';
    await tester.binding.setSurfaceSize(const Size(375, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpAndSettle();
    final nostr = find.text('Nostr');
    final tor = find.text(german);
    final copyButton = find.byTooltip('.onion-Adresse kopieren');
    expect(tester.getCenter(tor).dy, closeTo(tester.getCenter(nostr).dy, 1));
    expect(
      tester.getCenter(copyButton).dy,
      closeTo(tester.getCenter(tor).dy, 1),
    );
    TextStyle style(Finder item) =>
        DefaultTextStyle.of(tester.element(item)).style;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    await mouse.moveTo(tester.getCenter(copyButton));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('.onion-Adresse kopieren'), findsOneWidget);
    final github = find.text('GitHub');
    await tester.tap(github);
    expect(opened.last, 'https://github.com/b1tc01n21/tara');
    for (final link in [nostr, github, tor]) {
      expect(style(link).color, muted);
      expect(style(link).decoration, TextDecoration.none);
      await mouse.moveTo(tester.getCenter(link));
      await tester.pumpAndSettle();
      expect(style(link).color, mint);
      expect(style(link).decoration, TextDecoration.underline);
      await mouse.moveTo(const Offset(2, 150));
      await tester.pumpAndSettle();
      expect(style(link).color, muted);
      expect(style(link).decoration, TextDecoration.none);
    }
    await mouse.removePointer();
    await tester.binding.setSurfaceSize(const Size(210, 600));
    await tester.pumpAndSettle();
    expect(tester.getCenter(tor).dy, greaterThan(tester.getCenter(nostr).dy));
    expect(
      tester.getCenter(copyButton).dy,
      closeTo(tester.getCenter(tor).dy, 1),
    );
    await tester.tap(nostr);
    expect(
      opened.last,
      'https://primal.net/p/npub1zv4nrgvha2cycmtrw4kavs3adu8lkjtuc8qy5hcjugj503ec6qfsylxjx3',
    );
  });
}
