import 'dart:convert';
import 'dart:typed_data';
import 'package:pointycastle/digests/sha3.dart';

bool isOnionHost(String host) {
  final name = host.toLowerCase();
  return name.endsWith('.onion') || name.endsWith('.onion.');
}

bool validOnionHost(String host) {
  final name = host.toLowerCase();
  if (!RegExp(r'^[a-z2-7]{56}\.onion$').hasMatch(name)) return false;
  const alphabet = 'abcdefghijklmnopqrstuvwxyz234567';
  final bytes = <int>[];
  var bits = 0;
  var value = 0;
  for (final ch in name.substring(0, 56).split('')) {
    value = (value << 5) | alphabet.indexOf(ch);
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      bytes.add((value >> bits) & 255);
      value &= (1 << bits) - 1;
    }
  }
  if (bytes[34] != 3) return false;
  final digest = SHA3Digest(256).process(Uint8List.fromList([
    ...ascii.encode('.onion checksum'),
    ...bytes.take(32),
    3,
  ]));
  return bytes[32] == digest[0] && bytes[33] == digest[1];
}

void _checkOnion(String host) {
  if (isOnionHost(host) && !validOnionHost(host)) {
    throw const FormatException('invalid_onion_address');
  }
}

enum BlockchainProtocol { esplora, electrum }

/// Only Esplora-compatible HTTP APIs are accepted here.
class ApiEndpoint {
  ApiEndpoint._(this.base);
  final Uri base;

  factory ApiEndpoint.parse(String value, {bool allowInsecureLan = false}) {
    var input = value.trim();
    if (!input.contains('://') &&
        isOnionHost(input.split('/').first.split(':').first)) {
      input = 'http://$input';
    }
    final parsed = Uri.tryParse(input);
    if (parsed == null ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty ||
        parsed.hasQuery ||
        parsed.hasFragment ||
        parsed.pathSegments.any((s) => s == '..' || s == '.')) {
      throw const FormatException('invalid_endpoint');
    }
    _checkOnion(parsed.host);
    if (parsed.scheme != 'https' &&
        !(parsed.scheme == 'http' &&
            (isOnionHost(parsed.host) ||
                (allowInsecureLan &&
                    (_isPrivate(parsed.host) ||
                        parsed.host.endsWith('.local')))))) {
      throw const FormatException('https_required');
    }
    final path = parsed.path.replaceAll(RegExp(r'/+$'), '');
    return ApiEndpoint._(parsed.replace(path: path));
  }

  static bool _isPrivate(String host) {
    if (host == 'localhost' || host == '::1' || host == '[::1]') return true;
    final octets = host.split('.').map(int.tryParse).toList();
    if (octets.length != 4 ||
        octets.any((v) => v == null || v < 0 || v > 255)) {
      return false;
    }
    final a = octets[0]!;
    final b = octets[1]!;
    return a == 127 ||
        a == 10 ||
        (a == 192 && b == 168) ||
        (a == 172 && b >= 16 && b <= 31);
  }

  Uri resource(String relativePath) {
    if (relativePath.startsWith('/') ||
        relativePath.contains('..') ||
        relativePath.contains('?') ||
        relativePath.contains('#')) {
      throw const FormatException('invalid_resource');
    }
    return base.replace(path: '${base.path}/$relativePath');
  }

  String get label => base.host;
  @override
  bool operator ==(Object other) => other is ApiEndpoint && other.base == base;
  @override
  int get hashCode => base.hashCode;
  @override
  String toString() => base.toString();
}

/// Electrum uses a separate endpoint, never an HTTP URL or Core RPC password.
class ElectrumEndpoint {
  ElectrumEndpoint._(this.uri);
  static const defaultUrl = 'ssl://bitcoin-mainnet.blockstream.info:50002';
  static const backupUrl = 'ssl://electrum1.bluewallet.io:443';
  final Uri uri;
  bool get secure => uri.scheme == 'ssl';
  String get label => 'Electrum · ${uri.host}';

  factory ElectrumEndpoint.parse(String value, {bool allowLocalNames = false}) {
    var input = value.trim();
    if (!input.contains('://') && isOnionHost(input.split(':').first)) {
      input = 'tcp://$input';
      if (!Uri.parse(input).hasPort) input = '$input:50001';
    }
    final uri = Uri.tryParse(input);
    if (uri == null ||
        uri.host.isEmpty ||
        !uri.hasPort ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.path.isNotEmpty ||
        !{'ssl', 'tcp'}.contains(uri.scheme)) {
      throw const FormatException('invalid_electrum_endpoint');
    }
    // Plain TCP is opt-in for a local node/VPN. Public servers require TLS.
    _checkOnion(uri.host);
    if (uri.scheme == 'tcp' &&
        !ApiEndpoint._isPrivate(uri.host) &&
        !(allowLocalNames && uri.host.endsWith('.local')) &&
        !isOnionHost(uri.host)) {
      throw const FormatException('electrum_tls_required');
    }
    return ElectrumEndpoint._(uri);
  }
  @override
  String toString() => uri.toString();
}

class BlockchainSettings {
  BlockchainSettings({
    required this.primary,
    this.allowMempoolFallback = false,
    this.backupEndpoint,
  });

  static const defaultUrl = 'https://mempool.space/api';
  static const blockstreamUrl = 'https://blockstream.info/api';
  final ApiEndpoint primary;
  final bool allowMempoolFallback;
  final ApiEndpoint? backupEndpoint;

  factory BlockchainSettings.defaults() => BlockchainSettings(
      primary: ApiEndpoint.parse(defaultUrl), allowMempoolFallback: true);

  /// Restoring defaults enables the alternative connection.
  BlockchainSettings restoreDefault() => BlockchainSettings.defaults();

  List<ApiEndpoint> get candidates {
    final backup = backupEndpoint ??
        (primary == ApiEndpoint.parse(defaultUrl)
            ? ApiEndpoint.parse(blockstreamUrl)
            : ApiEndpoint.parse(defaultUrl));
    return [
      primary,
      if (backupEndpoint != null ||
          (allowMempoolFallback && !isOnionHost(primary.base.host)))
        backup
    ];
  }
}
