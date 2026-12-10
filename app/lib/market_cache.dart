import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:tara_wallet/tara_wallet.dart';

/// Public currency series only: no wallet keys, names, balances or dates.
class MarketCache {
  static Future<File> _file(String currency, Directory? directory) async {
    if (!RegExp(r'^[A-Z]{3}$').hasMatch(currency)) {
      throw const FormatException();
    }
    final dir = directory ?? await getApplicationSupportDirectory();
    return File('${dir.path}/market-history-v1/$currency.json');
  }

  static Future<(HistoricalPrices, DateTime)?> read(
    String currency, {
    Directory? directory,
  }) async {
    try {
      final file = await _file(currency, directory);
      if (!await file.exists() || await file.length() > 20 * 1024 * 1024) {
        return null;
      }
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (data['currency'] != currency || data['version'] != 1) return null;
      final saved = DateTime.parse(data['saved'] as String).toUtc();
      final now = DateTime.now().toUtc();
      if (saved.isAfter(now) ||
          now.difference(saved) > const Duration(days: 7)) {
        return null;
      }
      final rows = data['samples'] as List<dynamic>;
      if (rows.isEmpty || rows.length > 250000) return null;
      final samples = <PriceSample>[];
      for (final row in rows) {
        final time = DateTime.fromMillisecondsSinceEpoch(
          row[0] as int,
          isUtc: true,
        );
        final price = (row[1] as num).toDouble();
        if (!price.isFinite || price <= 0 || time.isAfter(now)) return null;
        samples.add(PriceSample(time, price));
      }
      return (HistoricalPrices(currency, samples), saved);
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(
    HistoricalPrices prices,
    DateTime saved, {
    Directory? directory,
  }) async {
    try {
      final file = await _file(prices.currency, directory);
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        jsonEncode({
          'version': 1,
          'currency': prices.currency,
          'saved': saved.toUtc().toIso8601String(),
          'samples': [
            for (final p in prices.samples)
              [p.time.millisecondsSinceEpoch, p.price],
          ],
        }),
        flush: true,
      );
      await temp.rename(file.path);
    } catch (_) {
      /* A cache failure never affects wallet persistence. */
    }
  }
}
