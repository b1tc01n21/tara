import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'endpoint.dart';
import 'esplora.dart';
import 'transport.dart';

class ElectrumCall {
  const ElectrumCall(this.method, [this.params = const []]);
  final String method;
  final List<Object> params;
}

abstract interface class ElectrumRpc {
  Future<List<Object?>> batch(
      List<ElectrumCall> calls, Cancellation cancellation);
  void close();
}

typedef ElectrumFactory = ElectrumRpc Function(ElectrumEndpoint endpoint);

/// Narrow injectable byte stream; production always checks the TLS certificate.
abstract interface class ElectrumWire {
  Stream<List<int>> get bytes;
  void send(List<int> bytes);
  void close();
}

class SocketElectrumWire implements ElectrumWire {
  SocketElectrumWire(this.socket);
  final Socket socket;
  @override
  Stream<List<int>> get bytes => socket;
  @override
  void send(List<int> bytes) => socket.add(bytes);
  @override
  void close() => socket.destroy();
}

/// Pipelined individual JSON-RPC messages, compatible even with servers that
/// disable JSON-array batches. No broadcast method or private keys are accepted.
class ElectrumClient implements ElectrumRpc {
  ElectrumClient(
    this.endpoint, {
    this.timeout = const Duration(seconds: 20),
    this.retryDelay = const Duration(seconds: 1),
    this.maxRetries = 2,
    Future<ElectrumWire> Function(ElectrumEndpoint)? connect,
  }) : _connect = connect ?? _open;

  final ElectrumEndpoint endpoint;
  final Duration timeout;
  final Duration retryDelay;
  final int maxRetries;
  final Future<ElectrumWire> Function(ElectrumEndpoint) _connect;
  static const batchSize = 20;
  static const maxLineBytes = 8 * 1024 * 1024;
  static const _methods = {
    'server.version',
    'server.features',
    'blockchain.headers.subscribe',
    'blockchain.block.header',
    'blockchain.scripthash.get_history',
    'blockchain.scripthash.get_balance',
    'blockchain.transaction.get',
  };
  ElectrumWire? _wire;
  StreamSubscription<List<int>>? _subscription;
  final _pending = <int, Completer<Object?>>{};
  final _buffer = BytesBuilder(copy: false);
  int _nextId = 0;
  int _received = 0;
  bool _closed = false;
  bool _busy = false;
  SourceFailure? _failure;

  static Future<ElectrumWire> _open(ElectrumEndpoint endpoint) async {
    final uri = endpoint.uri;
    if (isOnionHost(uri.host)) {
      throw const SourceFailure(FailureKind.connection);
    }
    final socket = endpoint.secure
        ? await SecureSocket.connect(uri.host, uri.port,
            timeout: const Duration(seconds: 15))
        : await Socket.connect(uri.host, uri.port,
            timeout: const Duration(seconds: 15));
    socket.setOption(SocketOption.tcpNoDelay, true);
    return SocketElectrumWire(socket);
  }

  Future<T> _interruptible<T>(Future<T> work, Cancellation cancellation) =>
      cancellation.bind(work.timeout(timeout,
          onTimeout: () => throw const SourceFailure(FailureKind.timeout)));

  Future<void> _ensureConnected(Cancellation cancellation) async {
    if (_wire != null) return;
    var accepted = true;
    try {
      final opening = _connect(endpoint).then((wire) {
        if (!accepted || _closed) {
          wire.close();
          throw const SourceFailure(FailureKind.cancelled);
        }
        return wire;
      });
      _wire = await _interruptible(opening, cancellation);
    } finally {
      accepted = false;
    }
    _failure = null;
    _subscription = _wire!.bytes.listen(_receive,
        onError: (Object _) =>
            _disconnect(const SourceFailure(FailureKind.connection)),
        onDone: () => _disconnect(const SourceFailure(FailureKind.connection)));
    final version = (await _roundTrip([
      const ElectrumCall('server.version', ['TARA Wallet', '1.4']),
    ], cancellation))
        .single;
    if (version is! List ||
        version.length != 2 ||
        version[1] is! String ||
        !RegExp(r'^1\.4(?:\.[0-9]+)*$').hasMatch(version[1] as String)) {
      throw const SourceFailure(FailureKind.malformed);
    }
    final features = object((await _roundTrip([
      const ElectrumCall('server.features'),
    ], cancellation))
        .single);
    if (features['genesis_hash'] != mainnetGenesis) {
      throw const SourceFailure(FailureKind.wrongNetwork);
    }
    if (features['hash_function'] != null &&
        features['hash_function'] != 'sha256') {
      throw const SourceFailure(FailureKind.malformed);
    }
  }

