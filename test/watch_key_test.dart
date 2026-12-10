import 'dart:typed_data';

import 'package:bs58check/bs58check.dart' as base58;
import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  test('outer whitespace is removed before parsing and restoring public keys',
      () {
    final padded = '${' ' * 200}\n$accountXpub\t${' ' * 200}';
    final key = WatchKey.parse(padded);
    expect(key.canonicalXpub, accountXpub);
    final wallet = WalletAccount.fromJson({
      'name': 'Pasted',
      'keys': [
        {'key': padded, 'kind': 'automatic'}
      ],
    });
    expect(wallet.keys.single.canonicalXpub, accountXpub);
  });

  test('wallets persist more than 20 distinct public keys without a key cap',
      () {
    final keys = List.generate(64, (i) {
      // Synthetic public-only BIP32 material; no private key or user data.
      final payload = Uint8List.fromList(base58.decode(accountXpub));
      ByteData.sublistView(payload).setUint32(13, i);
      return WatchKey.parse(base58.encode(payload));
    });
    final wallet = WalletAccount(name: 'Many keys', keys: keys);
    final restored = WalletAccount.fromJson(wallet.toJson());
    expect(restored.keys.map((key) => key.id), keys.map((key) => key.id));
    expect(restored.keys, hasLength(64));
    expect(
        WatchKey.hasOverlaps([...keys, keys.last.derivations.first]), isTrue);
    expect(
        WatchKey.hasOverlaps([keys.last.derivations.first, ...keys]), isTrue);
  });

  test('rejects all ordinary payment address formats', () {
    for (final address in [
      '1BoatSLRHtKNngkdXEeobR76b53LETtpyT',
      '3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy',
      'bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4',
      'bc1p5cyxnuxmeuwuvkwfem96lqzszd02n6xdcjrs20cac6yqjjwudpxqkedrcr',
      'bitcoin:1BoatSLRHtKNngkdXEeobR76b53LETtpyT',
    ]) {
      expect(
        () => WatchKey.parse(address),
        throwsA(
          isA<KeyImportException>().having(
            (e) => e.problem,
            'problem',
            KeyProblem.paymentAddress,
          ),
        ),
      );
    }
  });

  test('xpub scans all supported scripts rather than guessing one', () {
    final key = WatchKey.parse(accountXpub);
    expect(key.kind, AddressKind.automatic);
    expect(key.derivations.map((k) => k.kind), [
      AddressKind.legacy,
      AddressKind.nestedSegwit,
      AddressKind.nativeSegwit,
      AddressKind.taproot,
    ]);
    expect(key.derivations.map((k) => k.address(branch: 0, index: 0)).toSet(),
        hasLength(4));
    expect(
      () => key.address(branch: 0, index: 0),
      throwsA(
        isA<KeyImportException>().having(
          (e) => e.problem,
          'problem',
          KeyProblem.addressKindRequired,
        ),
      ),
    );
  });

  test('automatic xpub overlaps its ypub and zpub aliases', () {
    final automatic = WatchKey.parse(accountXpub);
    for (final version in [0x049d7cb2, 0x04b24746]) {
      final payload = Uint8List.fromList(base58.decode(accountXpub));
      ByteData.sublistView(payload).setUint32(0, version);
      final alias = WatchKey.parse(base58.encode(payload));
      expect(alias.derivations, hasLength(1));
      expect(automatic.overlapsWith(alias), isTrue);
      expect(alias.overlapsWith(automatic), isTrue);
      expect(() => WalletAccount(name: 'Duplicate', keys: [automatic, alias]),
          throwsA(isA<VaultException>()));
    }
  });

  test(
      'automatic mode survives persistence without changing existing typed keys',
      () {
    for (final kind in AddressKind.values) {
      final key = WatchKey.parse(accountXpub, kind: kind);
      final original = WalletAccount(name: 'Round trip', keys: [key]);
      final restored = WalletAccount.fromJson(original.toJson());
      expect(restored.keys.single.kind, kind);
      expect(restored.keys.single.id, key.id);
    }
  });

  test('derives BIP86 official first and second receiving addresses', () {
    final key = WatchKey.parse(accountXpub, kind: AddressKind.taproot);
    expect(
      key.address(branch: 0, index: 0),
      'bc1p5cyxnuxmeuwuvkwfem96lqzszd02n6xdcjrs20cac6yqjjwudpxqkedrcr',
    );
    expect(
      key.address(branch: 0, index: 1),
      'bc1p4qhjn9zdvkux4e44uhx8tc55attvtyu358kutcqkudyccelu0was9fqzwh',
    );
    expect(
      key.address(branch: 1, index: 0),
      isNot(key.address(branch: 0, index: 0)),
    );
  });

  test('rejects root public key and branch-level public key', () {
    for (final depth in [0, 1, 2, 4, 5]) {
      final payload = Uint8List.fromList(base58.decode(accountXpub));
      payload[4] = depth;
      expect(
        () => WatchKey.parse(base58.encode(payload), kind: AddressKind.taproot),
        throwsA(
          isA<KeyImportException>().having(
            (e) => e.problem,
            'problem',
            KeyProblem.notAccountLevel,
          ),
        ),
      );
    }
  });

  test('normalizes SLIP132 without counting identical keys twice', () {
    final payload = Uint8List.fromList(base58.decode(accountXpub));
    ByteData.sublistView(payload).setUint32(0, 0x04b24746);
    final zpub = WatchKey.parse(base58.encode(payload));
    final xpub = WatchKey.parse(accountXpub, kind: AddressKind.nativeSegwit);
    expect(zpub.id, xpub.id);
    expect(zpub.kind, AddressKind.nativeSegwit);
  });

  test('rejects conflicting script type, malformed checksum and secrets', () {
    final payload = Uint8List.fromList(base58.decode(accountXpub));
    ByteData.sublistView(payload).setUint32(0, 0x049d7cb2);
    expect(
      () => WatchKey.parse(base58.encode(payload), kind: AddressKind.taproot),
      throwsA(isA<KeyImportException>()),
    );
    expect(
      () => WatchKey.parse(
        '${accountXpub.substring(0, 110)}1',
        kind: AddressKind.taproot,
      ),
      throwsA(isA<KeyImportException>()),
    );
    for (final input in [
      'xprvInvalid',
      'abandon abandon abandon',
      '02${'a' * 64}',
    ]) {
      expect(() => WatchKey.parse(input), throwsA(isA<KeyImportException>()));
    }
  });
}
