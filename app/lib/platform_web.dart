import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'dart:ui' show AppLifecycleState;

import 'package:tara_wallet/tara_wallet.dart';
import 'package:web/web.dart' as web;

import 'device_vault.dart';
import 'umbrel_sources.dart' show LocalIndexFailure;

export 'web_password.dart' show createBox, openBox, sealBox;

final bool isMobileBrowser =
    RegExp(
      r'Android|iPhone|iPad|iPod',
      caseSensitive: false,
    ).hasMatch(web.window.navigator.userAgent) ||
    (web.window.navigator.platform == 'MacIntel' &&
        web.window.navigator.maxTouchPoints > 1);

void coverDesktop(bool covered) {
  web.document.documentElement?.classList.toggle('tara-covered', covered);
}

void Function() observeBrowserPresence(
  void Function(AppLifecycleState) change,
) {
  final doc = web.document;
  final win = web.window;
  AppLifecycleState? last;
  Timer? afterBlur;

  void update(AppLifecycleState state) {
    if (last == state) return;
    last = state;
    change(state);
  }

  void readDocument() => update(
    doc.hidden
        ? AppLifecycleState.hidden
        : isMobileBrowser || doc.hasFocus()
        ? AppLifecycleState.resumed
        : AppLifecycleState.inactive,
  );
  final read = ((web.Event _) {
    afterBlur?.cancel();
    readDocument();
  }).toJS;
  final blur = ((web.Event event) {
    if (event.target != win) return;
    afterBlur?.cancel();
    if (doc.hidden || isMobileBrowser) {
      readDocument();
      return;
    }
    // A dropdown may release and reclaim focus in the same event turn.
    // Decide from the settled document, before changing the privacy screen.
    afterBlur = Timer(Duration.zero, readDocument);
  }).toJS;
  final focus = ((web.Event event) {
    if (event.target != win) return;
    afterBlur?.cancel();
    update(doc.hidden ? AppLifecycleState.hidden : AppLifecycleState.resumed);
  }).toJS;
  final interact = ((web.Event event) {
    if (!event.isTrusted || doc.hidden) return;
    if (event.type == 'focusin' && !doc.hasFocus()) return;
    // Cancel a pending blur even if the previous state was already resumed.
    afterBlur?.cancel();
    update(AppLifecycleState.resumed);
  }).toJS;
  final hide = ((web.Event _) {
    afterBlur?.cancel();
    update(AppLifecycleState.hidden);
  }).toJS;
  win.addEventListener('blur', blur);
  win.addEventListener('focus', focus);
  win.addEventListener('pageshow', read);
  win.addEventListener('pagehide', hide);
  doc.addEventListener('visibilitychange', read);
  doc.addEventListener('focusin', interact, true.toJS);
  doc.addEventListener('pointerdown', interact, true.toJS);
  doc.addEventListener('keydown', interact, true.toJS);
  readDocument();
  return () {
    afterBlur?.cancel();
    win.removeEventListener('blur', blur);
    win.removeEventListener('focus', focus);
    win.removeEventListener('pageshow', read);
    win.removeEventListener('pagehide', hide);
    doc.removeEventListener('visibilitychange', read);
    doc.removeEventListener('focusin', interact, true.toJS);
    doc.removeEventListener('pointerdown', interact, true.toJS);
    doc.removeEventListener('keydown', interact, true.toJS);
  };
}

@JS('taraVault.load')
external JSPromise<JSUint8Array?> _load();
@JS('taraVault.save')
external JSPromise<JSAny?> _save(JSUint8Array bytes);
@JS('taraVault.pickBackupFile')
external JSPromise<web.File?> _pickBackupFile();
@JS('taraVault.download')
external void _download(JSUint8Array bytes, String name);

@JS('taraVault.copyText')
external JSPromise<JSAny?> _writeClipboard(JSString text);
@JS('taraVault.supportsClipboardRead')
external bool get supportsClipboardRead;
Future<void> writeClipboard(String text) async {
  await _writeClipboard(text.toJS).toDart;
}

@JS('taraVault.changed')
external JSPromise<JSBoolean> _changed();
@JS('taraVault.lastIssue')
external JSString _lastIssue();
@JS('taraVault.legacyBytes')
external JSPromise<JSUint8Array> _legacyBytes();
@JS('taraVault.discardExportedLegacy')
external JSPromise<JSAny?> _discardExportedLegacy();

@JS('taraVault.saveGuard')
external JSPromise<JSAny?> _saveGuard(JSString guard);

@JS('taraPasskey.available')
external JSPromise<JSBoolean> _passkeyAvailable();
@JS('taraPasskey.save')
external JSPromise<JSAny?> _passkeySave(JSUint8Array bytes);
@JS('taraPasskey.load')
external JSPromise<JSUint8Array> _passkeyLoad();
@JS('taraPasskey.remove')
external void _passkeyRemove();
@JS('taraPasskey.has')
external bool _passkeyHas();