  void _receive(List<int> bytes) {
    try {
      _received += bytes.length;
      if (_received > 32 * 1024 * 1024) {
        throw const SourceFailure(FailureKind.malformed);
      }
      // Bound incomplete frames before decoding; a missing newline cannot grow
      // memory indefinitely. Parse coalesced and fragmented frames equally.
      var start = 0;
      while (start < bytes.length) {
        final newline = bytes.indexOf(10, start);
        final end = newline < 0 ? bytes.length : newline;
        if (_buffer.length + end - start > maxLineBytes) {
          throw const SourceFailure(FailureKind.malformed);
        }
        _buffer.add(bytes is Uint8List
            ? Uint8List.sublistView(bytes, start, end)
            : Uint8List.fromList(bytes.sublist(start, end)));
        start = end + 1;
        if (newline < 0) break;
        final message = object(jsonDecode(utf8.decode(_buffer.takeBytes())));
        final id = message['id'];
        if (id == null &&
            message['method'] == 'blockchain.headers.subscribe' &&
            message['params'] is List) {
          continue;
        }
        final completer = _pending[id];
        if (id is! int || completer == null || completer.isCompleted) {
          throw const SourceFailure(FailureKind.malformed);
        }
        if (message['error'] != null) {
          // Do not expose arbitrary server text (which can contain addresses).
          throw const SourceFailure(FailureKind.connection);
        }
        if (!message.containsKey('result')) {
          throw const SourceFailure(FailureKind.malformed);
        }
        completer.complete(message['result']);
      }
    } catch (error) {
      _disconnect(error is SourceFailure
          ? error
          : const SourceFailure(FailureKind.malformed));
    }
  }

  Future<List<Object?>> _roundTrip(
      List<ElectrumCall> calls, Cancellation cancellation) async {
    cancellation.check();
    _received = 0;
    final frames = StringBuffer();
    final futures = <Future<Object?>>[];
    for (final call in calls) {
      final id = ++_nextId;
      final completer = Completer<Object?>();
      _pending[id] = completer;
      futures.add(completer.future);
      frames.writeln(jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': call.method,
        'params': call.params
      }));
    }
    // Attach error handlers before writing: a peer may answer immediately.
    final response = _interruptible(Future.wait(futures), cancellation);
    try {
      _wire!.send(utf8.encode(frames.toString()));
    } catch (_) {
      _disconnect(const SourceFailure(FailureKind.connection));
    }
    try {
      final values = await response;
      if (_failure != null) throw _failure!;
      return values;
    } catch (error) {
      _disconnect(error is SourceFailure
          ? error
          : const SourceFailure(FailureKind.connection));
      rethrow;
    } finally {
      _pending.clear();
    }
  }

  @override
  Future<List<Object?>> batch(
      List<ElectrumCall> calls, Cancellation cancellation) async {
    if (calls.isEmpty) return [];
    if (calls.length > batchSize ||
        calls.any((call) => !_methods.contains(call.method))) {
      throw ArgumentError('unsupported_electrum_read');
    }
    if (_busy) throw StateError('electrum_batch_already_running');
    _busy = true;
    try {
      for (var attempt = 0;; attempt++) {
        await cancellation.waitIfPaused();
        if (_closed) throw const SourceFailure(FailureKind.cancelled);
        try {
          await _ensureConnected(cancellation);
          return await _roundTrip(calls, cancellation);
        } catch (error) {
          final failure = error is SourceFailure
              ? error
              : const SourceFailure(FailureKind.connection);
          _disconnect(failure);
          if (attempt >= maxRetries ||
              !{FailureKind.connection, FailureKind.timeout}
                  .contains(failure.kind)) {
            throw failure;
          }
          await _interruptible(
              Future<void>.delayed(retryDelay * (attempt + 1)), cancellation);
        }
      }
    } finally {
      _busy = false;
    }
  }

  void _disconnect(SourceFailure error) {
    _failure = error;
    _subscription?.cancel();
    _subscription = null;
    _wire?.close();
    _wire = null;
    _buffer.clear();
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
  }

  @override
  void close() {
    _closed = true;
    _disconnect(const SourceFailure(FailureKind.cancelled));
  }
}
