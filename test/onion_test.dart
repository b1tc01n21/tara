import 'package:test/test.dart';
import 'package:tara_wallet/tara_wallet.dart';

const onion = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaam2dqd.onion';
void main() {
  test('v3 checksums, schemes and automatic defaults', () {
    expect(validOnionHost(onion), isTrue);
    expect(isOnionHost('${onion.toUpperCase()}.'), isTrue);
    expect(
        () => ApiEndpoint.parse('https://$onion./api'), throwsFormatException);
    expect(validOnionHost('b${onion.substring(1)}'), isFalse);
    expect(ElectrumEndpoint.parse(onion).toString(), 'tcp://$onion:50001');
    expect(ElectrumEndpoint.parse('$onion:1234').uri.port, 1234);
    expect(ApiEndpoint.parse('$onion/api').toString(), 'http://$onion/api');
    expect(() => ElectrumEndpoint.parse('tcp://bad.onion:50001'),
        throwsFormatException);
    expect(
        () => ApiEndpoint.parse('http://bad.onion/api'), throwsFormatException);
    expect(
        () => ApiEndpoint.parse('http://example.com'), throwsFormatException);
  });
  test('onion Esplora never enables public fallback', () {
    final settings = BlockchainSettings(
        primary: ApiEndpoint.parse('$onion/api'), allowMempoolFallback: true);
    expect(settings.candidates, hasLength(1));
  });
  test('default transports fail closed without a Tor connector', () async {
    final transport = HttpReadTransport(maxTransientRetries: 0);
    addTearDown(transport.close);
    await expectLater(transport.get(Uri.parse('http://$onion/')),
        throwsA(isA<SourceFailure>()));
    final rpc = ElectrumClient(ElectrumEndpoint.parse(onion), maxRetries: 0);
    addTearDown(rpc.close);
    await expectLater(
        rpc.batch([const ElectrumCall('server.features')], Cancellation()),
        throwsA(isA<SourceFailure>()));
  });
  test('onion Electrum failure never calls a public fallback', () async {
    final targets = <String>[];
    final sync = ElectrumSync(ElectrumEndpoint.parse(onion),
        allowFallback: true, factory: (endpoint) {
      targets.add(endpoint.uri.host);
      return _FailureRpc();
    });
    // Validation reaches the configured provider with a public fixture key.
    final key = WatchKey.parse(
        'xpub6BgBgsespWvERF3LHQu6CnqdvfEvtMcQjYrcRzx53QJjSxarj2afYWcLteoGVky7D3UKDP9QyrLprQ3VCECoY49yfdDEHGCtMMj92pReUsQ',
        kind: AddressKind.taproot);
    await expectLater(
        sync.refresh(keys: [key], cancellation: Cancellation(), gapLimit: 1),
        throwsA(isA<AllProvidersFailed>()));
    expect(targets, [onion]);
  });
}

class _FailureRpc implements ElectrumRpc {
  @override
  Future<List<Object?>> batch(
          List<ElectrumCall> calls, Cancellation cancellation) async =>
      throw const SourceFailure(FailureKind.connection);
  @override
  void close() {}
}
