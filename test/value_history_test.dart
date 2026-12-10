import 'dart:async';
import 'dart:convert';
import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';
import 'helpers.dart';

BitcoinTransaction movement(int id, int sats,
        {int? day, bool confirmed = true, bool internal = false}) =>
    BitcoinTransaction(
      txid: id.toRadixString(16).padLeft(64, '0'),
      confirmed: confirmed,
      feeSats: internal ? -sats : 0,
      blockHeight: day ?? id,
      blockTime: confirmed ? DateTime.utc(2026, 1, day ?? id) : null,
      spentOutputs: sats < 0
          ? [
              TxOutput(
                  sats: -sats + (internal ? 100 : 0),
                  script: '',
                  address: 'ours')
            ]
          : [],
      outputs: sats > 0
          ? [TxOutput(sats: sats, script: '', address: 'ours')]
          : internal
              ? [const TxOutput(sats: 100, script: '', address: 'ours')]
              : [],
    );
AccountSnapshot snapshot(List<BitcoinTransaction> transactions, int balance) =>
    AccountSnapshot(
        tipHash: 'a' * 64,
        fetchedAt: DateTime.utc(2026, 1, 4),
        transactions: transactions,
        addresses: [
          TrackedAddress(
              keyId: 'key',
              branch: 0,
              index: 0,
              address: 'ours',
              state: AddressState(
                  confirmedSats: balance,
                  pendingDeltaSats: 0,
                  confirmedTransactions: transactions.length,
                  pendingTransactions: 0))
        ]);

void main() {
  test('an empty performance period differs from an unchanged investment', () {
    final date = DateTime.utc(2026, 1, 4);
    final prices = HistoricalPrices('EUR', [
      for (var i = 1; i <= 4; i++) PriceSample(DateTime.utc(2026, 1, i), 100)
    ]);
    for (final held in [0, 100000000]) {
      final wallet = snapshot(
          [movement(1, 100000000), if (held == 0) movement(2, -100000000)],
          held);
      final history =
          WalletValueHistory.build(wallet, prices: prices, now: date);
      final result = history.performance(wallet,
          prices: prices, startDate: DateTime.utc(2026, 1, 3));
      expect(result.gain, held == 0 ? null : 0);
      expect(result.percent, held == 0 ? null : 0);
    }
  });
  test('same-block receipts are available to subsequent same-block spending',
      () {
    final result = WalletValueHistory.build(
        snapshot([
          movement(1, -50, day: 1),
          movement(2, 100, day: 1),
        ], 50),
        now: DateTime.utc(2026, 1, 4));
    expect(
        result.transactions.where((r) => r.deltaSats > 0).single.remainingSats,
        50);
    expect(result.points.last.sats, 50);
  });
  test(
      'uses real historical prices and FIFO remaining receipts, ignoring pending',
      () {
    final prices = HistoricalPrices('EUR', [
      PriceSample(DateTime.utc(2026, 1, 1), 100),
      PriceSample(DateTime.utc(2026, 1, 2), 200)
    ]);
    final result = WalletValueHistory.build(
        snapshot([
          movement(1, 100000000),
          movement(2, 100000000),
          movement(3, -150000000),
          movement(4, 900000000, confirmed: false)
        ], 50000000),
        prices: prices,
        now: DateTime.utc(2026, 1, 4),
        quote: FiatQuote(
            currency: 'EUR',
            perBitcoin: 300,
            retrievedAt: DateTime.utc(2026, 1, 4)));
    expect(result.points.last.fiat, 150);
    expect(result.transactions.length, 3);
    expect(result.transactions.last.remainingSats, 0);
    expect(result.transactions[1].remainingSats, 50000000);
    expect(result.transactions[1].gain(result.currentPrice), 50);
    expect(result.transactions.first.gain(result.currentPrice), isNull);
    expect(result.transactions.last.valueThen, 100);
  });
  test('internal change is not new income; its fee reduces the existing lot',
      () {
    final result = WalletValueHistory.build(
        snapshot([movement(1, 1000), movement(2, -10, internal: true)], 990),
        now: DateTime.utc(2026, 1, 4));
    expect(result.transactions.last.remainingSats, 990);
    expect(result.transactions.first.deltaSats, -10);
  });
  test('prices never borrow the future, cross large gaps or another currency',
      () {
    final prices =
        HistoricalPrices('EUR', [PriceSample(DateTime.utc(2026, 1, 2), 100)]);
    expect(prices.at(DateTime.utc(2026, 1, 1)), isNull);
    expect(prices.at(DateTime.utc(2026, 1, 12)), isNull);
    final result = WalletValueHistory.build(snapshot([movement(1, 1000)], 1000),
        prices: prices,
        quote: FiatQuote(
            currency: 'USD',
            perBitcoin: 1,
            retrievedAt: DateTime.utc(2026, 1, 12)),
        now: DateTime.utc(2026, 1, 12));
    expect(result.currentPrice, isNull);
    expect(result.transactions.single.gain(100), isNull);
  });
  test('incomplete history never invents a baseline balance', () {
    expect(
        () => WalletValueHistory.build(snapshot([movement(1, 1000)], 2000),
            now: DateTime.utc(2026, 1, 4)),
        throwsA(isA<SourceFailure>()));
  });
  test(
      'generic price fetch omits wallet data and ignores current FX conversions',
      () async {
    final transport = FakeTransport((uri) => jsonEncode({
          'prices': [
            {'time': 1767225600, 'EUR': -1, 'USD': 10},
            {'time': 1767312000, 'EUR': 20, 'USD': 30}
          ],
          'exchangeRates': {'USDEUR': 99}
        }));
    final prices = await HistoricalPrices.fetch(transport, 'EUR');
    expect(transport.calls.single.queryParameters, {'currency': 'EUR'});
    expect(prices.samples.single.price, 20);
    expect(prices.at(DateTime.utc(2026, 1, 1)), isNull);
  });
  test('pause waits, resume continues and cancellation releases a paused wait',
      () async {
    final token = Cancellation()..pause();
    var completed = false;
    final wait = token.waitIfPaused().then((_) => completed = true);
    await Future<void>.delayed(Duration.zero);
    expect(completed, false);
    token.resume();
    await wait;
    expect(completed, true);
    token.pause();
    final stopped = token.waitIfPaused();
    final expectation = expectLater(stopped, throwsA(isA<SourceFailure>()));
    token.cancel();
    await expectation;
  });
  test(
      'connection migration enables both backups once and respects later opt-out',
      () {
    final legacy =
        const WalletPreferences(fallback: false, quoteFallback: false).toJson()
          ..remove('connectionDefaultsVersion');
    final migrated = WalletPreferences.fromJson(legacy);
    expect(migrated.fallback, true);
    expect(migrated.quoteFallback, true);
    final optedOut = WalletPreferences.fromJson(
        const WalletPreferences(fallback: false, quoteFallback: false)
            .toJson());
    expect(optedOut.fallback, false);
    expect(optedOut.quoteFallback, false);
  });
}
