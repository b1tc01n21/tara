import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:crypto/crypto.dart';
import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';

import 'helpers.dart' show accountXpub;
import 'electrum_helpers.dart';

void main() {
  final endpoint = ElectrumEndpoint.parse(ElectrumEndpoint.defaultUrl);
  final key = WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit);
  Future<ProviderResult<AccountSnapshot>> run(FixtureRpc rpc,
          {AccountSnapshot? previous, int gap = 2}) =>
      ElectrumSync(endpoint, factory: (_) => rpc).refresh(
          keys: [key],
          gapLimit: gap,
          previous: previous,
          cancellation: Cancellation());

  test('large hex payloads decode exactly and malformed bytes are rejected',
      () {
    final bytes = Uint8List(1000000)..fillRange(0, 1000000, 171);
    final expected = sha256
        .convert(bytes)
        .bytes
        .reversed
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    expect(electrumScriptHash('AB' * 1000000), expected);
    for (final invalid in ['', 'abc', 'gg', 'ab\n', 'ａｂ']) {
      expect(() => electrumScriptHash(invalid), throwsA(isA<SourceFailure>()));
    }
  });

  test('large coalesced and fragmented typed frames preserve every result',
      () async {
    final wire = MemoryWire()..fragment = false;
    final raw = 'ab' * 1000000;
    wire.handler = (calls) {
      if (calls.first['method'].toString().startsWith('server.')) {
        wire.reply(calls);
        return;
      }
      final payload = utf8.encode('${calls.map((c) => jsonEncode({
                'id': c['id'],
                'result': raw
              })).join('\n')}\n');
      for (var start = 0; start < payload.length; start += 16381) {
        final end =
            start + 16381 < payload.length ? start + 16381 : payload.length;
        wire.incoming.add(Uint8List.sublistView(payload, start, end));
      }
    };
    final client = ElectrumClient(endpoint, connect: (_) async => wire);
    addTearDown(client.close);
    final result = await client.batch([
      const ElectrumCall('blockchain.transaction.get', ['a']),
      const ElectrumCall('blockchain.transaction.get', ['b'])
    ], Cancellation());
    expect(result, [raw, raw]);
  });

  test(
      'large witness transactions retain correct balances and previous outputs',
      () async {
    final rpc = FixtureRpc();
    rpc.outgoing = btc.BtcTransaction(
        inputs: rpc.outgoing.inputs,
        outputs: rpc.outgoing.outputs,
        witnesses: [
          btc.TxWitnessInput(stack: ['ab' * 300000])
        ]);
    final result = await run(rpc);
    expect(result.value.totalSats, 29000);
    final tx = result.value.transactions
        .firstWhere((t) => t.txid == rpc.outgoing.txId());
    expect(tx.spentOutputs.single.sats, 90000);
    expect(tx.feeSats, 1000);
    expect(rpc.closed, true);
  });

  test('Electrum endpoint requires TLS publicly and accepts explicit local TCP',
      () {
    expect(ElectrumEndpoint.parse('tcp://192.168.1.20:50001').secure, false);
    expect(ElectrumEndpoint.parse('ssl://node.example:50002').secure, true);
    for (final value in [
      'tcp://8.8.8.8:50001',
      'https://node.example:50002',
      'ssl://user:pass@node.example:50002',
      'ssl://node.example',
      'ssl://node.example:0',
      'ssl://node.example:50002/path',
      'ssl://node.example:50002?x=y'
    ]) {
      expect(() => ElectrumEndpoint.parse(value), throwsFormatException,
          reason: value);
    }
  });
  test(
      'preferences and snapshots retain Electrum and legacy built-in connections migrate',
      () async {
    const prefs = WalletPreferences(
        protocol: BlockchainProtocol.electrum,
        electrumUrl: 'tcp://10.0.0.2:50001',
        fallback: false);
    final restored = WalletPreferences.fromJson(prefs.toJson());
    expect(restored.protocol, BlockchainProtocol.electrum);
    expect(
        () => WalletPreferences.fromJson({...prefs.toJson(), 'protocol': null}),
        throwsA(isA<VaultException>()));
    expect(restored.electrumUrl, prefs.electrumUrl);
    expect(restored.fallback, false);
    final old = prefs.toJson()
      ..remove('protocol')
      ..remove('electrumUrl')
      ..['connectionDefaultsVersion'] = 2;
    expect(
        WalletPreferences.fromJson(old).protocol, BlockchainProtocol.electrum);
    final snapshot = (await run(FixtureRpc())).value;
    final copy = snapshotFromJson(snapshotToJson(snapshot));
    expect(copy.sourceUrl, endpoint.toString());
    expect(copy.tipHeight, 100);
    expect(copy.totalSats, 29000);
  });
  test(
      'working defaults use Electrum and migrations preserve own nodes and explicit later choices',
      () {
    const defaults = WalletPreferences();
    expect(defaults.protocol, BlockchainProtocol.electrum);
    expect(defaults.electrumUrl, ElectrumEndpoint.defaultUrl);
    expect(defaults.fallback, true);
    expect(defaults.quoteFallback, true);
    expect(defaults.gapLimit, 100);
    for (final endpoint in [
      BlockchainSettings.defaultUrl,
      BlockchainSettings.blockstreamUrl
    ]) {
      final legacy = WalletPreferences(
              protocol: BlockchainProtocol.esplora,
              endpoint: endpoint,
              fallback: false,
              quoteFallback: false)
          .toJson()
        ..['connectionDefaultsVersion'] = 2;
      final upgraded = WalletPreferences.fromJson(legacy);
      expect(upgraded.protocol, BlockchainProtocol.electrum);
      expect(upgraded.fallback, false);
      expect(upgraded.quoteFallback, false);
    }
    final own = const WalletPreferences(
            protocol: BlockchainProtocol.esplora,
            endpoint: 'https://node.example/api',
            fallback: false)
        .toJson()
      ..['connectionDefaultsVersion'] = 2;
    expect(
        WalletPreferences.fromJson(own).protocol, BlockchainProtocol.esplora);
    const manual = WalletPreferences(protocol: BlockchainProtocol.esplora);
    expect(WalletPreferences.fromJson(manual.toJson()).protocol,
        BlockchainProtocol.esplora);
    const ownElectrum = WalletPreferences(
        electrumUrl: 'tcp://192.168.1.20:50001', fallback: false);
    final oldOwn = ownElectrum.toJson()..['connectionDefaultsVersion'] = 2;
    expect(WalletPreferences.fromJson(oldOwn).toJson(), ownElectrum.toJson());
  });
  test('fragments and out of order replies are correlated in one write',
      () async {
    final wire = MemoryWire();
    final client = ElectrumClient(endpoint, connect: (_) async => wire);
    addTearDown(client.close);
    final result = await client.batch([
      for (var i = 0; i < 20; i++)
        ElectrumCall('blockchain.scripthash.get_history', ['$i'])
    ], Cancellation());
    expect(result, [
      for (var i = 0; i < 20; i++) ['$i']
    ]);
    expect(wire.groups.map((g) => g.length), [1, 1, 20]);
    expect(wire.methods.take(2), ['server.version', 'server.features']);
  });
  test('wrong network is rejected before any wallet lookup', () async {
    final wire = MemoryWire()..wrongNetwork = true;
    final client = ElectrumClient(endpoint, connect: (_) async => wire);
    addTearDown(client.close);
    await expectLater(
        client.batch([
          const ElectrumCall('blockchain.scripthash.get_history', ['secret'])
        ], Cancellation()),
        throwsA(isA<SourceFailure>()
            .having((e) => e.kind, 'kind', FailureKind.wrongNetwork)));
    expect(wire.methods, ['server.version', 'server.features']);
    expect(wire.closed, true);
  });
  test('broadcast cannot reach the wire', () async {
    var connects = 0;
    final client = ElectrumClient(endpoint, connect: (_) async {
      connects++;
      return MemoryWire();
    });
    await expectLater(
        client.batch([const ElectrumCall('blockchain.transaction.broadcast')],
            Cancellation()),
        throwsArgumentError);
    expect(connects, 0);
  });
  test(
      'connection retry repeats only the failed group and verifies the new peer',
      () async {
    final wires = <MemoryWire>[];
    final client =
        ElectrumClient(endpoint, retryDelay: Duration.zero, connect: (_) async {
      final wire = MemoryWire();
      wires.add(wire);
      wire.handler = (requests) {
        if (wires.length == 1 &&
            requests.first['params'].toString() == '[second]') {
          wire.incoming.addError(StateError('disconnect'));
        } else {
          wire.reply(requests);
        }
      };
      return wire;
    });
    addTearDown(client.close);
    await client.batch([
      const ElectrumCall('blockchain.scripthash.get_history', ['first'])
    ], Cancellation());
    final result = await client.batch([
      const ElectrumCall('blockchain.scripthash.get_history', ['second'])
    ], Cancellation());
    expect(result, [
      ['second']
    ]);
    expect(wires.length, 2);
    expect(wires.last.groups.last.single['params'], ['second']);
    expect(wires.last.methods, [
      'server.version',
      'server.features',
      'blockchain.scripthash.get_history'
    ]);
  });
  test('cancel closes an in-flight request promptly and pause sends nothing',
      () async {
    final wire = MemoryWire();
    final entered = Completer<void>();
    wire.handler = (requests) {
      if (requests.first['method'] == 'blockchain.scripthash.get_history') {
        entered.complete();
      } else {
        wire.reply(requests);
      }
    };
    final client = ElectrumClient(endpoint, connect: (_) async => wire);
    final cancellation = Cancellation()..pause();
    final pending = client.batch(
        [const ElectrumCall('blockchain.scripthash.get_history')],
        cancellation);
    final expectation = expectLater(
        pending,
        throwsA(isA<SourceFailure>()
            .having((e) => e.kind, 'kind', FailureKind.cancelled)));
    await Future<void>.delayed(Duration.zero);
    expect(wire.methods, isEmpty);
    cancellation.resume();
    await entered.future;
    cancellation.cancel();
    await expectation;
    expect(wire.closed, true);
  });
  test('duplicate and malformed replies cannot produce a successful batch',
      () async {
    final wire = MemoryWire()..fragment = false;
    wire.handler = (requests) => wire.reply(requests, duplicate: true);
    final client = ElectrumClient(endpoint, connect: (_) async => wire);
    await expectLater(
        client.batch([const ElectrumCall('blockchain.headers.subscribe')],
            Cancellation()),
        throwsA(isA<SourceFailure>()
            .having((e) => e.kind, 'kind', FailureKind.malformed)));
    expect(wire.closed, true);
  });
  test('timeout is bounded and closes the connection', () async {
    final wire = MemoryWire()..handler = (_) {};
    final client = ElectrumClient(endpoint,
        timeout: const Duration(milliseconds: 20),
        maxRetries: 0,
        connect: (_) async => wire);
    await expectLater(
        client.batch([const ElectrumCall('blockchain.headers.subscribe')],
            Cancellation()),
        throwsA(isA<SourceFailure>()
            .having((e) => e.kind, 'kind', FailureKind.timeout)));
    expect(wire.closed, true);
  });
  test('automatic first sync checks all 800 addresses in 40 pipelined groups',
      () async {
    final rpc = FixtureRpc()..empty = true;
    final result = await ElectrumSync(endpoint, factory: (_) => rpc).refresh(
        keys: [WatchKey.parse(accountXpub)], cancellation: Cancellation());
    final groups = rpc.batches
        .where((b) => b.first.method == 'blockchain.scripthash.get_history')
        .toList();
    expect(result.value.addresses.length, 800);
    expect(groups.length, 40);
    expect(groups.every((b) => b.length == 20), true);
    expect(groups.expand((g) => g.map((c) => c.params.single)).toSet().length,
        800);
    expect(
        rpc.methods
            .where((c) => c.method == 'blockchain.scripthash.get_balance'),
        isEmpty);
    expect(result.value.totalSats, 0);
  });
  test(
      'history deduplicates raw transactions and parents, includes change and pending spends',
      () async {
    final rpc = FixtureRpc();
    final result = await run(rpc);
    expect(result.value.confirmedSats, 90000);
    expect(result.value.pendingDeltaSats, -61000);
    expect(result.value.totalSats, 29000);
    expect(result.value.transactions.first.outputs.first.address,
        '1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa');
    expect(result.value.transactions.length, 2);
    expect(result.value.transactions.first.txid, rpc.outgoing.txId());
    expect(result.value.transactions.every((tx) => tx.feeSats == 1000), true);
    expect(
        rpc.methods
            .where((c) => c.method == 'blockchain.transaction.get')
            .map((c) => c.params.first)
            .toSet()
            .length,
        3);
    expect(
        rpc.methods
            .where((c) => c.method == 'blockchain.transaction.get')
            .length,
        3);
    expect(
        result.value.addresses
            .where((a) => a.state.used)
            .map((a) => a.branch)
            .toSet(),
        {0, 1});
    expect(rpc.closed, true);
  });
  test(
      'canonical cache reuses confirmed transactions and reloads pending on next block',
      () async {
    final previous = (await run(FixtureRpc())).value;
    final rpc = FixtureRpc()
      ..tipHeight = 101
      ..confirmedOutgoing = true;
    final result = await run(rpc, previous: previous);
    expect(result.value.confirmedSats, 29000);
    expect(result.value.pendingDeltaSats, 0);
    expect(
        rpc.methods
            .where((c) => c.method == 'blockchain.transaction.get')
            .map((c) => c.params.first),
        [rpc.outgoing.txId()]);
  });
  test(
      'reorganisation, altered raw transactions and inconsistent balances never commit',
      () async {
    for (final rpc in [
      FixtureRpc()..reorganized = true,
      FixtureRpc()..corruptRaw = true,
      FixtureRpc()..wrongBalance = true
    ]) {
      await expectLater(run(rpc), throwsA(isA<AllProvidersFailed>()));
      expect(rpc.closed, true);
    }
  });
  test(
      'server attempts stay ordered and close the failed primary before fallback',
      () async {
    final primary = FixtureRpc()
      ..gate = (_) async => throw const SourceFailure(FailureKind.connection);
    final backup = FixtureRpc();
    final urls = <String>[];
    final result =
        await ElectrumSync(endpoint, allowFallback: true, factory: (target) {
      urls.add(target.toString());
      if (urls.length == 1) return primary;
      expect(primary.closed, true);
      return backup;
    }).refresh(keys: [key], gapLimit: 2, cancellation: Cancellation());
    expect(urls, [endpoint.toString(), ElectrumEndpoint.backupUrl]);
    expect(result.value.totalSats, 29000);
    expect(result.previousFailures, hasLength(1));
    expect(backup.closed, true);
  });
  test('disabled fallback makes only one failed attempt', () async {
    final urls = <String>[];
    await expectLater(
        ElectrumSync(endpoint, factory: (target) {
          urls.add(target.toString());
          return FixtureRpc()
            ..gate =
                (_) async => throw const SourceFailure(FailureKind.connection);
        }).refresh(keys: [key], gapLimit: 2, cancellation: Cancellation()),
        throwsA(isA<AllProvidersFailed>()));
    expect(urls, [endpoint.toString()]);
  });
  test('custom primary falls back to the default endpoint', () async {
    final custom = ElectrumEndpoint.parse('tcp://192.168.1.20:50001');
    final urls = <String>[];
    final result =
        await ElectrumSync(custom, allowFallback: true, factory: (target) {
      urls.add(target.toString());
      final rpc = FixtureRpc();
      if (urls.length == 1) {
        rpc.gate =
            (_) async => throw const SourceFailure(FailureKind.connection);
      }
      return rpc;
    }).refresh(keys: [key], gapLimit: 2, cancellation: Cancellation());
    expect(urls, [custom.toString(), ElectrumEndpoint.defaultUrl]);
    expect(result.value.totalSats, 29000);
  });
  test('late failure does not silently start over on the fallback server',
      () async {
    final rpc = FixtureRpc()
      ..empty = true
      ..failAfterDiscovery = true;
    var connections = 0;
    await expectLater(
        ElectrumSync(endpoint, allowFallback: true, factory: (_) {
          connections++;
          return rpc;
        }).refresh(keys: [key], gapLimit: 1, cancellation: Cancellation()),
        throwsA(isA<AllProvidersFailed>()));
    expect(connections, 1);
  });
  test('pool bounds simultaneous wallets and cancelled queued jobs never start',
      () async {
    final pool = ElectrumPool(limit: 1);
    final release = Completer<void>();
    final started = Completer<void>();
    final first = pool.run(() async {
      started.complete();
      await release.future;
      return 1;
    }, Cancellation());
    await started.future;
    var ran = false;
    final cancel = Cancellation();
    final second = pool.run(() async {
      ran = true;
      return 2;
    }, cancel);
    final expectation = expectLater(second, throwsA(isA<SourceFailure>()));
    cancel.cancel();
    await expectation;
    release.complete();
    expect(await first, 1);
    expect(ran, false);
  });
}
