import 'dart:async';

import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  test('shared lifecycle fixture supplies a complete Esplora address response',
      () async {
    final network = GatedChain();
    final key = WatchKey.parse(accountXpub, kind: AddressKind.taproot);
    final firstAddressFinished = Completer<void>();
    final cancellation = Cancellation();
    final sync = AccountSync(BlockchainRouter(
      BlockchainSettings(
          primary: ApiEndpoint.parse(BlockchainSettings.defaultUrl)),
      network,
    ));
    final run = sync.refresh(
        keys: [key],
        gapLimit: 1,
        cancellation: cancellation,
        onProgress: (progress) {
          if (progress.checked == 1) firstAddressFinished.complete();
        });
    await network.entered.future;
    cancellation.pause();
    network.release.complete();
    await firstAddressFinished.future;
    expect(network.addressReads, 1);
    expect(cancellation.isPaused, isTrue);
    cancellation.resume();
    final result = await run;
    expect(network.genesisReads, 1);
    expect(network.addressReads, 2);
    expect(result.value.addresses, hasLength(2));
    expect(result.value.confirmedSats, 0);
    expect(result.previousFailures, isEmpty);
  });

  test(
      'a shared fixture validates two concurrent scans without partial results',
      () async {
    final network = GatedChain();
    final key = WatchKey.parse(accountXpub, kind: AddressKind.taproot);
    Future<ProviderResult<AccountSnapshot>> run() =>
        AccountSync(BlockchainRouter(
          BlockchainSettings(
              primary: ApiEndpoint.parse(BlockchainSettings.defaultUrl)),
          network,
        )).refresh(keys: [key], gapLimit: 1, cancellation: Cancellation());
    final first = run();
    final second = run();
    await network.entered.future;
    network.release.complete();
    final results = await Future.wait([first, second]);
    expect(network.genesisReads, 2);
    expect(network.addressReads, 4);
    for (final result in results) {
      expect(result.previousFailures, isEmpty);
      expect(result.value.addresses, hasLength(2));
      expect(result.value.confirmedSats, 0);
    }
  });
}
