import 'dart:async';

import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';

void main() {
  Matcher getCancelled() => throwsA(isA<SourceFailure>()
      .having((e) => e.kind, 'kind', FailureKind.cancelled));

  test('completed requests keep their values after later cancellation',
      () async {
    final token = Cancellation();
    final results = <Future<int>>[];
    for (var i = 0; i < 1000; i++) {
      final result = token.bind(Future.value(i));
      expect(await result, i);
      results.add(result);
    }
    token.cancel();
    expect(await Future.wait(results), List.generate(1000, (i) => i));
  });

  test('cancel settles all waits and observes late success and error',
      () async {
    final token = Cancellation();
    final success = Completer<int>();
    final failure = Completer<int>();
    final waits = [
      expectLater(token.bind(success.future), getCancelled()),
      expectLater(token.bind(failure.future), getCancelled()),
    ];
    token.cancel();
    token.cancel();
    await Future.wait(waits);
    success.complete(42);
    failure.completeError(StateError('late'));
    await Future<void>.delayed(Duration.zero);
  });

  test('an already cancelled token still observes errors from supplied work',
      () async {
    final token = Cancellation()..cancel();
    await expectLater(
        token.bind(Future<int>.error(StateError('late'))), getCancelled());
  });

  test('one failed request does not cancel another bound request', () async {
    final token = Cancellation();
    final later = Completer<int>();
    final success = token.bind(later.future);
    await expectLater(
        token.bind(Future<int>.error(StateError('failed'))), throwsStateError);
    later.complete(42);
    expect(await success, 42);
    token.cancel();
  });
}
