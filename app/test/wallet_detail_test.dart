import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/account_page.dart';
import 'package:tara_mobile/home_page.dart';
import 'package:tara_mobile/main.dart';
import 'package:tara_mobile/ui.dart';
import 'package:tara_mobile/wallet_controller.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart' show MemoryVault, Offline, account, pass, start;

void main() {
  testWidgets(
    'locked wallet removal is available on home and requires confirmation, not a password',
    (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryVault();
      final network = Offline();
      await tester.runAsync(() async {
        final controller = await start(store, transport: network);
        try {
          await controller.addAccount(
            account(name: 'Locked savings'),
            AccountPrivacy.locked,
            pass,
          );
          controller.lockAccount(controller.visibleRecords.single.id);
          await controller.addAccount(
            account(name: 'Keep wallet'),
            AccountPrivacy.open,
            '',
          );
        } finally {
          controller.dispose();
        }
      });
      // Only fixture encryption needs real asynchronous scheduling. Create
      // the UI controller in the test clock so pumpAndSettle also drains its
      // serialized writes after confirming removal.
      final c = await start(store, transport: network);
      addTearDown(c.dispose);
      final lockedId = c.visibleRecords.first.id;
      final keptId = c.visibleRecords.last.id;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            dialogTheme: const DialogThemeData(alignment: Alignment.topCenter),
          ),
          home: ListenableBuilder(
            listenable: c,
            builder: (_, _) => HomePage(c),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final menu = find.byKey(ValueKey('wallet-menu-$lockedId'));
      expect(menu, findsOneWidget);
      expect(find.byKey(ValueKey('wallet-refresh-$lockedId')), findsNothing);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(tester.widget<Dialog>(find.byType(Dialog)).backgroundColor, panel);
      expect(find.text('Rename wallet'), findsNothing);
      expect(find.text('Technical information'), findsNothing);
      expect(find.text('Unlock wallet'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('wallet-action-unlock')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        tester.getCenter(find.byType(AlertDialog)).dy,
        closeTo(852 / 2, 1),
      );
      expect(find.byIcon(Icons.face_rounded), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove wallet'));
      await tester.pumpAndSettle();
      expect(find.text('Remove wallet?'), findsOneWidget);
      expect(find.textContaining('Locked savings\n\n'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.visibleRecords, hasLength(2));
      expect(c.sessions[lockedId]!.account, isNull);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove wallet'));
      await tester.pumpAndSettle();
      store.failSave = true;
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(c.visibleRecords, hasLength(2));
      expect(c.sessions[lockedId]!.account, isNull);
      expect(find.byType(SnackBar), findsOneWidget);
      store.failSave = false;
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove wallet'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(c.visibleRecords.single.id, keptId);
      expect(find.text('Locked savings'), findsNothing);
      expect(find.text('Keep wallet'), findsOneWidget);
      expect(c.sessions.containsKey(lockedId), isFalse);
      expect(network.requests, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('opening a synced wallet never starts another sync', (
    tester,
  ) async {
    final network = Offline();
    final c = await start(MemoryVault(), transport: network);
    addTearDown(c.dispose);
    await c.addAccount(account(name: 'Saved wallet'), AccountPrivacy.open, '');
    await c.setPreferences(
      const WalletPreferences(
        protocol: BlockchainProtocol.esplora,
        fiat: false,
      ),
    );
    // The fixture is older than two minutes. Navigation must still be read-only.
    c.suspended = false;
    await tester.pumpWidget(MaterialApp(home: HomePage(c)));
    await tester.pumpAndSettle();
    expect(network.requests, 0);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Saved wallet'));
      await tester.pumpAndSettle();
      expect(find.byType(AccountPage), findsOneWidget);
      expect(network.requests, 0);
      expect(c.sessions.values.single.loading, isFalse);
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Saved wallet'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Refresh'), findsOneWidget);
    expect(find.byKey(const ValueKey('wallet-balance-card')), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(network.requests, 2);
    expect(c.sessions.values.single.account!.snapshot!.confirmedSats, 12000);
  });

  Future<WalletController> openWallet(WidgetTester tester) async {
    final base = account(name: 'Savings');
    final owned = base.snapshot!.addresses.single.address;
    BitcoinTransaction tx(bool confirmed) => BitcoinTransaction(
      txid: (confirmed ? 'a' : 'b') * 64,
      confirmed: confirmed,
      feeSats: 0,
      blockHeight: confirmed ? 1 : null,
      blockTime: confirmed ? DateTime.utc(2026, 10, 27) : null,
      spentOutputs: [],
      outputs: [
        TxOutput(sats: confirmed ? 12000 : 500, script: '51', address: owned),
      ],
    );
    final wallet = base.withSnapshot(
      AccountSnapshot(
        tipHash: 'a' * 64,
        fetchedAt: DateTime.utc(2026, 10, 27, 9, 15, 7),
        addresses: base.snapshot!.addresses,
        transactions: [tx(true), tx(false)],
      ),
    );
    final store = MemoryVault();
    await store.save(
      encodeVaultJson({
        'version': 1,
        'password': false,
        'data': WalletDocument(
          preferences: const WalletPreferences(),
          records: [
            AccountRecord(
              id: 'a' * 32,
              privacy: AccountPrivacy.open,
              label: wallet.name,
              account: wallet,
            ),
          ],
        ).toJson(),
      }),
    );
    final c = WalletController(store, transport: Offline());
    await tester.pumpWidget(TaraApp(controller: c));
    await tester.pumpAndSettle();
    c.quote = FiatQuote(
      currency: 'EUR',
      perBitcoin: 90000,
      retrievedAt: DateTime.now(),
    );
    // The balance tap on the home card changes units, without opening the wallet.
    await tester.tap(find.byTooltip('Change unit'));
    await tester.pumpAndSettle();
    expect(find.byType(AccountPage), findsNothing);
    expect(find.text('12.000 sats'), findsOneWidget);
    await tester.tap(find.text('Savings'));
    await tester.pumpAndSettle();
    return c;
  }

  testWidgets(
    'wallet focuses on balance and pending transactions with a unit cycle',
    (tester) async {
      await openWallet(tester);
      expect(find.text('Wallet keys'), findsNothing);
      expect(find.text('Derived addresses'), findsNothing);
      expect(find.text('0.00012000 BTC'), findsOneWidget);
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      expect(find.text('12.000 sats'), findsOneWidget);
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      expect(find.text('≈ 10,80 EUR'), findsOneWidget);
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      expect(find.text('0.00012000 BTC'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('toggle-transactions')));
      await tester.pumpAndSettle();
      // The graph is above a lazy transaction list. Scroll to its rows before
      // checking their content, order and pending styling.
      final scrollable = find
          .descendant(
            of: find.byType(AccountPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('+0.00012000 BTC'),
        180,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      expect(find.text('Received · Pending'), findsOneWidget);
      expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('+0.00000500 BTC')).style!.color,
        amber,
      );
      expect(
        tester.getTopLeft(find.text('+0.00000500 BTC')).dy,
        lessThan(tester.getTopLeft(find.text('+0.00012000 BTC')).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('eye masks balances, pending amounts and transaction details', (
    tester,
  ) async {
    await openWallet(tester);
    expect(find.byType(WalletActivityStatus), findsOneWidget);
    expect(find.textContaining('Last transaction'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Hide amounts'));
    await tester.pumpAndSettle();
    expect(find.text('12.000 sats'), findsNothing);
    expect(find.text('Pending: $hiddenAmount'), findsOneWidget);
    await tester.tap(find.byTooltip('Change unit'));
    await tester.pumpAndSettle();
    expect(find.text('≈ 10,80 EUR'), findsNothing);
    await tester.tap(find.text('Savings'));
    await tester.pumpAndSettle();
    expect(find.text('0.00012000 BTC'), findsNothing);
    expect(find.text('+0.00000500 BTC'), findsNothing);
    expect(find.text(hiddenAmount), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('toggle-transactions')));
    await tester.pumpAndSettle();
    final pending = find.widgetWithText(ListTile, 'Received · Pending');
    await tester.scrollUntilVisible(
      pending,
      180,
      scrollable: find
          .descendant(
            of: find.byType(AccountPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(pending);
    await tester.pumpAndSettle();
    expect(
      find.textContaining(
        'Network fee for the entire transaction: $hiddenAmount',
      ),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('top-panel-content'))).dy,
      lessThan(100),
    );
    Navigator.of(tester.element(find.byType(Dialog))).pop();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Show amounts'));
    await tester.pumpAndSettle();
    expect(find.text('≈ 10,80 EUR'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'styled wallet menu renames, exposes information and confirms removal',
    (tester) async {
      final c = await openWallet(tester);
      await tester.tap(find.byTooltip('Manage wallet'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(tester.widget<Dialog>(find.byType(Dialog)).backgroundColor, panel);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('top-panel-content'))).dy,
        lessThan(100),
      );
      expect(
        tester
                .getBottomRight(find.byKey(const ValueKey('top-panel-content')))
                .dy -
            tester.getBottomRight(find.text('Remove wallet')).dy,
        lessThan(80),
      );
      await tester.tap(find.text('Rename wallet'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Holiday');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Holiday'), findsOneWidget);
      expect(c.visibleRecords.single.label, 'Holiday');
      expect(c.sessions.values.single.account!.snapshot!.confirmedSats, 12000);
      await tester.tap(find.byTooltip('Manage wallet'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Technical information'));
      await tester.pumpAndSettle();
      expect(find.text('Derived addresses'), findsOneWidget);
      await tester.tap(find.text('Derived addresses'));
      await tester.pumpAndSettle();
      expect(find.byType(AddressesPage), findsOneWidget);
      final address =
          c.sessions.values.single.account!.snapshot!.addresses.single.address;
      await tester.tap(find.text(shortId(address)));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('Address'), findsOneWidget);
      expect(find.text('Transactions · 2'), findsOneWidget);
      expect(find.text('Address history'), findsNothing);
      Navigator.of(tester.element(find.text('Address'))).pop();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Manage wallet'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Remove wallet'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove wallet'));
      await tester.pumpAndSettle();
      expect(find.text('Remove wallet?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.visibleRecords, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'balance row leaves amount taps to navigation on web and cycles on native',
    (tester) async {
      var opens = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InkWell(
              onTap: () => opens++,
              child: const BalanceSwitcher(
                sats: 12000,
                preferences: WalletPreferences(),
                quote: null,
              ),
            ),
          ),
        ),
      );
      final amount = find.descendant(
        of: find.byType(BalanceSwitcher),
        matching: find.byType(Text),
      );
      final initial = tester.widget<Text>(amount).data;
      await tester.tap(amount);
      await tester.pump();
      expect(opens, kIsWeb ? 1 : 0);
      final afterAmountTap = tester.widget<Text>(amount).data;
      expect(afterAmountTap, kIsWeb ? initial : '12.000 sats');
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pump();
      expect(opens, kIsWeb ? 1 : 0);
      expect(tester.widget<Text>(amount).data, isNot(afterAmountTap));
    },
  );

  testWidgets(
    'fiat switching handles missing quotes and the fiat-off setting',
    (tester) async {
      Future<void> show(bool fiat, {bool rates = true}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300,
                child: BalanceSwitcher(
                  sats: 1,
                  preferences: WalletPreferences(fiat: fiat),
                  currentRatesEnabled: rates,
                  quote: null,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(true);
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      expect(find.text('≈ — EUR'), findsOneWidget);
      expect(find.text('0,00 EUR'), findsNothing);
      await show(true, rates: false);
      expect(find.text('0.00000001 BTC'), findsOneWidget);
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      expect(find.text('1 sats'), findsOneWidget);
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      expect(find.text('0.00000001 BTC'), findsOneWidget);
      await show(true);
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      expect(find.text('≈ — EUR'), findsOneWidget);
      await show(false);
      expect(find.text('0.00000001 BTC'), findsOneWidget);
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      expect(find.text('1 sats'), findsOneWidget);
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      expect(find.text('0.00000001 BTC'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
