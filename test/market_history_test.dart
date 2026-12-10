import 'dart:convert';
import 'package:test/test.dart';
import 'package:tara_wallet/tara_wallet.dart';
import 'helpers.dart';

void main() {
  final now = DateTime.utc(2026, 1, 20);
  String kraken({String pair = 'XXBTZEUR'}) => jsonEncode({
        'error': <String>[],
        'result': {
          pair: [
            [
              DateTime.utc(2026, 1, 1).millisecondsSinceEpoch ~/ 1000,
              '100',
              '250',
              '80',
              '200',
              '150',
              '1',
              10
            ],
            [
              DateTime.utc(2026, 1, 19).millisecondsSinceEpoch ~/ 1000,
              '999999',
              '999999',
              '999999',
              '999999',
              '999999',
              '1',
              1
            ],
          ],
          'last': 0
        },
      });

  test('publishes usable primary history before a slow backup completes',
      () async {
    HistoricalPrices? partial;
    final transport = FakeTransport((uri) {
      if (uri.host == 'mempool.space') {
        return jsonEncode({
          'prices': [
            {'time': now.millisecondsSinceEpoch ~/ 1000, 'EUR': 123}
          ]
        });
      }
      expect(partial, isNotNull);
      expect(partial!.samples.single.price, 123);
      return kraken();
    });
    await HistoricalPrices.fetch(transport, 'EUR',
        now: now,
        requiredFrom: DateTime.utc(2026, 1, 1),
        allowFallback: true,
        onPartial: (prices) => partial = prices);
    expect(transport.calls.length, 3);
  });
  test('complete recent primary data does not contact a backup', () async {
    final transport = FakeTransport((uri) {
      expect(uri.host, 'mempool.space');
      return jsonEncode({
        'prices': [
          {
            'time':
                now.subtract(const Duration(days: 1)).millisecondsSinceEpoch ~/
                    1000,
            'EUR': 100
          },
          {'time': now.millisecondsSinceEpoch ~/ 1000, 'EUR': 110},
        ]
      });
    });
    await HistoricalPrices.fetch(transport, 'EUR',
        allowFallback: true,
        now: now,
        requiredFrom: now.subtract(const Duration(hours: 12)));
    expect(transport.calls, hasLength(1));
  });
  test('cancellation prevents a backup request', () async {
    final token = Cancellation();
    final transport = FakeTransport((_) {
      token.cancel();
      throw const SourceFailure(FailureKind.cancelled);
    });
    await expectLater(
        HistoricalPrices.fetch(transport, 'EUR',
            allowFallback: true, cancellation: token, now: now),
        throwsA(isA<SourceFailure>()
            .having((e) => e.kind, 'kind', FailureKind.cancelled)));
    expect(transport.calls, hasLength(1));
  });
  test('other-currency cached data is never reused', () async {
    final transport =
        FakeTransport((_) => throw const SourceFailure(FailureKind.connection));
    await expectLater(
        HistoricalPrices.fetch(transport, 'EUR',
            now: now,
            previous: HistoricalPrices('USD', [PriceSample(now, 999)])),
        throwsA(isA<SourceFailure>()));
  });

  test('backup validates currency and excludes the uncommitted last candle',
      () async {
    final transport = FakeTransport((uri) {
      if (uri.host == 'mempool.space') {
        throw const SourceFailure(FailureKind.connection);
      }
      return kraken();
    });
    final result = await HistoricalPrices.fetch(transport, 'EUR',
        allowFallback: true, requiredFrom: DateTime.utc(2026, 1, 1), now: now);
    expect(transport.calls.length, 3);
    expect(transport.calls.skip(1).map((uri) => uri.queryParameters), [
      {'pair': 'XBTEUR', 'interval': '10080'},
      {'pair': 'XBTEUR', 'interval': '1440'},
    ]);
    expect(result.samples.every((point) => point.price <= 200), true);
    expect(result.at(DateTime.utc(2026, 1, 1))!.price, 100);
    expect(result.at(DateTime.utc(2026, 1, 2))!.price, 200);
  });
  test('disabled fallback never contacts a backup and preserves cached prices',
      () async {
    final transport =
        FakeTransport((_) => throw const SourceFailure(FailureKind.connection));
    final cached =
        HistoricalPrices('EUR', [PriceSample(DateTime.utc(2026, 1, 1), 123)]);
    final result = await HistoricalPrices.fetch(transport, 'EUR',
        now: now, previous: cached);
    expect(result.samples.single.price, 123);
    expect(transport.calls.single.host, 'mempool.space');
  });
  test('bad JSON and wrong-currency backup never become displayed prices',
      () async {
    final transport = FakeTransport((uri) =>
        uri.host == 'mempool.space' ? 'not json' : kraken(pair: 'XXBTZUSD'));
    await expectLater(
        HistoricalPrices.fetch(transport, 'EUR', allowFallback: true, now: now),
        throwsA(isA<SourceFailure>()));
  });
  test(
      'a short fresh response does not erase previously verified older samples',
      () async {
    final cached =
        HistoricalPrices('EUR', [PriceSample(DateTime.utc(2026, 1, 1), 100)]);
    final transport = FakeTransport((_) => jsonEncode({
          'prices': [
            {'time': now.millisecondsSinceEpoch ~/ 1000, 'EUR': 200},
          ]
        }));
    final result = await HistoricalPrices.fetch(transport, 'EUR',
        now: now, previous: cached);
    expect(result.samples.map((p) => p.price), [100, 200]);
  });
  test(
      'chart interpolates known weekly prices but not before history or across outages',
      () {
    final prices = HistoricalPrices('EUR', [
      PriceSample(DateTime.utc(2026, 1, 1), 100),
      PriceSample(DateTime.utc(2026, 1, 8), 800),
      PriceSample(DateTime.utc(2026, 2, 1), 1000),
    ]);
    expect(prices.chartPriceAt(DateTime.utc(2026, 1, 4)), 400);
    expect(prices.at(DateTime.utc(2026, 1, 4))!.price, 100);
    expect(prices.chartPriceAt(DateTime.utc(2025, 12, 31)), isNull);
    expect(prices.chartPriceAt(DateTime.utc(2026, 1, 20)), isNull);
  });
}
