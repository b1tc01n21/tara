import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';
import 'helpers.dart';

void main() {
  test('personal start includes the boundary and pending payments', () {
    final start = DateTime.utc(2026, 11, 2);
    final mine = TxOutput(sats: 50, script: '51', address: 'mine');
    final other = TxOutput(sats: 50, script: '51', address: 'other');
    BitcoinTransaction payment(String id, DateTime? time, bool sent) =>
        BitcoinTransaction(
            txid: id * 64,
            confirmed: time != null,
            blockTime: time,
            spentOutputs: [sent ? mine : other],
            outputs: [sent ? other : mine],
            feeSats: 0);
    final old = payment('a', start.subtract(const Duration(seconds: 1)), false);
    final atStart = payment('b', start, false);
    final pending = payment('c', null, true);
    final snapshot =
        AccountSnapshot(tipHash: 'a' * 64, fetchedAt: start, addresses: [
      TrackedAddress(
          keyId: 'key',
          branch: 0,
          index: 0,
          address: 'mine',
          state: const AddressState(
              confirmedSats: 100,
              pendingDeltaSats: -50,
              confirmedTransactions: 2,
              pendingTransactions: 1))
    ], transactions: [
      old,
      atStart,
      pending
    ]);
    WalletAccount wallet(DateTime? date, bool enabled) => WalletAccount(
        name: 'Test',
        keys: [WatchKey.parse(accountXpub)],
        snapshot: snapshot,
        performanceStartDate: date,
        performanceStartEnabled: enabled);
    final filtered = wallet(start, true);
    expect(filtered.visibleTransactions, [atStart, pending]);
    expect(filtered.visiblePaymentCounts, (received: 1, sent: 1));
    expect(filtered.snapshot!.confirmedSats, 100);
    final later = wallet(start.add(const Duration(days: 1)), true);
    expect(later.visibleTransactions, [pending]);
    expect(later.visiblePaymentCounts, (received: 0, sent: 1));
    final disabled = wallet(start, false);
    expect(
        identical(disabled.visibleTransactions, snapshot.transactions), isTrue);
    expect(disabled.visiblePaymentCounts, (received: 2, sent: 1));
  });

  test(
      'counts each wallet payment once including pending, excluding change and self transfers',
      () {
    TxOutput output(String address, int sats) =>
        TxOutput(sats: sats, script: '00', address: address);
    BitcoinTransaction tx(int id, List<TxOutput> from, List<TxOutput> to) =>
        BitcoinTransaction(
            txid: id.toRadixString(16).padLeft(64, '0'),
            confirmed: id != 2,
            spentOutputs: from,
            outputs: to,
            feeSats: 1);
    final snap = AccountSnapshot(
        tipHash: 'a' * 64,
        fetchedAt: DateTime.utc(2026),
        addresses: [
          for (final name in ['mine', 'change'])
            TrackedAddress(
                keyId: 'key',
                branch: 0,
                index: 0,
                address: name,
                state: const AddressState(
                    confirmedSats: 0,
                    pendingDeltaSats: 0,
                    confirmedTransactions: 0,
                    pendingTransactions: 0)),
        ],
        transactions: [
          tx(1, [output('other', 21)],
              [output('mine', 10), output('change', 10)]),
          tx(2, [output('mine', 10), output('change', 10)],
              [output('other', 9), output('change', 10)]),
          tx(3, [output('mine', 10)], [output('change', 9)]),
          tx(4, [], [output('mine', 50)]),
          tx(5, [output('other', 10), output('mine', 5)],
              [output('mine', 5), output('other', 9)]),
        ]);
    expect(snap.paymentCounts, (received: 2, sent: 1));
  });
}
