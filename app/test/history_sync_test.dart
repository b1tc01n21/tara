import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/donations.dart';
import 'package:tara_mobile/account_page.dart';
import 'package:tara_mobile/home_page.dart';
import 'package:tara_mobile/ui.dart';
import 'package:tara_mobile/value_history_card.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart' show MemoryVault, account, start;
import '../../test/helpers.dart' show GatedChain;

class GatedSave extends MemoryVault {
  bool hold = false;
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<void> save(Uint8List value) async {
    if (hold) {
      entered.complete();
      await release.future;
      hold = false;
    }
    await super.save(value);
  }
}

void main() {
  test(
    'a late foreground write cannot unlock a wallet after background locking',
    () async {
      final store = GatedSave();
      final c = await start(store);
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.locked, 'x');
      final id = c.visibleRecords.single.id;
      store.hold = true;
      final rename = c.renameAccount(id, 'Updated');
      await store.entered.future;
      c.enterBackground();
      store.release.complete();
      await rename;
      expect(c.sessions[id]!.account, isNull);
      c.resume();
      await c.unlockAccount('x', id: id);
      expect(c.sessions[id]!.account!.name, 'Updated');
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test('pull refresh covers every open wallet exactly once', () async {
    final store = MemoryVault();
    final network = GatedChain();
    await store.save(
      encodeVaultJson({
        'version': 1,
        'password': false,
        'data': WalletDocument(
          preferences: const WalletPreferences(
            protocol: BlockchainProtocol.esplora,
            fiat: false,
            fallback: false,
            gapLimit: 1,
          ),
          records: [
            for (final letter in ['a', 'b'])
              AccountRecord(
                id: letter * 32,
                privacy: AccountPrivacy.open,
                label: letter,
                account: account(name: letter),
              ),
          ],
        ).toJson(),
      }),
    );
    final c = await start(store, transport: network);
    addTearDown(c.dispose);
    c.suspended = false;
    final run = c.refreshAll();
    await network.entered.future;
    final duplicate = c.refreshAll();
    network.release.complete();
    await Future.wait([run, duplicate]);
    expect(network.genesisReads, 2);
    expect(network.addressReads, 4);
    expect(
      c.sessions.values.every((s) => s.account!.snapshot!.confirmedSats == 0),
      true,
    );
  });
  test('repeated pull joins one run and pause resumes without restarting discovery', () async {
    final network = GatedChain();
    final c = await start(MemoryVault(), transport: network);
    addTearDown(c.dispose);
    await c.setPreferences(
      const WalletPreferences(
        protocol: BlockchainProtocol.esplora,
        fiat: false,
        fallback: false,
        gapLimit: 1,
      ),
    );
    await c.addAccount(account(), AccountPrivacy.open, '');
    c.suspended = false;
    final id = c.visibleRecords.single.id;
    final run = c.refreshAll();
    await network.entered.future;
    final repeated = c.refreshAll();
    c.togglePause(id);
    network.release.complete();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(c.sessions[id]!.paused, true);
    expect(network.addressReads, 1);
    expect(network.genesisReads, 1);
    c.togglePause(id);
    await Future.wait([run, repeated]);
    expect(network.addressReads, 2);
    expect(network.genesisReads, 1);
    expect(c.sessions[id]!.account!.snapshot!.confirmedSats, 0);
  });
  test(
    'background sync persists before releasing app encryption keys',
    () async {
      final network = GatedChain();
      final store = MemoryVault();
      final c = await start(store, transport: network);
      addTearDown(c.dispose);
      await c.setPreferences(
        const WalletPreferences(
          protocol: BlockchainProtocol.esplora,
          fiat: false,
          fallback: false,
          gapLimit: 1,
        ),
      );
      await c.addAccount(account(), AccountPrivacy.open, '');
      await c.changeAppPassword('x');
      c.suspended = false;
      final run = c.refreshAll();
      await network.entered.future;
      c.enterBackground();
      expect(c.appLocked, true);
      expect(c.visibleRecords, isEmpty);
      expect(c.anyLoading, true);
      network.release.complete();
      await run;
      expect(c.document, isNull);
      expect(c.anyLoading, false);
      c.resume();
      await c.unlockApp('x');
      expect(c.sessions.values.single.account!.snapshot!.confirmedSats, 0);
      expect(network.genesisReads, 1);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'authentication on return does not discard an ongoing background job',
    () async {
      final network = GatedChain();
      final c = await start(MemoryVault(), transport: network);
      addTearDown(c.dispose);
      await c.setPreferences(
        const WalletPreferences(
          protocol: BlockchainProtocol.esplora,
          fiat: false,
          fallback: false,
          gapLimit: 1,
        ),
      );
      await c.addAccount(account(), AccountPrivacy.open, '');
      await c.changeAppPassword('x');
      c.suspended = false;
      final run = c.refreshAll();
      await network.entered.future;
      c.enterBackground();
      c.resume();
      await c.unlockApp('x');
      expect(c.appLocked, false);
      expect(c.anyLoading, true);
      network.release.complete();
      await run;
      expect(c.sessions.values.single.account!.snapshot!.confirmedSats, 0);
      expect(network.genesisReads, 1);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'expiration retains saved data and does not restart a background job',
    () async {
      final network = GatedChain();
      final c = await start(MemoryVault(), transport: network);
      addTearDown(c.dispose);
      await c.setPreferences(
        const WalletPreferences(
          protocol: BlockchainProtocol.esplora,
          fiat: false,
          fallback: false,
          gapLimit: 1,
        ),
      );
      await c.addAccount(account(), AccountPrivacy.open, '');
      c.suspended = false;
      final run = c.refreshAll();
      await network.entered.future;
      c.enterBackground();
      c.expireBackgroundSync();
      network.release.complete();
      await run;
      expect(c.anyLoading, false);
      expect(c.sessions.values.single.account!.snapshot!.confirmedSats, 12000);
      expect(network.genesisReads, 1);
    },
  );
  testWidgets('running wallet icon pauses and resumes', (tester) async {
    final network = GatedChain();
    final c = await start(MemoryVault(), transport: network);
    addTearDown(c.dispose);
    await c.setPreferences(
      const WalletPreferences(
        protocol: BlockchainProtocol.esplora,
        fiat: false,
        fallback: false,
        gapLimit: 1,
      ),
    );
    await c.addAccount(account(), AccountPrivacy.open, '');
    c.suspended = false;
    await tester.pumpWidget(
      MaterialApp(
        home: ListenableBuilder(listenable: c, builder: (_, _) => HomePage(c)),
      ),
    );
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pump();
    await tester.tap(find.byTooltip('Pause'));
    await tester.pump();
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    await tester.tap(find.byTooltip('Resume'));
    network.release.complete();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Refresh'), findsOneWidget);
    expect(network.genesisReads, 1);
  });
  testWidgets(
    'donation opens only selected owner destination and exposes fallback copy',
    (tester) async {
      final calls = <String>[];
      const channel = MethodChannel('local.tara.wallet/support');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call.arguments as String);
        return false;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await tester.pumpWidget(const MaterialApp(home: DonationPage()));
      expect(find.text(donationLightningAddress), findsOneWidget);
      expect(find.text(donationLnurl), findsOneWidget);
      expect(find.byKey(const ValueKey('lightning-qr')), findsOneWidget);
      expect(find.textContaining('only receives payments'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('open-donation-wallet')),
      );
      await tester.tap(find.byKey(const ValueKey('open-donation-wallet')));
      await tester.pumpAndSettle();
      expect(calls, ['lightning']);
      expect(
        find.textContaining('No compatible payment wallet'),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text('Onchain'));
      await tester.tap(find.text('Onchain'));
      await tester.pump();
      expect(find.text(donationOnchain), findsOneWidget);
      expect(find.byKey(const ValueKey('onchain-qr')), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('open-donation-wallet')),
      );
      await tester.tap(find.byKey(const ValueKey('open-donation-wallet')));
      await tester.pumpAndSettle();
      expect(calls, ['lightning', 'onchain']);
      ScaffoldMessenger.of(tester.element(find.byType(DonationPage)))
          .clearSnackBars();
      await tester.pumpAndSettle();
      final recommendations = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        expect(call.method, 'recommendApp');
        recommendations.add(call.arguments as String);
        return true;
      });
      await tester.ensureVisible(find.byKey(const ValueKey('recommend-app')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('recommend-app')));
      await tester.pumpAndSettle();
      expect(recommendations.single, contains('TARA Wallet'));
      expect(recommendations.single, isNot(contains(donationLnurl)));
      expect(recommendations.single, isNot(contains(donationOnchain)));
    },
  );
  testWidgets(
    'donation footer spans the width and each copy action names its payload',
    (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const Expanded(child: DonationPage()),
                DonationFooter(open: () {}),
              ],
            ),
          ),
        ),
      );
      final button = find.byKey(const ValueKey('donation-footer'));
      expect(tester.getSize(button).width, 288);
      expect(
        tester.widget<FilledButton>(button).style!.backgroundColor!.resolve({}),
        mint,
      );
      for (final label in [
        'Copy Lightning address',
        'Copy LNURL payment code',
      ]) {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(find.text('Onchain'));
      await tester.tap(find.text('Onchain'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Copy Bitcoin address'));
      await tester.tap(find.text('Copy Bitcoin address'));
      await tester.pumpAndSettle();
      expect(copied, [
        donationLightningAddress,
        donationLnurl,
        donationOnchain,
      ]);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'value history details and hidden amounts survive narrow layout',
    (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = await start(MemoryVault());
      addTearDown(c.dispose);
      final base = account().snapshot!;
      final date = DateTime.now().toUtc().subtract(const Duration(days: 1));
      final snapshot = AccountSnapshot(
        tipHash: base.tipHash,
        fetchedAt: date,
        addresses: base.addresses,
        transactions: [
          BitcoinTransaction(
            txid: 'a' * 64,
            confirmed: true,
            spentOutputs: [],
            outputs: [
              TxOutput(
                sats: 12000,
                script: '',
                address: base.addresses.single.address,
              ),
            ],
            feeSats: 0,
            blockTime: date,
            blockHeight: 1,
          ),
        ],
      );
      c.historicalPrices['EUR'] = HistoricalPrices('EUR', [
        PriceSample(date, 50000),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: AmountVisibility(
            hidden: true,
            child: Scaffold(
              body: ListView(children: [ValueHistoryCard(c, snapshot)]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('history-metric-0')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('toggle-value-history')));
      await tester.pumpAndSettle();
      expect(find.text(hiddenAmount), findsNWidgets(4));
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('performance-gain')))
            .data,
        hiddenAmount,
      );
      expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
      expect(find.byKey(const ValueKey('value-history-details')), findsNothing);
      final before = [
        for (var i = 0; i < 3; i++)
          tester.getRect(find.byKey(ValueKey('history-metric-$i'))),
      ];
      await tester.ensureVisible(
        find.byKey(const ValueKey('history-metric-0')),
      );
      // Compare after scrolling so viewport movement is not mistaken for resizing.
      final widths = before.map((r) => r.width).toList();
      await tester.tap(find.byKey(const ValueKey('history-metric-0')));
      await tester.pump();
      for (var i = 0; i < 3; i++) {
        expect(
          tester.getSize(find.byKey(ValueKey('history-metric-$i'))).width,
          widths[i],
        );
      }
      await tester.ensureVisible(
        find.byKey(const ValueKey('toggle-value-history')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('toggle-value-history')));
      await tester.pump();
      expect(find.byIcon(Icons.visibility_off_outlined), findsNothing);
      await tester.tap(find.byKey(const ValueKey('toggle-value-history')));
      await tester.pump();
      expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
      expect(find.text('1M'), findsNothing);
      expect(find.text('1Y'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('chart touch shows only the selected date on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = await start(MemoryVault());
    addTearDown(c.dispose);
    await c.setPreferences(const WalletPreferences(fiat: false));
    final base = account().snapshot!;
    final date = DateTime.utc(2026, 1, 15, 13, 47);
    final snapshot = AccountSnapshot(
      tipHash: base.tipHash,
      fetchedAt: date,
      addresses: base.addresses,
      transactions: [
        BitcoinTransaction(
          txid: 'a' * 64,
          confirmed: true,
          spentOutputs: [],
          outputs: [
            TxOutput(
              sats: 12000,
              script: '',
              address: base.addresses.single.address,
            ),
          ],
          feeSats: 0,
          blockTime: date,
          blockHeight: 1,
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(children: [ValueHistoryCard(c, snapshot)]),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('toggle-value-history')));
    await tester.pumpAndSettle();
    final chart = find.byKey(const ValueKey('history-chart'));
    await tester.ensureVisible(chart);
    final rect = tester.getRect(chart);
    await tester.tapAt(Offset(rect.left + 1, rect.center.dy));
    await tester.pump();
    final dateFinder = find.byKey(const ValueKey('history-selected-date'));
    final localizations = MaterialLocalizations.of(tester.element(dateFinder));
    expect(
      tester.widget<Text>(dateFinder).data,
      localizations.formatCompactDate(date.toLocal()),
    );
    await tester.dragFrom(
      Offset(rect.left + 1, rect.center.dy),
      Offset(rect.width - 2, 0),
    );
    await tester.pump();
    final selected = tester.widget<Text>(dateFinder).data!;
    expect(selected, isNot(contains(':')));
    expect(selected, localizations.formatCompactDate(DateTime.now()));
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'start-date caption follows the visible marker and explanation expands inside the tile',
    (tester) async {
      final c = await start(MemoryVault());
      addTearDown(c.dispose);
      final first = DateTime.utc(2025, 1, 7);
      final date = DateTime.utc(2025, 3, 10);
      final sample = account();
      final snapshot = AccountSnapshot(
        tipHash: sample.snapshot!.tipHash,
        fetchedAt: date,
        addresses: sample.snapshot!.addresses,
        transactions: [
          BitcoinTransaction(
            txid: 'b' * 64,
            confirmed: true,
            spentOutputs: [],
            outputs: [
              TxOutput(
                sats: 12000,
                script: '',
                address: sample.snapshot!.addresses.single.address,
              ),
            ],
            feeSats: 0,
            blockTime: first,
            blockHeight: 1,
          ),
        ],
      );
      final wallet = WalletAccount(
        name: sample.name,
        keys: sample.keys,
        snapshot: snapshot,
      );
      await c.addAccount(wallet, AccountPrivacy.open, '');
      final id = c.visibleRecords.single.id;
      await tester.pumpWidget(MaterialApp(home: AccountPage(c, id)));
      await tester.tap(find.byKey(const ValueKey('toggle-value-history')));
      await tester.pumpAndSettle();
      final caption = find.textContaining('dashed line marks the start date');
      expect(caption, findsNothing);
      await c.setPerformanceStart(id, date, true);
      await tester.pumpAndSettle();
      expect(caption, findsOneWidget);
      await c.setPerformanceStart(id, date, false);
      await tester.pumpAndSettle();
      expect(caption, findsNothing);
      final title = find.text('How this is calculated');
      await tester.dragUntilVisible(
        title.hitTestable(),
        find.byType(ListView),
        const Offset(0, -250),
      );
      await tester.pumpAndSettle();
      final explanation = find.textContaining(
        'Attributable network fees reduce the result',
      );
      expect(explanation, findsNothing);
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.ancestor(of: title, matching: find.byType(ExpansionTile)),
          matching: explanation,
        ),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'wallet sections start closed with matching headers and expand independently',
    (tester) async {
      final c = await start(MemoryVault());
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.open, '');
      final id = c.visibleRecords.single.id;
      await tester.pumpWidget(MaterialApp(home: AccountPage(c, id)));
      final history = find.byKey(const ValueKey('toggle-value-history'));
      final transactions = find.byKey(const ValueKey('toggle-transactions'));
      expect(find.byKey(const ValueKey('history-metric-0')), findsNothing);
      expect(find.byKey(const ValueKey('empty-transactions')), findsNothing);
      expect(tester.getSize(history), tester.getSize(transactions));
      expect(tester.widget<WalletSectionHeader>(history).expanded, false);
      expect(tester.widget<WalletSectionHeader>(transactions).expanded, false);
      await tester.tap(transactions);
      await tester.pump();
      expect(find.byKey(const ValueKey('empty-transactions')), findsOneWidget);
      expect(find.byKey(const ValueKey('history-metric-0')), findsNothing);
      await tester.tap(history);
      await tester.pump();
      expect(find.byKey(const ValueKey('history-metric-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('empty-transactions')), findsOneWidget);
      await tester.ensureVisible(history);
      await tester.tap(history);
      await tester.pump();
      expect(find.byKey(const ValueKey('history-metric-0')), findsNothing);
      expect(find.byKey(const ValueKey('empty-transactions')), findsOneWidget);
      // A fresh wallet entry must not inherit the previous entry's expanded state.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(home: AccountPage(c, id)));
      expect(tester.widget<WalletSectionHeader>(history).expanded, false);
      expect(tester.widget<WalletSectionHeader>(transactions).expanded, false);
      expect(tester.takeException(), isNull);
    },
  );
}
