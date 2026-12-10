import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bitcoin_base/bitcoin_base.dart' as btc;
import 'package:crypto/crypto.dart';

import 'electrum.dart';
import 'endpoint.dart';
import 'esplora.dart';
import 'sync.dart';
import 'transport.dart';
import 'watch_key.dart';

Uint8List _hex(Object? value, {int? length}) {
  if (value is! String ||
      value.isEmpty ||
      value.length.isOdd ||
      value.length > 8 * 1024 * 1024 ||
      (length != null && value.length != length * 2)) {
    throw const SourceFailure(FailureKind.malformed);
  }
  int nibble(int code) {
    if (code >= 48 && code <= 57) return code - 48;
    if (code >= 65 && code <= 70) return code - 55;
    if (code >= 97 && code <= 102) return code - 87;
    throw const SourceFailure(FailureKind.malformed);
  }

  final bytes = Uint8List(value.length ~/ 2);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = (nibble(value.codeUnitAt(i * 2)) << 4) |
        nibble(value.codeUnitAt(i * 2 + 1));
  }
  return bytes;
}

/// Witnesses and scriptSigs are needed while checking a raw transaction, not
/// while looking up its previous outputs. Do not retain them for the full scan.
class _RawTransaction {
  _RawTransaction(btc.BtcTransaction tx)
      : inputs = [
          for (final input in tx.inputs)
            (txId: input.txId, txIndex: input.txIndex, coinbase: input.coinbase)
        ],
        outputs = tx.outputs;
  final List<({String txId, int txIndex, bool coinbase})> inputs;
  final List<btc.TxOutput> outputs;
}

