import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';

class Fake {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

class Headers extends Fake implements HttpHeaders {
  Headers([this.retryAfter]);
  final String? retryAfter;
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  String? value(String name) =>
      name == HttpHeaders.retryAfterHeader ? retryAfter : null;
}

class Response extends Stream<List<int>> implements HttpClientResponse {
  Response(this.statusCode, [String? retryAfter])
      : headers = Headers(retryAfter);
  @override
  final int statusCode;
  @override
  final HttpHeaders headers;
  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      Stream.value(utf8.encode('ok')).listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Request extends Fake implements HttpClientRequest {
  Request(this.response);
  final Response response;
  @override
  bool followRedirects = false;
  @override
  HttpHeaders get headers => Headers();
  @override
  Future<HttpClientResponse> close() async => response;
}

class DelayedResponse extends Response {
  DelayedResponse(this.ready) : super(200);
  final Future<void> ready;
  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      Stream.fromFuture(ready.then((_) => utf8.encode('ok'))).listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);
}

class Client extends Fake implements HttpClient {
  Client(this.reply, {this.onClose});
  final Response Function(Uri) reply;
  final void Function()? onClose;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> getUrl(Uri uri) async => Request(reply(uri));
  @override
  void close({bool force = false}) => onClose?.call();
}

void main() {
  final uri = Uri.parse('https://node.example/api/block-height/0');
  HttpReadTransport transport() => HttpReadTransport(
      minimumInterval: Duration.zero,
      transientRetryDelay: const Duration(milliseconds: 1),
      rateLimitDelay: const Duration(milliseconds: 10));

  test('cancel a stalled response releases its provider queue immediately',
      () async {
    final ready = Completer<void>();
    final entered = Completer<void>();
    var calls = 0;
    var closes = 0;
    await HttpOverrides.runZoned(() async {
      final t = transport();
      final token = Cancellation();
      final run = t.get(uri, cancellation: token);
      final failed = expectLater(
          run,
          throwsA(isA<SourceFailure>()
              .having((e) => e.kind, 'kind', FailureKind.cancelled)));
      await entered.future;
      // Let getUrl/close reach the body stream before cancelling it.
      await Future<void>.delayed(Duration.zero);
      final queued = t.get(uri);
      token.cancel();
      await failed.timeout(const Duration(seconds: 1));
      expect(await queued.timeout(const Duration(seconds: 1)), 'ok');
      expect(closes, 1);
      // A late error from the old request is still observed.
      ready.completeError(const SocketException('late'));
      await Future<void>.delayed(Duration.zero);
      t.close();
    },
        createHttpClient: (_) => Client((_) {
              calls++;
              if (calls == 1) {
                entered.complete();
                return DelayedResponse(ready.future);
              }
              return Response(200);
            }, onClose: () => closes++));
    expect(calls, 2);
  });

  test('a queued cancelled request does not wait for or cancel another wallet',
      () async {
    final ready = Completer<void>();
    var calls = 0;
    await HttpOverrides.runZoned(() async {
      final t = transport();
      final first = t.get(uri);
      final token = Cancellation();
      final second = t.get(uri, cancellation: token);
      final failed = expectLater(
          second,
          throwsA(isA<SourceFailure>()
              .having((e) => e.kind, 'kind', FailureKind.cancelled)));
      token.cancel();
      await failed.timeout(const Duration(seconds: 1));
      ready.complete();
      expect(await first, 'ok');
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      t.close();
    },
        createHttpClient: (_) => Client((_) {
              calls++;
              return DelayedResponse(ready.future);
            }));
  });

  test('temporary failures retry the same GET without restarting discovery',
      () async {
    for (final failure in [503, 502, 408]) {
      final calls = <Uri>[];
      await HttpOverrides.runZoned(() async {
        final t = transport();
        expect(await t.get(uri), 'ok');
        t.close();
      },
          createHttpClient: (_) => Client((url) {
                calls.add(url);
                return Response(calls.length == 1 ? failure : 200);
              }));
      expect(calls, [uri, uri]);
    }
  });

  test('persistent connection failure stops after bounded retries', () async {
    var calls = 0;
    await HttpOverrides.runZoned(() async {
      final t = transport();
      await expectLater(
          t.get(uri),
          throwsA(isA<SourceFailure>()
              .having((e) => e.kind, 'kind', FailureKind.connection)));
      t.close();
    },
        createHttpClient: (_) => Client((_) {
              calls++;
              throw const SocketException('offline');
            }));
    expect(calls, 3);
  });

  test('a stalled quote source does not delay a different blockchain provider',
      () async {
    final ready = Completer<void>();
    await HttpOverrides.runZoned(() async {
      final t = transport();
      final quote = t.get(Uri.parse('https://quotes.example/rates'));
      try {
        expect(await t.get(uri).timeout(const Duration(seconds: 1)), 'ok');
      } finally {
        ready.complete();
      }
      expect(await quote, 'ok');
      t.close();
    },
        createHttpClient: (_) => Client((url) => url.host == 'quotes.example'
            ? DelayedResponse(ready.future)
            : Response(200)));
  });

  test('successful address requests reuse the client until its owner closes it',
      () async {
    var clients = 0;
    var closes = 0;
    await HttpOverrides.runZoned(() async {
      final t = transport();
      expect(await t.get(uri), 'ok');
      expect(await t.get(uri.replace(path: '/api/address/second')), 'ok');
      expect(clients, 1);
      expect(closes, 0);
      t.close();
      expect(closes, 1);
      await expectLater(
          t.get(uri),
          throwsA(isA<SourceFailure>()
              .having((error) => error.kind, 'kind', FailureKind.cancelled)));
      expect(clients, 1);
    }, createHttpClient: (_) {
      clients++;
      return Client((_) => Response(200), onClose: () => closes++);
    });
  });

  test('a failed connection is discarded before a later request', () async {
    var clients = 0;
    var closes = 0;
    await HttpOverrides.runZoned(() async {
      final t = transport();
      await expectLater(t.get(uri), throwsA(isA<SourceFailure>()));
      expect(closes, 1);
      expect(await t.get(uri), 'ok');
      expect(clients, 2);
      t.close();
      expect(closes, 2);
    }, createHttpClient: (_) {
      final number = ++clients;
      return Client((_) => Response(number == 1 ? 403 : 200),
          onClose: () => closes++);
    });
  });

  test('429 retries the same request and succeeds without restarting a scan',
      () async {
    final calls = <Uri>[];
    await HttpOverrides.runZoned(() async {
      expect(await transport().get(uri), 'ok');
    },
        createHttpClient: (_) => Client((url) {
              calls.add(url);
              return Response(calls.length == 1 ? 429 : 200);
            }));
    expect(calls, [uri, uri]);
  });

  test('persistent 429 stops after two retries', () async {
    var calls = 0;
    await HttpOverrides.runZoned(() async {
      await expectLater(
          transport().get(uri),
          throwsA(
              isA<SourceFailure>().having((e) => e.statusCode, 'HTTP', 429)));
    },
        createHttpClient: (_) => Client((_) {
              calls++;
              return Response(429);
            }));
    expect(calls, 3);
  });

  test('short Retry-After is waited out before the successful retry', () async {
    final times = <DateTime>[];
    await HttpOverrides.runZoned(() async {
      expect(await transport().get(uri), 'ok');
    },
        createHttpClient: (_) => Client((_) {
              times.add(DateTime.now());
              return Response(times.length == 1 ? 429 : 200, '1');
            }));
    expect(times.last.difference(times.first),
        greaterThanOrEqualTo(const Duration(seconds: 1)));
  });

  for (final retryAfter in [
    '3600',
    HttpDate.format(DateTime.now().add(const Duration(hours: 1)))
  ]) {
    test('long Retry-After prevents a new request: $retryAfter', () async {
      var calls = 0;
      await HttpOverrides.runZoned(() async {
        final t = transport();
        for (var refresh = 0; refresh < 2; refresh++) {
          await expectLater(t.get(uri), throwsA(isA<SourceFailure>()));
        }
      },
          createHttpClient: (_) => Client((_) {
                calls++;
                return Response(429, retryAfter);
              }));
      expect(calls, 1);
    });
  }

  test('cancel during cooldown prevents retry and clears the queue', () async {
    var calls = 0;
    final token = Cancellation();
    await HttpOverrides.runZoned(() async {
      final t = transport();
      await expectLater(
          t.get(uri, cancellation: token),
          throwsA(isA<SourceFailure>()
              .having((e) => e.kind, 'kind', FailureKind.cancelled)));
      expect(await t.get(Uri.parse('https://other.example/api')), 'ok');
    },
        createHttpClient: (_) => Client((url) {
              calls++;
              if (url.host == uri.host) {
                scheduleMicrotask(token.cancel);
                return Response(429);
              }
              return Response(200);
            }));
    expect(calls, 2);
  });

  test('other HTTP errors are not retried', () async {
    var calls = 0;
    await HttpOverrides.runZoned(() async {
      await expectLater(transport().get(uri), throwsA(isA<SourceFailure>()));
    },
        createHttpClient: (_) => Client((_) {
              calls++;
              return Response(403);
            }));
    expect(calls, 1);
  });
}
