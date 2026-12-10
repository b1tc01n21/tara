import 'dart:convert';

import 'endpoint.dart';
import 'transport.dart';

const mainnetGenesis =
    '000000000019d6689c085ae165831e934ff763ae46a2a6c172b3f1b60a8ce26f';

String hashString(Object? input) {
  if (input is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(input)) {
    throw const SourceFailure(FailureKind.malformed);
  }
  return input;
}

Map<String, dynamic> object(Object? input) {
  if (input is! Map<String, dynamic>) {
    throw const SourceFailure(FailureKind.malformed);
  }
  return input;
}

class AddressState {
  const AddressState({
    required this.confirmedSats,
    required this.pendingDeltaSats,
    required this.confirmedTransactions,
    required this.pendingTransactions,
  });
  final int confirmedSats;
  final int pendingDeltaSats;
  final int confirmedTransactions;
  final int pendingTransactions;
  int get totalSats => confirmedSats + pendingDeltaSats;
  bool get used => confirmedTransactions > 0 || pendingTransactions > 0;

  factory AddressState.fromJson(Map<String, dynamic> data) {
    final chain = object(data['chain_stats']);
    final mempool = object(data['mempool_stats']);
    final confirmed =
        integer(chain['funded_txo_sum']) - integer(chain['spent_txo_sum']);
    final pending =
        integer(mempool['funded_txo_sum']) - integer(mempool['spent_txo_sum']);
    if (confirmed < 0 || confirmed + pending < 0) {
      throw const SourceFailure(FailureKind.malformed);
    }
    return AddressState(
      confirmedSats: confirmed,
      pendingDeltaSats: pending,
      confirmedTransactions: integer(chain['tx_count']),
      pendingTransactions: integer(mempool['tx_count']),
    );
  }
}

class TxOutput {
  const TxOutput({required this.sats, required this.script, this.address});
  final int sats;
  final String script;
  final String? address;

  factory TxOutput.fromJson(Map<String, dynamic> data) {
    final sats = integer(data['value']);
    final script = data['scriptpubkey'];
    final address = data['scriptpubkey_address'];
    if (sats > 21000000 * 100000000 ||
        script is! String ||
        !RegExp(r'^(?:[0-9a-f]{2})*$').hasMatch(script) ||
        (address != null && address is! String)) {
      throw const SourceFailure(FailureKind.malformed);
    }
    return TxOutput(sats: sats, script: script, address: address as String?);
  }
}

class BitcoinTransaction {
  BitcoinTransaction({
    required this.txid,
    required this.confirmed,
    required List<TxOutput> spentOutputs,
    required List<TxOutput> outputs,
    required this.feeSats,
    this.blockHeight,
    this.blockTime,
  })  : spentOutputs = List.unmodifiable(spentOutputs),
        outputs = List.unmodifiable(outputs);

  final String txid;
  final bool confirmed;
  final int? blockHeight;
  final DateTime? blockTime;
  final List<TxOutput> spentOutputs;
  final List<TxOutput> outputs;
  final int feeSats;

  int deltaFor(Set<String> addresses) =>
      outputs
          .where((o) => addresses.contains(o.address))
          .fold<int>(0, (s, o) => s + o.sats) -
      spentOutputs
          .where((o) => addresses.contains(o.address))
          .fold<int>(0, (s, o) => s + o.sats);

  bool internalTo(Set<String> addresses) =>
      spentOutputs.isNotEmpty &&
      spentOutputs.every((o) => addresses.contains(o.address)) &&
      outputs.every((o) => o.sats == 0 || addresses.contains(o.address));