String _hexString(Iterable<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
String electrumScriptHash(String script) =>
    _hexString(sha256.convert(_hex(script)).bytes.reversed);
String _headerHash(List<int> bytes) =>
    _hexString(sha256.convert(sha256.convert(bytes).bytes).bytes.reversed);
String? _standardAddress(String script) {
  final btc.BitcoinBaseAddress? address;
  if (RegExp(r'^76a914[0-9a-f]{40}88ac$').hasMatch(script)) {
    address = btc.P2pkhAddress.fromHash160(addrHash: script.substring(6, 46));
  } else if (RegExp(r'^a914[0-9a-f]{40}87$').hasMatch(script)) {
    address = btc.P2shAddress.fromHash160(addrHash: script.substring(4, 44));
  } else if (RegExp(r'^0014[0-9a-f]{40}$').hasMatch(script)) {
    address = btc.P2wpkhAddress.fromProgram(program: script.substring(4));
  } else if (RegExp(r'^0020[0-9a-f]{64}$').hasMatch(script)) {
    address = btc.P2wshAddress.fromProgram(program: script.substring(4));
  } else if (RegExp(r'^5120[0-9a-f]{64}$').hasMatch(script)) {
    address = btc.P2trAddress.fromProgram(program: script.substring(4));
  } else {
    address = null; // Non-standard scripts have no invented payment address.
  }
  return address?.toAddress(btc.BitcoinNetwork.mainnet);
}

int _signedAmount(Object? value) {
  if (value is! int || value.abs() > 2100000000000000) {
    throw const SourceFailure(FailureKind.malformed);
  }
  return value;
}

class _Address {
  _Address(this.key, this.branch, this.index, this.address, this.script,
      this.history);
  final String key;
  final int branch;
  final int index;
  final String address;
  final String script;
  final Map<String, int> history;
  String get hash => electrumScriptHash(script);
}

Map<String, int> _history(Object? value) {
  if (value is! List || value.length > 100000) {
    throw const SourceFailure(FailureKind.malformed);
  }
  final result = <String, int>{};
  for (final raw in value) {
    final item = object(raw);
    final id = hashString(item['tx_hash']);
    final height = item['height'];
    if (height is! int ||
        height < -1 ||
        height > 0x7fffffff ||
        result.containsKey(id)) {
      throw const SourceFailure(FailureKind.malformed);
    }
    result[id] = math.max(0, height);
  }
  return result;
}

/// Limits simultaneous wallet connections during pull-to-refresh. Waiting jobs
/// retain their cancellation/pause state and never restart an existing job.
class ElectrumPool {
  ElectrumPool({this.limit = 2}) : assert(limit > 0);
  final int limit;
  final _running = <Future<void>>{};
  Future<T> run<T>(
      Future<T> Function() action, Cancellation cancellation) async {
    while (true) {
      await cancellation.waitIfPaused();
      if (_running.length < limit) break;
      await cancellation.bind(Future.any(_running));
    }
    final done = Completer<void>();
    _running.add(done.future);
    try {
      return await action();
    } finally {
      _running.remove(done.future);
      done.complete();
    }
  }
}

class ElectrumSync {
  ElectrumSync(this.endpoint,
      {this.allowFallback = false,
      ElectrumFactory? factory,
      this.deriveAddresses})
      : factory = factory ?? ElectrumClient.new;
  final ElectrumEndpoint endpoint;
  final bool allowFallback;
  final ElectrumFactory factory;
  final AddressBatch? deriveAddresses;

  Future<ProviderResult<AccountSnapshot>> refresh({
    required List<WatchKey> keys,
    required Cancellation cancellation,
    int gapLimit = 100,
    AccountSnapshot? previous,
    void Function(SyncProgress)? onProgress,
  }) async {
    if (keys.isEmpty ||
        WatchKey.hasOverlaps(keys) ||
        gapLimit < 1 ||
        gapLimit > 10000) {
      throw ArgumentError('invalid_discovery');
    }
    final failures = <ProviderAttempt>[];
    final backup = endpoint.toString() == ElectrumEndpoint.defaultUrl
        ? ElectrumEndpoint.backupUrl
        : ElectrumEndpoint.defaultUrl;
    final attempts = allowFallback && !isOnionHost(endpoint.uri.host) ? 2 : 1;
    for (var attempt = 0; attempt < attempts; attempt++) {
      final target = attempt == 0 ? endpoint : ElectrumEndpoint.parse(backup);
      final scan = _ElectrumScan(
        target: target,
        rpc: factory(target),
        deriveAddresses: deriveAddresses,
        keys: keys,
        cancellation: cancellation,
        gapLimit: gapLimit,
        previous: previous,
        onProgress: onProgress,
      );
      try {
        return ProviderResult(await scan.run(), target.label, failures);
      } on SourceFailure catch (error) {
        if (error.kind == FailureKind.cancelled) rethrow;
        failures.add(ProviderAttempt(target.label, error));
        if (scan.checked > 0) {
          break; // Do not restart discovery on another node.
        }
      } finally {
        scan.rpc.close();
      }
    }
    throw AllProvidersFailed(failures);
  }
}

// Keep per-server state separate from the async provider loop. The build-6
// iPhone crash and the ARM64 AOT regression fail in the former monolithic
// refresh function, whose nested closures capture its asynchronous loop state.
class _ElectrumScan {
  _ElectrumScan({
    required this.target,
    required this.rpc,
    required this.deriveAddresses,
    required this.keys,
    required this.cancellation,
    required this.gapLimit,
    required this.previous,
    required this.onProgress,
  }) : total = keys.fold<int>(
            0, (n, key) => n + key.derivations.length * 2 * gapLimit);

  final ElectrumEndpoint target;
  final ElectrumRpc rpc;
  final AddressBatch? deriveAddresses;
  final List<WatchKey> keys;
  final Cancellation cancellation;
  final int gapLimit;
  final AccountSnapshot? previous;
  final void Function(SyncProgress)? onProgress;
  int checked = 0;
  int total;

  Future<List<Object?>> batch(List<ElectrumCall> calls) async {
    final values = <Object?>[];
    for (var start = 0;
        start < calls.length;
        start += ElectrumClient.batchSize) {
      await cancellation.waitIfPaused();
      final group = calls.sublist(
          start, math.min(start + ElectrumClient.batchSize, calls.length));
      final response = await rpc.batch(group, cancellation);
      if (response.length != group.length) {
        throw const SourceFailure(FailureKind.malformed);
      }
      values.addAll(response);
    }
    return values;
  }

  Future<Object?> call(String method, [List<Object> args = const []]) async =>
      (await batch([ElectrumCall(method, args)])).single;

  Future<AccountSnapshot> run() async {
    final previous = this.previous;
    final tip = object(await call('blockchain.headers.subscribe'));
    final height = integer(tip['height']);
    final startHeader = _hex(tip['hex'], length: 80);
    final startHash = _headerHash(startHeader);
    final reusable = previous != null &&
        previous.sourceUrl == target.toString() &&
        (previous.tipHash == startHash ||
            (previous.tipHeight != null &&
                previous.tipHeight! <= height &&
                _headerHash(_hex(
                        await call(
                            'blockchain.block.header', [previous.tipHeight!]),
                        length: 80)) ==
                    previous.tipHash));
    final cached = <String, BitcoinTransaction>{
      if (reusable)
        for (final tx in previous.transactions)
          if (tx.confirmed) tx.txid: tx,
    };
    final addresses = <String, _Address>{};
    final histories = <String, int>{};
    for (var keyNumber = 0; keyNumber < keys.length; keyNumber++) {
      final key = keys[keyNumber];
      for (final variant in key.derivations) {
        for (var branch = 0; branch < 2; branch++) {
          var unused = 0;
          var index = 0;
          while (unused < gapLimit) {
            await cancellation.waitIfPaused();
            final count = math.min(ElectrumClient.batchSize, gapLimit - unused);
            final derive = deriveAddresses;
            final window = derive == null
                ? [
                    for (var i = index; i < index + count; i++)
                      variant.address(branch: branch, index: i),
                  ]
                : await derive(variant, branch, index, count);
            final scripts = window.map(variant.scriptForAddress).toList();
            final responses = await batch([
              for (final script in scripts)
                ElectrumCall('blockchain.scripthash.get_history',
                    [electrumScriptHash(script)]),
            ]);
            for (var offset = 0; offset < count; offset++) {
              final history = _history(responses[offset]);
              for (final entry in history.entries) {
                if (entry.value > height ||
                    (histories.containsKey(entry.key) &&
                        histories[entry.key] != entry.value)) {
                  throw const SourceFailure(FailureKind.chainChanged);
                }
                histories[entry.key] = entry.value;
              }
              if (history.isNotEmpty) total += unused + 1;
              unused = history.isNotEmpty ? 0 : unused + 1;
              final address = window[offset];
              addresses[address] = _Address(
                  key.id, branch, index, address, scripts[offset], history);
              checked++;
              onProgress?.call(SyncProgress(keyNumber, branch, index, unused,
                  checked: checked, total: total));
              index++;
            }
            // Give pause/cancel and rendering a turn between derivation groups.
            await Future<void>.delayed(Duration.zero);
          }
        }
      }
    }
    onProgress?.call(SyncProgress(0, 0, 0, 0,
        checked: 0, total: histories.length, phase: SyncPhase.transactions));
    final owners = {for (final a in addresses.values) a.script: a.address};
    TxOutput remap(TxOutput o) => TxOutput(
        sats: o.sats,
        script: o.script,
        address: owners[o.script] ?? _standardAddress(o.script));
    final transactions = <String, BitcoinTransaction>{};
    for (final entry in histories.entries) {
      final old = cached[entry.key];
      if (old != null && old.blockHeight == entry.value && entry.value > 0) {
        transactions[entry.key] = BitcoinTransaction(
            txid: old.txid,
            confirmed: true,
            spentOutputs: old.spentOutputs.map(remap).toList(),
            outputs: old.outputs.map(remap).toList(),
            feeSats: old.feeSats,
            blockHeight: old.blockHeight,
            blockTime: old.blockTime);
      }
    }
    final raw = <String, _RawTransaction>{};
    Future<void> loadRaw(List<String> ids) async {
      for (var start = 0;
          start < ids.length;
          start += ElectrumClient.batchSize) {
        final group = ids.sublist(
            start, math.min(start + ElectrumClient.batchSize, ids.length));
        final responses = await batch([
          for (final id in group)
            ElectrumCall('blockchain.transaction.get', [id, false])
        ]);
        for (var i = 0; i < group.length; i++) {
          try {
            final bytes = _hex(responses[i]);
            final tx = btc.BtcTransaction.deserialize(bytes);
            if (tx.txId() != group[i] ||
                tx.toHex() != (responses[i] as String).toLowerCase() ||
                tx.inputs.isEmpty ||
                tx.outputs.isEmpty ||
                tx.outputs.any((o) =>
                    o.amount < BigInt.zero ||
                    o.amount > BigInt.from(2100000000000000)) ||
                tx.outputs.fold<BigInt>(BigInt.zero, (n, o) => n + o.amount) >
                    BigInt.from(2100000000000000)) {
              throw const SourceFailure(FailureKind.malformed);
            }
            raw[group[i]] = _RawTransaction(tx);
          } catch (_) {
            throw const SourceFailure(FailureKind.malformed);
          }
          await Future<void>.delayed(Duration.zero);
          await cancellation.waitIfPaused();
        }
        onProgress?.call(SyncProgress(0, 0, 0, 0,
            checked: transactions.length +
                raw.keys.where(histories.containsKey).length,
            total: histories.length,
            phase: SyncPhase.transactions));
      }
    }

    await loadRaw(
        histories.keys.where((id) => !transactions.containsKey(id)).toList());
    // Deduplicate parents shared by transactions. Cached, verified outputs
    // are sufficient; unrelated ancestors are never recursively downloaded.
    final parents = {
      for (final tx in raw.values)
        for (final input in tx.inputs)
          if (!input.coinbase &&
              !raw.containsKey(input.txId) &&
              !cached.containsKey(input.txId))
            input.txId
    };
    await loadRaw(parents.toList());
    final heights = {
      for (final entry in histories.entries)
        if (entry.value > 0 && !transactions.containsKey(entry.key)) entry.value
    }.toList();
    final headers = await batch([
      for (final h in heights) ElectrumCall('blockchain.block.header', [h])
    ]);
    final times = <int, DateTime>{};
    for (var i = 0; i < heights.length; i++) {
      final header = Uint8List.fromList(_hex(headers[i], length: 80));
      times[heights[i]] = DateTime.fromMillisecondsSinceEpoch(
          ByteData.sublistView(header).getUint32(68, Endian.little) * 1000,
          isUtc: true);
    }
    TxOutput output(btc.TxOutput o) => TxOutput(
        sats: o.amount.toInt(),
        script: o.scriptPubKey.toHex(),
        address: owners[o.scriptPubKey.toHex()] ??
            _standardAddress(o.scriptPubKey.toHex()));
    for (final entry in histories.entries) {
      if (transactions.containsKey(entry.key)) continue;
      final tx = raw[entry.key]!;
      final spent = <TxOutput>[];
      for (final input in tx.inputs) {
        if (input.coinbase) {
          if (tx.inputs.length != 1 || input.txIndex != 0xffffffff) {
            throw const SourceFailure(FailureKind.malformed);
          }
          continue;
        }
        final parent = raw[input.txId];
        final previousOutputs = cached[input.txId]?.outputs;
        final count = parent?.outputs.length ?? previousOutputs?.length ?? 0;
        if (input.txIndex < 0 || input.txIndex >= count) {
          throw const SourceFailure(FailureKind.malformed);
        }
        spent.add(parent != null
            ? output(parent.outputs[input.txIndex])
            : remap(previousOutputs![input.txIndex]));
      }
      final outputs = tx.outputs.map(output).toList();
      final fee = spent.isEmpty
          ? 0
          : spent.fold<int>(0, (n, o) => n + o.sats) -
              outputs.fold<int>(0, (n, o) => n + o.sats);
      if (fee < 0) throw const SourceFailure(FailureKind.malformed);
      transactions[entry.key] = BitcoinTransaction(
          txid: entry.key,
          confirmed: entry.value > 0,
          spentOutputs: spent,
          outputs: outputs,
          feeSats: fee,
          blockHeight: entry.value > 0 ? entry.value : null,
          blockTime: times[entry.value]);
    }
    raw.clear();
    onProgress
        ?.call(const SyncProgress(0, 0, 0, 0, phase: SyncPhase.verification));
    final used = addresses.values.where((a) => a.history.isNotEmpty).toList();
    // Pipeline both independent checks together, reducing network round trips
    // while retaining full balance/history consistency validation.
    final verification = await batch([
      for (final a in used) ...[
        ElectrumCall('blockchain.scripthash.get_balance', [a.hash]),
        ElectrumCall('blockchain.scripthash.get_history', [a.hash]),
      ],
    ]);
    final balancesByAddress = {
      for (var i = 0; i < used.length; i++)
        used[i].address: object(verification[i * 2])
    };
    final checkedHistories = [
      for (var i = 0; i < used.length; i++) verification[i * 2 + 1]
    ];
    for (var i = 0; i < used.length; i++) {
      final current = _history(checkedHistories[i]);
      if (current.length != used[i].history.length ||
          current.entries.any((e) => used[i].history[e.key] != e.value)) {
        throw const SourceFailure(FailureKind.chainChanged);
      }
    }
    final byAddress = <String, List<BitcoinTransaction>>{};
    for (final tx in transactions.values) {
      final touched = {
        ...tx.outputs.map((o) => o.address),
        ...tx.spentOutputs.map((o) => o.address)
      };
      for (final address
          in touched.whereType<String>().where(addresses.containsKey)) {
        byAddress.putIfAbsent(address, () => []).add(tx);
      }
    }
    final tracked = <TrackedAddress>[];
    for (final a in addresses.values) {
      final relevant = byAddress[a.address] ?? <BitcoinTransaction>[];
      if (relevant.length != a.history.length ||
          relevant.any((tx) => !a.history.containsKey(tx.txid))) {
        throw const SourceFailure(FailureKind.incompleteHistory);
      }
      final confirmed = relevant.where((tx) => tx.confirmed).toList();
      final pending = relevant.where((tx) => !tx.confirmed).toList();
      final chainSats =
          confirmed.fold<int>(0, (n, tx) => n + tx.deltaFor({a.address}));
      final mempoolSats =
          pending.fold<int>(0, (n, tx) => n + tx.deltaFor({a.address}));
      final balance = balancesByAddress[a.address];
      if (chainSats < 0 ||
          chainSats + mempoolSats < 0 ||
          (balance != null &&
              (_signedAmount(balance['confirmed']) != chainSats ||
                  _signedAmount(balance['unconfirmed']) != mempoolSats))) {
        throw const SourceFailure(FailureKind.chainChanged);
      }
      tracked.add(TrackedAddress(
          keyId: a.key,
          branch: a.branch,
          index: a.index,
          address: a.address,
          state: AddressState(
              confirmedSats: chainSats,
              pendingDeltaSats: mempoolSats,
              confirmedTransactions: confirmed.length,
              pendingTransactions: pending.length)));
    }
    if (_headerHash(_hex(await call('blockchain.block.header', [height]),
            length: 80)) !=
        startHash) {
      throw const SourceFailure(FailureKind.chainChanged);
    }
    await cancellation.waitIfPaused();
    final sorted = transactions.values.toList()
      ..sort((a, b) {
        if (a.confirmed != b.confirmed) return a.confirmed ? 1 : -1;
        final time = (b.blockTime?.millisecondsSinceEpoch ?? 0)
            .compareTo(a.blockTime?.millisecondsSinceEpoch ?? 0);
        return time != 0 ? time : a.txid.compareTo(b.txid);
      });
    return AccountSnapshot(
        previouslySeen: previous?.pendingSince,
        tipHash: startHash,
        tipHeight: height,
        fetchedAt: DateTime.now().toUtc(),
        addresses: tracked,
        transactions: sorted,
        sourceUrl: target.toString());
  }
}
