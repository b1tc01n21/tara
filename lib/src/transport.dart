import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'endpoint.dart';

enum FailureKind {
  connection,
  timeout,
  http,
  redirect,
  malformed,
  wrongNetwork,
  incompleteHistory,
  chainChanged,
  cancelled,
}

class SourceFailure implements Exception {
  const SourceFailure(this.kind, {this.statusCode, this.retryAfter});
  final FailureKind kind;
  final int? statusCode;
  final Duration? retryAfter;
  @override
  String toString() => 'SourceFailure(${kind.name}, $statusCode)';
}

class Cancellation {
  bool _cancelled = false;
  final Completer<void> _cancelSignal = Completer<void>();
  final _listeners = <void Function()>{};
  Future<void> get whenCancelled => _cancelSignal.future;

  /// Observe both outcomes even if cancellation wins, so a late network error
  /// cannot escape as an unhandled asynchronous error.
  Future<T> bind<T>(Future<T> work) {
    final result = Completer<T>();
    void cancelled() {
      if (!result.isCompleted) {
        result.completeError(const SourceFailure(FailureKind.cancelled));
      }
    }

    // A Future.any listener on whenCancelled cannot be removed. It retains the
    // completed result (including raw transaction replies) for the whole scan.
    // Detach this listener as soon as either side finishes instead.
    if (_cancelled) {
      cancelled();
    } else {
      _listeners.add(cancelled);
    }
    work.then((value) {
      _listeners.remove(cancelled);
      if (!result.isCompleted) result.complete(value);
    }, onError: (Object error, StackTrace stack) {
      _listeners.remove(cancelled);
      if (!result.isCompleted) result.completeError(error, stack);
    });
    return result.future;
  }

  Completer<void>? _pause;
  bool get isPaused => _pause != null;
  void pause() {
    if (!_cancelled) _pause ??= Completer<void>();
  }

  void resume() {
    _pause?.complete();
    _pause = null;
  }

  Future<void> waitIfPaused() async {
    while (_pause != null && !_cancelled) {
      await _pause!.future;
    }
    check();
  }

  void cancel() {
    _cancelled = true;
    if (!_cancelSignal.isCompleted) _cancelSignal.complete();
    final listeners = _listeners.toList();
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
    resume();
  }

  void check() {
    if (_cancelled) throw const SourceFailure(FailureKind.cancelled);
  }
}

abstract interface class ReadTransport {
  Future<String> get(Uri uri, {Cancellation? cancellation});
}

/// GET-only: no signing, transaction creation or broadcasting surface.
/// Never follows redirects or includes endpoint credentials, keys or addresses
/// in thrown errors. The caller localizes error codes for the user interface.
class HttpReadTransport implements ReadTransport {
  HttpReadTransport({
    this.configureClient,
    this.timeout = const Duration(seconds: 15),
    this.minimumInterval = defaultMinimumInterval,
    this.rateLimitDelay = const Duration(seconds: 30),
    this.maxRateLimitRetries = 2,
    this.maxTransientRetries = 2,
    this.transientRetryDelay = const Duration(seconds: 1),
    this.maxBytes = 8 * 1024 * 1024,
  });

  static const defaultMinimumInterval = Duration(milliseconds: 250);
  final void Function(HttpClient, Uri)? configureClient;
  final Duration timeout;
  final Duration minimumInterval;
  final Duration rateLimitDelay;
  final int maxRateLimitRetries;
  final int maxTransientRetries;
  final Duration transientRetryDelay;
  final int maxBytes;
  final Map<String, DateTime> _lastRequest = {};
  final Map<String, DateTime> _blockedUntil = {};
  final Map<String, Duration> _adaptiveInterval = {};
  final Map<String, Future<void>> _queues = {};
  final Map<String, HttpClient> _clients = {};
  bool _closed = false;

  /// Retain TLS connections across address requests; release them with the owner.
  void close() {
    _closed = true;
    for (final client in _clients.values) {
      client.close(force: true);
    }
    _clients.clear();
  }

  void _check(Cancellation? cancellation) {
    if (_closed) throw const SourceFailure(FailureKind.cancelled);
    cancellation?.check();
  }

  /// Requests sharing a server budget also share its queue and cooldown.
  String requestGroup(Uri uri) => uri.origin;

  @override
  Future<String> get(Uri uri, {Cancellation? cancellation}) {
    // Rate limits are per origin. A slow exchange-rate feed must not hold up
    // blockchain discovery, and a failed feed must not close its connections.
    final previous = _queues[requestGroup(uri)] ?? Future<void>.value();
    final result = previous.then((_) => _withRetries(uri, cancellation));
    _queues[requestGroup(uri)] =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return cancellation?.bind(result) ?? result;
  }

  Future<void> _wait(Duration duration, Cancellation? cancellation) async {
    final until = DateTime.now().add(duration);
    while (true) {
      _check(cancellation);
      final remaining = until.difference(DateTime.now());
      if (remaining <= Duration.zero) return;
      await Future<void>.delayed(remaining > const Duration(milliseconds: 100)
          ? const Duration(milliseconds: 100)
          : remaining);
    }
  }