class _BrowserVault
    implements
        SharedDeviceVault,
        TabSyncState,
        WatchVault,
        BiometricVault,
        UnlockGuardStore {
  @override
  Future<void> saveUnlockGuard(Map<String, dynamic> guard) async {
    try {
      await _saveGuard(jsonEncode(guard).toJS).toDart;
    } catch (_) {
      throw VaultException(_lastIssue().toDart);
    }
  }

  @override
  Future<bool> biometricAvailable() async =>
      (await _passkeyAvailable().toDart).toDart;
  @override
  Future<bool> biometricHas(String id) async => id == 'app' && _passkeyHas();
  @override
  Future<void> biometricSave(String id, Uint8List key) async {
    if (id != 'app') throw const VaultException('biometric_app_only');
    try {
      await _passkeySave(key.toJS).toDart;
    } catch (_) {
      throw const VaultException('biometric_unavailable');
    }
  }

  @override
  Future<Uint8List?> biometricLoad(String id) async {
    if (id != 'app') return null;
    try {
      return (await _passkeyLoad().toDart).toDart;
    } catch (_) {
      throw const VaultException('biometric_unavailable');
    }
  }

  @override
  Future<void> biometricRemove(String id) async {
    if (id == 'app') _passkeyRemove();
  }

  @override
  Future<Map<String, dynamic>> watch(
    String operation,
    Map<String, dynamic> request,
  ) async {
    final abort = web.AbortController();
    try {
      final result = await web.window
          .fetch(
            '/api/watch/$operation'.toJS,
            web.RequestInit(
              method: 'POST',
              credentials: 'same-origin',
              mode: 'same-origin',
              redirect: 'error',
              signal: abort.signal,
              headers:
                  {
                        'Content-Type': 'application/json',
                        'X-Tara-Watch': '1',
                      }.jsify()
                      as JSObject,
              body: jsonEncode(request).toJS,
            ),
          )
          .toDart
          .timeout(const Duration(seconds: 60));
      if (!result.ok) {
        throw SourceFailure(FailureKind.http, statusCode: result.status);
      }
      return jsonObject((await result.text().toDart).toDart);
    } finally {
      abort.abort();
    }
  }

  static const _scanKey = 'tara.scan.active';

  @override
  bool get hadActiveScan {
    try {
      return web.window.sessionStorage.getItem(_scanKey) == '1';
    } catch (_) {
      return false;
    }
  }

  @override
  set activeScan(bool value) {
    try {
      if (value) {
        web.window.sessionStorage.setItem(_scanKey, '1');
      } else {
        web.window.sessionStorage.removeItem(_scanKey);
      }
    } catch (_) {
      // A blocked tab store must not interrupt the encrypted wallet write.
    }
  }

  @override
  Future<Uint8List?> load() async {
    try {
      return (await _load().toDart)?.toDart;
    } catch (_) {
      throw VaultException(_lastIssue().toDart);
    }
  }

  @override
  Future<bool> changed() async => (await _changed().toDart).toDart;
  @override
  Future<Uint8List> legacyBytes() async => (await _legacyBytes().toDart).toDart;
  @override
  Future<void> discardExportedLegacy() async {
    await _discardExportedLegacy().toDart;
  }

  @override
  Future<void> save(Uint8List data) async {
    try {
      await _save(data.toJS).toDart;
    } catch (_) {
      throw VaultException(_lastIssue().toDart);
    }
  }

  @override
  Future<Uint8List?> pickBackup() async {
    final web.File? file;
    try {
      file = await _pickBackupFile().toDart;
    } catch (_) {
      throw const VaultException('invalid_file');
    }
    if (file == null) return null;
    if (file.size > VaultCipher.maxBackupFileBytes) {
      throw const VaultException('file_too_large');
    }
    try {
      return (await file.arrayBuffer().toDart).toDart.asUint8List();
    } catch (_) {
      throw const VaultException('invalid_file');
    }
  }

  @override
  Future<bool> exportBackup(Uint8List bytes, String name) async {
    _download(bytes.toJS, name);
    return true;
  }
}

Future<bool> openPublisherLink(String address) async => _openLink(
  web.HTMLAnchorElement()
    ..href = address
    ..target = '_blank'
    ..rel = 'noopener noreferrer',
);

Future<bool> openDonationWallet({
  required bool onchain,
  required String address,
}) async {
  final scheme = onchain ? 'bitcoin' : 'lightning';
  return _openLink(web.HTMLAnchorElement()..href = '$scheme:$address');
}

// Dispatch while the original tap still grants browser user activation.
bool _openLink(web.HTMLAnchorElement link) {
  try {
    web.document.body?.append(link);
    link.click();
    return true;
  } catch (_) {
    return false;
  } finally {
    link.remove();
  }
}

@JS('taraVault.widgetDisplay')
external void _widgetDisplay(JSString json);
void updateWidgetDisplay(String json) => _widgetDisplay(json.toJS);

