import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/home_page.dart';
import 'package:tara_mobile/main.dart';
import 'package:tara_mobile/settings_page.dart';
import 'package:tara_mobile/ui.dart';
import 'package:tara_mobile/wallet_controller.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart' show MemoryVault, Offline, account, start;
import 'refinements_test.dart' show Biometrics;

void phone(WidgetTester tester, {Size size = const Size(393, 852)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Finder passwordDialogSurface() => find.descendant(
  of: find.byType(AlertDialog),
  matching: find.byWidgetPredicate(
    (widget) => widget is Material && widget.type == MaterialType.card,
  ),
);

void main() {
  testWidgets(
    'cancelled automatic Face ID does not loop and retries after a real return',
    (tester) async {
      final store = Biometrics();
      await tester.runAsync(() async {
        final fixture = await start(store);
        try {
          await fixture.addAccount(account(), AccountPrivacy.open, '');
          await fixture.changeAppPassword('app');
          await fixture.setBiometrics('app', true);
        } finally {
          fixture.dispose();
        }
      });
      store.authorized = false;
      final c = WalletController(store, transport: Offline());
      await tester.pumpWidget(TaraApp(controller: c));
      await tester.pumpAndSettle();
      expect(store.loadCalls, 1);
      expect(c.appLocked, true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(store.loadCalls, 1);
      expect(find.byType(TextField), findsOneWidget);
      store.authorized = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(store.loadCalls, 2);
      expect(c.appLocked, false);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('password entry is centered, outlined and frozen while saving', (
    tester,
  ) async {
    phone(tester);
    final saving = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          dialogTheme: const DialogThemeData(alignment: Alignment.topCenter),
          inputDecorationTheme: const InputDecorationTheme(
            border: OutlineInputBorder(borderSide: BorderSide.none),
          ),
        ),
        home: Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () => passwordAction(
                c,
                title: 'Set app password',
                create: true,
                action: (_) => saving.future,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.getCenter(passwordDialogSurface()).dy, closeTo(426, 1));
    expect(tester.getSize(passwordDialogSurface()).width, closeTo(361, 1));
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(2));
    for (final field in tester.widgetList<TextField>(fields)) {
      final border = field.decoration!.enabledBorder! as OutlineInputBorder;
      expect(border.borderSide.style, BorderStyle.solid);
      expect(border.borderSide.color.a, greaterThan(0));
    }
    await tester.enterText(fields.first, 'x');
    await tester.enterText(fields.last, 'y');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(Notice), findsOneWidget);
    await tester.enterText(fields.last, 'x');
    await tester.tap(find.text('Continue'));
    await tester.pump();
    expect(
      tester.widgetList<TextField>(fields).every((f) => f.enabled == false),
      isTrue,
    );
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    saving.complete();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('password entry scrolls above a keyboard on a small phone', (
    tester,
  ) async {
    phone(tester, size: const Size(320, 568));
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () => passwordAction(
                c,
                title: 'Set app password',
                create: true,
                action: (_) async {},
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pumpAndSettle();
    // AlertDialog itself includes the full-screen route padding. Measure
    // its visible Material surface against the simulated keyboard instead.
    final keyboardTop =
        (tester.view.physicalSize.height - tester.view.viewInsets.bottom) /
        tester.view.devicePixelRatio;
    expect(
      tester.getBottomRight(passwordDialogSurface()).dy,
      lessThanOrEqualTo(keyboardTop),
    );
    await tester.ensureVisible(find.byType(TextField).last);
    await tester.pumpAndSettle();
    expect(find.byType(TextField).last.hitTestable(), findsOneWidget);
    expect(
      tester.getBottomRight(find.byType(TextField).last).dy,
      lessThanOrEqualTo(keyboardTop),
    );
    expect(
      find.widgetWithText(TextButton, 'Cancel').hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'masked balance keeps a BTC-sized footprint and a fixed control',
    (tester) async {
      phone(tester);
      Future<void> show(bool hidden, int sats) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AmountVisibility(
              hidden: hidden,
              child: SizedBox(
                width: 300,
                child: BalanceSwitcher(
                  sats: sats,
                  preferences: const WalletPreferences(),
                  quote: null,
                ),
              ),
            ),
          ),
        ),
      );
      await show(false, 647732);
      final visibleWidth = tester.getSize(find.text('0.00647732 BTC')).width;
      final control = tester.getCenter(find.byTooltip('Change unit'));
      await show(true, 647732);
      final masked = find.text(hiddenAmount);
      final rect = tester.getRect(masked);
      expect(hiddenAmount, matches(RegExp(r'^\*{16}$')));
      expect(rect.width, greaterThan(visibleWidth * .75));
      expect(rect.width, lessThan(visibleWidth * 1.5));
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pump();
      expect(tester.getRect(masked), rect);
      await show(true, 55500000000);
      expect(tester.getRect(masked), rect);
      expect(tester.getCenter(find.byTooltip('Change unit')), control);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('hidden wallet unlock is on home and absent from settings', (
    tester,
  ) async {
    phone(tester);
    final c = await start(MemoryVault());
    addTearDown(c.dispose);
    await tester.pumpWidget(MaterialApp(home: HomePage(c)));
    final unlock = find.byKey(const ValueKey('unlock-hidden-wallet'));
    expect(unlock, findsOneWidget);
    await tester.tap(unlock);
    await tester.pumpAndSettle();
    expect(find.text('Unlock wallet'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('app-password-settings')),
      300,
      scrollable: find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Unlock hidden wallet'), findsNothing);
    expect(find.byKey(const ValueKey('unlock-hidden-wallet')), findsNothing);
    expect(find.byKey(const ValueKey('app-biometric-settings')), findsNothing);
    await tester.ensureVisible(
      find.byKey(const ValueKey('app-password-settings')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('app-password-settings')));
    await tester.pumpAndSettle();
    expect(find.text('Set app password'), findsOneWidget);
    expect(tester.getCenter(passwordDialogSurface()).dy, closeTo(426, 1));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Face ID starts automatically, and biometrics do not unlock individual wallets',
    (tester) async {
      phone(tester);
      final store = Biometrics();
      await tester.runAsync(() async {
        final fixture = await start(store);
        try {
          await fixture.addAccount(account(), AccountPrivacy.locked, 'wallet');
          await fixture.changeAppPassword('app');
          await fixture.setBiometrics('app', true);
        } finally {
          fixture.dispose();
        }
      });
      final c = WalletController(store, transport: Offline());
      store.delayed = Completer<Uint8List?>();
      await tester.pumpWidget(TaraApp(controller: c));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('app-unlock-panel'));
      final content = tester.getRect(
        find.ancestor(of: panel, matching: find.byType(Scaffold)).first,
      );
      expect(find.byKey(const ValueKey('donation-footer')), findsNothing);
      expect(tester.getCenter(panel).dy, closeTo(content.center.dy, 1));
      expect(find.text('Unlock with Face ID'), findsOneWidget);
      expect(store.loadCalls, 1);
      store.delayed!.complete(Uint8List.fromList(store.keys['app']!));
      await tester.pumpAndSettle();
      expect(c.appLocked, isFalse);
      expect(c.sessions.values.single.account, isNull);
      expect(find.text('Locked'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
