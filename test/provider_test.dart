import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  test(
      'mempool falls back to Blockstream and Blockstream to mempool only with consent',
      () async {
    for (final primary in [
      BlockchainSettings.defaultUrl,
      BlockchainSettings.blockstreamUrl
    ]) {
      final other = primary == BlockchainSettings.defaultUrl
          ? 'blockstream.info'
          : 'mempool.space';
      final transport = FakeTransport((_) => mainnetGenesis);
      final router = BlockchainRouter(
          BlockchainSettings(
            primary: ApiEndpoint.parse(primary),
            allowMempoolFallback: true,
          ),
          transport);
      final visited = <String>[];
      final result = await router.run((api) async {
        visited.add(api.endpoint.label);
        if (visited.length == 1) throw const SourceFailure(FailureKind.timeout);
        return 7;
      }, cancellation: Cancellation());
      expect(visited, [Uri.parse(primary).host, other]);
      expect(result.value, 7);
      expect(result.usedFallback, isTrue);
      expect(BlockchainSettings(primary: ApiEndpoint.parse(primary)).candidates,
          hasLength(1));
    }
  });

  test('does not contact public fallback without opt-in', () async {
    final transport = FakeTransport(
      (_) => throw const SourceFailure(FailureKind.connection),
    );
    final router = BlockchainRouter(
      BlockchainSettings(
        primary: ApiEndpoint.parse('https://node.example/api'),
      ),
      transport,
    );
    await expectLater(
      router.run((_) async => 1, cancellation: Cancellation()),
      throwsA(isA<AllProvidersFailed>()),
    );
    expect(transport.calls.map((u) => u.host).toSet(), {'node.example'});
  });

  test(
    'fallback restarts the full operation and reports primary failure',
    () async {
      final transport = FakeTransport((_) => mainnetGenesis);
      final visited = <String>[];
      final router = BlockchainRouter(
        BlockchainSettings(
          primary: ApiEndpoint.parse('https://node.example/api'),
          allowMempoolFallback: true,
        ),
        transport,
      );
      final result = await router.run((api) async {
        visited.add(api.endpoint.label);
        if (api.endpoint.label == 'node.example') {
          throw const SourceFailure(FailureKind.timeout);
        }
        return 42;
      }, cancellation: Cancellation());
      expect(visited, ['node.example', 'mempool.space']);
      expect(result.value, 42);
      expect(result.usedFallback, isTrue);
      expect(result.previousFailures.single.failure.kind, FailureKind.timeout);
    },
  );

  test('wrong chain is never queried for address data', () async {
    final transport = FakeTransport((_) => 'wrong-genesis');
    final router = BlockchainRouter(BlockchainSettings.defaults(), transport);
    var called = false;
    await expectLater(
      router.run((_) async {
        called = true;
      }, cancellation: Cancellation()),
      throwsA(isA<AllProvidersFailed>()),
    );
    expect(called, isFalse);
  });

  test('cancellation never activates fallback', () async {
    final transport = FakeTransport((_) => mainnetGenesis);
    final cancellation = Cancellation()..cancel();
    final router = BlockchainRouter(BlockchainSettings.defaults(), transport);
    await expectLater(
      router.run((_) async => 1, cancellation: cancellation),
      throwsA(
        isA<SourceFailure>().having(
          (e) => e.kind,
          'kind',
          FailureKind.cancelled,
        ),
      ),
    );
    expect(transport.calls, isEmpty);
  });

  test('defaults restore endpoint and enable fallback', () {
    final settings = BlockchainSettings(
      primary: ApiEndpoint.parse('https://node.example/api'),
      allowMempoolFallback: true,
    ).restoreDefault();
    expect(settings.primary.toString(), BlockchainSettings.defaultUrl);
    expect(settings.allowMempoolFallback, isTrue);
    expect(settings.candidates, hasLength(2));
  });

  test('rejects endpoint credentials and public plaintext HTTP', () {
    for (final url in [
      'https://user:password@node.example/api',
      'http://example.com/api',
      'https://example.com/api?key=secret',
      'file:///tmp/key',
    ]) {
      expect(() => ApiEndpoint.parse(url), throwsFormatException);
    }
    expect(
      () => ApiEndpoint.parse('http://192.168.1.2/api'),
      throwsFormatException,
    );
    expect(
      ApiEndpoint.parse('http://192.168.1.2/api', allowInsecureLan: true).label,
      '192.168.1.2',
    );
  });
}
