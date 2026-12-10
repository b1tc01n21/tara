import 'dart:async';
import 'dart:convert';

import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:bs58check/bs58check.dart' as base58;
import 'package:tara_wallet/tara_wallet.dart';

import 'helpers.dart' show accountXpub;

// Public-only fixture accounts with different chain codes, never owner keys.
WatchKey multiWalletKey(int index) {
  final bytes = base58.decode(accountXpub);
  bytes[13] = index >> 8;
  bytes[14] = index & 255;
  return WatchKey.parse(base58.encode(bytes), kind: AddressKind.nativeSegwit);
}

class MemoryWire implements ElectrumWire {
  final incoming = StreamController<List<int>>();
  final methods = <String>[];
  final groups = <List<Map<String, dynamic>>>[];
  bool closed = false;
  bool fragment = true;
  bool wrongNetwork = false;
  void Function(List<Map<String, dynamic>>)? handler;
  @override
  Stream<List<int>> get bytes => incoming.stream;
  @override
  void close() {
    closed = true;
    incoming.close();
  }

  void reply(List<Map<String, dynamic>> requests, {bool duplicate = false}) {
    final messages = [
      for (final request in requests.reversed)
        {
          'jsonrpc': '2.0',
          'id': request['id'],
          'result': switch (request['method']) {
            'server.version' => ['test', '1.4'],
            'server.features' => {
                'genesis_hash': wrongNetwork ? '0' * 64 : mainnetGenesis,
                'hash_function': 'sha256'
              },
            _ => request['params'],
          },
        }
    ];
    if (duplicate) messages.add(messages.first);
    final bytes = utf8.encode('${messages.map(jsonEncode).join('\n')}\n');
    if (fragment) {
      for (var i = 0; i < bytes.length; i += 7) {
        incoming
            .add(bytes.sublist(i, i + 7 > bytes.length ? bytes.length : i + 7));
      }
    } else {
      incoming.add(bytes);
    }
  }

  @override
  void send(List<int> bytes) {
    final requests = utf8
        .decode(bytes)
        .trim()
        .split('\n')
        .map((s) => jsonDecode(s) as Map<String, dynamic>)
        .toList();
    groups.add(requests);
    methods.addAll(requests.map((r) => r['method'] as String));
    if (handler != null) {
      handler!(requests);
    } else {
      reply(requests);
    }
  }
}

class FixtureRpc implements ElectrumRpc {
  FixtureRpc({WatchKey? key}) {
    key ??= WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit);
    receiveScript = key.script(branch: 0, index: 0);
    changeScript = key.script(branch: 1, index: 0);
    funding = btc.BtcTransaction(inputs: [
      btc.TxInput(txId: '0' * 64, txIndex: 0xffffffff)
    ], outputs: [
      btc.TxOutput(
          amount: BigInt.from(100000),
          scriptPubKey: btc.P2pkhAddress.fromAddress(
                  address: '1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa',
                  network: btc.BitcoinNetwork.mainnet)
              .toScriptPubKey())
    ]);
    incoming = btc.BtcTransaction(inputs: [
      btc.TxInput(txId: funding.txId(), txIndex: 0)
    ], outputs: [
      btc.TxOutput(
          amount: BigInt.from(90000),
          scriptPubKey: btc.P2wpkhAddress.fromAddress(
                  address: key.address(branch: 0, index: 0),
                  network: btc.BitcoinNetwork.mainnet)
              .toScriptPubKey()),
      btc.TxOutput(
          amount: BigInt.from(9000),
          scriptPubKey: btc.P2pkhAddress.fromAddress(
                  address: '1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa',
                  network: btc.BitcoinNetwork.mainnet)
              .toScriptPubKey()),
    ]);
    outgoing = btc.BtcTransaction(witnesses: [
      btc.TxWitnessInput(stack: ['01'])
    ], inputs: [
      btc.TxInput(txId: incoming.txId(), txIndex: 0)
    ], outputs: [
      btc.TxOutput(
          amount: BigInt.from(60000),
          scriptPubKey: btc.P2pkhAddress.fromAddress(
                  address: '1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa',
                  network: btc.BitcoinNetwork.mainnet)
              .toScriptPubKey()),
      btc.TxOutput(
          amount: BigInt.from(29000),
          scriptPubKey: btc.P2wpkhAddress.fromAddress(
                  address: key.address(branch: 1, index: 0),
                  network: btc.BitcoinNetwork.mainnet)
              .toScriptPubKey()),
    ]);
  }
  late String receiveScript, changeScript;
  late btc.BtcTransaction funding, incoming, outgoing;
  final methods = <ElectrumCall>[];
  final batches = <List<ElectrumCall>>[];
  bool closed = false;
  bool empty = false;
  bool corruptRaw = false;
  bool wrongBalance = false;
  bool reorganized = false;
  bool failAfterDiscovery = false;
  bool confirmedOutgoing = false;
  int tipHeight = 100;
  int subscriptions = 0;
  int reads = 0;
  Future<void> Function(List<ElectrumCall>)? gate;
  String header(int height) =>
      '${height.toRadixString(16).padLeft(8, '0')}${'00' * 64}0065cd1d${'00' * 8}';
  @override
  void close() => closed = true;
  @override
  Future<List<Object?>> batch(
      List<ElectrumCall> calls, Cancellation cancellation) async {
    await cancellation.waitIfPaused();
    if (gate != null) await gate!(calls);
    cancellation.check();
    methods.addAll(calls);
    batches.add(calls);
    return calls.map((call) {
      switch (call.method) {
        case 'blockchain.headers.subscribe':
          subscriptions++;
          return {'height': tipHeight, 'hex': header(tipHeight)};
        case 'blockchain.block.header':
          return reorganized ? '01' * 80 : header(call.params.single as int);
        case 'blockchain.scripthash.get_history':
          reads++;
          if (failAfterDiscovery && reads > 1) {
            throw const SourceFailure(FailureKind.timeout);
          }
          if (empty) return <Object?>[];
          final hash = call.params.single;
          return [
            if (hash == electrumScriptHash(receiveScript))
              {'tx_hash': incoming.txId(), 'height': 100},
            if ({
              electrumScriptHash(receiveScript),
              electrumScriptHash(changeScript)
            }.contains(hash))
              {
                'tx_hash': outgoing.txId(),
                'height': confirmedOutgoing ? 100 : 0
              },
          ];
        case 'blockchain.scripthash.get_balance':
          final receive =
              call.params.single == electrumScriptHash(receiveScript);
          return {
            'confirmed': (confirmedOutgoing
                    ? (receive ? 0 : 29000)
                    : (receive ? 90000 : 0)) +
                (wrongBalance ? 1 : 0),
            'unconfirmed': confirmedOutgoing
                ? 0
                : receive
                    ? -90000
                    : 29000
          };
        case 'blockchain.transaction.get':
          if (corruptRaw) return funding.toHex();
          return [funding, incoming, outgoing]
              .firstWhere((t) => t.txId() == call.params.first)
              .toHex();
      }
      throw StateError('unexpected method');
    }).toList();
  }
}
