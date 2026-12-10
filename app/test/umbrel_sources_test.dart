import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/umbrel_sources.dart';
import 'package:tara_wallet/tara_wallet.dart';

import '../../test/helpers.dart';

void main() {
  final origin = Uri.parse('https://my-umbrel.local:18443/');
  const id = 'ab0123456789ab0123456789';
  final entry = {'id': id, 'label': 'mempool · Umbrel', 'format': 'mempool'};
  final source = UmbrelSource.fromJson(origin, entry);
  final mempool = UmbrelSources(source, source, source);
  final now = DateTime.utc(2026, 12, 4);
  final seconds = now.millisecondsSinceEpoch ~/ 1000;

  test(
    'built-in local mempool scans 200 addresses in ten local index batches',
    () async {
      final indexer = UmbrelSource.fromJson(origin, {
        ...entry,
        'id': 'e' * 24,
        'format': 'electrum',
        'endpoint': 'tcp://10.21.21.10:50001',
      });
      final sources = UmbrelSources(
        source,
        null,
        null,
        localMempool: true,
        localIndexer: indexer,
      );
      final header = '00' * 80;
      final groups = <int>[];
      final external = FakeTransport(
        (_) => throw StateError('unexpected public request'),
      );
      final local = FakeTransport((uri) {
        expect(uri.path, indexer.api.resource('rpc').path);
        final calls = jsonDecode(uri.queryParameters['calls']!) as List;
        if (calls.first[0] == 'blockchain.scripthash.get_history') {
          expect(
            calls.every(
              (call) => call[0] == 'blockchain.scripthash.get_history',
            ),
            isTrue,
          );
          groups.add(calls.length);
          return jsonEncode([for (final _ in calls) <Object?>[]]);
        }
        if (calls.single[0] == 'blockchain.block.header') {
          return jsonEncode([header]);
        }
        expect(calls.single[0], 'blockchain.headers.subscribe');
        return jsonEncode([
          {'height': 850000, 'hex': header},
        ]);
      });
      final result = await sources.refresh(
        keys: [WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit)],
        cancellation: Cancellation(),
        gapLimit: 100,
        transport: external,
        localTransport: local,
        onProgress: (_) {},
      );
      expect(groups, List.filled(10, 20));
      expect(local.calls, hasLength(12)); // two additional chain-tip checks
      expect(external.calls, isEmpty);
      expect(result.usedFallback, isFalse);
      expect(result.provider, source.label);
      expect(result.value.addresses, hasLength(200));
    },
  );

  test(
    'unavailable local index retries via local HTTP before any selected backup',
    () async {
      final sources = await UmbrelSources.load(
        origin,
        FakeTransport(
          (_) => jsonEncode({
            'chain': entry,
            'localChainId': id,
            'chainBackups': [
              {...entry, 'id': 'd' * 24, 'label': 'Public'},
            ],
            'localIndexer': {
              ...entry,
              'id': 'e' * 24,
              'format': 'electrum',
              'endpoint': 'tcp://10.21.21.10:50001',
            },
          }),
        ),
        Cancellation(),
      );
      final external = FakeTransport(
        (_) => throw StateError('unexpected public request'),
      );
      final local = FakeTransport((uri) {
        if (uri.path.endsWith('/rpc')) {
          throw const SourceFailure(FailureKind.http, statusCode: 424);
        }
        expect(uri.pathSegments[1], id);
        if (uri.path.endsWith('/block-height/0')) return mainnetGenesis;
        if (uri.path.endsWith('/blocks/tip/hash')) return 'a' * 64;
        return jsonEncode(addressJson(uri.pathSegments.last));
      });
      final result = await sources.refresh(
        keys: [WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit)],
        cancellation: Cancellation(),
        gapLimit: 1,
        transport: external,
        localTransport: local,
        onProgress: (_) {},
      );
      expect(local.calls.first.path, endsWith('/rpc'));
      expect(result.value.addresses, hasLength(2));
      expect(result.usedFallback, isFalse);
      expect(external.calls, isEmpty);
      final failure = sources.refresh(
        keys: [WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit)],
        cancellation: Cancellation(),
        gapLimit: 1,
        onProgress: (_) {},
        localTransport: FakeTransport((uri) {
          if (uri.path.endsWith('/rpc')) {
            throw const LocalIndexFailure('connection-refused');
          }
          throw const SourceFailure(FailureKind.http, statusCode: 500);
        }),
        transport: FakeTransport(
          (_) => throw const SourceFailure(FailureKind.http, statusCode: 502),
        ),
      );
      await expectLater(
        failure,
        throwsA(
          isA<AllProvidersFailed>()
              .having(
                (e) => e.attempts.map((a) => a.provider).toList(),
                'sources',
                ['Electrs · Umbrel', source.label, 'Public'],
              )
              .having(
                (e) => e.attempts.map((a) => a.failure.statusCode).toList(),
                'statuses',
                [424, 500, 502],
              ),
        ),
      );
    },
  );

  test('mixed protocol priority restarts a failed scan and only accelerates the local candidate', () async {
    final localId = 'c' * 24;
    final publicId = 'd' * 24;
    final sources = await UmbrelSources.load(
      origin,
      FakeTransport(
        (_) => jsonEncode({
          'chain': {
            ...entry,
            'format': 'electrum',
            'endpoint': ElectrumEndpoint.defaultUrl,
            'label': 'Electrum',
          },
          'chainBackups': [
            {...entry, 'id': localId},
            {...entry, 'id': publicId, 'label': 'Public'},
          ],
          'localChainId': localId,
          'price': null,
          'history': null,
        }),
      ),
      Cancellation(),
    );
    final calls = <String>[];
    var localAddresses = 0;
    String esplora(Uri uri) {
      if (uri.path.endsWith('/block-height/0')) return mainnetGenesis;
      if (uri.path.endsWith('/blocks/tip/hash')) return 'a' * 64;
      return jsonEncode(addressJson(uri.pathSegments.last));
    }

    final result = await sources.refresh(
      keys: [WatchKey.parse(accountXpub, kind: AddressKind.taproot)],
      gapLimit: 1,
      cancellation: Cancellation(),
      onProgress: (_) {},
      transport: FakeTransport((uri) {
        final provider = uri.pathSegments[1];
        calls.add(provider);
        if (provider == id) throw const SourceFailure(FailureKind.connection);
        expect(provider, publicId);
        return esplora(uri);
      }),
      localTransport: FakeTransport((uri) {
        expect(uri.pathSegments[1], localId);
        calls.add(localId);
        if (uri.path.contains('/address/') && ++localAddresses == 2) {
          throw const SourceFailure(FailureKind.connection);
        }
        return esplora(uri);
      }),
    );
    expect(calls.toSet().toList(), [id, localId, publicId]);
    expect(result.provider, 'Public');
    expect(result.previousFailures.map((s) => s.provider), [
      'Electrum',
      'mempool · Umbrel',
    ]);
    expect(result.value.addresses, hasLength(2));
    expect(result.value.sourceUrl, endsWith('/$publicId'));
  });

  test(
    'history tries the checked endpoints in order before optional backfill',
    () async {
      final uris = [
        for (final id in ['first', 'second', 'third']) origin.resolve('/$id'),
      ];
      final transport = FakeTransport((uri) {
        if (uri == uris.first) {
          throw const SourceFailure(FailureKind.connection);
        }
        if (uri == uris[1]) return '{"prices":[]}';
        return jsonEncode({
          'prices': [
            {'time': seconds, 'EUR': 80000},
          ],
        });
      });
      final result = await HistoricalPrices.fetch(
        transport,
        'EUR',
        now: now,
        primaryEndpoints: uris,
      );
      expect(result.samples.single.price, 80000);
      expect(transport.calls, uris);
    },
  );

  test(
    'central selection resolves through the origin with no mobile preferences',
    () async {
      final transport = FakeTransport((uri) {
        expect(uri.toString(), 'https://my-umbrel.local:18443/api/sources');
        return jsonEncode({
          'chain': entry,
          'price': {...entry, 'format': 'coinbase', 'label': 'coinbase'},
          'history': entry,
        });
      });
      final selected = await UmbrelSources.load(
        origin,
        transport,
        Cancellation(),
      );
      expect(selected.localMempool, isFalse);
      final quote = await selected.quote(
        FakeTransport(
          (_) => jsonEncode({
            'data': {
              'currency': 'BTC',
              'rates': {'EUR': '80000'},
            },
          }),
        ),
        'EUR',
        Cancellation(),
        now,
      );
      expect(quote.provider, 'coinbase');
      expect(quote.value.perBitcoin, 80000);
    },
  );

  test(
    'an enabled public fallback never uses the accelerated local transport',
    () async {
      final backupId = 'c' * 24;
      final sources = await UmbrelSources.load(
        origin,
        FakeTransport(
          (_) => jsonEncode({
            'chain': entry,
            'price': entry,
            'history': entry,
            'localMempool': true,
            'backup': {...entry, 'label': 'mempool.space', 'id': backupId},
          }),
        ),
        Cancellation(),
      );
      expect(sources.localMempool, isTrue);
      final local = FakeTransport(
        (_) => throw const SourceFailure(FailureKind.connection),
      );
      final regular = FakeTransport(
        (uri) =>
            uri.path.endsWith('/block-height/0') ? mainnetGenesis : 'a' * 64,
      );
      final router = BlockchainRouter(
        sources.blockchain,
        regular,
        primaryTransport: local,
      );
      final result = await router.run(
        (api) => api.tipHash(),
        cancellation: Cancellation(),
      );
      expect(result.usedFallback, isTrue);
      expect(local.calls.map((uri) => uri.path), ['/api/$id/block-height/0']);
      expect(regular.calls.map((uri) => uri.path), [
        '/api/$backupId/block-height/0',
        '/api/$backupId/blocks/tip/hash',
      ]);
    },
  );

  test('blockchain and fiat requests use the same local origin and port', () async {
    expect(mempool.blockchain.candidates.map((e) => e.toString()), [
      'https://my-umbrel.local:18443/api/$id',
    ]);
    final transport = FakeTransport(
      (uri) => jsonEncode(
        uri.path.endsWith('/prices')
            ? {'time': seconds, 'USD': 95000, 'EUR': 81000}
            : {
                'prices': [
                  {'time': seconds, 'EUR': 80000},
                ],
              },
      ),
    );
    final quote = await mempool.quote(transport, 'EUR', Cancellation(), now);
    final history = await HistoricalPrices.fetch(
      transport,
      'EUR',
      now: now,
      primaryEndpoint: mempool.historyUri('EUR'),
    );
    expect(transport.calls.map((uri) => uri.toString()), [
      'https://my-umbrel.local:18443/api/$id/v1/prices?currency=EUR',
      'https://my-umbrel.local:18443/api/$id/v1/historical-price?currency=EUR',
    ]);
    expect(quote.value.perBitcoin, 81000);
    expect(quote.value.sourceUpdatedAt, now);
    expect(history.samples.single.price, 80000);
  });

  test('selected backups use the Umbrel relay for wallet, quote and missing history', () async {
    final backup = UmbrelSource.fromJson(origin, {
      ...entry,
      'id': '0' * 24,
      'label': 'mempool.space',
    });
    final configured = UmbrelSources(
      source,
      source,
      source,
      backup: backup,
      backfill: true,
      priceBackups: [backup],
    );
    expect(configured.blockchain.candidates, [source.api, backup.api]);
    final transport = FakeTransport((uri) {
      expect(uri.origin, origin.origin);
      if (uri.path.endsWith('/v1/prices')) {
        if (uri.path.contains(id)) {
          throw const SourceFailure(FailureKind.connection);
        }
        return jsonEncode({'time': seconds, 'EUR': 80000});
      }
      if (uri.path.endsWith('/v1/historical-price')) return '{"prices":[]}';
      expect(uri.path, '/api/$id/v1/ohlc');
      expect(uri.queryParameters['currency'], 'EUR');
      return jsonEncode({
        'error': <String>[],
        'result': {
          'XXBTZEUR': [
            [seconds - 8 * 86400, '255', '320', '250', '300', '280', '1', 10],
            [seconds, '999', '999', '999', '999', '999', '1', 1],
          ],
        },
      });
    });
    final result = await configured.quote(
      transport,
      'EUR',
      Cancellation(),
      now,
    );
    expect(result.usedFallback, isTrue);
    expect(result.provider, 'mempool.space');
    final prices = await HistoricalPrices.fetch(
      transport,
      'EUR',
      now: now,
      allowFallback: configured.backfill,
      primaryEndpoint: configured.historyUri('EUR'),
      backupEndpoint: configured.backfillUri,
    );
    expect(prices.samples.map((s) => s.price), containsAll([255, 300]));
    expect(
      transport.calls
          .where((u) => u.path.endsWith('/ohlc'))
          .map((u) => u.queryParameters['interval']),
      ['10080', '1440'],
    );
  });

  test(
    'missing, zero or stale local prices do not produce a valuation',
    () async {
      for (final row in [
        {'time': seconds, 'USD': 95000},
        {'time': seconds, 'EUR': 0},
        {'time': seconds - 7200, 'EUR': 81000},
        {'time': seconds + 600, 'EUR': 81000},
      ]) {
        final transport = FakeTransport((_) => jsonEncode(row));
        await expectLater(
          mempool.quote(transport, 'EUR', Cancellation(), now),
          throwsA(isA<SourceFailure>()),
        );
        expect(transport.calls, hasLength(1));
      }
    },
  );
}
