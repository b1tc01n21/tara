import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';
import 'helpers.dart';

const password = 'test password only 2026';
Matcher code(String value) =>
    isA<VaultException>().having((e) => e.code, 'code', value);

void main() {
  late Map<String, dynamic> fixture;
  setUpAll(() {
    // Generated independently with Apple's CommonCrypto PBKDF2 and CryptoKit GCM.
    fixture =
        jsonDecode(File('test/fixtures/apple_vault_v1.json').readAsStringSync())
            as Map<String, dynamic>;
  });
  test('decrypts an independent Apple AES-GCM/PBKDF2 fixture', () {
    final box = VaultCipher.open(fixture, password, 'backup');
    expect(utf8.decode(box.data), '{"message":"TARA round trip ✓"}');
    box.dispose();
    expect(box.data.every((byte) => byte == 0), isTrue);
    expect(() => box.seal(Uint8List(0)), throwsStateError);
  });
  test('refuses altered ciphertext, wrong password and wrong context', () {
    final damaged = Map<String, dynamic>.from(fixture);
    final bytes = base64Decode(damaged['ciphertext'] as String);
    bytes[0] ^= 1;
    damaged['ciphertext'] = base64Encode(bytes);
    for (final attempt in [
      () => VaultCipher.open(damaged, password, 'backup'),
      () => VaultCipher.open(fixture, 'incorrect password', 'backup'),
      () => VaultCipher.open(fixture, password, 'app'),
    ]) {
      expect(attempt, throwsA(code('wrong_password_or_damaged_file')));
    }
  });
  test('short passwords and biometric keys authenticate the same envelope', () {
    final box =
        VaultCipher.create('1', Uint8List.fromList([1, 2, 3]), 'account/test');
    final envelope = box.seal(box.data);
    final key = box.biometricUnlockKey();
    final opened = VaultCipher.openWithKey(envelope, key, 'account/test');
    expect(opened.data, [1, 2, 3]);
    expect(() => VaultCipher.openWithKey(envelope, key, 'app'),
        throwsA(isA<VaultException>()));
    final changedSalt = base64Decode(envelope['salt'] as String);
    changedSalt[0] ^= 1;
    expect(
        () => VaultCipher.openWithKey(
            {...envelope, 'salt': base64Encode(changedSalt)},
            key,
            'account/test'),
        throwsA(isA<VaultException>()));
    key[0] ^= 1;
    expect(() => VaultCipher.openWithKey(envelope, key, 'account/test'),
        throwsA(isA<VaultException>()));
    opened.dispose();
    box.dispose();
    key.fillRange(0, key.length, 0);
  });
  test('randomizes salts and nonces, authenticates round trips', () {
    final first = VaultCipher.create(password, Uint8List(0), 'backup');
    final second = VaultCipher.create(password, Uint8List(0), 'backup');
    final a = first.seal(Uint8List.fromList([1, 2, 3]));
    final b = first.seal(Uint8List.fromList([1, 2, 3]));
    final c = second.seal(Uint8List.fromList([1, 2, 3]));
    expect(a['nonce'], isNot(b['nonce']));
    expect(a['salt'], isNot(c['salt']));
    final opened = VaultCipher.open(a, password, 'backup');
    expect(opened.data, [1, 2, 3]);
    opened.dispose();
    first.dispose();
    second.dispose();
  });
  test('rejects empty passwords, unsafe parameters and malformed input', () {
    expect(() => VaultCipher.create('', Uint8List(0), 'backup'),
        throwsA(code('password_length')));
    expect(
        () =>
            VaultCipher.open({...fixture, 'iterations': 1}, password, 'backup'),
        throwsA(code('unsupported_file')));
    expect(
        () =>
            VaultCipher.open({...fixture, 'nonce': 'AAAA'}, password, 'backup'),
        throwsA(code('invalid_file')));
    expect(() => decodeVaultJson(Uint8List.fromList(utf8.encode('[]'))),
        throwsA(code('invalid_file')));
  });
  test('document round trip retains exact integer balances and transactions',
      () {
    final key = WatchKey.parse(accountXpub, kind: AddressKind.taproot);
    final address = key.address(branch: 0, index: 0);
    final account = WalletAccount(
        name: 'Public vector',
        keys: [key],
        snapshot: AccountSnapshot(
          tipHash: 'a' * 64,
          fetchedAt: DateTime.utc(2026, 10, 26),
          addresses: [
            TrackedAddress(
                keyId: key.id,
                branch: 0,
                index: 0,
                address: address,
                state: const AddressState(
                    confirmedSats: 123456789,
                    pendingDeltaSats: -1000,
                    confirmedTransactions: 1,
                    pendingTransactions: 1))
          ],
          transactions: [BitcoinTransaction.fromJson(txJson(1))],
        ));
    final doc =
        WalletDocument(preferences: const WalletPreferences(), records: [
      AccountRecord(
          id: 'a' * 32,
          privacy: AccountPrivacy.open,
          label: account.name,
          account: account)
    ]);
    final restored =
        WalletDocument.fromJson(decodeVaultJson(encodeVaultJson(doc.toJson())));
    final snapshot = restored.records.single.account!.snapshot!;
    expect(snapshot.confirmedSats, 123456789);
    expect(snapshot.pendingDeltaSats, -1000);
    expect(snapshot.transactions.single.txid, '1'.padLeft(64, '0'));
    expect(restored.toJson(), doc.toJson());
  });
  test('hidden records never serialize labels or public account data', () {
    final record = AccountRecord(
        id: 'b' * 32,
        privacy: AccountPrivacy.hidden,
        label: null,
        encrypted: fixture);
    final roundTrip = AccountRecord.fromJson(record.toJson());
    expect(roundTrip.label, isNull);
    expect(roundTrip.account, isNull);
    expect(() => AccountRecord.fromJson({...record.toJson(), 'label': 'leak'}),
        throwsA(code('invalid_file')));
    expect(
        () => AccountRecord.fromJson(
            {...record.toJson(), 'account': <String, dynamic>{}}),
        throwsA(code('invalid_file')));
  });
  test(
      'portable records validate encrypted fields and discard local watch identifiers',
      () {
    final record = AccountRecord(
        id: 'a' * 32,
        privacy: AccountPrivacy.hidden,
        label: null,
        encrypted: fixture,
        watchId: 'b' * 64);
    final stored = record.toJson();
    expect(AccountRecord.fromJson(stored).watchId, record.watchId);
    expect(AccountRecord.fromJson(stored, portable: true).watchId, isNull);
    expect(
        () => AccountRecord.fromJson({
              ...stored,
              'encrypted': {...fixture, 'nonce': ''}
            }, portable: true),
        throwsA(code('invalid_file')));
  });
  test('invalid settings and duplicate record identities cannot be imported',
      () {
    final prefs = const WalletPreferences().toJson();
    for (final change in [
      {'gapLimit': 0},
      {'gapLimit': 10001},
      {'currency': 'usd'},
      {'language': 'xx'}
    ]) {
      expect(() => WalletPreferences.fromJson({...prefs, ...change}),
          throwsA(code('invalid_file')));
    }
    expect(
        () => WalletPreferences.fromJson(
            {...prefs, 'endpoint': 'http://example.org/api'}),
        throwsA(isA<FormatException>()));
    final r = AccountRecord(
        id: 'c' * 32,
        privacy: AccountPrivacy.hidden,
        label: null,
        encrypted: fixture);
    expect(
        () => WalletDocument(
            preferences: const WalletPreferences(), records: [r, r]),
        throwsA(code('invalid_file')));
  });
}
