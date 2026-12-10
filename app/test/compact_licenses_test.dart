import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/compact_licenses.dart';

class _CountedLicense extends LicenseEntry {
  _CountedLicense(this.index);
  final int index;
  int reads = 0;
  @override
  Iterable<String> get packages => const ['zebra'];
  @override
  Iterable<LicenseParagraph> get paragraphs {
    reads++;
    return [LicenseParagraph('Zebra entry $index', 0)];
  }
}

void main() {
  testWidgets(
    'license navigation pins TARA and keeps the selected package across layouts',
    (tester) async {
      LicenseRegistry.reset();
      addTearDown(LicenseRegistry.reset);
      final longLicense = List.generate(500, _CountedLicense.new);
      LicenseRegistry.addLicense(() async* {
        for (final name in ['zebra', 'Alpha', 'beta', 'alpha', 'TARA Wallet']) {
          yield LicenseEntryWithLineBreaks([name], 'Terms for $name');
        }
        yield* Stream.fromIterable(longLicense);
      });
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        final path = const StringCodec().decodeMessage(message);
        return path == 'assets/legal/TARA.txt'
            ? const StringCodec().encodeMessage('Own terms')
            : null;
      });
      addTearDown(
        () => messenger.setMockMessageHandler('flutter/assets', null),
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        const MaterialApp(home: CompactLicenses(version: 'test')),
      );
      await tester.pumpAndSettle();
      const expected = ['TARA Wallet', 'Alpha', 'alpha', 'beta', 'zebra'];
      final tiles = find.byType(ListTile);
      ListTile activeTile() => tester
          .widgetList<ListTile>(tiles)
          .singleWhere((tile) => tile.selected);
      expect(
        tester
            .widgetList<ListTile>(tiles)
            .map((tile) => (tile.title! as Text).data),
        expected,
      );
      expect((activeTile().title! as Text).data, 'TARA Wallet');
      expect(activeTile().selectedTileColor?.a, inExclusiveRange(0, .15));
      expect(find.text('Own terms'), findsOneWidget);
      expect(find.text('Terms for TARA Wallet'), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, 'beta'));
      await tester.pumpAndSettle();
      expect((activeTile().title! as Text).data, 'beta');

      await tester.tap(find.widgetWithText(ListTile, 'zebra'));
      await tester.pumpAndSettle();
      expect(find.text('Zebra entry 0'), findsOneWidget);
      expect(longLicense.first.reads, 1);
      expect(longLicense.last.reads, 0);
      await tester.tap(find.widgetWithText(ListTile, 'beta'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'zebra'));
      await tester.pumpAndSettle();
      expect(longLicense.first.reads, 1);
      expect(longLicense.last.reads, 0);
      await tester.tap(find.widgetWithText(ListTile, 'beta'));
      await tester.pumpAndSettle();

      tester.view.physicalSize = const Size(375, 750);
      await tester.pumpAndSettle();
      final dropdown = find.byType(DropdownButton<String>);
      DropdownButton<String> menu() =>
          tester.widget<DropdownButton<String>>(dropdown);
      expect(menu().items!.map((item) => item.value), expected);
      expect(menu().value, 'beta');
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alpha').last);
      await tester.pumpAndSettle();
      expect(menu().value, 'Alpha');
      expect(find.text('Terms for Alpha'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