  Future<String> _withRetries(Uri uri, Cancellation? cancellation) async {
    var rateAttempts = 0;
    var transientAttempts = 0;
    while (true) {
      await cancellation?.waitIfPaused();
      _check(cancellation);
      final blocked = _blockedUntil[requestGroup(uri)];
      if (blocked != null) {
        final remaining = blocked.difference(DateTime.now());
        // Long server cooldowns are reported rather than keeping the UI busy
        // indefinitely. Subsequent refreshes still respect the same cooldown.
        if (remaining > const Duration(minutes: 2)) {
          throw SourceFailure(FailureKind.http,
              statusCode: 429, retryAfter: remaining);
        }
        await _wait(remaining, cancellation);
      }
      try {
        return await _perform(uri, cancellation);
      } on SourceFailure catch (error) {
        if (error.statusCode != 429) {
          final temporary = error.kind == FailureKind.connection ||
              error.kind == FailureKind.timeout ||
              (error.kind == FailureKind.http &&
                  const [408, 500, 502, 503, 504].contains(error.statusCode));
          if (!temporary || transientAttempts >= maxTransientRetries) rethrow;
          final backoff = transientRetryDelay * (1 << transientAttempts++);
          final delay = error.retryAfter != null && error.retryAfter! > backoff
              ? error.retryAfter!
              : backoff;
          if (error.retryAfter != null) {
            _blockedUntil[requestGroup(uri)] = DateTime.now().add(delay);
          }
          if (delay > const Duration(minutes: 2)) rethrow;
          await _wait(delay, cancellation);
          continue;
        }
        final previousInterval =
            _adaptiveInterval[requestGroup(uri)] ?? minimumInterval;
        final ceiling = minimumInterval > const Duration(seconds: 5)
            ? minimumInterval
            : const Duration(seconds: 5);
        final slower = previousInterval * 2;
        _adaptiveInterval[requestGroup(uri)] =
            slower < const Duration(seconds: 1)
                ? const Duration(seconds: 1)
                : slower > ceiling
                    ? ceiling
                    : slower;
        final backoff = rateLimitDelay * (1 << rateAttempts);
        final delay = error.retryAfter != null && error.retryAfter! > backoff
            ? error.retryAfter!
            : backoff;
        _blockedUntil[requestGroup(uri)] = DateTime.now().add(delay);
        if (rateAttempts++ >= maxRateLimitRetries) rethrow;
      }
    }
  }

  static Duration? _retryAfter(String? value) {
    if (value == null) return null;
    final seconds = int.tryParse(value);
    if (seconds != null) {
      return seconds >= 0 ? Duration(seconds: seconds) : null;
    }
    try {
      final duration = HttpDate.parse(value).difference(DateTime.now());
      return duration > Duration.zero ? duration : Duration.zero;
    } on FormatException {
      return null;
    }
  }

  Future<String> _perform(Uri uri, Cancellation? cancellation) async {
    _check(cancellation);
    final last = _lastRequest[requestGroup(uri)];
    if (last != null) {
      final wait = (_adaptiveInterval[requestGroup(uri)] ?? minimumInterval) -
          DateTime.now().difference(last);
      if (wait > Duration.zero) await _wait(wait, cancellation);
    }
    _check(cancellation);
    await cancellation?.waitIfPaused();
    _lastRequest[requestGroup(uri)] = DateTime.now();
    return requestOnce(uri, cancellation);
  }

  /// Performs a single bounded request after the per-origin scheduling checks.
  Future<String> requestOnce(Uri uri, Cancellation? cancellation) async {
    if (isOnionHost(uri.host) && configureClient == null) {
      throw const SourceFailure(FailureKind.connection);
    }
    final client = _clients.putIfAbsent(uri.origin, () {
      final client = HttpClient()..connectionTimeout = timeout;
      configureClient?.call(client, uri);
      return client;
    });
    var reusable = false;
    try {
      final work = (() async {
        final request = await client.getUrl(uri);
        _check(cancellation);
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.acceptHeader,
          'application/json, text/plain',
        );
        request.headers.set(HttpHeaders.userAgentHeader, 'TARA-Wallet/0.1');
        final response = await request.close();
        if (response.statusCode >= 300 && response.statusCode < 400) {
          throw const SourceFailure(FailureKind.redirect);
        }
        if (response.statusCode != 200) {
          throw SourceFailure(
            FailureKind.http,
            statusCode: response.statusCode,
            retryAfter: _retryAfter(
                response.headers.value(HttpHeaders.retryAfterHeader)),
          );
        }
        final bytes = <int>[];
        await for (final chunk in response) {
          _check(cancellation);
          if (bytes.length + chunk.length > maxBytes) {
            throw const SourceFailure(FailureKind.malformed);
          }
          bytes.addAll(chunk);
        }
        _check(cancellation);
        return utf8.decode(bytes);
      })()
          .timeout(
              isOnionHost(uri.host) ? const Duration(seconds: 60) : timeout);
      final result = await (cancellation?.bind(work) ?? work);
      reusable = true;
      return result;
    } on SourceFailure {
      rethrow;
    } on TimeoutException {
      throw const SourceFailure(FailureKind.timeout);
    } on FormatException {
      throw const SourceFailure(FailureKind.malformed);
    } on IOException {
      throw const SourceFailure(FailureKind.connection);
    } finally {
      if (!reusable) {
        client.close(force: true);
        if (identical(_clients[uri.origin], client)) {
          _clients.remove(uri.origin);
        }
      }
    }
  }
}

Map<String, dynamic> jsonObject(String raw) {
  try {
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic>) {
      throw const FormatException();
    }
    return value;
  } on FormatException {
    throw const SourceFailure(FailureKind.malformed);
  }
}

int integer(Object? value, {bool signed = false}) {
  if (value is! int || (!signed && value < 0)) {
    throw const SourceFailure(FailureKind.malformed);
  }
  return value;
}
