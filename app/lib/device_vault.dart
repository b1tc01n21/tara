import 'package:flutter/services.dart';

abstract interface class DeviceVault {
  Future<Uint8List?> load();
  Future<void> save(Uint8List data);
  Future<Uint8List?> pickBackup();
  Future<bool> exportBackup(Uint8List bytes, String name);
}

/// Server revision checks and the one-time transfer from browser storage.
abstract interface class SharedDeviceVault implements DeviceVault {
  Future<bool> changed();
  Future<Uint8List> legacyBytes();
  Future<void> discardExportedLegacy();
}

abstract interface class UnlockGuardStore {
  Future<void> saveUnlockGuard(Map<String, dynamic> guard);
}

abstract interface class WatchVault {
  Future<Map<String, dynamic>> watch(
    String operation,
    Map<String, dynamic> request,
  );
}

/// A single tab remembers an unfinished refresh across a browser reload.
abstract interface class TabSyncState {
  bool get hadActiveScan;
  set activeScan(bool value);
}

/// The native side encrypts local bytes with a device-only OS-protected key.
abstract interface class BiometricVault {
  Future<bool> biometricAvailable();
  Future<bool> biometricHas(String id);
  Future<void> biometricSave(String id, Uint8List key);
  Future<Uint8List?> biometricLoad(String id);
  Future<void> biometricRemove(String id);
}

class NativeDeviceVault implements DeviceVault, BiometricVault {
  static const _channel = MethodChannel('local.tara.wallet/vault');
  Future<String> biometricName() async =>
      await _channel.invokeMethod<String>('biometricName') ?? 'Face ID';
  @override
  Future<bool> biometricAvailable() async {
    try {
      return await _channel.invokeMethod<bool>('biometricAvailable') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> biometricHas(String id) async =>
      await _channel.invokeMethod<bool>('biometricHas', id) ?? false;
  @override
  Future<void> biometricSave(String id, Uint8List key) =>
      _channel.invokeMethod<void>('biometricSave', {'id': id, 'key': key});
  @override
  Future<Uint8List?> biometricLoad(String id) =>
      _channel.invokeMethod<Uint8List>('biometricLoad', id);
  @override
  Future<void> biometricRemove(String id) =>
      _channel.invokeMethod<void>('biometricRemove', id);
  @override
  Future<Uint8List?> load() => _channel.invokeMethod<Uint8List>('loadVault');
  @override
  Future<void> save(Uint8List data) =>
      _channel.invokeMethod<void>('saveVault', data);
  @override
  Future<Uint8List?> pickBackup() =>
      _channel.invokeMethod<Uint8List>('importBackup');
  @override
  Future<bool> exportBackup(Uint8List bytes, String name) async =>
      await _channel.invokeMethod<bool>('exportBackup', {
        'bytes': bytes,
        'name': name,
      }) ??
      false;
}
