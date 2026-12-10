import 'esplora.dart';
import 'transport.dart';
import 'watch_key.dart';

class TrackedAddress {
  const TrackedAddress({
    required this.keyId,
    required this.branch,
    required this.index,
    required this.address,
    required this.state,
  });
  final String keyId;
  final int branch;
  final int index;
  final String address;
  final AddressState state;
}

class AccountSnapshot {
  AccountSnapshot({
    required this.tipHash,
    required this.fetchedAt,
    required List<TrackedAddress> addresses,
    required List<BitcoinTransaction> transactions,
    Map<String, DateTime>? previouslySeen,
    this.sourceUrl,
    this.tipHeight,
  })  : addresses = List.unmodifiable(addresses),
        transactions = List.unmodifiable(transactions),
        pendingSince = Map.unmodifiable({
          for (final tx in transactions)
            if (!tx.confirmed) tx.txid: previouslySeen?[tx.txid] ?? fetchedAt,
        });

  final String tipHash;
  final DateTime fetchedAt;
  final List<TrackedAddress> addresses;
  final List<BitcoinTransaction> transactions;
  final String? sourceUrl;
  final int? tipHeight;
  final Map<String, DateTime> pendingSince;

  late final int confirmedSats =
      addresses.fold<int>(0, (sum, a) => sum + a.state.confirmedSats);
  late final int pendingDeltaSats =
      addresses.fold<int>(0, (sum, a) => sum + a.state.pendingDeltaSats);
  int get totalSats => confirmedSats + pendingDeltaSats;
  Set<String> get ownedAddresses => addresses.map((a) => a.address).toSet();
  late final bool hasPendingTransactions =
      transactions.any((tx) => !tx.confirmed);
  late final DateTime? firstConfirmedTransactionTime =
      transactions.fold<DateTime?>(null, (first, tx) {
    final time = tx.blockTime;
    return tx.confirmed &&
            time != null &&
            (first == null || time.isBefore(first))
        ? time
        : first;
  });

  DateTime? boundedPerformanceStart(DateTime? date) {
    final first = firstConfirmedTransactionTime;
    if (date == null || first == null) return null;
    return date.isBefore(first) ? first : date;
  }

  late final DateTime? lastTransactionTime =
      transactions.fold<DateTime?>(null, (latest, tx) {
    final time = tx.blockTime;
    return tx.confirmed &&
            time != null &&
            (latest == null || time.isAfter(latest))
        ? time
        : latest;
  });

  late final ({int received, int sent}) paymentCounts =
      countPayments(transactions);

  ({int received, int sent}) countPayments(
      Iterable<BitcoinTransaction> payments) {
    final owned = ownedAddresses;
    var received = 0;
    var sent = 0;
    for (final tx in payments) {
      if (tx.internalTo(owned)) continue;
      final delta = tx.deltaFor(owned);
      if (delta > 0) received++;
      if (delta < 0) sent++;
    }
    return (received: received, sent: sent);
  }
}

enum SyncPhase { addresses, transactions, verification }

class SyncProgress {
  const SyncProgress(this.keyNumber, this.branch, this.index, this.unusedRun,
      {this.checked = 0, this.total = 0, this.phase = SyncPhase.addresses});
  final SyncPhase phase;
  final int keyNumber;
  final int branch;
  final int index;
  final int unusedRun;
  final int checked;

  /// Current search target, extended when activity expands the trailing gap.
  final int total;
}

/// No timers and no background tasks. The application calls refresh only
/// for initial discovery or on explicit refresh. Existing snapshots are reused
/// when navigating, resuming or unlocking instead of restarting a full scan.
class AccountSync {
  AccountSync(this.router,
      {this.deriveAddresses, this.includeTipHeight = false});
  final AddressBatch? deriveAddresses;
  final bool includeTipHeight;
  final BlockchainRouter router;

