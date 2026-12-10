import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/settings_page.dart';
import 'package:tara_mobile/donations.dart';
import 'package:tara_mobile/ui.dart';

import 'controller_test.dart' show MemoryVault, start;

void main() {
  testWidgets(
    'settings have section help and donation navigation follows the final settings action',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = await start(MemoryVault());
      addTearDown(c.dispose);
      await tester.pumpWidget(MaterialApp(home: SettingsPage(c)));
      await tester.pumpAndSettle();
      final body = tester.widget<PageBody>(find.byType(PageBody));
      final saveIndex = body.children.indexWhere(
        (w) => w.key == const ValueKey('save-settings'),
      );
      expect(saveIndex, greaterThan(0));
      expect(
        body.children
            .skip(saveIndex + 1)
            .every(
              (w) =>
                  w is SizedBox ||
                  w.key == const ValueKey('donation-menu-entry'),
            ),
        isTrue,
      );
      for (final id in [
        'display',
        'quotes',
        'blockchain',
        'security',
        'about',
      ]) {
        final button = find.byKey(ValueKey('settings-info-$id'));
        expect(button, findsOneWidget);
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsOneWidget);
        final close = find.text('Got it');
        await tester.ensureVisible(close);
        await tester.pumpAndSettle();
        await tester.tap(close);
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);
      }
      await tester.ensureVisible(find.byKey(const ValueKey('save-settings')));
      await tester.pumpAndSettle();
      final donation = find.byKey(const ValueKey('donation-menu-entry'));
      await tester.ensureVisible(donation);
      await tester.pumpAndSettle();
      await tester.tap(donation);
      await tester.pumpAndSettle();
      expect(find.byType(DonationPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
