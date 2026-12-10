import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

typedef _Envelope = ({Uint8List salt, Uint8List nonce, Uint8List ciphertext});

class VaultException implements Exception {
  const VaultException(this.code);
  final String code;
  @override
  String toString() => 'VaultException($code)';
}

/// Versioned, authenticated password envelope shared by backups and account locks.
/// Cryptographic primitives are supplied by Pointy Castle, never implemented here.
class VaultCipher {
  static const iterations = 600000;
  static const maxBytes = 16 * 1024 * 1024;
  // Backups can wrap an entire Umbrel vault plus its source settings. Keep the
  // tighter existing limit for individual accounts and app-password envelopes.
  static const maxBackupBytes = 2 * maxBytes + 128 * 1024;
  static const maxBackupFileBytes = ((maxBackupBytes + 18) ~/ 3) * 4 + 1024;
  static int _limit(String context) =>
      context == 'backup' ? maxBackupBytes : maxBytes;
  static final Random _random = Random.secure();

  static Uint8List randomBytes(int length) =>
      Uint8List.fromList(List.generate(length, (_) => _random.nextInt(256)));

  static String newId() =>
      randomBytes(16).map((n) => n.toRadixString(16).padLeft(2, '0')).join();

  static void validateNewPassword(String password) {
    if (password.isEmpty || password.length > 1024) {
      throw const VaultException('password_length');
    }
    final bytes = utf8.encode(password);
    try {
      if (bytes.length > 1024) throw const VaultException('password_length');
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  static Uint8List _newSalt(String password, Uint8List data, String context) {
    validateNewPassword(password);
    if (data.length > _limit(context)) {
      throw const VaultException('file_too_large');
    }
    return randomBytes(32);
  }

  static OpenedBox create(String password, Uint8List data, String context) {
    final salt = _newSalt(password, data, context);
    return OpenedBox._(_derive(password, salt), salt, context, data);
  }

  /// Browsers derive the same password key using asynchronous Web Crypto.
  static Future<OpenedBox> createAsync(
      String password,
      Uint8List data,
      String context,
      Future<Uint8List> Function(String, Uint8List) derive) async {
    final salt = _newSalt(password, data, context);
    final key = await derive(password, salt);
    return OpenedBox._(key, salt, context, data);
  }

  static _Envelope _readEnvelope(Map<String, dynamic> envelope,
      {String unsupported = 'unsupported_file', int limit = maxBytes}) {
    if (envelope['format'] != 'TARA' ||
        envelope['version'] != 1 ||
        envelope['cipher'] != 'AES-256-GCM' ||
        envelope['kdf'] != 'PBKDF2-HMAC-SHA256' ||
        envelope['iterations'] != iterations) {
      throw VaultException(unsupported);
    }
    final salt = _bytes(envelope['salt'], exactLength: 32);
    final nonce = _bytes(envelope['nonce'], exactLength: 12);
    final ciphertext =
        _bytes(envelope['ciphertext'], maxLength: ((limit + 18) ~/ 3) * 4);
    if (ciphertext.length < 16 || ciphertext.length > limit + 16) {
      throw const VaultException('invalid_file');
    }
    return (salt: salt, nonce: nonce, ciphertext: ciphertext);
  }

  static void validateEnvelope(Map<String, dynamic> envelope) {
    _readEnvelope(envelope);
  }

  static OpenedBox _decrypt(_Envelope envelope, Uint8List key, String context) {
    try {
      final cipher = GCMBlockCipher(AESEngine())
        ..init(
            false,
            AEADParameters(
                KeyParameter(key), 128, envelope.nonce, _aad(context)));
      return OpenedBox._(
          key, envelope.salt, context, cipher.process(envelope.ciphertext));
    } catch (_) {
      key.fillRange(0, key.length, 0);
      throw const VaultException('wrong_password_or_damaged_file');
    }
  }

  static OpenedBox open(
      Map<String, dynamic> envelope, String password, String context) {
    final parsed = _readEnvelope(envelope, limit: _limit(context));
    return _decrypt(parsed, _derive(password, parsed.salt), context);
  }

  static Future<OpenedBox> openAsync(
      Map<String, dynamic> envelope,
      String password,
      String context,
      Future<Uint8List> Function(String, Uint8List) derive,
      {Future<Uint8List> Function(Uint8List key, Uint8List nonce, Uint8List aad,
              Uint8List ciphertext)?
          decrypt}) async {
    final parsed = _readEnvelope(envelope, limit: _limit(context));
    final key = await derive(password, parsed.salt);
    if (decrypt == null) return _decrypt(parsed, key, context);
    try {
      final data =
          await decrypt(key, parsed.nonce, _aad(context), parsed.ciphertext);
      return OpenedBox._(key, parsed.salt, context, data);
    } catch (_) {
      key.fillRange(0, key.length, 0);
      throw const VaultException('wrong_password_or_damaged_file');
    }
  }

  /// Used only with a key released by OS biometric access control.
  static OpenedBox openWithKey(
      Map<String, dynamic> envelope, Uint8List unlockKey, String context) {
    if (unlockKey.length != 64) throw const VaultException('invalid_file');
    final parsed = _readEnvelope(envelope, unsupported: 'invalid_file');
    // Bind the stored unlock token to the original KDF salt.
    for (var i = 0; i < parsed.salt.length; i++) {
      if (parsed.salt[i] != unlockKey[32 + i]) {
        throw const VaultException('wrong_password_or_damaged_file');
      }
    }
    return _decrypt(parsed, Uint8List(32)..setRange(0, 32, unlockKey), context);
  }

  static Uint8List _derive(String password, Uint8List salt) {
    if (password.isEmpty || password.length > 1024) {
      throw const VaultException('wrong_password_or_damaged_file');
    }
    final bytes = utf8.encode(password);
    try {
      if (bytes.length > 1024) {
        throw const VaultException('wrong_password_or_damaged_file');
      }
      final derivator = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
        ..init(Pbkdf2Parameters(salt, iterations, 32));
      return derivator.process(bytes);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  static Uint8List _aad(String context) => Uint8List.fromList(
        utf8.encode(
            'TARA|1|AES-256-GCM|PBKDF2-HMAC-SHA256|$iterations|$context'),
      );

  static Uint8List _bytes(Object? value, {int? exactLength, int? maxLength}) {
    if (value is! String ||
        value.length > (maxLength ?? ((exactLength! + 2) ~/ 3) * 4)) {
      throw const VaultException('invalid_file');
    }
    try {
      final bytes = base64Decode(value);
      if (exactLength != null && bytes.length != exactLength) {
        throw const FormatException();
      }
      return bytes;
    } on FormatException {
      throw const VaultException('invalid_file');
    }
  }
}

/// An unlocked password record. Retains the derived key, never the password.
/// Run create/open in an isolate; call dispose as soon as the record is locked.
class OpenedBox {
  OpenedBox._(this._key, this._salt, this._context, this.data);
  final Uint8List _key;
  final Uint8List _salt;
  final String _context;
  final Uint8List data;
  bool _disposed = false;

  /// Caller must persist exclusively behind OS biometric authentication and
  /// erase this temporary copy. It is never included in wallet backups.
  Uint8List biometricUnlockKey() {
    if (_disposed) throw StateError('box_locked');
    return Uint8List(64)
      ..setRange(0, 32, _key)
      ..setRange(32, 64, _salt);
  }

  // The watch service receives only this domain-separated capability. It
  // cannot use it to decrypt the password-protected account.
  String watchToken(Iterable<String> keyIds) {
    if (_disposed) throw StateError('box_locked');
    final mac = HMac(SHA256Digest(), 64)..init(KeyParameter(_key));
    final keys = (keyIds.toList()..sort()).join(',');
    return mac
        .process(utf8.encode('TARA watch v1|$_context|$keys'))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  /// Use an already unlocked session to read a newer revision of the same box.
  OpenedBox reopen(Map<String, dynamic> envelope) {
    if (_disposed) throw StateError('box_locked');
    final parsed = VaultCipher._readEnvelope(envelope,
        limit: VaultCipher._limit(_context));
    if (base64Encode(parsed.salt) != base64Encode(_salt)) {
      throw const VaultException('wrong_password_or_damaged_file');
    }
    return VaultCipher._decrypt(parsed, Uint8List.fromList(_key), _context);
  }

  Map<String, dynamic> sealJson(Map<String, dynamic> value) {
    final bytes = encodeVaultJson(value);
    try {
      return seal(bytes);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Map<String, dynamic> seal(Uint8List plaintext) {
    if (_disposed) throw StateError('box_locked');
    if (plaintext.length > VaultCipher._limit(_context)) {
      throw const VaultException('file_too_large');
    }
    final nonce = VaultCipher.randomBytes(12);
    final cipher = GCMBlockCipher(AESEngine())
      ..init(
          true,
          AEADParameters(
            KeyParameter(_key),
            128,
            nonce,
            VaultCipher._aad(_context),
          ));
    return _envelope(nonce, cipher.process(plaintext));
  }

  Future<Map<String, dynamic>> sealAsync(
      Uint8List plaintext,
      Future<Uint8List> Function(Uint8List, Uint8List, Uint8List, Uint8List)
          encrypt) async {
    if (_disposed) throw StateError('box_locked');
    if (plaintext.length > VaultCipher._limit(_context))
      throw const VaultException('file_too_large');
    final nonce = VaultCipher.randomBytes(12);
    final ciphertext =
        await encrypt(_key, nonce, VaultCipher._aad(_context), plaintext);
    if (_disposed) throw StateError('box_locked');
    return _envelope(nonce, ciphertext);
  }

  Map<String, dynamic> _envelope(Uint8List nonce, Uint8List ciphertext) {
    return {
      'format': 'TARA',
      'version': 1,
      'cipher': 'AES-256-GCM',
      'kdf': 'PBKDF2-HMAC-SHA256',
      'iterations': VaultCipher.iterations,
      'salt': base64Encode(_salt),
      'nonce': base64Encode(nonce),
      'ciphertext': base64Encode(ciphertext),
    };
  }

  void dispose() {
    _disposed = true;
    _key.fillRange(0, _key.length, 0);
    data.fillRange(0, data.length, 0);
  }
}

Uint8List encodeVaultJson(Map<String, dynamic> value) =>
    utf8.encode(jsonEncode(value));

Map<String, dynamic> decodeVaultJson(Uint8List bytes,
    {int limit = VaultCipher.maxBytes * 2}) {
  if (bytes.length > limit) {
    throw const VaultException('file_too_large');
  }
  try {
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<String, dynamic>) throw const FormatException();
    return value;
  } on FormatException {
    throw const VaultException('invalid_file');
  }
}
