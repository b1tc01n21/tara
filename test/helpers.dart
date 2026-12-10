import 'dart:async';
import 'dart:convert';

import 'package:tara_wallet/tara_wallet.dart';

// Public BIP86 test vector, NOT a user's key. No seed or private key needed.
const accountXpub =
    'xpub6BgBgsespWvERF3LHQu6CnqdvfEvtMcQjYrcRzx53QJjSxarj2afYWcLteoGVky7D3UKDP9QyrLprQ3VCECoY49yfdDEHGCtMMj92pReUsQ';

class FakeTransport implements ReadTransport {
  FakeTransport(this.respond);
  final FutureOr<String> Function(Uri uri) respond;
  final List<Uri> calls = [];
  @override
  Future<String> get(Uri uri, {Cancellation? cancellation}) async {
    cancellation?.check();
    calls.add(uri);
    return respond(uri);
  }
}

/// A complete, validated Esplora response with a controllable first request.
/// Shared by core and Flutter tests so an invalid mock cannot masquerade as a
/// lifecycle, persistence or pause failure.
class GatedChain implements ReadTransport {
  final entered = Completer<void>();
  final release = Completer<void>();
  int genesisReads = 0;
  int addressReads = 0;

  @override
  Future<String> get(Uri uri, {Cancellation? cancellation}) async {
    cancellation?.check();
    if (uri.path.endsWith('/block-height/0')) {
      genesisReads++;
      return mainnetGenesis;
    }
    if (uri.path.endsWith('/blocks/tip/hash')) return 'a' * 64;
    if (uri.pathSegments.length == 3 && uri.pathSegments[1] == 'address') {
      addressReads++;
      if (!entered.isCompleted) entered.complete();
      await release.future;
      cancellation?.check();
      return jsonEncode(addressJson(uri.pathSegments.last));
    }
    throw StateError('Unexpected Esplora request: ${uri.path}');
  }
}

Map<String, dynamic> txJson(int id, {bool confirmed = true}) => {
      'txid': id.toRadixString(16).padLeft(64, '0'),
      'fee': 0,
      'status': {
        'confirmed': confirmed,
        if (confirmed) 'block_height': 100,
        if (confirmed) 'block_time': 1700000000,
      },
      'vin': [
        {'is_coinbase': true, 'prevout': null},
      ],
      'vout': [
        {
          'value': 1000,
          'scriptpubkey': '51',
          'scriptpubkey_address': 'testAddress',
        },
      ],
    };

Map<String, dynamic> addressJson(
  String address, {
  int txCount = 0,
  int balance = 0,
}) =>
    {
      'address': address,
      'chain_stats': {
        'funded_txo_sum': balance,
        'spent_txo_sum': 0,
        'tx_count': txCount,
      },
      'mempool_stats': {'funded_txo_sum': 0, 'spent_txo_sum': 0, 'tx_count': 0},
    };
