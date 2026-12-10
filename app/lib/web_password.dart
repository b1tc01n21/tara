import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:tara_wallet/tara_wallet.dart';

@JS('taraVault.derivePasswordKey')
external JSPromise<JSUint8Array> _derivePasswordKey(
  JSUint8Array password,
  JSUint8Array salt,
  int iterations,
);

@JS('taraVault.nativeCipher')
external bool get _nativeCipher;

@JS('taraVault.encryptEnvelope')
external JSPromise<JSUint8Array> _encryptEnvelope(
  JSUint8Array key,
  JSUint8Array iv,
  JSUint8Array aad,
  JSUint8Array plaintext,
);

Future<Map<String, dynamic>> sealBox(OpenedBox box, Uint8List data) async =>
    _nativeCipher
    ? box.sealAsync(
        data,
        (key, nonce, aad, plaintext) async => (await _encryptEnvelope(
          key.toJS,
          nonce.toJS,
          aad.toJS,
          plaintext.toJS,
        ).toDart).toDart,
      )
    : box.seal(data);

@JS('taraVault.decryptEnvelope')
external JSPromise<JSUint8Array> _decryptEnvelope(
  JSUint8Array key,
  JSUint8Array nonce,
  JSUint8Array aad,
  JSUint8Array ciphertext,
);

Future<Uint8List> _decrypt(
  Uint8List key,
  Uint8List nonce,
  Uint8List aad,
  Uint8List ciphertext,
) async => (await _decryptEnvelope(
  key.toJS,
  nonce.toJS,
  aad.toJS,
  ciphertext.toJS,
).toDart).toDart;

Future<Uint8List> _derive(String password, Uint8List salt) async {
  if (password.isEmpty || password.length > 1024) {
    throw const VaultException('wrong_password_or_damaged_file');
  }
  final bytes = utf8.encode(password);
  try {
    if (bytes.length > 1024) {
      throw const VaultException('wrong_password_or_damaged_file');
    }
    return (await _derivePasswordKey(
      bytes.toJS,
      salt.toJS,
      VaultCipher.iterations,
    ).toDart).toDart;
  } finally {
    bytes.fillRange(0, bytes.length, 0);
  }
}

Future<OpenedBox> createBox(String password, Uint8List bytes, String context) =>
    VaultCipher.createAsync(password, bytes, context, _derive);
Future<OpenedBox> openBox(
  Map<String, dynamic> envelope,
  String password,
  String context,
) => VaultCipher.openAsync(
  envelope,
  password,
  context,
  _derive,
  decrypt: _nativeCipher ? _decrypt : null,
);
