import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bitcoin_base/bitcoin_base.dart';
import 'package:bs58check/bs58check.dart' as base58;
import 'package:crypto/crypto.dart';

// Keep existing indices stable: they are part of stored key identifiers.
enum AddressKind { legacy, nestedSegwit, nativeSegwit, taproot, automatic }

enum KeyProblem {
  paymentAddress,
  notExtendedPublicKey,
  invalidChecksumOrPoint,
  notAccountLevel,
  addressKindRequired,
  addressKindMismatch,
}

/// Never includes the submitted key in an exception or a log.
class KeyImportException implements Exception {
  const KeyImportException(this.problem);
  final KeyProblem problem;
  @override
  String toString() => 'KeyImportException(${problem.name})';
}

typedef AddressBatch = Future<List<String>> Function(
    WatchKey key, int branch, int start, int count);

// The four address types of an automatic xpub use the same BIP32 child.
class _ChildKeys {
  _ChildKeys(this.node, {required this.shareChildren});
  final bip32.BIP32 node;
  final bool shareChildren;
  final _branches = <int, bip32.BIP32>{};
  final _children = <(int, int), Uint8List>{};

  Uint8List at(int branch, int index) {
    final cached = _children[(branch, index)];
    if (cached != null) return cached;
    final parent = _branches.putIfAbsent(branch, () => node.derive(branch));
    final bytes = parent.derive(index).publicKey;
    if (shareChildren && _children.length < 2048) {
      _children[(branch, index)] = bytes;
    }
    return bytes;
  }
}

/// A mainnet, single-signature, account-level BIP32 PUBLIC key only.
/// Root keys cannot derive through hardened purpose/coin/account boundaries.
class WatchKey {
  WatchKey._(this._children, this.kind, this.canonicalXpub, this._material,
      this._materialId)
      : id = sha256.convert([kind.index, ..._material]).toString();

  final _ChildKeys _children;
  final Uint8List _material;
  final AddressKind kind;
  final String canonicalXpub;
  final String _materialId;
  final Map<(int, int), String> _addresses = {};
  List<WatchKey>? _variants;

  /// Identifier covers the full public key and chain code, not a fingerprint.
  /// The script kind is included because one key can identify multiple scripts.
  final String id;

  static const _xpub = 0x0488b21e;
  static const _ypub = 0x049d7cb2;
  static const _zpub = 0x04b24746;

  factory WatchKey.parse(String input, {AddressKind? kind}) {
    final text = input.trim();
    if (text.startsWith('bitcoin:') ||
        text.startsWith('1') ||
        text.startsWith('3') ||
        text.toLowerCase().startsWith('bc1')) {
      throw const KeyImportException(KeyProblem.paymentAddress);
    }
    // Reject seeds, WIFs, xprv/yprv/zprv, descriptors and individual pubkeys
    // BEFORE giving any input to a library with private-key capabilities.
    if (!RegExp(r'^(xpub|ypub|zpub)[1-9A-HJ-NP-Za-km-z]+$').hasMatch(text)) {
      throw const KeyImportException(KeyProblem.notExtendedPublicKey);
    }
    late Uint8List payload;
    try {
      payload = Uint8List.fromList(base58.decode(text));
    } catch (_) {
      throw const KeyImportException(KeyProblem.invalidChecksumOrPoint);
    }
    if (payload.length != 78 || (payload[45] != 2 && payload[45] != 3)) {
      throw const KeyImportException(KeyProblem.notExtendedPublicKey);
    }
    final bytes = ByteData.sublistView(payload);
    final version = bytes.getUint32(0);
    if (!{_xpub, _ypub, _zpub}.contains(version)) {
      throw const KeyImportException(KeyProblem.notExtendedPublicKey);
    }
    // Standard BIP44/49/84/86 account export m/purpose'/0'/account'.
    // The full ancestor path is NOT encoded and cannot be inferred from xpub.
    if (payload[4] != 3 || bytes.getUint32(9) < 0x80000000) {
      throw const KeyImportException(KeyProblem.notAccountLevel);
    }
    final inferred = switch (version) {
      _ypub => AddressKind.nestedSegwit,
      _zpub => AddressKind.nativeSegwit,
      _ => null,
    };
    if (inferred != null &&
        kind != null &&
        kind != AddressKind.automatic &&
        inferred != kind) {
      throw const KeyImportException(KeyProblem.addressKindMismatch);
    }
    // xpub has no script-type marker. Track every supported standard script
    // rather than guessing from its prefix or an account's current activity.
    final selected = inferred ?? kind ?? AddressKind.automatic;
    bytes.setUint32(0, _xpub);
    final canonical = base58.encode(payload);
    late bip32.BIP32 node;
    try {
      node = bip32.BIP32.fromBase58(canonical);
      if (!node.isNeutered() || node.privateKey != null) {
        throw const KeyImportException(KeyProblem.notExtendedPublicKey);
      }
    } catch (_) {
      throw const KeyImportException(KeyProblem.invalidChecksumOrPoint);
    }
    final material =
        payload.sublist(13); // Chain code and compressed public key.
    return WatchKey._(
        _ChildKeys(node, shareChildren: selected == AddressKind.automatic),
        selected,
        canonical,
        material,
        sha256.convert(material).toString());
  }

