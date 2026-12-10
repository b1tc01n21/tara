import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/tor_network.dart';
import 'package:tara_wallet/tara_wallet.dart';

const onion = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaam2dqd.onion';
void main() {
  test(
    'concurrent bootstrap joins one operation and errors remain retryable',
    () async {
      var starts = 0;
      final result = Completer<int>();
      final network = TorNetwork(
        start: () {
          starts++;
          return result.future;
        },
      );
      final first = network.ready();
      final second = network.ready();
      expect(starts, 1);
      result.complete(9150);
      expect(await first, 9150);
      expect(await second, 9150);
      var failures = 0;
      final broken = TorNetwork(
        start: () async {
          failures++;
          throw StateError('private details');
        },
      );
      await expectLater(broken.ready(), throwsA(isA<SourceFailure>()));
      await expectLater(broken.ready(), throwsA(isA<SourceFailure>()));
      expect(failures, 2);
    },
  );
  test('onion HTTP sends the hostname to SOCKS and receives response through tunnel', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final peers = <Socket>[];
    addTearDown(() async {
      for (final peer in peers) {
        peer.destroy();
      }
      await server.close();
    });
    String? requestedHost;
    var requestedPort = 0;
    server.listen((socket) {
      peers.add(socket);
      final buffer = <int>[];
      var phase = 0;
      socket.listen((chunk) {
        buffer.addAll(chunk);
        if (phase == 0 && buffer.length >= 3) {
          expect(buffer.sublist(0, 3), [5, 1, 0]);
          buffer.removeRange(0, 3);
          socket.add([5, 0]);
          phase = 1;
        }
        if (phase == 1 &&
            buffer.length >= 5 &&
            buffer.length >= 7 + buffer[4]) {
          expect(buffer.sublist(0, 4), [5, 1, 0, 3]);
          final length = buffer[4];
          requestedHost = ascii.decode(buffer.sublist(5, 5 + length));
          requestedPort = buffer[5 + length] * 256 + buffer[6 + length];
          buffer.removeRange(0, 7 + length);
          socket.add([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
          phase = 2;
        }
        if (phase == 2 && ascii.decode(buffer).contains('\r\n\r\n')) {
          socket.add(
            ascii.encode(
              'HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n42',
            ),
          );
          phase = 3;
        }
      });
    });
    final network = TorNetwork(start: () async => server.port);
    final transport = HttpReadTransport(
      configureClient: network.configureHttp,
      maxTransientRetries: 0,
    );
    addTearDown(transport.close);
    expect(
      await transport.get(
        Uri.parse('http://$onion:8080/api/blocks/tip/height'),
      ),
      '42',
    );
    expect(requestedHost, onion);
    expect(requestedPort, 8080);
  });
}
