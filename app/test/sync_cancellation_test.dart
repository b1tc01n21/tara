import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/background_sync.dart';
import 'package:tara_mobile/home_page.dart';
import 'package:tara_mobile/wallet_controller.dart';
import 'package:tara_wallet/tara_wallet.dart';

import '../../test/electrum_helpers.dart';
import '../../test/helpers.dart' show accountXpub;
import 'controller_test.dart' show MemoryVault, HeldTransport, Offline, start;

void main() {
  testWidgets(
    'recovery opens saved wallets without automatically retrying Electrum on launch or resume',
    (tester) async {
      final nativeCalls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        BackgroundSync.channel,
        (call) async {
          nativeCalls.add(call.method);
          return call.method == 'wasInterrupted' ? true : null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          BackgroundSync.channel,
          null,
        ),
      );
      final store = MemoryVault();
      final seed = await start(store);
      await seed.setPreferences(
        const WalletPreferences(
          protocol: BlockchainProtocol.electrum,
          fiat: false,
          fallback: false,
          gapLimit: 1,
        ),
      );
      await seed.addAccount(
        WalletAccount(
          name: 'Saved wallet',
          keys: [WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit)],
        ),
        AccountPrivacy.open,
        '',
      );
      final id = seed.visibleRecords.single.id;
      seed.dispose();
      var connections = 0;
      final offline = Offline();
      final c = WalletController(
        store,
        transport: offline,
        electrumFactory: (_) {
          connections++;
          return FixtureRpc()..empty = true;
        },
      );
      c.backgroundSync = BackgroundSync();
      addTearDown(c.dispose);
      await c.initialize();
      c.resume();
      await c.refreshIfMissing(id);
      expect(c.ready, true);
      expect(c.storageError, isNull);
      expect(c.visibleRecords.single.id, id);
      expect(c.sessions[id]!.account!.name, 'Saved wallet');
      expect(c.syncRecoveryRequired, true);
      expect(connections, 0);
      expect(offline.requests, 0);
      expect(nativeCalls, ['wasInterrupted']);
      await tester.pumpWidget(MaterialApp(home: HomePage(c)));
      expect(find.textContaining('Automatic refresh is paused'), findsNothing);
      final refresh = c.refreshWallet(id);
      for (var i = 0; c.anyLoading && i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(c.anyLoading, false);
      await refresh;
      await tester.pump();
      expect(connections, 1);
      expect(c.syncRecoveryRequired, false);
      expect(c.sessions[id]!.error, isNull);
      expect(nativeCalls, contains('begin'));
      expect(nativeCalls, contains('end'));
    },
  );
  for (final pause in [false, true]) {
    testWidgets(
      'pull spinner ends when all wallets are ${pause ? 'paused' : 'stopped'}',
      (tester) async {
        final network = HeldTransport();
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
        await c.addAccount(
          WalletAccount(
            name: 'Test',
            keys: [WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit)],
          ),
          AccountPrivacy.open,
          '',
        );
        c.suspended = false;
        await tester.pumpWidget(
          MaterialApp(
            home: ListenableBuilder(
              listenable: c,
              builder: (_, _) => HomePage(c),
            ),
          ),
        );
        final indicator = tester.state<RefreshIndicatorState>(
          find.byType(RefreshIndicator),
        );
        final pull = indicator.show();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(c.anyLoading, true);
        expect(find.byType(RefreshProgressIndicator), findsNothing);
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsOneWidget,
        );
        final id = c.visibleRecords.single.id;
        if (pause) {
          c.togglePause(id);
        } else {
          c.cancelRefresh(id);
        }
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await pull;
        expect(find.byType(RefreshProgressIndicator), findsNothing);
        if (pause) {
          expect(c.sessions[id]!.paused, true);
          // Another pull joins the paused job and dismisses its own spinner.
          final again = indicator.show();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await tester.pump(const Duration(seconds: 1));
          await again;
          expect(c.sessions[id]!.paused, true);
          c.cancelRefresh(id);
        }
        network.result.completeError(
          const SourceFailure(FailureKind.connection),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  test('save Electrum while a stopped HTTP request is pending, refresh and reopen without losing wallets', () async {
    final store = MemoryVault();
    final old = HeldTransport();
    var connections = 0;
    final c = await start(
      store,
      transport: old,
      electrumFactory: (_) {
        connections++;
        return FixtureRpc();
      },
    );
    addTearDown(c.dispose);
    await c.setPreferences(
      const WalletPreferences(
        protocol: BlockchainProtocol.esplora,
        fiat: false,
        fallback: false,
        gapLimit: 2,
      ),
    );
    await c.addAccount(
      WalletAccount(
        name: 'Test',
        keys: [WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit)],
      ),
      AccountPrivacy.open,
      '',
    );
    final id = c.visibleRecords.single.id;
    c.suspended = false;
    final first = c.refreshAll();
    await old.entered.future;
    c.cancelRefresh(id);
    await first.timeout(const Duration(seconds: 1));
    await c
        .setPreferences(
          const WalletPreferences(
            protocol: BlockchainProtocol.electrum,
            fiat: false,
            fallback: false,
            gapLimit: 2,
          ),
        )
        .timeout(const Duration(seconds: 1));
    expect(connections, 0); // Saving must not secretly restart a stopped scan.
    c.resume();
    await Future<void>.delayed(Duration.zero);
    expect(connections, 0);
    await c.refreshAll();
    expect(connections, 1);
    expect(c.sessions[id]!.account!.snapshot!.totalSats, 29000);
    old.result.completeError(const SourceFailure(FailureKind.connection));
    await Future<void>.delayed(Duration.zero);
    expect(c.sessions[id]!.error, isNull);
    final reopened = await start(store);
    addTearDown(reopened.dispose);
    expect(reopened.preferences.protocol, BlockchainProtocol.electrum);
    expect(reopened.visibleRecords.single.id, id);
    expect(reopened.sessions[id]!.account!.snapshot!.totalSats, 29000);
  });

  test(
    'saving a connection stops an active generation before writing preferences',
    () async {
      final network = HeldTransport();
      final c = await start(MemoryVault(), transport: network);
      addTearDown(c.dispose);
      await c.setPreferences(
        const WalletPreferences(
          protocol: BlockchainProtocol.esplora,
          fiat: false,
        ),
      );
      await c.addAccount(
        WalletAccount(
          name: 'Test',
          keys: [WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit)],
        ),
        AccountPrivacy.open,
        '',
      );
      c.suspended = false;
      final run = c.refreshAll();
      await network.entered.future;
      await c
          .setPreferences(
            const WalletPreferences(
              protocol: BlockchainProtocol.electrum,
              fiat: false,
            ),
          )
          .timeout(const Duration(seconds: 1));
      await run;
      expect(c.anyLoading, false);
      expect(c.preferences.protocol, BlockchainProtocol.electrum);
      network.result.completeError(const SourceFailure(FailureKind.connection));
      await Future<void>.delayed(Duration.zero);
      expect(c.sessions.values.single.error, isNull);
    },
  );
}
