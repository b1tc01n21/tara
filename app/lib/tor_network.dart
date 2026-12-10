import 'dart:async';
import 'dart:io';

import 'package:socks5_proxy/socks_client.dart';
import 'package:tara_wallet/tara_wallet.dart';
import 'package:tor/tor.dart';

/// Embedded Tor is started lazily. Onion names are handed to SOCKS as names,
/// never to the device resolver, and never sent to a public fallback.
class TorNetwork {
  TorNetwork({Future<int> Function()? start})
    : _start = start ?? _startEmbedded;
  static final instance = TorNetwork();
  final Future<int> Function() _start;
  Future<int>? _starting;

  static Future<int> _startEmbedded() async {
    final tor = await Tor.init();
    await tor.start().timeout(
      const Duration(seconds: 110),
      onTimeout: () async {
        await tor.stop();
        throw const SourceFailure(FailureKind.timeout);
      },
    );
    await tor.setClientDormant(false);
    if (tor.port < 1) throw const SourceFailure(FailureKind.connection);
    return tor.port;
  }

  Future<int> ready() {
    if (_starting case final running?) return running;
    late final Future<int> run;
    run = _start()
        .timeout(const Duration(minutes: 2))
        .then((port) {
          if (port < 1 || port > 65535) {
            throw const SourceFailure(FailureKind.connection);
          }
          return port;
        })
        .catchError((Object _) {
          throw const SourceFailure(FailureKind.connection);
        })
        .whenComplete(() {
          if (identical(_starting, run)) _starting = null;
        });
    _starting = run;
    return run;
  }

  Future<Socket> connect(Uri uri) async {
    if (!validOnionHost(uri.host)) {
      throw const SourceFailure(FailureKind.malformed);
    }
    Socket? socket;
    try {
      final port = await ready();
      final opening = SocksTCPClient.connect(
        [ProxySettings(InternetAddress.loopbackIPv4, port)],
        InternetAddress(uri.host, type: InternetAddressType.unix),
        uri.port,
      );
      var accepted = true;
      Future<Socket> finish() async {
        try {
          final socks = await opening
              .then((value) {
                if (!accepted) {
                  value.destroy();
                  throw const SourceFailure(FailureKind.cancelled);
                }
                return value;
              })
              .timeout(const Duration(seconds: 45));
          socket = socks;
          if (uri.scheme == 'ssl' || uri.scheme == 'https') {
            // No certificate bypass: TLS, if selected, remains end-to-end verified.
            socket = await socks
                .secure(uri.host)
                .timeout(const Duration(seconds: 45));
          }
          return socket!;
        } finally {
          accepted = false;
        }
      }

      return await finish();
    } catch (_) {
      socket?.destroy();
      throw const SourceFailure(FailureKind.connection);
    }
  }

  ElectrumRpc electrum(ElectrumEndpoint endpoint) =>
      isOnionHost(endpoint.uri.host)
      ? ElectrumClient(
          endpoint,
          timeout: const Duration(seconds: 60),
          connect: (e) async => SocketElectrumWire(await connect(e.uri)),
        )
      : ElectrumClient(endpoint);

  void configureHttp(HttpClient client, Uri origin) {
    if (!isOnionHost(origin.host)) return;
    client.connectionTimeout = const Duration(seconds: 60);
    client.connectionFactory = (uri, proxyHost, proxyPort) async {
      final opening = connect(uri);
      return ConnectionTask.fromSocket(opening, () {
        unawaited(
          opening.then<void>(
            (socket) => socket.destroy(),
            onError: (Object _) {},
          ),
        );
      });
    };
  }
}
