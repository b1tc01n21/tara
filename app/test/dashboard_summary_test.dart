import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/dashboard_summary.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart' show account;

void main() {
  test('widgets count overlaps once and publish the latest activity', () {
    final fixture = account();
    final own = fixture.snapshot!.addresses.single.address;
    final date = DateTime.utc(2026, 12, 4);
    TxOutput output(String address, int sats) =>
        TxOutput(address: address, sats: sats, script: '51');
    BitcoinTransaction movement(
      String id,
      String from,
      String to,
      int sats, {
      bool pending = false,
    }) => BitcoinTransaction(
      txid: id * 64,
      confirmed: !pending,
      feeSats: 1,
      blockTime: pending ? null : date,
      blockHeight: pending ? null : 100,
      spentOutputs: [output(from, sats + 1)],
      outputs: [output(to, sats)],
    );
    final incoming = movement('a', 'external', own, 900);
    final outgoing = movement('b', own, 'external', 100);
    final internal = movement('c', own, own, 30);
    final pending = movement('d', 'external', own, 330, pending: true);
    WalletAccount withTransactions(List<BitcoinTransaction> payments) =>
        fixture.withSnapshot(
          AccountSnapshot(
            tipHash: 'a' * 64,
            tipHeight: 105,
            fetchedAt: date,
            addresses: fixture.snapshot!.addresses,
            transactions: payments,
          ),
        );
    final summary = dashboardSummary([
      withTransactions([incoming, outgoing, internal, pending]),
      withTransactions([incoming, internal]),
    ]);
    expect(summary['received'], 2);
    expect(summary['sent'], 1);
    expect(summary['wallets'], 2);
    expect(summary['balance'], 12000);
    expect(summary['complete'], true);
    expect(summary['latestAt'], date.millisecondsSinceEpoch);
    expect(summary['latestConfirmations'], 0);
    expect(summary.containsKey('recent'), isFalse);
    final oldJson = snapshotToJson(withTransactions([pending]).snapshot!);
    (oldJson['transactions'] as List).single.remove('seen');
    final legacy = snapshotFromJson(oldJson);
    final tomorrow = date.add(const Duration(days: 1));
    final newer = movement('e', 'external', own, 270, pending: true);
    final next = AccountSnapshot(
      tipHash: legacy.tipHash,
      fetchedAt: tomorrow,
      addresses: legacy.addresses,
      transactions: [pending, newer],
      previouslySeen: legacy.pendingSince,
    );
    final reloaded = snapshotFromJson(snapshotToJson(next));
    expect(
      dashboardSummary([fixture.withSnapshot(reloaded)])['latestAt'],
      tomorrow.millisecondsSinceEpoch,
    );
    expect(reloaded.pendingSince[pending.txid], date);
    final confirmed = dashboardSummary([
      withTransactions([incoming, outgoing, pending]),
      withTransactions([movement('d', 'external', own, 330)]),
    ]);
    expect(confirmed['received'], 2);
    expect(confirmed['latestAt'], date.millisecondsSinceEpoch);
    expect(confirmed['latestConfirmations'], 6);

    final olderPending = fixture.withSnapshot(
      AccountSnapshot(
        tipHash: legacy.tipHash,
        fetchedAt: date.subtract(const Duration(hours: 1)),
        addresses: fixture.snapshot!.addresses,
        transactions: [
          pending,
          newer,
          movement('f', 'external', own, 90, pending: true),
        ],
      ),
    );
    final mixed = dashboardSummary([
      olderPending,
      withTransactions([incoming]),
    ]);
    expect(mixed['latestAt'], date.millisecondsSinceEpoch);
    expect(latestWalletActivity([fixture.withSnapshot(next)]), (
      time: tomorrow,
      confirmed: false,
    ));
    final overlap = dashboardSummary([
      fixture.withSnapshot(
        AccountSnapshot(
          tipHash: legacy.tipHash,
          fetchedAt: tomorrow,
          addresses: legacy.addresses,
          transactions: [pending],
        ),
      ),
      withTransactions([movement('d', 'external', own, 330)]),
    ]);
    expect(overlap['latestAt'], date.millisecondsSinceEpoch);
    expect(overlap['latestConfirmations'], 6);

    WalletAccount observed(int? tip, DateTime asOf) => fixture.withSnapshot(
      AccountSnapshot(
        tipHash: legacy.tipHash,
        tipHeight: tip,
        fetchedAt: asOf,
        addresses: legacy.addresses,
        transactions: [incoming],
      ),
    );
    final firstBlock = observed(100, date);
    final laterTip = observed(120, tomorrow);
    expect(dashboardSummary([firstBlock])['latestConfirmations'], 1);
    expect(dashboardSummary([firstBlock, laterTip])['latestConfirmations'], 21);
    expect(dashboardSummary([laterTip, firstBlock])['latestConfirmations'], 21);
    expect(
      dashboardSummary([observed(null, date)])['latestConfirmations'],
      isNull,
    );
    expect(
      dashboardSummary([observed(99, date)])['latestConfirmations'],
      isNull,
    );

    final filtered = WalletAccount(
      name: 'date',
      keys: fixture.keys,
      performanceStartEnabled: true,
      performanceStartDate: date.add(const Duration(days: 1)),
      snapshot: withTransactions([incoming, outgoing, pending]).snapshot,
    );
    expect(dashboardSummary([filtered])['received'], 0);
    expect(dashboardSummary([filtered])['balance'], 12000);
    expect(dashboardSummary([filtered])['sent'], 0);
    final mixedStarts = dashboardSummary([
      filtered,
      withTransactions([outgoing]),
    ]);
    expect(mixedStarts['received'], 0);
    expect(mixedStarts['sent'], 1);
    final onDate = WalletAccount(
      name: 'on date',
      keys: fixture.keys,
      performanceStartEnabled: true,
      performanceStartDate: date,
      snapshot: filtered.snapshot,
    );
    expect(dashboardSummary([onDate])['received'], 2);
    expect(dashboardSummary([onDate])['sent'], 1);
    expect(latestWalletActivity([filtered]), isNull);
    expect(
      latestWalletActivity([
        filtered.withSnapshot(withTransactions([incoming]).snapshot!),
      ]),
      isNull,
    );
    final unsynced = WalletAccount(name: 'empty', keys: fixture.keys);
    final partial = dashboardSummary([fixture, unsynced]);
    expect(partial['complete'], false);
    expect(dashboardSummary([])['at'], isNull);
  });
}
