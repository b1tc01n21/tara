import 'dart:async';
import 'dart:js_interop';

import 'package:tara_wallet/tara_wallet.dart';
import 'package:web/web.dart' as web;

// Keep only locally derived public addresses while their unlocked key is live.
final _addresses = Expando<Map<(int, int), String>>();

Future<T> withScanDerivation<T>(
  Cancellation cancellation,
  Future<T> Function(AddressBatch?) scan,
) async {
  web.Worker? worker;
  Completer<List<String>>? pending;
  var workerUnavailable = false;
  void failed(web.Event _) {
    pending?.completeError(StateError('address_worker_unavailable'));
    pending = null;
  }

  Future<List<String>> inWorker(
    WatchKey key,
    int branch,
    int start,
    int count,
  ) async {
    final reply = Completer<List<String>>();
    pending = reply;
    try {
      if (worker == null) {
        final instance = web.Worker('address-worker-fast.js'.toJS);
        worker = instance;
        instance.onerror = failed.toJS;
        instance.onmessageerror = failed.toJS;
        instance.onmessage = ((web.MessageEvent event) {
          final result = event.data.dartify();
          if (result is List && result.every((item) => item is String)) {
            pending?.complete(result.cast<String>());
            pending = null;
          } else {
            failed(event);
          }
        }).toJS;
      }
      worker!.postMessage(
        [key.canonicalXpub, key.kind.name, branch, start, count].jsify(),
      );
      return await cancellation
          .bind(reply.future)
          .timeout(const Duration(minutes: 2));
    } finally {
      pending = null;
    }
  }

  Future<List<String>> derive(
    WatchKey key,
    int branch,
    int start,
    int count,
  ) async {
    await cancellation.waitIfPaused();
    final cache = _addresses[key] ??= {};
    final cached = [
      for (var i = start; i < start + count; i++) cache[(branch, i)],
    ];
    if (!cached.contains(null)) return cached.cast<String>();
    if (!workerUnavailable) {
      try {
        final values = await inWorker(key, branch, start, count);
        if (values.length != count) {
          throw StateError('invalid_derivation_batch');
        }
        for (var i = 0; i < count && cache.length < 2048; i++) {
          cache[(branch, start + i)] = values[i];
        }
        return values;
      } catch (_) {
        cancellation.check();
        worker?.terminate();
        worker = null;
        workerUnavailable = true;
      }
    }
    // A browser may disable workers. Yield between individual derivations.
    final values = <String>[];
    for (var i = start; i < start + count; i++) {
      await Future<void>.delayed(Duration.zero);
      await cancellation.waitIfPaused();
      values.add(key.address(branch: branch, index: i));
    }
    return values;
  }

  try {
    return await scan(derive);
  } finally {
    worker?.terminate();
  }
}
