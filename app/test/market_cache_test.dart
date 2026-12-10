import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/market_cache.dart';
import 'package:tara_wallet/tara_wallet.dart';

void main() {
  test(
    'public price cache survives reopen and rejects expired or corrupt data',
    () async {
      final dir = await Directory.systemTemp.createTemp('tara-market-test-');
      addTearDown(() => dir.delete(recursive: true));
      final now = DateTime.now().toUtc().subtract(const Duration(seconds: 1));
      final prices = HistoricalPrices('EUR', [PriceSample(now, 12345)]);
      await MarketCache.write(prices, now, directory: dir);
      final read = await MarketCache.read('EUR', directory: dir);
      expect(read!.$1.samples.single.price, 12345);
      expect(read.$2, now);
      expect(await MarketCache.read('USD', directory: dir), isNull);
      await MarketCache.write(
        prices,
        now.subtract(const Duration(days: 8)),
        directory: dir,
      );
      expect(await MarketCache.read('EUR', directory: dir), isNull);
      await File('${dir.path}/market-history-v1/EUR.json')
          .writeAsString('{broken');
      expect(await MarketCache.read('EUR', directory: dir), isNull);
      expect(await MarketCache.read('../EUR', directory: dir), isNull);
      await MarketCache.write(
        HistoricalPrices('EUR', [PriceSample(now, -1)]),
        now,
        directory: dir,
      );
      expect(await MarketCache.read('EUR', directory: dir), isNull);
    },
  );
}
