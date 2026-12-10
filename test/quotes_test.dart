import 'dart:convert';

import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  test('custom quotes detect all three supported formats on the same server',
      () async {
    for (final format in [
      QuoteFormat.coinbase,
      QuoteFormat.blockchainInfo,
      QuoteFormat.coinGecko
    ]) {
      const settings = QuoteSettings(
          url: 'https://custom.example/prices',
          format: QuoteFormat.automatic,
          allowFallback: false);
      final transport = FakeTransport((uri) {
        final expected =
            QuoteSource(format: format, url: settings.url).request('EUR');
        if (uri != expected) {
          throw const SourceFailure(FailureKind.http, statusCode: 400);
        }
        return jsonEncode(switch (format) {
          QuoteFormat.coinbase => {
              'data': {
                'currency': 'BTC',
                'rates': {'EUR': '12345.67'}
              }
            },
          QuoteFormat.blockchainInfo => {
              'EUR': {'last': 12345.67}
            },
          _ => {
              'bitcoin': {
                'eur': 12345.67,
                'last_updated_at': DateTime.now().millisecondsSinceEpoch ~/ 1000
              }
            },
        });
      });
      final result = await QuoteRouter(transport, settings.candidates)
          .fetch('EUR', cancellation: Cancellation());
      expect(result.value.perBitcoin, 12345.67);
      expect(
          transport.calls.map((uri) => uri.host).toSet(), {'custom.example'});
      expect(transport.calls.length, lessThanOrEqualTo(3));
      expect(result.previousFailures, isEmpty);
    }
    const prefs = WalletPreferences(
        quoteUrl: 'https://custom.example/prices',
        quoteFormat: QuoteFormat.automatic);
    expect(WalletPreferences.fromJson(prefs.toJson()).quoteFormat,
        QuoteFormat.automatic);
    expect(prefs.quotes.candidates, hasLength(3));
  });

  test(
      'automatic format detection does not retry timeouts, rate limits or cancellation',
      () async {
    for (final failure in [
      const SourceFailure(FailureKind.timeout),
      const SourceFailure(FailureKind.http, statusCode: 429),
      const SourceFailure(FailureKind.cancelled),
    ]) {
      final transport = FakeTransport((_) => throw failure);
      const settings = QuoteSettings(
          url: 'https://custom.example/prices',
          format: QuoteFormat.automatic,
          allowFallback: false);
      await expectLater(
          QuoteRouter(transport, settings.candidates)
              .fetch('EUR', cancellation: Cancellation()),
          throwsA(anything));
      expect(transport.calls, hasLength(1));
    }
  });

  test(
      'automatic format detection rejects wrong base currency and stale prices',
      () async {
    for (final body in [
      {
        'data': {
          'currency': 'USD',
          'rates': {'EUR': '12345.67'}
        }
      },
      {
        'bitcoin': {'eur': 12345.67, 'last_updated_at': 1000}
      },
      {
        'EUR': {'last': 0}
      },
    ]) {
      final transport = FakeTransport((_) => jsonEncode(body));
      const settings = QuoteSettings(
          url: 'https://custom.example/prices',
          format: QuoteFormat.automatic,
          allowFallback: false);
      await expectLater(
          QuoteRouter(transport, settings.candidates)
              .fetch('EUR', cancellation: Cancellation()),
          throwsA(isA<AllProvidersFailed>()));
      expect(transport.calls, hasLength(3));
    }
  });

  test('quote preferences round trip and older backups keep their defaults',
      () {
    const prefs = WalletPreferences(
      quoteUrl: 'https://rates.example/ticker',
      quoteFormat: QuoteFormat.blockchainInfo,
      quoteFallback: false,
    );
    final restored = WalletPreferences.fromJson(prefs.toJson());
    expect(restored.toJson(), prefs.toJson());
    expect(restored.quotes.candidates.single.base.host, 'rates.example');
    final legacy = prefs.toJson()
      ..remove('quoteUrl')
      ..remove('quoteFormat')
      ..remove('quoteFallback');
    final migrated = WalletPreferences.fromJson(legacy);
    expect(migrated.quoteUrl, QuoteSettings.defaultUrl);
    expect(migrated.quoteFormat, QuoteFormat.coinbase);
    expect(migrated.quoteFallback, isTrue);
    expect(migrated.quotes.candidates, hasLength(3));
    for (final invalid in [
      {...prefs.toJson(), 'quoteFormat': 'unknown'},
      {...prefs.toJson(), 'quoteFormat': null},
      {...prefs.toJson(), 'quoteFallback': 'false'},
      {...prefs.toJson(), 'quoteUrl': 'http://rates.example/ticker'},
      {...prefs.toJson(), 'quoteUrl': 'https://user:secret@rates.example'},
    ]) {
      expect(() => WalletPreferences.fromJson(invalid), throwsA(anything));
    }
  });

  test('configured URL and format are used without contacting backups',
      () async {
    const settings = QuoteSettings(
      url: 'https://rates.example/ticker',
      format: QuoteFormat.blockchainInfo,
      allowFallback: false,
    );
    final transport = FakeTransport((uri) => jsonEncode({
          'EUR': {'last': 12345.67},
        }));
    final result = await QuoteRouter(transport, settings.candidates)
        .fetch('EUR', cancellation: Cancellation());
    expect(result.value.perBitcoin, 12345.67);
    expect(transport.calls.single.toString(), settings.url);
  });

  test('disabled quote fallback stays disabled even after a source failure',
      () async {
    final transport =
        FakeTransport((_) => throw const SourceFailure(FailureKind.timeout));
    await expectLater(
      QuoteRouter(
              transport, const QuoteSettings(allowFallback: false).candidates)
          .fetch('EUR', cancellation: Cancellation()),
      throwsA(isA<AllProvidersFailed>()),
    );
    expect(transport.calls, hasLength(1));
  });

  test('changing primary provider selects distinct ordered backups', () async {
    const settings = QuoteSettings(
      url: 'https://rates.example/gecko',
      format: QuoteFormat.coinGecko,
    );
    final transport = FakeTransport((uri) {
      if (uri.host == 'rates.example') {
        expect(uri.queryParameters['vs_currencies'], 'eur');
        throw const SourceFailure(FailureKind.http, statusCode: 503);
      }
      if (uri.host == 'api.coinbase.com') return '{}';
      return '{"EUR":{"last":50000}}';
    });
    final result = await QuoteRouter(transport, settings.candidates)
        .fetch('EUR', cancellation: Cancellation());
    expect(transport.calls.map((uri) => uri.host),
        ['rates.example', 'api.coinbase.com', 'blockchain.info']);
    expect(result.previousFailures, hasLength(2));
    expect(result.value.perBitcoin, 50000);
  });

  test('uses primary only when successful', () async {
    final transport = FakeTransport(
      (_) => jsonEncode({
        'data': {
          'currency': 'BTC',
          'rates': {'EUR': '65000.25'},
        },
      }),
    );
    final result = await QuoteRouter(
      transport,
      QuoteSource.defaults(),
    ).fetch('EUR', cancellation: Cancellation());
    expect(transport.calls, hasLength(1));
    expect(result.value.perBitcoin, 65000.25);
    expect(result.value.sourceUpdatedAt, isNull);
  });

  test(
    'tries both backups in order, including malformed provider responses',
    () async {
      final transport = FakeTransport((uri) {
        if (uri.host == 'api.coinbase.com') {
          throw const SourceFailure(FailureKind.timeout);
        }
        if (uri.host == 'blockchain.info') return '<html>unavailable</html>';
        return jsonEncode({
          'bitcoin': {
            'eur': 65000,
            'last_updated_at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
          },
        });
      });
      final result = await QuoteRouter(
        transport,
        QuoteSource.defaults(),
      ).fetch('EUR', cancellation: Cancellation());
      expect(transport.calls.map((u) => u.host).toList(), [
        'api.coinbase.com',
        'blockchain.info',
        'api.coingecko.com',
      ]);
      expect(result.previousFailures, hasLength(2));
      expect(result.value.currency, 'EUR');
    },
  );

  test(
    'zero, wrong base and stale prices fail instead of creating a zero value',
    () async {
      final transport = FakeTransport(
        (uri) => jsonEncode(switch (uri.host) {
          'api.coinbase.com' => {
              'data': {
                'currency': 'ETH',
                'rates': {'EUR': '65000'},
              },
            },
          'blockchain.info' => {
              'EUR': {'last': 0},
            },
          _ => {
              'bitcoin': {'eur': 65000, 'last_updated_at': 1000},
            },
        }),
      );
      await expectLater(
        QuoteRouter(
          transport,
          QuoteSource.defaults(),
        ).fetch('EUR', cancellation: Cancellation()),
        throwsA(
          isA<AllProvidersFailed>().having(
            (e) => e.attempts.length,
            'attempts',
            3,
          ),
        ),
      );
    },
  );

  test('quote requests carry only public currency parameters', () {
    for (final source in QuoteSource.defaults()) {
      final request = source.request('EUR');
      expect(request.userInfo, isEmpty);
      expect(request.query, isNot(contains('address')));
      expect(request.query, isNot(contains('xpub')));
    }
  });

  test('quote cancellation stops all providers', () async {
    final transport = FakeTransport(
      (_) => throw StateError('Network must not run'),
    );
    await expectLater(
      QuoteRouter(
        transport,
        QuoteSource.defaults(),
      ).fetch('EUR', cancellation: Cancellation()..cancel()),
      throwsA(isA<SourceFailure>()),
    );
    expect(transport.calls, isEmpty);
  });
}