@JS('taraVault.widgetsWanted')
external bool getWidgetDemand();
@JS('taraVault.widgetUpdate')
external JSPromise<JSBoolean> _widgetUpdate(JSString json, JSBoolean busy);
Future<bool> updateDashboard(String json, bool busy) async =>
    (await _widgetUpdate(json.toJS, busy.toJS).toDart).toDart;

Future<int> saveUmbrelSettings(String json) async {
  final request = web.AbortController();
  try {
    final response = await web.window
        .fetch(
          '/api/settings'.toJS,
          web.RequestInit(
            method: 'PUT',
            mode: 'same-origin',
            credentials: 'same-origin',
            redirect: 'error',
            headers:
                {
                      'Content-Type': 'application/json',
                      'X-Tara-Settings': '1',
                    }.jsify()
                    as JSObject,
            body: json.toJS,
            signal: request.signal,
          ),
        )
        .toDart
        .timeout(const Duration(seconds: 15));
    return response.status;
  } finally {
    request.abort();
  }
}

DeviceVault createVault() => _BrowserVault();
HttpReadTransport createTransport({
  Duration minimumInterval = HttpReadTransport.defaultMinimumInterval,
}) => _BrowserTransport(minimumInterval: minimumInterval);
ElectrumRpc createElectrum(ElectrumEndpoint endpoint) =>
    throw const VaultException('web_esplora_required');
Future<int> prepareOnion() async =>
    throw const VaultException('web_esplora_required');
Future<T> runWork<T>(FutureOr<T> Function() work) => Future(work);

class _BrowserTransport extends HttpReadTransport {
  _BrowserTransport({required super.minimumInterval});
  final _active = <web.AbortController>{};
  static final _relayPath = RegExp(r'^/api/[a-f0-9]{24}/');

  // Local configuration reads must stay responsive while a relay is in backoff.
  @override
  String requestGroup(Uri uri) =>
      uri.path == '/api/settings' || uri.path == '/api/sources'
      ? '${uri.origin}/settings'
      : super.requestGroup(uri);

  @override
  void close() {
    for (final request in _active) {
      request.abort();
    }
    super.close();
  }

  @override
  Future<String> requestOnce(Uri uri, Cancellation? cancellation) async {
    if (uri.origin != Uri.base.origin ||
        !uri.path.startsWith('/api/') ||
        uri.userInfo.isNotEmpty) {
      throw const SourceFailure(FailureKind.malformed);
    }
    final controller = web.AbortController();
    _active.add(controller);
    try {
      // The relay applies its own upstream deadline, including Tor circuit setup.
      final deadline = uri.path.endsWith('/rpc')
          ? const Duration(minutes: 3, seconds: 10)
          : _relayPath.hasMatch(uri.path)
          ? const Duration(seconds: 50)
          : timeout;
      final work = _read(uri, controller.signal).timeout(deadline);
      return await (cancellation?.bind(work) ?? work);
    } on SourceFailure {
      rethrow;
    } on TimeoutException {
      throw const SourceFailure(FailureKind.timeout);
    } on FormatException {
      throw const SourceFailure(FailureKind.malformed);
    } catch (_) {
      throw const SourceFailure(FailureKind.connection);
    } finally {
      controller.abort();
      _active.remove(controller);
    }
  }

  Future<String> _read(Uri uri, web.AbortSignal signal) async {
    final init = web.RequestInit(
      method: 'GET',
      redirect: 'error',
      credentials: 'same-origin',
      cache: 'no-store',
      referrerPolicy: 'no-referrer',
      signal: signal,
    );
    if (uri.path.endsWith('/rpc')) {
      init.headers =
          {'Accept': 'application/x-ndjson, application/json'}.jsify()
              as JSObject;
    }
    final response = await web.window.fetch(uri.toString().toJS, init).toDart;
    if (response.status != 200) {
      if (response.status == 424 && uri.path.endsWith('/rpc')) {
        throw LocalIndexFailure(
          response.headers.get('X-Tara-Electrs'),
          method: response.headers.get('X-Tara-Electrs-Method'),
        );
      }
      final seconds = int.tryParse(response.headers.get('Retry-After') ?? '');
      throw SourceFailure(
        FailureKind.http,
        statusCode: response.status,
        retryAfter: seconds == null || seconds < 0
            ? null
            : Duration(seconds: seconds),
      );
    }
    final reader =
        response.body?.getReader() as web.ReadableStreamDefaultReader?;
    if (reader == null) throw const SourceFailure(FailureKind.malformed);
    final bytes = BytesBuilder(copy: false);
    while (true) {
      final chunk = await reader.read().toDart;
      if (chunk.done) break;
      final data = (chunk.value as JSUint8Array).toDart;
      if (data.length + bytes.length > maxBytes) {
        throw const SourceFailure(FailureKind.malformed);
      }
      bytes.add(data);
    }
    return utf8.decode(bytes.takeBytes());
  }
}
