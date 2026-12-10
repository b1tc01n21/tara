import 'dart:js_interop';

import 'package:tara_wallet/tara_wallet.dart';
import 'package:web/web.dart';

@JS('self')
external DedicatedWorkerGlobalScope get _worker;

void main() {
  WatchKey? key;
  _worker.onmessage = ((MessageEvent event) {
    try {
      final [String xpub, String kind, int branch, int start, int count] =
          event.data.dartify() as List;
      if (count < 1 || count > ElectrumClient.batchSize) {
        throw StateError('invalid_count');
      }
      if (key?.canonicalXpub != xpub) key = WatchKey.parse(xpub);
      final variant = key!.derivations.firstWhere(
        (item) => item.kind.name == kind,
      );
      _worker.postMessage(
        [
          for (var i = start; i < start + count; i++)
            variant.address(branch: branch, index: i),
        ].jsify(),
      );
    } catch (_) {
      _worker.postMessage(null);
    }
  }).toJS;
}
