import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/home_page.dart';
import 'package:tara_mobile/ui.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart' show MemoryVault, account, start;

void main() {
  test('total display is opt-in and persists across restart', () async {
    final old = const WalletPreferences().toJson()..remove('showTotalBalance');
    expect(WalletPreferences.fromJson(old).showTotalBalance, isFalse);
    final store = MemoryVault();
    final c = await start(store);
    addTearDown(c.dispose);
    await c.setPreferences(
      const WalletPreferences(showTotalBalance: true, autoRefresh: false),
    );
    final reopened = await start(store);
    addTearDown(reopened.dispose);
    expect(reopened.preferences.showTotalBalance, isTrue);
    expect(reopened.preferences.autoRefresh, isFalse);
  });

  testWidgets('summary respects masking and excludes a locked hidden wallet', (
    tester,
  ) async {
    final c = (await tester.runAsync(() async {
      final controller = await start(MemoryVault());
      await controller.addAccount(account(), AccountPrivacy.hidden, 'test');
      return controller;
    }))!;
    addTearDown(c.dispose);
    final id = c.visibleRecords.single.id;
    expect(c.confirmedTotal, 12000);
    Future<void> render(bool hidden) => tester.pumpWidget(
      MaterialApp(
        home: AmountVisibility(
          hidden: hidden,
          child: Scaffold(body: TotalBalanceCard(c)),
        ),
      ),
    );
    await render(false);
    await tester.pumpAndSettle();
    expect(
      tester.widget<BalanceSwitcher>(find.byType(BalanceSwitcher)).sats,
      12000,
    );
    expect(find.text('Unlocked wallets only'), findsNothing);
    await render(true);
    await tester.pumpAndSettle();
    expect(find.textContaining(hiddenAmount), findsWidgets);
    c.lockAccount(id);
    await render(false);
    await tester.pumpAndSettle();
    expect(
      tester.widget<BalanceSwitcher>(find.byType(BalanceSwitcher)).sats,
      isNull,
    );
    expect(find.text('No unlocked wallet'), findsOneWidget);
    expect(find.text('Unlocked wallets only'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('total shows the latest activity across unlocked wallets only', (
    tester,
  ) async {
    final first = account();
    final seen = DateTime.now().toUtc().subtract(const Duration(minutes: 21));
    final second = WalletAccount(
      name: 'Second',
      keys: [
        WatchKey.parse(
          first.keys.single.canonicalXpub,
          kind: AddressKind.nativeSegwit,
        ),
      ],
      snapshot: AccountSnapshot(
        tipHash: 'b' * 64,
        fetchedAt: seen,
        addresses: first.snapshot!.addresses,
        transactions: [
          BitcoinTransaction(
            txid: 'b' * 64,
            confirmed: false,
            feeSats: 1,
            spentOutputs: [],
            outputs: [],
          ),
        ],
      ),
    );
    final c = (await tester.runAsync(() async {
      final controller = await start(MemoryVault());
      await controller.addAccount(first, AccountPrivacy.open, '');
      await controller.addAccount(second, AccountPrivacy.locked, 'test');
      return controller;
    }))!;
    addTearDown(c.dispose);
    Future<void> render(bool hidden) => tester.pumpWidget(
      MaterialApp(
        home: AmountVisibility(
          hidden: hidden,
          child: Scaffold(body: TotalBalanceCard(c)),
        ),
      ),
    );
    final card = find.byKey(const ValueKey('total-balance-card'));
    final activity = find.text('Last transaction 21 minutes ago · Pending');
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final width in [320.0, 960.0]) {
      await tester.binding.setSurfaceSize(Size(width, 700));
      await render(false);
      expect(activity, findsOneWidget);
      final visibleHeight = tester.getSize(card).height;

      await render(true);
      expect(activity, findsOneWidget);
      expect(find.textContaining(hiddenAmount), findsWidgets);
      expect(tester.getSize(card).height, visibleHeight);

      await render(false);
      expect(activity, findsOneWidget);
      expect(tester.getSize(card).height, visibleHeight);
    }
    c.lockAccount(c.visibleRecords.last.id);
    await render(false);
    expect(find.textContaining('Last transaction'), findsNothing);
  });
}
