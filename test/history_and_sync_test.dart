import 'dart:convert';

import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  test('repeat sync reuses canonical confirmed history and reloads mempool',
      () async {
    final key = WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit);
    final used = key.address(branch: 0, index: 0);
    var tip = 'a' * 64;
    var pendingId = 2;
    Map<String, dynamic> tx(int id, bool confirmed) {
      final result = txJson(id, confirmed: confirmed);
      result['vout'] = [
        {'value': 1000, 'scriptpubkey': '51', 'scriptpubkey_address': used}
      ];
      return result;
    }

    final transport = FakeTransport((uri) {
      if (uri.path.endsWith('/block-height/0')) return mainnetGenesis;
      if (uri.path.endsWith('/blocks/tip/hash')) return tip;
      if (uri.path.endsWith('/status')) return '{"in_best_chain":true}';
      if (uri.path.endsWith('/txs/chain')) return jsonEncode([tx(1, true)]);
      if (uri.path.endsWith('/txs/mempool')) {
        return jsonEncode([tx(pendingId, false)]);
      }
      final address = uri.pathSegments.last;
      final state = addressJson(address,
          txCount: address == used ? 1 : 0,
          balance: address == used ? 1000 : 0);
      if (address == used) {
        state['mempool_stats'] = {
          'tx_count': 1,
          'funded_txo_sum': 1000,
          'spent_txo_sum': 0
        };
      }
      return jsonEncode(state);
    });
    final sync =
        AccountSync(BlockchainRouter(BlockchainSettings.defaults(), transport));
    final progress = <SyncProgress>[];
    Future<ProviderResult<AccountSnapshot>> run([AccountSnapshot? previous]) =>
        sync.refresh(
            keys: [key],
            cancellation: Cancellation(),
            gapLimit: 1,
            previous: previous,
            onProgress: progress.add);
    final first = (await run()).value;
    expect(progress.map((p) => p.checked), [1, 2, 3]);
    expect(progress.every((p) => p.checked <= p.total), isTrue);
    expect(progress.last.checked, progress.last.total);
    // Exercise persistence too, not just in-memory reuse.
    final stored = snapshotFromJson(snapshotToJson(first));
    transport.calls.clear();
    pendingId = 3; // RBF with the same transaction count and amount.
    final second = (await run(stored)).value;
    expect(
        transport.calls.where((u) => u.path.endsWith('/txs/chain')), isEmpty);
    expect(transport.calls.where((u) => u.path.endsWith('/txs/mempool')),
        hasLength(1));
    expect(second.transactions.where((tx) => !tx.confirmed).single.txid,
        txJson(3)['txid']);
    // Ordinary chain growth keeps validated confirmed history reusable.
    transport.calls.clear();
    tip = 'b' * 64;
    await run(second);
    expect(
        transport.calls.where((u) => u.path.endsWith('/txs/chain')), isEmpty);
    // A different endpoint and legacy snapshots without source must reload.
    tip = first.tipHash;
    for (final source in [null, 'https://other.example/api']) {
      transport.calls.clear();
      await run(AccountSnapshot(
          tipHash: first.tipHash,
          fetchedAt: first.fetchedAt,
          addresses: first.addresses,
          transactions: first.transactions,
          sourceUrl: source));
      expect(transport.calls.where((u) => u.path.endsWith('/txs/chain')),
          hasLength(1));
    }
    // Incomplete cached transaction lists cannot masquerade as a full history.
    transport.calls.clear();
    await run(AccountSnapshot(
        tipHash: first.tipHash,
        fetchedAt: first.fetchedAt,
        addresses: first.addresses,
        transactions: [],
        sourceUrl: first.sourceUrl));
    expect(transport.calls.where((u) => u.path.endsWith('/txs/chain')),
        hasLength(1));
  });
  test('loads confirmed history beyond the first page', () async {
    Map<String, dynamic> transaction(int id) {
      final tx = txJson(id);
      (tx['vout'] as List).first['scriptpubkey_address'] =
          '1BoatSLRHtKNngkdXEeobR76b53LETtpyT';
      return tx;
    }

    final first = List.generate(25, (i) => transaction(i + 1));
    final transport = FakeTransport((uri) {
      if (uri.path.endsWith('/txs/chain')) return jsonEncode(first);
      if (uri.path.contains('/txs/chain/')) {
        return jsonEncode([transaction(26)]);
      }
      if (uri.path.endsWith('/txs/mempool')) return '[]';
      throw StateError('Unexpected path');
    });
    final api = EsploraApi(
      ApiEndpoint.parse(BlockchainSettings.defaultUrl),
      transport,
      Cancellation(),
    );
    final list = await api.history(
      '1BoatSLRHtKNngkdXEeobR76b53LETtpyT',
      const AddressState(
        confirmedSats: 26000,
        pendingDeltaSats: 0,
        confirmedTransactions: 26,
        pendingTransactions: 0,
      ),
    );
    expect(list, hasLength(26));
    expect(transport.calls, hasLength(2));
    expect(transport.calls.every((u) => u.path.contains('/txs/chain')), isTrue);
  });

  test(
    'truncated mempool history is an error, not a successful partial list',
    () async {
      final transport = FakeTransport(
        (uri) => uri.path.endsWith('/txs/chain')
            ? '[]'
            : jsonEncode(
                List.generate(50, (i) => txJson(i + 1, confirmed: false)),
              ),
      );
      final api = EsploraApi(
        ApiEndpoint.parse(BlockchainSettings.defaultUrl),
        transport,
        Cancellation(),
      );
      await expectLater(
        api.history(
          '1BoatSLRHtKNngkdXEeobR76b53LETtpyT',
          const AddressState(
            confirmedSats: 0,
            pendingDeltaSats: 51000,
            confirmedTransactions: 0,
            pendingTransactions: 51,
          ),
        ),
        throwsA(isA<SourceFailure>()),
      );
    },
  );

  test(
    'gap is trailing unused addresses, independently on both branches',
    () async {
      final key = WatchKey.parse(accountXpub, kind: AddressKind.taproot);
      final used = key.address(branch: 0, index: 1);
      final transport = FakeTransport((uri) {
        if (uri.path.endsWith('/block-height/0')) return mainnetGenesis;
        if (uri.path.endsWith('/blocks/tip/hash')) return 'a' * 64;
        if (uri.path.endsWith('/txs/mempool')) return '[]';
        if (uri.path.endsWith('/txs/chain')) {
          final tx = txJson(1);
          tx['vout'] = [
            {'value': 1000, 'scriptpubkey': '51', 'scriptpubkey_address': used},
          ];
          return jsonEncode([tx]);
        }
        final address = uri.pathSegments.last;
        return jsonEncode(
          addressJson(
            address,
            txCount: address == used ? 1 : 0,
            balance: address == used ? 1000 : 0,
          ),
        );
      });
      final sync = AccountSync(
        BlockchainRouter(BlockchainSettings.defaults(), transport),
      );
      final result = await sync.refresh(
        keys: [key],
        gapLimit: 2,
        cancellation: Cancellation(),
      );
      expect(result.value.addresses.where((a) => a.branch == 0).length, 4);
      expect(result.value.addresses.where((a) => a.branch == 1).length, 2);
      expect(result.value.totalSats, 1000);
      expect(
        result.value.transactions.single.deltaFor(result.value.ownedAddresses),
        1000,
      );
    },
  );

  test('duplicates are rejected before network activity', () {
    final key = WatchKey.parse(accountXpub, kind: AddressKind.taproot);
    final transport = FakeTransport(
      (_) => throw StateError('Network must not run'),
    );
    final sync = AccountSync(
      BlockchainRouter(BlockchainSettings.defaults(), transport),
    );
    expect(
      () => sync.refresh(keys: [key, key], cancellation: Cancellation()),
      throwsArgumentError,
    );
    expect(transport.calls, isEmpty);
  });

  test(
      'automatic xpub checks every script and both branches, including used change',
      () async {
    final key = WatchKey.parse(accountXpub);
    final taproot = WatchKey.parse(accountXpub, kind: AddressKind.taproot);
    final used = taproot.address(branch: 1, index: 1);
    final transport = FakeTransport((uri) {
      if (uri.path.endsWith('/block-height/0')) return mainnetGenesis;
      if (uri.path.endsWith('/blocks/tip/hash')) return 'a' * 64;
      if (uri.path.endsWith('/txs/mempool')) return '[]';
      if (uri.path.endsWith('/txs/chain')) {
        final tx = txJson(1);
        tx['vout'] = [
          {'value': 1000, 'scriptpubkey': '51', 'scriptpubkey_address': used}
        ];
        return jsonEncode([tx]);
      }
      final address = uri.pathSegments.last;
      return jsonEncode(addressJson(address,
          txCount: address == used ? 1 : 0,
          balance: address == used ? 1000 : 0));
    });
    final result = await AccountSync(
            BlockchainRouter(BlockchainSettings.defaults(), transport))
        .refresh(keys: [key], cancellation: Cancellation(), gapLimit: 2);
    expect(result.value.totalSats, 1000);
    expect(result.value.addresses, hasLength(18));
    expect(result.value.addresses.every((a) => a.keyId == key.id), isTrue);
    for (final variant in key.derivations) {
      for (final branch in [0, 1]) {
        expect(result.value.ownedAddresses,
            contains(variant.address(branch: branch, index: 0)));
      }
    }
    expect(
        result.value.transactions.single.deltaFor(result.value.ownedAddresses),
        1000);
    final count = transport.calls.length;
    expect(
        () => AccountSync(
                BlockchainRouter(BlockchainSettings.defaults(), transport))
            .refresh(keys: [key, taproot], cancellation: Cancellation()),
        throwsArgumentError);
    expect(transport.calls, hasLength(count));
  });

  test(
    'change is subtracted from gross spending when calculating net outgoing',
    () {
      final tx = BitcoinTransaction(
        txid: 'a' * 64,
        confirmed: true,
        feeSats: 1000,
        spentOutputs: [
          const TxOutput(sats: 100000, script: '51', address: 'owned'),
        ],
        outputs: [
          const TxOutput(sats: 30000, script: '51', address: 'recipient'),
          const TxOutput(sats: 69000, script: '51', address: 'change'),
        ],
      );
      expect(tx.deltaFor({'owned', 'change'}), -31000);
      expect(tx.internalTo({'owned', 'change'}), isFalse);
    },
  );

  test(
    'failed refresh stays an error instead of creating a zero snapshot',
    () async {
      final transport = FakeTransport(
        (_) => throw const SourceFailure(FailureKind.connection),
      );
      final state = AccountRefreshState();
      final sync = AccountSync(
        BlockchainRouter(BlockchainSettings.defaults(), transport),
      );
      await state.refresh(sync, [
        WatchKey.parse(accountXpub, kind: AddressKind.taproot),
      ]);
      expect(state.error, isA<AllProvidersFailed>());
      expect(state.lastSuccess, isNull);
      expect(state.loading, isFalse);
    },
  );

  test('locking cancels a running refresh and clears data', () async {
    final state = AccountRefreshState();
    state.error = const SourceFailure(FailureKind.timeout);
    state.loading = true;
    state.lockOrHide();
    expect(state.error, isNull);
    expect(state.lastSuccess, isNull);
    expect(state.loading, isFalse);
  });
}