  Future<ProviderResult<AccountSnapshot>> refresh({
    required List<WatchKey> keys,
    required Cancellation cancellation,
    int gapLimit = 100,
    AccountSnapshot? previous,
    void Function(SyncProgress)? onProgress,
  }) {
    if (keys.isEmpty) throw ArgumentError('account_requires_public_key');
    if (gapLimit < 1 || gapLimit >= 0x80000000) {
      throw ArgumentError.value(gapLimit, 'gapLimit');
    }
    if (WatchKey.hasOverlaps(keys)) {
      throw ArgumentError('duplicate_public_key');
    }
    var completedAddresses = 0;
    return router.run((api) async {
      final startTip = await api.tipHash();
      final reusable = previous != null &&
          previous.sourceUrl == api.endpoint.base.toString() &&
          (previous.tipHash == startTip ||
              await api.inBestChain(previous.tipHash));
      final cachedHistories = <String, List<BitcoinTransaction>>{};
      if (reusable) {
        final known = previous.ownedAddresses;
        for (final tx in previous.transactions.where((tx) => tx.confirmed)) {
          final touched = {
            ...tx.outputs.map((o) => o.address),
            ...tx.spentOutputs.map((o) => o.address)
          };
          for (final address
              in touched.whereType<String>().where(known.contains)) {
            cachedHistories.putIfAbsent(address, () => []).add(tx);
          }
        }
      }
      var checked = 0;
      var total = keys.fold<int>(
          0, (sum, key) => sum + key.derivations.length * 2 * gapLimit);
      final addresses = <String, TrackedAddress>{};
      final transactions = <String, BitcoinTransaction>{};
      for (var keyNumber = 0; keyNumber < keys.length; keyNumber++) {
        final key = keys[keyNumber];
        for (final variant in key.derivations) {
          for (var branch = 0; branch <= 1; branch++) {
            var unused = 0;
            var index = 0;
            while (unused < gapLimit) {
              cancellation.check();
              final derive = deriveAddresses;
              final address = derive == null
                  ? variant.address(branch: branch, index: index)
                  : (await derive(variant, branch, index, 1)).single;
              await cancellation.waitIfPaused();
              var state = await api.address(address);
              final cached = reusable
                  ? cachedHistories[address] ?? <BitcoinTransaction>[]
                  : null;
              var history = <BitcoinTransaction>[];
              // A transaction may confirm between the stats and history calls.
              // Retry that address, without discarding the entire long scan.
              for (var attempt = 0;; attempt++) {
                try {
                  if (state.used) {
                    history = await api.history(address, state,
                        confirmedCache: cached);
                  }
                  break;
                } on SourceFailure catch (error) {
                  if (error.kind != FailureKind.incompleteHistory ||
                      attempt >= 2) {
                    rethrow;
                  }
                  state = await api.address(address);
                }
              }
              if (state.used) total += unused + 1;
              unused = state.used ? 0 : unused + 1;
              addresses.putIfAbsent(
                  address,
                  () => TrackedAddress(
                      keyId: key.id,
                      branch: branch,
                      index: index,
                      address: address,
                      state: state));
              for (final transaction in history) {
                final earlier = transactions[transaction.txid];
                if (earlier != null &&
                    (earlier.confirmed != transaction.confirmed ||
                        earlier.blockHeight != transaction.blockHeight)) {
                  throw const SourceFailure(FailureKind.chainChanged);
                }
                transactions[transaction.txid] = transaction;
              }
              checked++;
              completedAddresses = checked;
              onProgress?.call(SyncProgress(keyNumber, branch, index, unused,
                  checked: checked, total: total));
              index++;
            }
          }
        }
      }
      final endTip = await api.tipHash();
      // Ordinary block growth is not a reorganisation. Confirm the original
      // tip is still canonical; keep its hash as the conservative cache anchor.
      if (endTip != startTip && !await api.inBestChain(startTip)) {
        throw const SourceFailure(FailureKind.chainChanged);
      }
      // Cross-address confirmations/spends must agree with every address state.
      // Inconsistent reads never become a successful partial wallet snapshot.
      final byAddress = <String, List<BitcoinTransaction>>{};
      for (final tx in transactions.values) {
        final touched = {
          for (final o in tx.outputs) o.address,
          for (final o in tx.spentOutputs) o.address,
        };
        for (final address in touched.whereType<String>()) {
          if (addresses.containsKey(address)) {
            byAddress.putIfAbsent(address, () => []).add(tx);
          }
        }
      }
      for (final tracked in addresses.values) {
        final relevant =
            byAddress[tracked.address] ?? const <BitcoinTransaction>[];
        final confirmed = relevant.where((tx) => tx.confirmed).toList();
        final pending = relevant.where((tx) => !tx.confirmed).toList();
        if (confirmed.length != tracked.state.confirmedTransactions ||
            pending.length != tracked.state.pendingTransactions ||
            confirmed.fold<int>(
                    0, (sum, tx) => sum + tx.deltaFor({tracked.address})) !=
                tracked.state.confirmedSats ||
            pending.fold<int>(
                    0, (sum, tx) => sum + tx.deltaFor({tracked.address})) !=
                tracked.state.pendingDeltaSats) {
          throw const SourceFailure(FailureKind.chainChanged);
        }
      }
      cancellation.check();
      final sorted = transactions.values.toList()
        ..sort((a, b) {
          if (a.confirmed != b.confirmed) return a.confirmed ? 1 : -1;
          final time = (b.blockTime?.millisecondsSinceEpoch ?? 0).compareTo(
            a.blockTime?.millisecondsSinceEpoch ?? 0,
          );
          return time != 0 ? time : a.txid.compareTo(b.txid);
        });
      int? height =
          reusable && previous.tipHash == startTip ? previous.tipHeight : null;
      if (includeTipHeight &&
          height == null &&
          sorted.any((tx) => tx.confirmed)) {
        try {
          height = await api.blockHeight(startTip).timeout(
                const Duration(seconds: 3),
                onTimeout: () => null,
              );
        } on SourceFailure {
          // A provider can supply a valid wallet history without block metadata.
        }
        cancellation.check();
      }
      return AccountSnapshot(
        tipHash: startTip,
        tipHeight: height,
        previouslySeen: previous?.pendingSince,
        fetchedAt: DateTime.now().toUtc(),
        addresses: addresses.values.toList(),
        transactions: sorted,
        sourceUrl: api.endpoint.base.toString(),
      );
    },
        cancellation: cancellation,
        canChangeProvider: () => completedAddresses == 0);
  }
}

/// A failed refresh is a first-class state, even if an older snapshot exists.
/// Consumers must render error != null and lastSuccess.fetchedAt explicitly.
class AccountRefreshState {
  ProviderResult<AccountSnapshot>? lastSuccess;
  Object? error;
  bool loading = false;
  int _generation = 0;
  Cancellation? _active;

  void lockOrHide() {
    _generation++;
    _active?.cancel();
    _active = null;
    lastSuccess = null;
    error = null;
    loading = false;
  }

  Future<void> refresh(
    AccountSync sync,
    List<WatchKey> keys, {
    int gapLimit = 100,
  }) async {
    final generation = ++_generation;
    _active?.cancel();
    final cancellation = Cancellation();
    _active = cancellation;
    loading = true;
    error = null;
    try {
      final value = await sync.refresh(
        keys: keys,
        cancellation: cancellation,
        gapLimit: gapLimit,
      );
      if (generation == _generation) lastSuccess = value;
    } catch (failure) {
      if (generation == _generation) error = failure;
    } finally {
      if (generation == _generation) {
        loading = false;
        _active = null;
      }
    }
  }
}
