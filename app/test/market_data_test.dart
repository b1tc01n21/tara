import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/wallet_controller.dart';
import 'package:tara_wallet/tara_wallet.dart';

import '../../test/helpers.dart';
import 'controller_test.dart' show MemoryVault, account;

void main() {
  test('a temporary history error retries after cooldown and concurrent loads join', () async {
    var now = DateTime.utc(2026, 1, 20);
    var fail = true;
    Completer<String>? held;
    final transport = FakeTransport((_) {
      if (fail) throw const SourceFailure(FailureKind.connection);
      return held!.future;
    });
    final c = WalletController(
      MemoryVault(),
      transport: transport,
      now: () => now,
    )..suspend();
    addTearDown(c.dispose);
    await c.initialize();
    await c.setPreferences(const WalletPreferences(quoteFallback: false));
    await c.loadHistoricalPrices();
    expect(c.historyErrors.containsKey('EUR'), true);
    await c.loadHistoricalPrices();
    expect(transport.calls.length, 1);
    now = now.add(const Duration(seconds: 31));
    fail = false;
    held = Completer<String>();
    final run = c.loadHistoricalPrices();
    await c.loadHistoricalPrices();
    expect(transport.calls.length, 2);
    held.complete(
      jsonEncode({
        'prices': [
          {'time': now.millisecondsSinceEpoch ~/ 1000, 'EUR': 12345},
        ],
      }),
    );
    await run;
    expect(c.historyErrors, isEmpty);
    expect(c.historicalPrices['EUR']!.samples.single.price, 12345);
  });
  test('recent same-currency quote survives outage; old or mismatched quote does not', () async {
    var now = DateTime.utc(2026, 1, 20);
    final transport = FakeTransport(
      (_) => throw const SourceFailure(FailureKind.connection),
    );
    final c = WalletController(
      MemoryVault(),
      transport: transport,
      now: () => now,
    )..suspend();
    addTearDown(c.dispose);
    await c.initialize();
    await c.addAccount(account(), AccountPrivacy.open, '');
    c.suspended = false;
    final recent = FiatQuote(
      currency: 'EUR',
      perBitcoin: 12345,
      retrievedAt: now,
    );
    c.quote = recent;
    await c.refreshQuote();
    expect(c.quote, same(recent));
    expect(c.quoteError, isNotNull);
    now = now.add(const Duration(hours: 2));
    await c.refreshQuote();
    expect(c.quote, isNull);
    c.quote = FiatQuote(currency: 'USD', perBitcoin: 999, retrievedAt: now);
    await c.refreshQuote();
    expect(c.quote, isNull);
  });
}
