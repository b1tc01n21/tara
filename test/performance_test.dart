import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';
import 'value_history_test.dart' show movement, snapshot;

void main() {
  WalletPerformance calculate(
      List<BitcoinTransaction> txs, int balance, List<double> rates,
      {int? start}) {
    final prices = HistoricalPrices('EUR', [
      for (var i = 0; i < rates.length; i++)
        PriceSample(DateTime.utc(2026, 1, i + 1), rates[i]),
    ]);
    final s = snapshot(txs, balance);
    final h = WalletValueHistory.build(s,
        prices: prices, now: DateTime.utc(2026, 1, 4));
    return h.performance(s,
        prices: prices,
        startDate: start == null ? null : DateTime.utc(2026, 1, start));
  }

  test(
      '100 EUR deposit is not profit, further deposits and withdrawals neither',
      () {
    for (final txs in [
      [movement(1, 100000000)],
      [movement(1, 100000000), movement(2, 100000000)],
      [movement(1, 100000000), movement(2, -50000000)],
      [movement(1, 100000000), movement(2, -100000000)],
    ]) {
      final result = calculate(
          txs,
          txs.fold(0, (n, tx) => n + tx.deltaFor({'ours'})),
          [100, 100, 100, 100]);
      expect(result.gain, closeTo(0, 1e-9));
      expect(result.percent, closeTo(0, 1e-9));
    }
  });
  test('later deposits start accruing at receipt, weighted return', () {
    final result = calculate([movement(1, 100000000), movement(2, 100000000)],
        200000000, [100, 200, 250, 300]);
    expect(result.gain, closeTo(300, 1e-9));
    expect(result.percent, closeTo(300 / (100 + 200 * 2 / 3) * 100, 1e-9));
  });
  test('custom baseline excludes earlier gains and date before funding is safe',
      () {
    final txs = [movement(1, 100000000)];
    expect(calculate(txs, 100000000, [100, 200, 250, 300], start: 2).gain, 100);
    expect(
        calculate(txs, 100000000, [100, 200, 250, 300], start: 2).percent, 50);
    expect(calculate(txs, 100000000, [100, 200, 250, 300], start: 4).gain, 0);
    expect(
        calculate(txs, 100000000, [100, 200, 250, 300], start: 5).gain, isNull);
  });
  test('self transfer fee is a loss, not a withdrawal', () {
    final result = calculate(
        [movement(1, 100000000), movement(2, -1000000, internal: true)],
        99000000,
        [100, 100, 100, 100]);
    expect(result.gain, closeTo(-1, 1e-9));
    expect(result.percent, closeTo(-1, 1e-9));
  });
  test('missing prices do not fabricate a gain', () {
    final s = snapshot([movement(1, 100000000)], 100000000);
    expect(
        WalletValueHistory.build(s, now: DateTime.utc(2026, 1, 4))
            .performance(s)
            .gain,
        isNull);
  });
  group('observed performance facts', () {
    WalletPerformanceFacts facts(
        List<BitcoinTransaction> txs, Map<int, double> rates,
        {int? start}) {
      final prices = HistoricalPrices('EUR', [
        for (final entry in rates.entries)
          PriceSample(DateTime.utc(2026, 1, entry.key), entry.value),
      ]);
      final s = snapshot(
          txs,
          txs.fold(
              0, (v, tx) => v + (tx.confirmed ? tx.deltaFor({'ours'}) : 0)));
      return WalletValueHistory.build(s,
              prices: prices, now: DateTime.utc(2026, 2))
          .facts(s,
              startDate: start == null ? null : DateTime.utc(2026, 1, start));
    }

    test(
        'extrema exclude transfers and pending transactions, with return at the same instant',
        () {
      final f = facts([
        movement(1, 100000000),
        movement(2, 100000000),
        movement(4, -100000000),
        movement(5, 100000000, confirmed: false)
      ], {
        1: 100,
        2: 120,
        3: 160,
        4: 90,
        5: 80,
        6: 90
      });
      expect(f.high!.time, DateTime.utc(2026, 1, 3));
      expect(f.high!.result.gain, closeTo(100, 1e-8));
      expect(
          f.high!.result.percent, closeTo(100 / (100 + 120 / 2) * 100, 1e-8));
      expect(f.low!.time, DateTime.utc(2026, 1, 5));
      expect(f.low!.result.gain, closeTo(-50, 1e-8));
      expect(
          f.profit!.end.difference(f.profit!.start), const Duration(days: 1));
      expect(f.loss!.end.difference(f.loss!.start), const Duration(days: 2));
    });
    test('flat values, sign changes and missing observations interrupt streaks',
        () {
      final f = facts([movement(1, 100000000)],
          {1: 100, 2: 110, 3: 120, 4: 100, 5: 110, 16: 110, 17: 115, 18: 120});
      expect(f.loss, isNull);
      expect(f.profit,
          (start: DateTime.utc(2026, 1, 16), end: DateTime.utc(2026, 1, 18)));
      final flat = facts(
          [movement(1, 100000000), movement(2, -100000000)], {1: 100, 2: 100});
      expect(flat.high, isNull);
      expect(flat.low, isNull);
    });
    test(
        'start date resets baseline and unpriced flows stop reliable observations',
        () {
      final txs = [movement(1, 100000000), movement(15, 100000000)];
      final f = facts(txs, {1: 100, 2: 300, 3: 200, 20: 800}, start: 2);
      expect(f.high, isNull);
      expect(f.low!.result.gain, -100);
      expect(f.low!.result.percent, closeTo(-100 / 3, 1e-8));
      expect(f.loss!.end, DateTime.utc(2026, 1, 3));
      final missing = facts(txs, {18: 700});
      expect(missing.high, isNull);
      expect(missing.low, isNull);
    });
    test('fees are expenses even on an internal transfer', () {
      final f = facts(
          [movement(1, 100000000), movement(2, -1000000, internal: true)],
          {1: 100, 2: 100});
      expect(f.low!.result.gain, closeTo(-1, 1e-8));
      expect(f.low!.result.percent, closeTo(-1, 1e-8));
    });
  });
}