  factory BitcoinTransaction.fromJson(Map<String, dynamic> data) {
    final status = object(data['status']);
    final confirmed = status['confirmed'];
    final inputs = data['vin'];
    final outputs = data['vout'];
    if (confirmed is! bool ||
        inputs is! List ||
        outputs is! List ||
        inputs.isEmpty ||
        outputs.isEmpty) {
      throw const SourceFailure(FailureKind.malformed);
    }
    final spent = <TxOutput>[];
    for (final raw in inputs) {
      final input = object(raw);
      if (input['is_coinbase'] == true) continue;
      spent.add(TxOutput.fromJson(object(input['prevout'])));
    }
    return BitcoinTransaction(
      txid: hashString(data['txid']),
      confirmed: confirmed,
      blockHeight: confirmed ? integer(status['block_height']) : null,
      blockTime: confirmed
          ? DateTime.fromMillisecondsSinceEpoch(
              integer(status['block_time']) * 1000,
              isUtc: true,
            )
          : null,
      spentOutputs: spent,
      outputs: outputs.map((v) => TxOutput.fromJson(object(v))).toList(),
      feeSats: integer(data['fee']),
    );
  }
}

class EsploraApi {
  EsploraApi(this.endpoint, this.transport, this.cancellation);
  final ApiEndpoint endpoint;
  final ReadTransport transport;
  final Cancellation cancellation;

  Future<String> _get(String path) async {
    await cancellation.waitIfPaused();
    return transport.get(endpoint.resource(path), cancellation: cancellation);
  }

  Future<void> verifyMainnet() async {
    if ((await _get('block-height/0')).trim() != mainnetGenesis) {
      throw const SourceFailure(FailureKind.wrongNetwork);
    }
  }

  Future<String> tipHash() async =>
      hashString((await _get('blocks/tip/hash')).trim());

  Future<int?> blockHeight(String hash) async {
    final block = jsonObject(await _get('block/${hashString(hash)}'));
    if (block['id'] != hash) return null;
    return integer(block['height']);
  }

  Future<bool> inBestChain(String hash) async {
    hashString(hash);
    final data = jsonObject(await _get('block/$hash/status'));
    final best = data['in_best_chain'];
    if (best is! bool) throw const SourceFailure(FailureKind.malformed);
    return best;
  }

  Future<AddressState> address(String address) async {
    _checkAddress(address);
    final data = jsonObject(await _get('address/$address'));
    if (data['address'] != address) {
      throw const SourceFailure(FailureKind.malformed);
    }
    return AddressState.fromJson(data);
  }

  Future<List<BitcoinTransaction>> _page(String path) async {
    try {
      final raw = jsonDecode(await _get(path));
      if (raw is! List) throw const SourceFailure(FailureKind.malformed);
      return raw.map((v) => BitcoinTransaction.fromJson(object(v))).toList();
    } on FormatException {
      throw const SourceFailure(FailureKind.malformed);
    }
  }

