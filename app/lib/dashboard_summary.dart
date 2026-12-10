import 'package:tara_wallet/tara_wallet.dart';

typedef WalletActivity = ({DateTime time, bool confirmed});

/// Wallets and their snapshots are immutable. Index confirmations only when a
/// pending transaction could also have been confirmed in an overlapping wallet.
final _confirmedIds = Expando<Set<String>>();

WalletActivity? latestWalletActivity(List<WalletAccount> wallets) {
  WalletActivity? latest;
  final pending = <String, DateTime>{};
  for (final wallet in wallets) {
    final snapshot = wallet.snapshot;
    if (snapshot == null) continue;
    final time = snapshot.lastTransactionTime;
    final start = wallet.performanceStartEnabled
        ? wallet.performanceStartDate
        : null;
    if (time != null &&
        (start == null || !time.isBefore(start)) &&
        (latest == null || time.isAfter(latest.time))) {
      latest = (time: time, confirmed: true);
    }
    for (final entry in snapshot.pendingSince.entries) {
      if (start != null && entry.value.isBefore(start)) continue;
      final previous = pending[entry.key];
      if (previous == null || entry.value.isBefore(previous)) {
        pending[entry.key] = entry.value;
      }
    }
  }
  for (final entry in pending.entries) {
    if (latest != null && entry.value.isBefore(latest.time)) continue;
    final confirmedElsewhere = wallets.any((wallet) {
      final snapshot = wallet.snapshot;
      if (snapshot == null || snapshot.pendingSince.containsKey(entry.key)) {
        return false;
      }
      final ids = _confirmedIds[wallet] ??= {
        for (final tx in wallet.visibleTransactions)
          if (tx.confirmed) tx.txid,
      };
      return ids.contains(entry.key);
    });
    if (!confirmedElsewhere) latest = (time: entry.value, confirmed: false);
  }
  return latest;
}

/// Aggregate a single unlocked view. Only these figures leave a password session.
Map<String, dynamic> dashboardSummary(List<WalletAccount> wallets) {
  // Two imported accounts can observe the same address.
  final addresses = <String, (DateTime, AddressState)>{};
  final transfers = <String, BitcoinTransaction>{};
  final latest = latestWalletActivity(wallets);
  String? latestTxid;
  DateTime? confirmationAsOf;
  int? confirmations = latest?.confirmed == false ? 0 : null;
  var complete = wallets.isNotEmpty;
  DateTime? oldest;
  for (final account in wallets) {
    final snapshot = account.snapshot;
    if (snapshot == null) {
      complete = false;
      continue;
    }
    if (oldest == null || snapshot.fetchedAt.isBefore(oldest)) {
      oldest = snapshot.fetchedAt;
    }
    for (final entry in snapshot.addresses) {
      final previous = addresses[entry.address];
      if (previous == null || snapshot.fetchedAt.isAfter(previous.$1)) {
        addresses[entry.address] = (snapshot.fetchedAt, entry.state);
      }
    }
    final start = account.performanceStartEnabled
        ? account.performanceStartDate
        : null;
    for (final tx in account.visibleTransactions) {
      if (!tx.confirmed &&
          start != null &&
          snapshot.pendingSince[tx.txid]!.isBefore(start)) {
        continue;
      }
      final previous = transfers[tx.txid];
      if (previous == null || (!previous.confirmed && tx.confirmed)) {
        transfers[tx.txid] = tx;
      }
      if (latest?.confirmed == true &&
          tx.confirmed &&
          tx.blockTime == latest!.time) {
        // Transactions in one block share a time. Pick the same one regardless
        // of wallet order and use its most recent observation across wallets.
        if (latestTxid == null ||
            tx.txid.compareTo(latestTxid) < 0 ||
            (tx.txid == latestTxid &&
                snapshot.fetchedAt.isAfter(confirmationAsOf!))) {
          latestTxid = tx.txid;
          confirmationAsOf = snapshot.fetchedAt;
          final tip = snapshot.tipHeight;
          final height = tx.blockHeight;
          confirmations = tip != null && height != null && tip >= height
              ? tip - height + 1
              : null;
        }
      }
    }
  }
  var received = 0;
  var sent = 0;
  final balance = addresses.values.fold<int>(
    0,
    (total, entry) => total + entry.$2.confirmedSats,
  );
  final owned = addresses.keys.toSet();
  for (final tx in transfers.values) {
    final delta = tx.deltaFor(owned);
    final internal = tx.internalTo(owned);
    if (!internal && delta > 0) received++;
    if (!internal && delta < 0) sent++;
  }
  return {
    'wallets': wallets.length,
    'complete': complete,
    'balance': balance,
    'received': received,
    'sent': sent,
    'at': oldest?.millisecondsSinceEpoch,
    'latestAt': latest?.time.millisecondsSinceEpoch,
    'latestConfirmations': confirmations,
  };
}
