import 'dart:convert';
import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';
import 'helpers.dart';

void main() {
  test('gap 100 checks 201 addresses with one used receiving address',
      () async {
    final key = WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit);
    final used = key.address(branch: 0, index: 0);
    final transaction = txJson(1);
    (transaction['vout'] as List).first['scriptpubkey_address'] = used;
    final progress = <SyncProgress>[];
    final transport = FakeTransport((uri) {
      if (uri.path.endsWith('/block-height/0')) return mainnetGenesis;
      if (uri.path.endsWith('/blocks/tip/hash')) return 'a' * 64;
      if (uri.path.endsWith('/txs/chain')) return jsonEncode([transaction]);
      if (uri.path.endsWith('/txs/mempool')) return '[]';
      final address = uri.pathSegments.last;
      return jsonEncode(addressJson(address,
          txCount: address == used ? 1 : 0,
          balance: address == used ? 1000 : 0));
    });
    final result = await AccountSync(
            BlockchainRouter(BlockchainSettings.defaults(), transport))
        .refresh(
            keys: [key],
            gapLimit: 100,
            cancellation: Cancellation(),
            onProgress: progress.add);
    expect(result.value.addresses.where((a) => a.branch == 0), hasLength(101));
    expect(result.value.addresses.where((a) => a.branch == 1), hasLength(100));
    expect(progress.last.checked, 201);
    expect(progress.last.total, 201);
  });

  test('normal block growth succeeds, orphaned starting block fails', () async {
    final key = WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit);
    for (final canonical in [true, false]) {
      var tipReads = 0;
      final transport = FakeTransport((uri) {
        if (uri.path.endsWith('/block-height/0')) return mainnetGenesis;
        if (uri.path.endsWith('/blocks/tip/hash')) {
          return (++tipReads == 1 ? 'a' : 'b') * 64;
        }
        if (uri.path.endsWith('/status')) {
          return jsonEncode({'in_best_chain': canonical});
        }
        return jsonEncode(addressJson(uri.pathSegments.last));
      });
      final task = AccountSync(BlockchainRouter(
              BlockchainSettings(
                  primary: ApiEndpoint.parse(BlockchainSettings.defaultUrl)),
              transport))
          .refresh(keys: [key], cancellation: Cancellation(), gapLimit: 1);
      if (canonical) {
        expect((await task).value.addresses, hasLength(2));
      } else {
        await expectLater(
            task,
            throwsA(isA<AllProvidersFailed>().having(
                (e) => e.attempts.single.failure.kind,
                'failure',
                FailureKind.chainChanged)));
      }
    }
  });

  test('wallet history includes spent addresses, change and multiple pages',
      () async {
    final key = WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit);
    final receiving = key.address(branch: 0, index: 0);
    final change = key.address(branch: 1, index: 0);
    Map<String, dynamic> incoming(int id) {
      final tx = txJson(id);
      (tx['vout'] as List).first['scriptpubkey_address'] = receiving;
      return tx;
    }

    final spent = txJson(27);
    spent['vin'] = [
      {
        'prevout': {
          'value': 26000,
          'scriptpubkey': '51',
          'scriptpubkey_address': receiving
        }
      }
    ];
    spent['vout'] = [
      {'value': 25000, 'scriptpubkey': '51', 'scriptpubkey_address': change}
    ];
    spent['fee'] = 1000;
    final history = [spent, for (var n = 26; n >= 1; n--) incoming(n)];
    final transport = FakeTransport((uri) {
      if (uri.path.endsWith('/block-height/0')) return mainnetGenesis;
      if (uri.path.endsWith('/blocks/tip/hash')) return 'a' * 64;
      if (uri.path.endsWith('/txs/mempool')) return '[]';
      if (uri.path.contains('/txs/chain')) {
        if (uri.path.contains(change)) return jsonEncode([spent]);
        return jsonEncode(uri.path.endsWith('/chain')
            ? history.take(25).toList()
            : history.skip(25).toList());
      }
      final a = uri.pathSegments.last;
      return jsonEncode(addressJson(a,
          txCount: a == receiving
              ? 27
              : a == change
                  ? 1
                  : 0,
          balance: a == change ? 25000 : 0));
    });
    final snapshot = (await AccountSync(
                BlockchainRouter(BlockchainSettings.defaults(), transport))
            .refresh(keys: [key], gapLimit: 2, cancellation: Cancellation()))
        .value;
    expect(snapshot.transactions, hasLength(27));
    expect(snapshot.confirmedSats, 25000);
    expect(
        snapshot.transactions.fold<int>(
            0, (sum, tx) => sum + tx.deltaFor(snapshot.ownedAddresses)),
        25000);
  });

  test('new transactions extend cached history without fetching old pages',
      () async {
    const address = '1BoatSLRHtKNngkdXEeobR76b53LETtpyT';
    Map<String, dynamic> tx(int id) {
      final result = txJson(id);
      (result['vout'] as List).first['scriptpubkey_address'] = address;
      return result;
    }

    final cached =
        List.generate(100, (i) => BitcoinTransaction.fromJson(tx(i + 1)));
    final transport = FakeTransport((uri) {
      if (uri.path.endsWith('/txs/chain')) {
        return jsonEncode([for (var i = 101; i >= 77; i--) tx(i)]);
      }
      if (uri.path.endsWith('/txs/mempool')) return '[]';
      throw StateError('Old history must not be downloaded again');
    });
    final result = await EsploraApi(
            ApiEndpoint.parse(BlockchainSettings.defaultUrl),
            transport,
            Cancellation())
        .history(
            address,
            const AddressState(
                confirmedSats: 101000,
                pendingDeltaSats: 0,
                confirmedTransactions: 101,
                pendingTransactions: 0),
            confirmedCache: cached);
    expect(result, hasLength(101));
    expect(transport.calls, hasLength(1));
    expect(transport.calls.single.path, endsWith('/txs/chain'));
  });

  test('a late failure never restarts completed discovery on the backup',
      () async {
    final key = WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit);
    var addresses = 0;
    final progress = <SyncProgress>[];
    final transport = FakeTransport((uri) {
      if (uri.path.endsWith('/block-height/0')) return mainnetGenesis;
      if (uri.path.endsWith('/blocks/tip/hash')) return 'a' * 64;
      if (++addresses == 2) throw const SourceFailure(FailureKind.connection);
      return jsonEncode(addressJson(uri.pathSegments.last));
    });
    await expectLater(
        AccountSync(BlockchainRouter(BlockchainSettings.defaults(), transport))
            .refresh(
                keys: [key],
                gapLimit: 2,
                cancellation: Cancellation(),
                onProgress: progress.add),
        throwsA(isA<AllProvidersFailed>()));
    expect(progress.map((p) => p.checked), [1]);
    expect(transport.calls.every((u) => u.host == 'mempool.space'), isTrue);
    expect(addresses, 2);
  });
}
