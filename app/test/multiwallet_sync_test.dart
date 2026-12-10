import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tara_wallet/tara_wallet.dart';

import '../../test/electrum_helpers.dart';
import 'controller_test.dart' show MemoryVault, start;

class SlowVault extends MemoryVault {
  bool hold = false;
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<void> save(Uint8List value) async {
    if (hold) {
      if (!entered.isCompleted) entered.complete();
      await release.future;
    }
    await super.save(value);
  }
}

class WalletRpc implements ElectrumRpc {
  WalletRpc(this.fixtures, {this.fail = false});
  final List<FixtureRpc> fixtures;
  final bool fail;
  final closed = Completer<void>();
  FixtureRpc? selected;
  @override
  Future<List<Object?>> batch(
    List<ElectrumCall> calls,
    Cancellation token,
  ) async {
    if (fail) throw const SourceFailure(FailureKind.connection);
    for (final call in calls) {
      if (call.method == 'blockchain.scripthash.get_history') {
        for (final fixture in fixtures) {
          if (call.params.single == electrumScriptHash(fixture.receiveScript)) {
            selected = fixture;
          }
        }
      }
    }
    return (selected ?? fixtures.first).batch(calls, token);
  }

  @override
  void close() {
    if (!closed.isCompleted) closed.complete();
  }
}

Future<void> seed(MemoryVault store, int count) async {
  await store.save(
    encodeVaultJson({
      'version': 1,
      'password': false,
      'data': WalletDocument(
        preferences: const WalletPreferences(
          fiat: false,
          fallback: false,
          gapLimit: 2,
        ),
        records: [
          for (var i = 0; i < count; i++)
            AccountRecord(
              id: i.toRadixString(16).padLeft(32, '0'),
              privacy: AccountPrivacy.open,
              label: 'Wallet $i',
              account: WalletAccount(
                name: 'Wallet $i',
                keys: [multiWalletKey(i)],
                snapshot: AccountSnapshot(
                  tipHash: 'f' * 64,
                  fetchedAt: DateTime.utc(2026),
                  addresses: [],
                  transactions: [],
                ),
              ),
            ),
        ],
      ).toJson(),
    }),
  );
}

void main() {
  test('twelve wallets finish once; slow storage cannot accumulate more than two in-flight results', () async {
    final store = SlowVault();
    await seed(store, 12);
    final fixtures = [
      for (var i = 0; i < 12; i++) FixtureRpc(key: multiWalletKey(i)),
    ];
    final clients = <WalletRpc>[];
    final c = await start(
      store,
      electrumFactory: (_) {
        final rpc = WalletRpc(fixtures);
        clients.add(rpc);
        return rpc;
      },
    );
    addTearDown(c.dispose);
    c.suspended = false;
    store.hold = true;
    final first = c.refreshAll();
    final duplicate = c.refreshAll();
    await store.entered.future;
    await Future.wait(clients.take(2).map((c) => c.closed.future));
    await Future<void>.delayed(Duration.zero);
    expect(
      clients,
      hasLength(2),
      reason: 'Pool slots must include persistence, not just network reads',
    );
    expect(c.anyLoading, true);
    c.enterBackground();
    store.release.complete();
    await Future.wait([first, duplicate]);
    expect(clients, hasLength(12));
    expect(c.anyLoading, false);
    expect(
      c.sessions.values.every(
        (s) => s.error == null && s.account!.snapshot!.totalSats == 29000,
      ),
      true,
    );
    final reopened = await start(store);
    addTearDown(reopened.dispose);
    expect(
      reopened.visibleRecords.map((r) => r.id),
      c.visibleRecords.map((r) => r.id),
    );
    expect(
      reopened.sessions.values.every(
        (s) => s.account!.snapshot!.totalSats == 29000,
      ),
      true,
    );
  });

  test(
    'third wallet failure leaves its cached snapshot and other wallets finish',
    () async {
      final store = MemoryVault();
      await seed(store, 8);
      final fixtures = [
        for (var i = 0; i < 8; i++) FixtureRpc(key: multiWalletKey(i)),
      ];
      var connections = 0;
      final c = await start(
        store,
        electrumFactory: (_) => WalletRpc(fixtures, fail: ++connections == 3),
      );
      addTearDown(c.dispose);
      c.suspended = false;
      await c.refreshAll();
      expect(connections, 8);
      expect(c.anyLoading, false);
      final failed = c.sessions.values.where((s) => s.error != null).single;
      expect(failed.error, isA<AllProvidersFailed>());
      expect(failed.account!.snapshot!.tipHash, 'f' * 64);
      expect(
        c.sessions.values
            .where((s) => s.error == null)
            .every((s) => s.account!.snapshot!.totalSats == 29000),
        true,
      );
      final reopened = await start(store);
      addTearDown(reopened.dispose);
      expect(
        reopened.sessions.values.where(
          (s) => s.account!.snapshot!.totalSats == 29000,
        ),
        hasLength(7),
      );
    },
  );
}