  /// An automatic xpub remains one account key, with four scan variants.
  List<WatchKey> get derivations =>
      _variants ??= List.unmodifiable(kind == AddressKind.automatic
          ? [
              for (final type in AddressKind.values)
                if (type != AddressKind.automatic)
                  WatchKey._(
                      _children, type, canonicalXpub, _material, _materialId)
            ]
          : [this]);

  bool overlapsWith(WatchKey other) =>
      _materialId == other._materialId &&
      (kind == other.kind ||
          kind == AddressKind.automatic ||
          other.kind == AddressKind.automatic);

  static bool hasOverlaps(List<WatchKey> keys) {
    final seen = <String, Set<AddressKind>>{};
    for (final key in keys) {
      final kinds = seen.putIfAbsent(key._materialId, () => {});
      if (kinds.contains(key.kind) ||
          kinds.contains(AddressKind.automatic) ||
          (key.kind == AddressKind.automatic && kinds.isNotEmpty)) {
        return true;
      }
      kinds.add(key.kind);
    }
    return false;
  }

  String address({required int branch, required int index}) {
    if (branch != 0 && branch != 1) {
      throw ArgumentError.value(branch, 'branch');
    }
    if (index < 0 || index >= 0x80000000) {
      throw ArgumentError.value(index, 'index');
    }
    final cached = _addresses[(branch, index)];
    if (cached != null) return cached;
    final key = ECPublic.fromBytes(_children.at(branch, index));
    final address = switch (kind) {
      AddressKind.legacy => key.toAddress().toAddress(BitcoinNetwork.mainnet),
      AddressKind.nestedSegwit => key.toP2wpkhInP2sh().toAddress(
            BitcoinNetwork.mainnet,
          ),
      AddressKind.nativeSegwit => key.toSegwitAddress().toAddress(
            BitcoinNetwork.mainnet,
          ),
      AddressKind.taproot => key.toTaprootAddress().toAddress(
            BitcoinNetwork.mainnet,
          ),
      AddressKind.automatic =>
        throw const KeyImportException(KeyProblem.addressKindRequired),
    };
    // Cache only locally derived addresses, never unverified backup contents.
    // Bound memory for unusually large gap limits and many imported keys.
    if (_addresses.length < 2048) _addresses[(branch, index)] = address;
    return address;
  }

  @override
  String toString() => 'WatchKey(${kind.name})';

  String script({required int branch, required int index}) =>
      scriptForAddress(address(branch: branch, index: index));

  String scriptForAddress(String value) {
    final BitcoinBaseAddress parsed = switch (kind) {
      AddressKind.legacy => P2pkhAddress.fromAddress(
          address: value, network: BitcoinNetwork.mainnet),
      AddressKind.nestedSegwit => P2shAddress.fromAddress(
          address: value, network: BitcoinNetwork.mainnet),
      AddressKind.nativeSegwit => P2wpkhAddress.fromAddress(
          address: value, network: BitcoinNetwork.mainnet),
      AddressKind.taproot => P2trAddress.fromAddress(
          address: value, network: BitcoinNetwork.mainnet),
      AddressKind.automatic =>
        throw const KeyImportException(KeyProblem.addressKindRequired),
    };
    return parsed.toScriptPubKey().toHex();
  }
}
