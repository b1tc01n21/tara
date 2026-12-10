import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/settings_page.dart';
import 'package:tara_wallet/tara_wallet.dart';

import '../../test/electrum_helpers.dart';
import '../../test/helpers.dart' show accountXpub;
import 'controller_test.dart' show MemoryVault, start;

void main() {
  test('Electrum refresh joins repeated pull, pauses and persists a complete wallet across updates', () async {
    final store = MemoryVault();
    final rpc = FixtureRpc();
    final entered = Completer<void>();
    final release = Completer<void>();
    rpc.gate = (calls) async {
      if (calls.first.method == 'blockchain.scripthash.get_history' &&
          !entered.isCompleted) {
        entered.complete();
        await release.future;
      }
    };
    var connections = 0;
    final c = await start(
      store,
      electrumFactory: (_) {
        connections++;
        return rpc;
      },
    );
    addTearDown(c.dispose);
    await c.setPreferences(
      const WalletPreferences(
        protocol: BlockchainProtocol.electrum,
        fiat: false,
        fallback: false,
        gapLimit: 2,
      ),
    );
    await c.addAccount(
      WalletAccount(
        name: 'Electrum',
        keys: [WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit)],
      ),
      AccountPrivacy.open,
      '',
    );
    c.suspended = false;
    final run = c.refreshAll();
    await entered.future;
    final duplicate = c.refreshAll();
    final id = c.visibleRecords.single.id;
    c.togglePause(id);
    release.complete();
    await Future<void>.delayed(Duration.zero);
    expect(c.sessions[id]!.paused, true);
    expect(c.sessions[id]!.account!.snapshot, isNull);
    c.togglePause(id);
    await Future.wait([run, duplicate]);
    expect(connections, 1);
    expect(c.sessions[id]!.error, isNull);
    expect(c.sessions[id]!.account!.snapshot!.totalSats, 29000);
    final reopened = await start(store);
    addTearDown(reopened.dispose);
    expect(reopened.preferences.protocol, BlockchainProtocol.electrum);
    expect(reopened.visibleRecords.single.id, id);
    expect(reopened.sessions[id]!.account!.snapshot!.totalSats, 29000);
  });

  testWidgets(
    'settings switch protocols and retain full custom node address and disabled fallback',
    (tester) async {
      final store = MemoryVault();
      final c = await start(store);
      addTearDown(c.dispose);
      await c.setPreferences(
        const WalletPreferences(protocol: BlockchainProtocol.esplora),
      );
      await tester.pumpWidget(MaterialApp(home: SettingsPage(c)));
      final protocol = find.byKey(const ValueKey('blockchain-protocol'));
      await tester.scrollUntilVisible(protocol, 400);
      await tester.tap(protocol);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Electrum').last);
      await tester.pumpAndSettle();
      final server = find.byKey(const ValueKey('electrum-source'));
      await tester.ensureVisible(server);
      await tester.tap(server);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Own node').last);
      await tester.pumpAndSettle();
      final url = find.byKey(const ValueKey('electrum-url'));
      await tester.ensureVisible(url);
      await tester.enterText(url, 'tcp://192.168.1.20:50001');
      final fallback = find.byKey(const ValueKey('blockchain-fallback'));
      await tester.ensureVisible(fallback);
      await tester.tap(fallback);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final save = find.byKey(const ValueKey('save-settings'));
      await tester.scrollUntilVisible(
        save,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(c.preferences.protocol, BlockchainProtocol.electrum);
      expect(c.preferences.electrumUrl, 'tcp://192.168.1.20:50001');
      expect(c.preferences.fallback, false);
      expect(c.preferences.endpoint, BlockchainSettings.defaultUrl);
      expect(tester.takeException(), isNull);
      final reopened = await start(store);
      addTearDown(reopened.dispose);
      expect(reopened.preferences.toJson(), c.preferences.toJson());
    },
  );
}