  Future<List<BitcoinTransaction>> history(
    String address,
    AddressState state, {
    List<BitcoinTransaction>? confirmedCache,
  }) async {
    _checkAddress(address);
    final found = <String, BitcoinTransaction>{};
    var cursor = '';
    var pages = 0;
    // Caller verifies that cached confirmed blocks remain on the active chain.
    // Never reuse pending entries: same-count replacements are possible.
    final cache = <String, BitcoinTransaction>{
      for (final tx in confirmedCache ?? <BitcoinTransaction>[])
        if (tx.confirmed) tx.txid: tx,
    };
    final validCache = confirmedCache != null &&
        cache.length == confirmedCache.length &&
        cache.length <= state.confirmedTransactions;
    bool complete() =>
        found.length == state.confirmedTransactions &&
        found.values.fold<int>(0, (sum, tx) => sum + tx.deltaFor({address})) ==
            state.confirmedSats;
    if (validCache) found.addAll(cache);
    final reused = complete();
    // Read new pages until the complete, validated history is assembled.
    // If cache validation fails, restart without it rather than hiding entries.
    if (!reused && found.length == state.confirmedTransactions) found.clear();
    final pageIds = <String>{};
    while (!complete() && state.confirmedTransactions > 0) {
      cancellation.check();
      if (++pages > 100000) {
        throw const SourceFailure(FailureKind.incompleteHistory);
      }
      final suffix = cursor.isEmpty ? '' : '/$cursor';
      final page = await _page('address/$address/txs/chain$suffix');
      if (page.length > 25 || page.any((t) => !t.confirmed)) {
        throw const SourceFailure(FailureKind.malformed);
      }
      for (final tx in page) {
        if (!pageIds.add(tx.txid)) {
          throw const SourceFailure(FailureKind.incompleteHistory);
        }
        found[tx.txid] = tx;
      }
      if (complete() || page.length < 25) break;
      cursor = page.last.txid;
    }
    final confirmedCount = found.length;
    if (!complete()) throw const SourceFailure(FailureKind.incompleteHistory);
    final pending = state.pendingTransactions == 0
        ? <BitcoinTransaction>[]
        : await _page('address/$address/txs/mempool');
    // Esplora caps this endpoint at 50 without pagination. Fail explicitly
    // instead of presenting a silently truncated history as complete.
    if (pending.length > 50 ||
        state.pendingTransactions > 50 ||
        confirmedCount != state.confirmedTransactions ||
        pending.length != state.pendingTransactions) {
      throw const SourceFailure(FailureKind.incompleteHistory);
    }
    for (final tx in pending) {
      if (tx.confirmed || found.containsKey(tx.txid)) {
        throw const SourceFailure(FailureKind.incompleteHistory);
      }
      found[tx.txid] = tx;
    }
    if (pending.fold<int>(0, (sum, tx) => sum + tx.deltaFor({address})) !=
        state.pendingDeltaSats) {
      throw const SourceFailure(FailureKind.incompleteHistory);
    }
    return found.values.toList();
  }

  static void _checkAddress(String value) {
    // These are derived internally; no UI import of payment addresses exists.
    if (!RegExp(r'^[a-zA-Z0-9]{14,90}$').hasMatch(value)) {
      throw const FormatException('invalid_derived_address');
    }
  }
}

class ProviderAttempt {
  const ProviderAttempt(this.provider, this.failure);
  final String provider;
  final SourceFailure failure;
}

class ProviderResult<T> {
  ProviderResult(this.value, this.provider, List<ProviderAttempt> failures)
      : previousFailures = List.unmodifiable(failures);
  final T value;
  final String provider;
  final List<ProviderAttempt> previousFailures;
  bool get usedFallback => previousFailures.isNotEmpty;
}

class AllProvidersFailed implements Exception {
  AllProvidersFailed(List<ProviderAttempt> attempts)
      : attempts = List.unmodifiable(attempts);
  final List<ProviderAttempt> attempts;
  @override
  String toString() => 'AllProvidersFailed(${attempts.length})';
}

class BlockchainRouter {
  BlockchainRouter(this.settings, this.transport, {this.primaryTransport});
  final BlockchainSettings settings;
  final ReadTransport transport;
  final ReadTransport? primaryTransport;

  Future<ProviderResult<T>> run<T>(
    Future<T> Function(EsploraApi api) operation, {
    required Cancellation cancellation,
    bool Function()? canChangeProvider,
  }) async {
    final failures = <ProviderAttempt>[];
    for (final endpoint in settings.candidates) {
      cancellation.check();
      try {
        final reads = endpoint == settings.primary
            ? primaryTransport ?? transport
            : transport;
        final api = EsploraApi(endpoint, reads, cancellation);
        await api.verifyMainnet();
        // The WHOLE operation restarts on fallback; data from different
        // providers is never committed as one successful snapshot.
        final value = await operation(api);
        cancellation.check();
        return ProviderResult(value, endpoint.label, failures);
      } on SourceFailure catch (error) {
        if (error.kind == FailureKind.cancelled) rethrow;
        failures.add(ProviderAttempt(endpoint.label, error));
        // Long scans can opt out once work has begun. A late source failure
        // must not silently replay the entire scan on another provider.
        if (canChangeProvider != null && !canChangeProvider()) break;
      }
    }
    throw AllProvidersFailed(failures);
  }
}
