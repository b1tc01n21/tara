import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, MethodChannel;
import 'package:tara_wallet/tara_wallet.dart';

import 'device_vault.dart';
import 'tor_network.dart';

const supportsClipboardRead = true;
const isMobileBrowser = false;
void coverDesktop(bool covered) {}
void Function() observeBrowserPresence(
  void Function(AppLifecycleState) change,
) => throw UnsupportedError('Browser only');
Future<void> writeClipboard(String text) =>
    Clipboard.setData(ClipboardData(text: text));

Future<bool> openPublisherLink(String address) async =>
    await const MethodChannel('local.tara.wallet/support')
        .invokeMethod<bool>('openPublisherLink', address) ??
    false;

Future<bool> openDonationWallet({
  required bool onchain,
  required String address,
}) async {
  return await const MethodChannel(
        'local.tara.wallet/support',
      ).invokeMethod<bool>('openDonation', onchain ? 'onchain' : 'lightning') ??
      false;
}

void updateWidgetDisplay(String json) {}
bool getWidgetDemand() => false;
Future<bool> updateDashboard(String json, bool busy) async => false;

Future<int> saveUmbrelSettings(String json) =>
    throw UnsupportedError('Umbrel web only');
DeviceVault createVault() => NativeDeviceVault();
HttpReadTransport createTransport({
  Duration minimumInterval = HttpReadTransport.defaultMinimumInterval,
}) => HttpReadTransport(
  configureClient: TorNetwork.instance.configureHttp,
  minimumInterval: minimumInterval,
);
ElectrumRpc createElectrum(ElectrumEndpoint endpoint) =>
    TorNetwork.instance.electrum(endpoint);
Future<int> prepareOnion() => TorNetwork.instance.ready();
Future<T> runWork<T>(FutureOr<T> Function() work) => Isolate.run(work);

FutureOr<Map<String, dynamic>> sealBox(OpenedBox box, Uint8List data) =>
    box.seal(data);

FutureOr<OpenedBox> createBox(
  String password,
  Uint8List bytes,
  String context,
) => VaultCipher.create(password, bytes, context);
FutureOr<OpenedBox> openBox(
  Map<String, dynamic> envelope,
  String password,
  String context,
) => VaultCipher.open(envelope, password, context);
