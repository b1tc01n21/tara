import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:tara_wallet/tara_wallet.dart';

import 'device_vault.dart';
import 'background_sync.dart';
import 'platform_native.dart'
    if (dart.library.js_interop) 'platform_web.dart'
    as host;
import 'market_cache.dart';
import 'umbrel_sources.dart';

class AccountSession {
  AccountSession(this._account, {this.box});
  WalletAccount? _account;
  bool screenLocked = false;
  WalletAccount? get account => screenLocked ? null : _account;
  set account(WalletAccount? value) {
    _account = value;
  }

  bool get paused => cancellation?.isPaused ?? false;
  OpenedBox? box;
  bool loading = false;
  Object? error;
  SyncProgress? progress;
  String? provider;
  List<ProviderAttempt> failures = [];
  Cancellation? cancellation;
  int generation = 0;
  bool manuallyStopped = false;

  void stop() {
    generation++;
    cancellation?.cancel();
    cancellation = null;
    loading = false;
    progress = null;
  }

  void lock() {
    stop();
    box?.dispose();
    box = null;
    account = null;
    screenLocked = true;
    error = null;
    failures = [];
    provider = null;
  }
}

class WalletController extends ChangeNotifier {
  WalletController(
    this.store, {
    ReadTransport? transport,
    ElectrumFactory? electrumFactory,
    DateTime Function()? now,
  }) : electrumFactory = electrumFactory ?? host.createElectrum,
       transport = transport ?? host.createTransport(),
       _now = now ?? DateTime.now,
       _ownsTransport = transport == null {
    if (store is NativeDeviceVault) {
      backgroundSync = BackgroundSync()..onExpired = expireBackgroundSync;
    }
  }
  BackgroundSync? backgroundSync;
  bool backgrounded = false;
  bool syncRecoveryRequired = false;
  bool _userInitiatedSync = false;
  DateTime? _lastAutomaticRefresh;
  final Map<String, DateTime> _lastRefreshAttempt = {};
  Future<void>? _refreshAllFuture;
  final Map<String, Future<void>> _refreshFutures = {};
  final Map<(String, int), int> _reportedChecks = {};
  int _completedChecks = 0;
  final DateTime Function() _now;
  WalletUnlockGuard _walletGuard = const WalletUnlockGuard();
  DateTime? get walletLockedUntil => _walletGuard.lockedUntil(_now());
  final DeviceVault store;
  final ReadTransport transport;
  final ElectrumFactory electrumFactory;
  final ElectrumPool _scanPool = ElectrumPool();
  final bool _ownsTransport;
  HttpReadTransport? _localMempoolTransport;

  // Share one serial queue across all wallet scans against the local node.
  ReadTransport get _localMempoolReads {
    if (!_ownsTransport) return transport;
    return _localMempoolTransport ??= host.createTransport(
      minimumInterval: Duration.zero,
    );
  }

  WalletDocument? document;
  final Map<String, AccountSession> sessions = {};
  bool ready = false;
  bool appLocked = false;
  bool suspended = false;
  bool busy = false;
  bool amountsHidden = false;

  Future<void> toggleAmounts() async {
    final epoch = _epoch;
    _check(epoch);
    amountsHidden = !amountsHidden;
    _notify();
    try {
      await _exclusive(() async {
        _check(epoch);
        await _commit(document!, epoch);
      });
    } catch (error) {
      storageError = error;
      _notify();
      rethrow;
    }
  }

  Uint8List? pendingBackup;
  Object? storageError;
  FiatQuote? quote;
  Object? quoteError;
  String? quoteProvider;
  List<ProviderAttempt> quoteFailures = [];
  bool quoteLoading = false;
  final Map<String, HistoricalPrices> historicalPrices = {};
  final Map<String, Object> historyErrors = {};
  final Set<String> historyLoading = {};
  final Map<String, DateTime> _historyLoadedAt = {};
  final Map<String, Future<void>> _cacheReads = {};
  final Map<String, DateTime> _historyAttemptAt = {};
  final Map<String, Cancellation> _historyTokens = {};

  bool umbrelConfigured = !kIsWeb;
  UmbrelSources? marketSources;

  bool _currentRates = !kIsWeb;
  bool _priceHistory = !kIsWeb;
  int _sourceGeneration = 0;
  bool get showsCurrentRates => preferences.fiat && _currentRates;
  bool get showsPriceHistory => preferences.fiat && _priceHistory;

  Future<void> useUmbrelSettings({
    required bool changed,
    required bool currentRates,
    required bool priceHistory,
  }) async {
    if (_disposed) return;
    _sourceGeneration++;
    _currentRates = currentRates;
    _priceHistory = priceHistory;
    if (changed) {
      for (final session in sessions.values) {
        session.stop();
      }
      _quoteCancellation?.cancel();
      _quoteCancellation = null;
      quoteLoading = false;
      quote = null;
      quoteProvider = null;
      quoteError = null;
      quoteFailures = [];
      marketSources = null;
      historyErrors.clear();
      _cancelHistoryRequests();
      historicalPrices.clear();
      _historyLoadedAt.clear();
      _historyAttemptAt.clear();
      _lastAutomaticRefresh = null;
      _lastRefreshAttempt.clear();
      await Future.wait(_refreshFutures.values.toList());
    }
    if (_disposed) return;
    umbrelConfigured = true;
    _notify();
    if (unlockedAccounts.isNotEmpty) ensureMarketData();
    unawaited(refreshAutomatically());
  }

  Future<UmbrelSources> umbrelSources(Cancellation cancellation) async {
    final generation = _sourceGeneration;
    final sources = await UmbrelSources.load(Uri.base, transport, cancellation);
    cancellation.check();
    if (!_disposed && umbrelConfigured && generation == _sourceGeneration) {
      final current = sources.price != null;
      final history = sources.hasPriceHistory;
      final changed = _currentRates != current || _priceHistory != history;
      marketSources = sources;
      _currentRates = current;
      _priceHistory = history;
      if (changed) _notify();
    }
    return sources;
  }

  void ensureMarketData({bool forceHistory = false}) {
    if (!umbrelConfigured || !preferences.fiat || appLocked || _disposed) {
      return;
    }
    if (showsCurrentRates &&
        !quoteLoading &&
        (quote?.currency != preferences.currency ||
            _now().difference(quote!.retrievedAt).abs() >
                const Duration(minutes: 5))) {
      unawaited(refreshQuote());
    }
    if (!showsPriceHistory) return;
    final currency = preferences.currency;
    final restore = _cacheReads.putIfAbsent(currency, () async {
      if (store is! NativeDeviceVault) return;
      final cached = await MarketCache.read(currency);
      if (_disposed ||
          cached == null ||
          historicalPrices.containsKey(currency)) {
        return;
      }
      historicalPrices[currency] = cached.$1;
      _historyLoadedAt[currency] = cached.$2;
      _notify();
    });
    unawaited(restore.then((_) => loadHistoricalPrices(force: forceHistory)));
  }

  void _cancelHistoryRequests() {
    for (final token in _historyTokens.values) {
      token.cancel();
    }
    _historyTokens.clear();
    historyLoading.clear();
  }

  Future<void> loadHistoricalPrices({bool force = false}) async {
    if (!showsPriceHistory) return;
    final currency = preferences.currency;
    final now = _now();
    DateTime? firstTransaction;
    for (final account in unlockedAccounts) {
      for (final tx
          in account.snapshot?.transactions ?? <BitcoinTransaction>[]) {
        final date = tx.blockTime;
        if (tx.confirmed &&
            date != null &&
            (firstTransaction == null || date.isBefore(firstTransaction))) {
          firstTransaction = date;
        }
      }
    }
    final cached = historicalPrices[currency];
    final coversStart =
        firstTransaction == null || cached?.at(firstTransaction) != null;
    final loaded = _historyLoadedAt[currency];
    final attempted = _historyAttemptAt[currency];
    if (!umbrelConfigured ||
        !preferences.fiat ||
        appLocked ||
        _disposed ||
        historyLoading.contains(currency) ||
        (!force &&
            ((loaded != null &&
                    cached != null &&
                    coversStart &&
                    now.difference(loaded) < const Duration(hours: 1)) ||
                (attempted != null &&
                    now.difference(attempted) <
                        const Duration(seconds: 30))))) {
      return;
    }
    final token = Cancellation();
    final epoch = _epoch;
    _historyTokens[currency] = token;
    _historyAttemptAt[currency] = now;
    historyLoading.add(currency);
    historyErrors.remove(currency);
    _notify();
    bool current() =>
        !_disposed &&
        epoch == _epoch &&
        !appLocked &&
        identical(_historyTokens[currency], token) &&
        preferences.currency == currency;
    try {
      final webSources = kIsWeb ? await umbrelSources(token) : null;
      if (!current()) return;
      if (webSources != null && !webSources.hasPriceHistory) return;
      final prices = await HistoricalPrices.fetch(
        transport,
        currency,
        cancellation: token,
        allowFallback: webSources?.backfill ?? preferences.quoteFallback,
        primaryEndpoints: webSources?.historyEndpoints(currency),
        backupEndpoint: webSources?.backfillUri,
        requiredFrom: firstTransaction,
        now: now.toUtc(),
        previous: cached,
        onPartial: (value) {
          if (current()) {
            historicalPrices[currency] = value;
            _notify();
          }
        },
      );
      if (current()) {
        historicalPrices[currency] = prices;
        _historyLoadedAt[currency] = now;
        if (store is NativeDeviceVault) {
          unawaited(MarketCache.write(prices, now));
        }
      }
    } catch (error) {
      if (current()) historyErrors[currency] = error;
    } finally {
      if (identical(_historyTokens[currency], token)) {
        _historyTokens.remove(currency);
        historyLoading.remove(currency);
      }
      _notify();
    }
  }

  bool biometricsAvailable = false;
  String biometricName = kIsWeb ? 'Passkey' : 'Face ID';
  bool authenticating = false;
  final Set<String> biometricIds = {};
  OpenedBox? _appBox;
  // Only the encrypted startup envelope is kept pending password entry.
  Map<String, dynamic>? _initialLocked;
  Cancellation? _quoteCancellation;
  int _epoch = 0;
  bool _disposed = false;
  Future<void> _walletAttempts = Future<void>.value();
  Future<void> _writes = Future<void>.value();

  WalletPreferences get preferences =>
      document?.preferences ?? const WalletPreferences();
  bool get hasAppPassword => appLocked || _appBox != null;
  List<AccountRecord> get visibleRecords => appLocked
      ? []
      : document?.records
                .where(
                  (record) =>
                      record.privacy != AccountPrivacy.hidden ||
                      sessions[record.id]?.account != null,
                )
                .toList() ??
            [];
  List<WalletAccount> get unlockedAccounts => visibleRecords
      .map((r) => sessions[r.id]?.account)
      .whereType<WalletAccount>()
      .toList();
  static ({int confirmed, int pending})? balanceOf(
    List<WalletAccount> wallets,
  ) {
    if (wallets.isEmpty) return null;
    var confirmed = 0;
    var pending = 0;
    for (final wallet in wallets) {
      final snapshot = wallet.snapshot;
      if (snapshot == null) return null;
      confirmed += snapshot.confirmedSats;
      pending += snapshot.pendingDeltaSats;
    }
    return (confirmed: confirmed, pending: pending);
  }

  int? get confirmedTotal => balanceOf(unlockedAccounts)?.confirmed;
  int? get pendingTotal => balanceOf(unlockedAccounts)?.pending;

  bool get anyLoading => sessions.values.any((s) => s.loading);
  bool get anyRunning => sessions.values.any((s) => s.loading && !s.paused);
  bool get anyAccountError =>
      visibleRecords.any((r) => sessions[r.id]?.error != null);

  void _notify() {
    if (!_disposed) {
      if (backgrounded && !authenticating) {
        for (final record in document?.records ?? <AccountRecord>[]) {
          if (record.privacy != AccountPrivacy.open) {
            sessions[record.id]?.screenLocked = true;
          }
        }
        if (_appBox != null) appLocked = true;
      }
      _releaseLockedIfIdle();
      // The visible page will render the latest state on resume.
      if (!kIsWeb || !backgrounded) notifyListeners();
      if (backgroundSync == null) return;
      final running = sessions.values.where((s) => s.loading && !s.paused);
      for (final entry in sessions.entries) {
        if (!entry.value.loading) continue;
        final identity = (entry.key, entry.value.generation);
        final checked = entry.value.progress?.checked ?? 0;
        final previous = _reportedChecks[identity] ?? 0;
        if (checked > previous) _completedChecks += checked - previous;
        _reportedChecks[identity] = checked;
      }
      unawaited(
        backgroundSync?.update(
          active: running.isNotEmpty,
          checked: _completedChecks,
          total:
              _completedChecks +
              running.fold(
                0,
                (sum, s) =>
                    sum +
                    ((s.progress?.total ?? 0) - (s.progress?.checked ?? 0))
                        .clamp(0, 100000000),
              ),
          userInitiated: _userInitiatedSync,
          german:
              preferences.language == 'de' || preferences.language == 'system',
        ),
      );
      if (!anyLoading) {
        _reportedChecks.clear();
        _completedChecks = 0;
      }
    }
  }

  void togglePause(String id) {
    final session = sessions[id];
    if (session == null || !session.loading) return;
    if (session.paused) {
      _userInitiatedSync = true;
      session.cancellation?.resume();
    } else {
      session.cancellation?.pause();
    }
    _notify();
  }

  /// Cover and lock access immediately, while already-authorized work keeps its
  /// in-memory keys until its encrypted result has been saved.
  void enterBackground() {
    backgrounded = true;
    if (authenticating) return;
    for (final record in document?.records ?? <AccountRecord>[]) {
      if (record.privacy != AccountPrivacy.open) {
        sessions[record.id]?.screenLocked = true;
      }
    }
    if (_appBox != null) appLocked = true;
    _releaseLockedIfIdle();
    _notify();
  }

  void _releaseLockedIfIdle() {
    if (anyLoading || _refreshAllFuture != null || _refreshFutures.isNotEmpty) {
      return;
    }
    for (final session in sessions.values) {
      if (session.screenLocked &&
          (session._account != null || session.box != null)) {
        session.lock();
      }
    }
    if (appLocked && _appBox != null) {
      _appBox!.dispose();
      _appBox = null;
      document = null;
      for (final session in sessions.values) {
        session.lock();
      }
      sessions.clear();
    }
  }

  void expireBackgroundSync() {
    for (final session in sessions.values) {
      if (session.loading) {
        session.stop();
        session.error = const SourceFailure(FailureKind.cancelled);
      }
    }
    _releaseLockedIfIdle();
    _notify();
  }

  void _check(int epoch) {
    if (_disposed || epoch != _epoch || document == null) {
      throw const VaultException('operation_cancelled');
    }
  }

  Future<void> initialize() async {
    _initialLocked = null;
    ready = false;
    storageError = null;
    biometricsAvailable = false;
    biometricIds.clear();
    _notify();
    try {
      syncRecoveryRequired = store is TabSyncState
          ? (store as TabSyncState).hadActiveScan
          : await backgroundSync?.wasInterrupted() ?? false;
      if (store case final BiometricVault biometric) {
        try {
          biometricsAvailable = await biometric.biometricAvailable();
          if (biometricsAvailable && store is NativeDeviceVault) {
            biometricName = await (store as NativeDeviceVault).biometricName();
          }
          if (biometricsAvailable && await biometric.biometricHas('app')) {
            biometricIds.add('app');
          }
        } catch (_) {
          // An optional authentication service must not make the actual vault
          // unreadable. Password authentication remains available.
          biometricsAvailable = false;
          biometricIds.clear();
        }
      }
      final bytes = await store.load();
      if (_disposed) return;
      if (bytes == null) {
        _install(
          kIsWeb
              ? WalletDocument(
                  preferences: const WalletPreferences(
                    protocol: BlockchainProtocol.esplora,
                    autoRefresh: true,
                    showTotalBalance: true,
                    fallback: false,
                  ),
                  records: [],
                )
              : WalletDocument.empty(),
        );
      } else {
        final local = decodeVaultJson(bytes);
        if (local['amountsHidden'] != null && local['amountsHidden'] is! bool) {
          throw const VaultException('invalid_file');
        }
        amountsHidden = local['amountsHidden'] as bool? ?? false;
        _walletGuard = WalletUnlockGuard.fromJson(local['walletUnlockGuard']);
        if (local['version'] != 1 ||
            local['password'] is! bool ||
            local['data'] is! Map<String, dynamic>) {
          throw const VaultException('invalid_file');
        }
        if (local['password'] == true) {
          if (store is SharedDeviceVault) _initialLocked = local;
          appLocked = true;
          document = null;
        } else {
          _install(
            WalletDocument.fromJson(local['data'] as Map<String, dynamic>),
          );
        }
      }
    } catch (error) {
      storageError = error;
      document = null;
    } finally {
      ready = true;
      _notify();
    }
    await _clearWalletBiometrics();
    if (document != null && !suspended) {
      unawaited(refreshAutomatically());
    }
  }

  bool _checkingShared = false;
  bool sharedOffline = false;

  /// Poll the revision without downloading the wallet; serialize installation
  /// of a changed revision with local writes. Return true to dismiss stale UI.
  Future<bool> refreshSharedVault() async {
    final shared = store;
    if (shared is! SharedDeviceVault ||
        !ready ||
        _disposed ||
        backgrounded ||
        authenticating ||
        _checkingShared ||
        (document == null && !appLocked)) {
      return false;
    }
    _checkingShared = true;
    try {
      final changed = await shared.changed();
      if (sharedOffline && !_disposed) {
        sharedOffline = false;
        _notify();
      }
      if (!changed && !_disposed && !backgrounded) await _checkWatchUpdates();
      if (!changed || _disposed || backgrounded) return false;
      return await _exclusive(() async {
        if (_disposed || backgrounded || !await shared.changed()) return false;
        _initialLocked = null;
        final bytes = await shared.load();
        if (_disposed) return false;
        try {
          if (bytes == null) throw const VaultException('invalid_file');
          return _applyShared(decodeVaultJson(bytes));
        } catch (error) {
          _epoch++;
          for (final session in sessions.values) {
            session.lock();
          }
          sessions.clear();
          _appBox?.dispose();
          _appBox = null;
          document = null;
          appLocked = false;
          storageError = error;
          return true;
        } finally {
          bytes?.fillRange(0, bytes.length, 0);
          _notify();
        }
      });
    } catch (_) {
      if (!sharedOffline && !_disposed) {
        sharedOffline = true;
        _notify();
      }
      return false;
    } finally {
      _checkingShared = false;
    }
  }

  bool _applyShared(Map<String, dynamic> wrapper) {
    final oldPrefs = preferences;
    final oldVisible = visibleRecords.map((r) => r.id).toSet();
    final oldUnlocked = sessions.entries
        .where((e) => e.value.account != null)
        .map((e) => e.key)
        .toSet();
    final wasLocked = appLocked;
    final oldBox = _appBox;
    final data = object(wrapper['data']);
    final protected = wrapper['password'];
    if (wrapper['version'] != 1 || protected is! bool) {
      throw const VaultException('invalid_file');
    }
    OpenedBox? nextBox;
    WalletDocument? next;
    if (protected && oldBox != null && !appLocked) {
      try {
        nextBox = oldBox.reopen(data);
      } on VaultException {
        /* A changed password locks this device. */
      }
    }
    if (!protected || nextBox != null) {
      next = WalletDocument.fromJson(
        nextBox == null ? data : decodeVaultJson(nextBox.data),
      );
    }
    _epoch++;
    _quoteCancellation?.cancel();
    quoteLoading = false;
    _cancelHistoryRequests();
    amountsHidden = wrapper['amountsHidden'] == true;
    _walletGuard = WalletUnlockGuard.fromJson(wrapper['walletUnlockGuard']);
    if (next == null) {
      for (final session in sessions.values) {
        session.lock();
      }
      sessions.clear();
      document = null;
      appLocked = true;
    } else {
      final retained = <String, (WalletAccount, OpenedBox)>{};
      for (final r in next.records) {
        final session = sessions[r.id];
        if (session?.account == null ||
            session?.box == null ||
            r.encrypted == null ||
            backgrounded) {
          continue;
        }
        OpenedBox? reopened;
        try {
          reopened = session!.box!.reopen(r.encrypted!);
          retained[r.id] = (
            WalletAccount.fromJson(decodeVaultJson(reopened.data)),
            reopened,
          );
        } on VaultException {
          reopened?.dispose();
        }
      }
      _install(next);
      for (final entry in retained.entries) {
        final session = sessions[entry.key]!;
        session.account = entry.value.$1;
        session.box = entry.value.$2;
      }
    }
    oldBox?.dispose();
    _appBox = nextBox;
    storageError = null;
    if (oldPrefs.currency != preferences.currency || appLocked) {
      quote = null;
      quoteProvider = null;
      historicalPrices.clear();
    }
    if (next != null && unlockedAccounts.isNotEmpty && !backgrounded) {
      ensureMarketData();
    }
    return wasLocked != appLocked ||
        oldVisible
            .difference(visibleRecords.map((r) => r.id).toSet())
            .isNotEmpty ||
        oldUnlocked.any((id) => sessions[id]?.account == null) ||
        jsonEncode(oldPrefs.toJson()) != jsonEncode(preferences.toJson());
  }

  Future<bool> legacyPasswordRequired() async {
    final bytes = await (store as SharedDeviceVault).legacyBytes();
    try {
      return decodeVaultJson(bytes)['password'] == true;
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<bool> exportLegacy(String backupPassword, String? oldPassword) async {
    final bytes = await (store as SharedDeviceVault).legacyBytes();
    OpenedBox? box;
    try {
      final wrapper = decodeVaultJson(bytes);
      final data = object(wrapper['data']);
      if (wrapper['password'] == true) {
        box = await _openBox(data, oldPassword ?? '', 'app');
      }
      final doc = WalletDocument.fromJson(
        box == null ? data : decodeVaultJson(box.data),
      );
      final sealed = await _encryptBackup(
        backupPassword,
        encodeVaultJson(doc.toJson()),
      );
      return await store.exportBackup(sealed, _backupFilename());
    } finally {
      box?.dispose();
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<void> finishLegacyExport() async {
    await (store as SharedDeviceVault).discardExportedLegacy();
    await initialize();
  }

  Future<void> _clearWalletBiometrics() async {
    if (kIsWeb || store is! BiometricVault) return;
    final biometric = store as BiometricVault;
    for (final record in document?.records ?? <AccountRecord>[]) {
      await biometric.biometricRemove(record.id);
      biometricIds.remove(record.id);
    }
    _notify();
  }

  Future<void> setBiometrics(String id, bool enabled) async {
    if (id != 'app' && enabled) {
      throw const VaultException('biometric_app_only');
    }
    if (!biometricsAvailable || store is! BiometricVault) return;
    final biometric = store as BiometricVault;
    final epoch = _epoch;
    _check(epoch);
    if (!enabled) {
      await biometric.biometricRemove(id);
      biometricIds.remove(id);
      _notify();
      return;
    }
    final box = _appBox;
    if (box == null) throw const VaultException('account_locked');
    final key = box.biometricUnlockKey();
    authenticating = true;
    try {
      await biometric.biometricSave(id, key);
      _check(epoch);
      if (!identical(box, _appBox)) {
        throw const VaultException('operation_cancelled');
      }
      biometricIds.add(id);
    } catch (_) {
      await biometric.biometricRemove(id);
      rethrow;
    } finally {
      key.fillRange(0, key.length, 0);
      authenticating = false;
      _notify();
    }
  }

  Future<bool> unlockWithBiometrics(String id) async {
    if (id != 'app' ||
        !biometricIds.contains('app') ||
        store is! BiometricVault) {
      return false;
    }
    final epoch = _epoch;
    authenticating = true;
    Uint8List? key;
    OpenedBox? box;
    try {
      key = await (store as BiometricVault).biometricLoad('app');
      if (key == null) return false;
      if (_disposed || epoch != _epoch) {
        throw const VaultException('operation_cancelled');
      }
      await _writes;
      _initialLocked = null;
      final bytes = await store.load();
      if (bytes == null) throw const VaultException('invalid_file');
      final local = decodeVaultJson(bytes);
      if (local['password'] != true) return false;
      box = VaultCipher.openWithKey(
        local['data'] as Map<String, dynamic>,
        key,
        'app',
      );
      if (_disposed || epoch != _epoch || backgrounded) {
        throw const VaultException('operation_cancelled');
      }
      if (appLocked && document != null && _appBox != null) {
        appLocked = false;
        unawaited(refreshAutomatically());
        return true;
      }
      _install(WalletDocument.fromJson(decodeVaultJson(box.data)));
      _appBox = box;
      box = null;
      await _clearWalletBiometrics();
      if (!suspended) unawaited(refreshAutomatically());
      return true;
    } finally {
      box?.dispose();
      key?.fillRange(0, key.length, 0);
      authenticating = false;
      _notify();
    }
  }

  void _install(WalletDocument value) {
    _initialLocked = null;
    for (final session in sessions.values) {
      session.lock();
    }
    sessions.clear();
    document = value;
    for (final record in value.records) {
      sessions[record.id] = AccountSession(record.account);
    }
    appLocked = false;
  }

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _writes.then((_) => action());
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<Map<String, dynamic>> _sealDocument(
    OpenedBox box,
    Map<String, dynamic> document,
  ) async {
    final bytes = encodeVaultJson(document);
    try {
      return await host.sealBox(box, bytes);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<Uint8List> _localBytes(WalletDocument value, OpenedBox? box) async =>
      encodeVaultJson({
        'version': 1,
        'password': box != null,
        'walletUnlockGuard': _walletGuard.toJson(),
        'amountsHidden': amountsHidden,
        'data': box == null
            ? value.toJson()
            : await _sealDocument(box, value.toJson()),
      });

  Future<void> _commit(WalletDocument next, int epoch) async {
    _check(epoch);
    final bytes = await _localBytes(next, _appBox);
    try {
      _check(epoch);
      await store.save(bytes);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
    _check(epoch);
    document = next;
    storageError = null;
  }

  Future<String?> _registerWatch(WalletAccount account, OpenedBox? box) async {
    if (store is! WatchVault || box == null) return null;
    final result = await (store as WatchVault).watch('register', {
      'token': box.watchToken(account.keys.map((k) => k.id)),
      'keys': [
        for (final k in account.keys)
          {'key': k.canonicalXpub, 'kind': k.kind.name},
      ],
    });
    return hashString(result['id']);
  }

  Future<void> _forgetWatch(String? id) async {
    if (store is WatchVault && id != null) {
      await (store as WatchVault).watch('forget', {'id': id});
    }
  }

  Future<void> _acceptWatchSnapshot(String id) async {
    final session = sessions[id];
    final box = session?.box;
    if (store is! WatchVault || session?.account == null || box == null) return;
    final epoch = _epoch;
    final keys = session!.account!.keys;
    final response = await (store as WatchVault).watch('read', {
      'token': box.watchToken(keys.map((k) => k.id)),
    });
    final data = response['snapshot'];
    if (data == null) return;
    final snapshot = snapshotFromJson(object(data));
    await _exclusive(() async {
      final account = session.account;
      if (_disposed ||
          epoch != _epoch ||
          !identical(session.box, box) ||
          account == null ||
          !listEquals(keys, account.keys) ||
          (account.snapshot != null &&
              !snapshot.fetchedAt.isAfter(account.snapshot!.fetchedAt))) {
        return;
      }
      final updated = account.withSnapshot(snapshot);
      await _commit(_replacing(id, updated), epoch);
      if (session.account != null && identical(session.box, box)) {
        session.account = updated;
      }
      _notify();
    });
  }

  Future<void> _checkWatchUpdates() async {
    if (store is! WatchVault || appLocked || anyLoading || document == null) {
      return;
    }
    final records = document!.records
        .where((r) => r.watchId != null && sessions[r.id]?.account != null)
        .toList();
    if (records.isEmpty) return;
    final times = await (store as WatchVault).watch('updates', {
      'ids': [for (final r in records) r.watchId],
    });
    for (final r in records) {
      final time = times[r.watchId];
      final session = sessions[r.id];
      if (time is! String || session?.account == null) continue;
      final updated = DateTime.tryParse(time);
      final cached = session!.account!.snapshot?.fetchedAt;
      if (updated != null && (cached == null || updated.isAfter(cached))) {
        await _acceptWatchSnapshot(r.id);
      }
    }
  }

  Future<void> _afterWalletUnlock(String id) async {
    if (store is! WatchVault) {
      await refreshIfMissing(id);
      return;
    }
    final session = sessions[id];
    final box = session?.box;
    final account = session?.account;
    if (box == null || account == null) return;
    final epoch = _epoch;
    try {
      final handle = await _registerWatch(account, box);
      await _exclusive(() async {
        if (_disposed ||
            epoch != _epoch ||
            !identical(session!.box, box) ||
            session.account == null ||
            !listEquals(session.account!.keys, account.keys)) {
          return;
        }
        final records = document!.records;
        final r = records.firstWhere((r) => r.id == id);
        if (r.watchId != handle) {
          final updated = AccountRecord(
            id: id,
            privacy: r.privacy,
            label: r.label,
            encrypted: r.encrypted,
            watchId: handle,
          );
          await _commit(
            WalletDocument(
              preferences: preferences,
              records: [
                for (final item in records) item.id == id ? updated : item,
              ],
            ),
            epoch,
          );
        }
      });
      if (!identical(session?.box, box)) return;
      await _acceptWatchSnapshot(id);
    } catch (error) {
      if (!_disposed && epoch == _epoch && identical(session?.box, box)) {
        session!.error = error;
        _notify();
      }
    }
    if (!suspended && !_disposed && identical(session?.box, box)) {
      if (_waitingForUnlock.remove(id) || _refreshAllFuture != null) {
        await refresh(id);
      } else {
        await refreshIfMissing(id);
      }
    }
  }

  final _waitingForUnlock = <String>{};

  Future<void> _refreshLocked(AccountRecord record) async {
    final service = store as WatchVault;
    final watchId = record.watchId!;
    final session = sessions[record.id]!;
    final epoch = _epoch;
    final token = Cancellation();
    session.cancellation = token;
    session.loading = true;
    session.error = null;
    _notify();
    try {
      var result = await service.watch('refresh', {
        'id': watchId,
        'gap': preferences.gapLimit,
      });
      while (result['state'] == 'queued' || result['state'] == 'running') {
        await token.bind(Future<void>.delayed(const Duration(seconds: 1)));
        result = await token.bind(service.watch('status', {'id': watchId}));
      }
      token.check();
      if (result['state'] != 'done') {
        throw const SourceFailure(FailureKind.connection);
      }
      if (epoch == _epoch && session.account != null) {
        await _acceptWatchSnapshot(record.id);
      }
    } catch (error) {
      if (identical(session.cancellation, token)) session.error = error;
    } finally {
      if (identical(session.cancellation, token)) {
        session.loading = false;
        session.cancellation = null;
        _notify();
      }
    }
  }

  Future<void> addAccount(
    WalletAccount account,
    AccountPrivacy privacy,
    String password,
  ) async {
    final epoch = _epoch;
    _check(epoch);
    final id = VaultCipher.newId();
    OpenedBox? box;
    if (privacy != AccountPrivacy.open) {
      final bytes = encodeVaultJson(account.toJson());
      box = await _createBox(password, bytes, 'account/$id');
    }
    try {
      await _exclusive(() async {
        _check(epoch);
        final existingKeys = sessions.values
            .expand((s) => s.account?.keys ?? <WatchKey>[])
            .toList();
        if (account.keys.any((key) => existingKeys.any(key.overlapsWith))) {
          throw const VaultException('duplicate_public_key');
        }
        final record = AccountRecord(
          id: id,
          privacy: privacy,
          label: privacy == AccountPrivacy.hidden ? null : account.name,
          account: privacy == AccountPrivacy.open ? account : null,
          encrypted: box?.sealJson(account.toJson()),
          watchId: await _registerWatch(account, box),
        );
        final next = WalletDocument(
          preferences: preferences,
          records: [...document!.records, record],
        );
        await _commit(next, epoch);
        sessions[id] = AccountSession(account, box: box);
        _notify();
      });
    } catch (_) {
      box?.dispose();
      rethrow;
    }
    unawaited(_refreshNewWallet(id, epoch));
  }

  Future<void> _refreshNewWallet(String id, int epoch) async {
    // Let the web form close and paint the saved wallet before deriving addresses.
    if (kIsWeb) await SchedulerBinding.instance.endOfFrame;
    final session = sessions[id];
    if (_disposed ||
        _epoch != epoch ||
        suspended ||
        backgrounded ||
        session?.account == null ||
        session!.manuallyStopped) {
      return;
    }
    _userInitiatedSync = true;
    unawaited(refresh(id));
    unawaited(refreshQuote());
  }

  Future<void> addKey(String id, WatchKey key) async {
    final epoch = _epoch;
    await _exclusive(() async {
      _check(epoch);
      final session = sessions[id]!;
      final account = session.account;
      if (account == null) throw const VaultException('account_locked');
      if (sessions.values.any(
        (s) => s.account?.keys.any(key.overlapsWith) ?? false,
      )) {
        throw const VaultException('duplicate_public_key');
      }
      session.stop();
      final nextAccount = WalletAccount(
        name: account.name,
        keys: [...account.keys, key],
        performanceStartDate: account.performanceStartDate,
        performanceStartEnabled: account.performanceStartEnabled,
      );
      final oldWatch = document!.records.firstWhere((r) => r.id == id).watchId;
      final watch = await _registerWatch(nextAccount, session.box);
      await _commit(_replacing(id, nextAccount, watchId: watch), epoch);
      if (watch != oldWatch) await _forgetWatch(oldWatch);
      session.account = nextAccount;
      _notify();
    });
    if (!suspended) {
      _userInitiatedSync = true;
      unawaited(refresh(id));
    }
  }

  WalletDocument _replacing(
    String id,
    WalletAccount account, {
    String? watchId,
  }) => WalletDocument(
    preferences: preferences,
    records: document!.records
        .map(
          (r) => r.id != id
              ? r
              : AccountRecord(
                  id: r.id,
                  privacy: r.privacy,
                  watchId: watchId ?? r.watchId,
                  label: r.privacy == AccountPrivacy.hidden
                      ? null
                      : account.name,
                  account: r.privacy == AccountPrivacy.open ? account : null,
                  encrypted: r.privacy == AccountPrivacy.open
                      ? null
                      : sessions[id]!.box!.sealJson(account.toJson()),
                ),
        )
        .toList(),
  );

  Future<void> removeAccount(String id) async {
    final epoch = _epoch;
    await _exclusive(() async {
      _check(epoch);
      final watchId = document!.records
          .where((r) => r.id == id)
          .firstOrNull
          ?.watchId;
      sessions[id]?.stop();
      await _commit(
        WalletDocument(
          preferences: preferences,
          records: document!.records.where((r) => r.id != id).toList(),
        ),
        epoch,
      );
      sessions.remove(id)?.lock();
      _waitingForUnlock.remove(id);
      await _forgetWatch(watchId);
      if (biometricIds.remove(id) && store is BiometricVault) {
        await (store as BiometricVault).biometricRemove(id);
      }
      _notify();
    });
  }

  Future<void> setPerformanceStart(
    String id,
    DateTime? date,
    bool enabled,
  ) async {
    if ((enabled && date == null) ||
        (date != null && (date.year < 2009 || date.isAfter(_now())))) {
      throw const VaultException('invalid_date');
    }
    final epoch = _epoch;
    await _exclusive(() async {
      _check(epoch);
      final session = sessions[id];
      final account = session?.account;
      if (session == null || account == null) {
        throw const VaultException('account_locked');
      }
      var start = date?.toUtc();
      if (store is SharedDeviceVault && start != null) {
        final first = account.snapshot?.firstConfirmedTransactionTime
            ?.toLocal();
        if (first == null ||
            start.isBefore(DateTime(first.year, first.month, first.day)) ||
            first.isAfter(_now())) {
          throw const VaultException('invalid_date');
        }
        // A date picker returns midnight, even for an afternoon's first receipt.
        start = account.snapshot!.boundedPerformanceStart(start)?.toUtc();
      }
      final next = WalletAccount(
        name: account.name,
        keys: account.keys,
        snapshot: account.snapshot,
        performanceStartDate: start,
        performanceStartEnabled: enabled,
      );
      await _commit(_replacing(id, next), epoch);
      session.account = next;
      _notify();
    });
  }

  Future<void> renameAccount(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 80) {
      throw const VaultException('invalid_wallet_name');
    }
    final epoch = _epoch;
    await _exclusive(() async {
      _check(epoch);
      final session = sessions[id];
      final account = session?.account;
      if (session == null || account == null) {
        throw const VaultException('operation_cancelled');
      }
      final renamed = WalletAccount(
        name: trimmed,
        performanceStartDate: account.performanceStartDate,
        performanceStartEnabled: account.performanceStartEnabled,
        keys: account.keys,
        snapshot: account.snapshot,
      );
      try {
        await _commit(_replacing(id, renamed), epoch);
        session.account = renamed;
      } finally {
        _notify();
      }
    });
  }

  Future<void> unlockAccount(String password, {String? id}) =>
      _checkAccountPassword(password, id: id);

  Future<void> _checkAccountPassword(
    String password, {
    String? id,
    OpenedBox? verifyOnly,
  }) async {
    final epoch = _epoch;
    // Serialize password attempts, but leave the vault write queue available
    // while the browser derives the password key.
    final attempt = _walletAttempts.then((_) async {
      final candidates = await _exclusive(() async {
        _check(epoch);
        await _saveWalletGuard(_walletGuard.reserve(_now()), epoch);
        return document!.records
            .where(
              (r) =>
                  r.encrypted != null &&
                  (id != null
                      ? r.id == id
                      : r.privacy == AccountPrivacy.hidden &&
                            sessions[r.id]?.account == null),
            )
            .toList();
      });
      for (final record in candidates) {
        OpenedBox? box;
        try {
          box = await _openBox(
            record.encrypted!,
            password,
            'account/${record.id}',
          );
        } on VaultException catch (error) {
          if (error.code == 'wrong_password_or_damaged_file') continue;
          rethrow;
        }
        try {
          await _exclusive(() async {
            _check(epoch);
            final latest = document!.records
                .where((r) => r.id == record.id)
                .firstOrNull;
            if (backgrounded || latest?.encrypted == null) {
              throw const VaultException('operation_cancelled');
            }
            if (!identical(latest!.encrypted, record.encrypted)) {
              final fresh = box!.reopen(latest.encrypted!);
              box!.dispose();
              box = fresh;
            }
            if (verifyOnly != null) {
              final session = sessions[record.id];
              if (session?.account == null ||
                  !identical(session?.box, verifyOnly)) {
                throw const VaultException('operation_cancelled');
              }
              await _saveWalletGuard(const WalletUnlockGuard(), epoch);
              return;
            }
            final account = WalletAccount.fromJson(decodeVaultJson(box!.data));
            if (sessions.entries.any(
              (e) =>
                  e.key != record.id &&
                  e.value.account?.keys.any(
                        (k) => account.keys.any(k.overlapsWith),
                      ) ==
                      true,
            )) {
              throw const VaultException('duplicate_public_key');
            }
            await _saveWalletGuard(const WalletUnlockGuard(), epoch);
            if (backgrounded) throw const VaultException('operation_cancelled');
            final session = sessions[record.id]!;
            session.box?.dispose();
            session.box = box;
            box = null;
            session.account = account;
            session.screenLocked = false;
            _notify();
          });
          if (!suspended && verifyOnly == null) {
            unawaited(_afterWalletUnlock(record.id));
            unawaited(refreshQuote());
          }
          return;
        } finally {
          box?.dispose();
        }
      }
      _notify();
      final locked = walletLockedUntil;
      if (locked != null) throw WalletUnlockDelayed(locked);
      throw const VaultException('wrong_password_or_damaged_file');
    });
    _walletAttempts = attempt.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    await attempt;
  }

  Future<void> changeAccountPassword(
    String id,
    String current,
    String replacement,
  ) async {
    VaultCipher.validateNewPassword(replacement);
    final epoch = _epoch;
    final session = sessions[id];
    if (session?.account == null || session?.box == null) {
      throw const VaultException('account_locked');
    }
    final verified = session!.box;
    await _checkAccountPassword(current, id: id, verifyOnly: verified);
    if (verified == null || session.account == null) {
      throw const VaultException('account_locked');
    }
    final replacementBox = await _createBox(
      replacement,
      Uint8List(0),
      'account/$id',
    );
    var installed = false;
    try {
      await _exclusive(() async {
        _check(epoch);
        final account = session.account;
        if (backgrounded ||
            account == null ||
            !identical(session.box, verified)) {
          throw const VaultException('operation_cancelled');
        }
        final records = document!.records;
        final record = records.firstWhere((r) => r.id == id);
        final bytes = encodeVaultJson(account.toJson());
        String? replacementWatch;
        try {
          replacementWatch = await _registerWatch(account, replacementBox);
          final updated = AccountRecord(
            id: id,
            privacy: record.privacy,
            label: record.label,
            watchId: replacementWatch,
            encrypted: replacementBox.seal(bytes),
          );
          await _forgetWatch(record.watchId);
          await _commit(
            WalletDocument(
              preferences: preferences,
              records: [for (final r in records) r.id == id ? updated : r],
            ),
            epoch,
          );
        } catch (_) {
          // A failed vault write leaves the old password and its watch usable.
          if (record.watchId != null && identical(session.box, verified)) {
            await _registerWatch(account, verified);
          }
          await _forgetWatch(replacementWatch);
          rethrow;
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
        if (identical(session.box, verified)) {
          verified.dispose();
          if (session.account != null) {
            session.box = replacementBox;
            installed = true;
          } else {
            session.lock();
          }
        }
        _notify();
      });
    } finally {
      if (!installed) replacementBox.dispose();
    }
  }

  Future<void> _saveWalletGuard(WalletUnlockGuard next, int epoch) async {
    final previous = _walletGuard;
    _walletGuard = next;
    try {
      if (store case final UnlockGuardStore guards) {
        _check(epoch);
        await guards.saveUnlockGuard(next.toJson());
        _check(epoch);
      } else {
        await _commit(document!, epoch);
      }
    } catch (_) {
      _walletGuard = previous;
      rethrow;
    }
  }

  void lockAccount(String id) {
    final record = document?.records.where((r) => r.id == id).firstOrNull;
    if (record == null || record.privacy == AccountPrivacy.open) return;
    sessions[id]?.lock();
    _notify();
  }

  Future<void> protectAccount(String id, String password) async {
    final epoch = _epoch;
    await _exclusive(() async {
      _check(epoch);
      final record = document!.records.where((r) => r.id == id).firstOrNull;
      final session = sessions[id];
      final account = session?.account;
      if (record == null ||
          session == null ||
          account == null ||
          record.privacy != AccountPrivacy.open) {
        throw const VaultException('operation_cancelled');
      }
      session.stop();
      _notify();
      final bytes = encodeVaultJson(account.toJson());
      OpenedBox? box;
      try {
        box = await _createBox(password, bytes, 'account/$id');
        _check(epoch);
        final protected = AccountRecord(
          id: id,
          privacy: AccountPrivacy.locked,
          label: account.name,
          watchId: await _registerWatch(account, box),
          encrypted: box.seal(bytes),
        );
        await _commit(
          WalletDocument(
            preferences: preferences,
            records: document!.records
                .map((r) => r.id == id ? protected : r)
                .toList(),
          ),
          epoch,
        );
        session.lock();
        _notify();
      } finally {
        bytes.fillRange(0, bytes.length, 0);
        box?.dispose();
      }
    });
  }

  Future<void> removeAccountPassword(String id, String password) async {
    final epoch = _epoch;
    await _exclusive(() async {
      _check(epoch);
      final record = document!.records.where((r) => r.id == id).firstOrNull;
      final session = sessions[id];
      final account = session?.account;
      if (record?.encrypted == null || session == null || account == null) {
        throw const VaultException('account_locked');
      }
      final generation = session.generation;
      await _saveWalletGuard(_walletGuard.reserve(_now()), epoch);
      OpenedBox verified;
      try {
        verified = await _openBox(record!.encrypted!, password, 'account/$id');
      } on VaultException catch (error) {
        final locked = walletLockedUntil;
        if (error.code == 'wrong_password_or_damaged_file' && locked != null) {
          _notify();
          throw WalletUnlockDelayed(locked);
        }
        rethrow;
      }
      verified.dispose();
      await _saveWalletGuard(const WalletUnlockGuard(), epoch);
      _check(epoch);
      if (generation != session.generation ||
          !identical(account, session.account)) {
        throw const VaultException('operation_cancelled');
      }
      if (store case final BiometricVault biometric) {
        await biometric.biometricRemove(id);
        _check(epoch);
        if (generation != session.generation) {
          throw const VaultException('operation_cancelled');
        }
      }
      final open = AccountRecord(
        id: id,
        privacy: AccountPrivacy.open,
        label: account.name,
        account: account,
      );
      await _commit(
        WalletDocument(
          preferences: preferences,
          records: document!.records.map((r) => r.id == id ? open : r).toList(),
        ),
        epoch,
      );
      // Stop only after persistence succeeds. A failed save keeps the protection
      // and ongoing sync intact; queued sync commits observe the new generation.
      await _forgetWatch(record.watchId);
      session.stop();
      session.box?.dispose();
      session.box = null;
      biometricIds.remove(id);
      _notify();
    });
  }

  void suspend() {
    suspended = true;
    for (final session in sessions.values) {
      session.stop();
    }
    _quoteCancellation?.cancel();
    _cancelHistoryRequests();
    quoteLoading = false;
    _notify();
  }

  void lock() {
    suspend();
    _epoch++;
    final records = document?.records ?? [];
    for (final record in records) {
      if (record.privacy != AccountPrivacy.open || _appBox != null) {
        sessions[record.id]?.lock();
      }
    }
    if (_appBox != null) {
      _appBox!.dispose();
      _appBox = null;
      document = null;
      sessions.clear();
      appLocked = true;
    }
    quote = null;
    quoteError = null;
    _notify();
  }

  void resume() {
    backgrounded = false;
    suspended = false;
    _notify();
    if (document != null && !authenticating && !appLocked) {
      if (syncRecoveryRequired) unawaited(refreshQuote());
      if (historicalPrices.isNotEmpty || historyErrors.isNotEmpty) {
        unawaited(loadHistoricalPrices());
      }
      unawaited(refreshAutomatically());
    }
  }

  Future<void> unlockApp(String password) => store is SharedDeviceVault
      ? _exclusive(() => _unlockApp(password))
      : _unlockApp(password);

  Future<void> _unlockApp(String password) async {
    final epoch = _epoch;
    if (store is! SharedDeviceVault) await _writes;
    final cached = _initialLocked;
    final shared = store;
    late Map<String, dynamic> local;
    if (cached != null &&
        shared is SharedDeviceVault &&
        !await shared.changed() &&
        identical(cached, _initialLocked)) {
      local = cached;
    } else {
      _initialLocked = null;
      final bytes = await store.load();
      if (bytes == null) throw const VaultException('invalid_file');
      try {
        local = decodeVaultJson(bytes);
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
    }
    if (_disposed || epoch != _epoch || backgrounded) {
      throw const VaultException('operation_cancelled');
    }
    if (store is SharedDeviceVault && local['password'] == false) {
      _applyShared(local);
      _notify();
      return;
    }
    final box = await _openBox(
      local['data'] as Map<String, dynamic>,
      password,
      'app',
    );
    if (_disposed || epoch != _epoch || backgrounded) {
      box.dispose();
      throw const VaultException('operation_cancelled');
    }
    try {
      if (store is! SharedDeviceVault &&
          appLocked &&
          document != null &&
          _appBox != null) {
        box.dispose();
        appLocked = false;
        _notify();
        unawaited(refreshAutomatically());
        return;
      }
      if (store is SharedDeviceVault &&
          appLocked &&
          document != null &&
          _appBox != null &&
          anyLoading) {
        // A hidden tab can have a scan in flight. Keep it only when the
        // freshly authenticated server document still matches that session.
        final current = encodeVaultJson(document!.toJson());
        final same = listEquals(current, box.data);
        current.fillRange(0, current.length, 0);
        if (same) {
          final guard = WalletUnlockGuard.fromJson(local['walletUnlockGuard']);
          _appBox!.dispose();
          _appBox = box;
          _walletGuard = guard;
          amountsHidden = local['amountsHidden'] == true;
          appLocked = false;
          _notify();
          if (!suspended) unawaited(refreshAutomatically());
          return;
        }
      }
      final doc = WalletDocument.fromJson(decodeVaultJson(box.data));
      if (store is SharedDeviceVault) {
        _epoch++;
        _quoteCancellation?.cancel();
        quoteLoading = false;
        _cancelHistoryRequests();
      }
      _install(doc);
      _appBox?.dispose();
      _appBox = box;
      _walletGuard = WalletUnlockGuard.fromJson(local['walletUnlockGuard']);
      amountsHidden = local['amountsHidden'] == true;
    } catch (_) {
      box.dispose();
      rethrow;
    }
    await _clearWalletBiometrics();
    _notify();
    if (!suspended) unawaited(refreshAutomatically());
  }

  Future<void> changeAppPassword(
    String? newPassword, {
    String? currentPassword,
  }) async {
    final epoch = _epoch;
    _check(epoch);
    final previous = _appBox;
    if (appLocked) throw const VaultException('operation_cancelled');
    if (previous != null) {
      final envelope = previous.seal(Uint8List(0));
      final check = await _openBox(envelope, currentPassword ?? '', 'app');
      check.dispose();
    }
    OpenedBox? nextBox;
    if (newPassword != null) {
      nextBox = await _createBox(newPassword, Uint8List(0), 'app');
    }
    try {
      await _exclusive(() async {
        _check(epoch);
        if (appLocked || !identical(previous, _appBox)) {
          throw const VaultException('operation_cancelled');
        }
        if (store case final BiometricVault biometric) {
          await biometric.biometricRemove('app');
          biometricIds.remove('app');
        }
        final bytes = await _localBytes(document!, nextBox);
        try {
          _check(epoch);
          await store.save(bytes);
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
        _check(epoch);
        _appBox?.dispose();
        _appBox = nextBox;
        _notify();
      });
    } catch (_) {
      nextBox?.dispose();
      rethrow;
    }
  }

  Future<void> reorderWallets(List<String> ids) async {
    final epoch = _epoch;
    await _exclusive(() async {
      _check(epoch);
      final visible = visibleRecords.map((r) => r.id).toSet();
      if (ids.length != visible.length ||
          ids.toSet().length != ids.length ||
          !ids.toSet().containsAll(visible)) {
        throw const VaultException('operation_cancelled');
      }
      final byId = {for (final r in document!.records) r.id: r};
      var index = 0;
      final ordered = document!.records
          .map((r) => visible.contains(r.id) ? byId[ids[index++]]! : r)
          .toList();
      await _commit(
        WalletDocument(preferences: preferences, records: ordered),
        epoch,
      );
      _notify();
    });
  }

  Future<void> _preferenceWrites = Future.value();

  // Apply edits to the latest shared preferences, including when a settings
  // page is closed and another one opened while a write is still in flight.
  Future<void> changePreference(String field, Object value) {
    final epoch = _epoch;
    final write = _preferenceWrites.then((_) {
      _check(epoch);
      return setPreferences(
        WalletPreferences.fromJson({...preferences.toJson(), field: value}),
      );
    });
    _preferenceWrites = write.catchError((Object _) {});
    return write;
  }

  Future<void> setPreferences(WalletPreferences nextPreferences) async {
    WalletPreferences.fromJson(nextPreferences.toJson());
    final old = preferences;
    if (mapEquals(old.toJson(), nextPreferences.toJson())) return;
    final networkChanged =
        old.endpoint != nextPreferences.endpoint ||
        old.protocol != nextPreferences.protocol ||
        old.electrumUrl != nextPreferences.electrumUrl ||
        old.fallback != nextPreferences.fallback ||
        old.gapLimit != nextPreferences.gapLimit;
    final quoteChanged =
        old.fiat != nextPreferences.fiat ||
        old.currency != nextPreferences.currency ||
        old.quoteUrl != nextPreferences.quoteUrl ||
        old.quoteFormat != nextPreferences.quoteFormat ||
        old.quoteFallback != nextPreferences.quoteFallback;
    final epoch = _epoch;
    if (networkChanged) {
      for (final session in sessions.values) {
        session.manuallyStopped = true;
        session.stop();
      }
      _notify();
      // Settle the old generation before saving a different connection.
      await Future.wait(_refreshFutures.values.toList());
    }
    if (quoteChanged) {
      _quoteCancellation?.cancel();
      quoteLoading = false;
      _cancelHistoryRequests();
      _historyAttemptAt.clear();
      _historyLoadedAt.clear();
    }
    await _exclusive(() async {
      _check(epoch);
      await _commit(
        WalletDocument(
          preferences: nextPreferences,
          records: document!.records,
        ),
        epoch,
      );
      if (quoteChanged) {
        quote = null;
        quoteError = null;
        quoteProvider = null;
        quoteFailures = [];
      }
      _notify();
    });
    if (!suspended && quoteChanged) {
      unawaited(refreshQuote());
    }
  }

  /// One foreground check after opening; returning to the app is throttled.
  /// Manual pauses/stops and crash recovery always take precedence.
  Future<void> refreshAutomatically() async {
    if (!umbrelConfigured ||
        (kIsWeb &&
            unlockedAccounts.isEmpty &&
            !(document?.records.any((r) => r.watchId != null) ?? false)) ||
        !preferences.autoRefresh ||
        suspended ||
        backgrounded ||
        appLocked ||
        document == null ||
        syncRecoveryRequired ||
        _disposed ||
        anyLoading ||
        _refreshAllFuture != null) {
      return;
    }
    final now = _now();
    final last = _lastAutomaticRefresh;
    if (last != null && now.difference(last) < const Duration(minutes: 10)) {
      return;
    }
    _lastAutomaticRefresh = now;
    _userInitiatedSync = false;
    ensureMarketData();
    final ids = document!.records
        .where((r) {
          final session = sessions[r.id]!;
          final attempt = _lastRefreshAttempt[r.id];
          return (session.account != null ||
                  (store is WatchVault && r.watchId != null)) &&
              !session.manuallyStopped &&
              !session.paused &&
              (attempt == null ||
                  now.difference(attempt) >= const Duration(minutes: 10));
        })
        .map((r) => r.id)
        .toList();
    await _refreshInOrder(ids);
  }

  Future<void> _refreshInOrder(List<String> ids) async {
    if (store is! SharedDeviceVault && store is! WatchVault) {
      await Future.wait(ids.map(refresh));
      return;
    }
    final epoch = _epoch;
    final open = <String>[];
    final locked = <String>[];
    for (final id in ids) {
      (sessions[id]?.account == null ? locked : open).add(id);
    }
    for (final group in [open, locked]) {
      final work = group.iterator;
      Future<void> worker() async {
        while (!_disposed &&
            epoch == _epoch &&
            !appLocked &&
            !suspended &&
            !backgrounded &&
            work.moveNext()) {
          await refresh(work.current);
        }
      }

      await Future.wait([worker(), worker()]);
    }
  }

  /// Called only while an Umbrel dashboard is actually polling a widget.
  Future<void> refreshForWidgets() async {
    if (!kIsWeb ||
        _disposed ||
        appLocked ||
        suspended ||
        backgrounded ||
        !umbrelConfigured ||
        syncRecoveryRequired ||
        amountsHidden ||
        anyLoading ||
        authenticating) {
      return;
    }
    final now = DateTime.now();
    final ids = sessions.entries
        .where((entry) {
          final s = entry.value;
          final at = s.account?.snapshot?.fetchedAt;
          return s.account != null &&
              !s.manuallyStopped &&
              !s.paused &&
              (at == null || now.difference(at) >= const Duration(minutes: 1));
        })
        .map((entry) => entry.key)
        .toList();
    await _refreshInOrder(ids);
  }

  Future<void> refreshIfMissing(String id) async {
    // Existing snapshots stay visible until the user explicitly refreshes.
    // App resume, navigation and password unlock never trigger full rescans.
    if (syncRecoveryRequired ||
        sessions[id]?.account?.snapshot != null ||
        sessions[id]?.manuallyStopped == true) {
      return;
    }
    await refresh(id);
  }

  Future<void> refreshWallet(String id) async {
    if (_refreshFutures[id] case final running?) {
      await running;
      return;
    }
    if (suspended || backgrounded || appLocked || document == null) return;
    syncRecoveryRequired = false;
    _userInitiatedSync = true;
    unawaited(refreshQuote());
    if (historicalPrices.containsKey(preferences.currency) ||
        historyErrors.containsKey(preferences.currency)) {
      unawaited(loadHistoricalPrices(force: true));
    }
    await refresh(id);
  }

  Future<void> refreshAll({bool onlyMissing = false}) {
    if (_refreshAllFuture case final running?) return running;
    if (onlyMissing && syncRecoveryRequired) return Future.value();
    if (!umbrelConfigured ||
        suspended ||
        backgrounded ||
        document == null ||
        appLocked) {
      return Future.value();
    }
    _userInitiatedSync = !onlyMissing;
    if (!onlyMissing) syncRecoveryRequired = false;
    final run = _refreshAll(onlyMissing: onlyMissing);
    _refreshAllFuture = run;
    return run.whenComplete(() {
      if (identical(_refreshAllFuture, run)) _refreshAllFuture = null;
      _releaseLockedIfIdle();
      _notify();
    });
  }

  /// Paused jobs remain joinable, without an endlessly spinning pull indicator.
  Future<void> refreshFromPull() async {
    final run = refreshAll();
    final inactive = Completer<void>();
    void changed() {
      if (!anyRunning && !inactive.isCompleted) inactive.complete();
    }

    addListener(changed);
    try {
      changed();
      await Future.any([run, inactive.future]);
    } finally {
      removeListener(changed);
    }
  }

  Future<void> _refreshAll({required bool onlyMissing}) async {
    unawaited(refreshQuote());
    if (!onlyMissing &&
        (historicalPrices.containsKey(preferences.currency) ||
            historyErrors.containsKey(preferences.currency))) {
      unawaited(loadHistoricalPrices(force: true));
    }
    if (!onlyMissing && store is WatchVault) {
      _waitingForUnlock.addAll(
        document!.records
            .where((r) => sessions[r.id]?.account == null && r.watchId == null)
            .map((r) => r.id),
      );
    }
    final ids = document!.records
        .where((r) {
          final session = sessions[r.id]!;
          if (session.account == null) {
            return !onlyMissing && store is WatchVault && r.watchId != null;
          }
          return !onlyMissing ||
              (session.account!.snapshot == null && !session.manuallyStopped);
        })
        .map((r) => r.id)
        .toList();
    await _refreshInOrder(ids);
  }

  Future<void> refresh(String id) {
    if (_refreshFutures[id] case final running?) return running;
    if (!umbrelConfigured ||
        suspended ||
        backgrounded ||
        document == null ||
        appLocked) {
      return Future.value();
    }
    _lastRefreshAttempt[id] = _now();
    final record = document!.records.where((r) => r.id == id).firstOrNull;
    final run =
        sessions[id]?.account == null &&
            record?.watchId != null &&
            store is WatchVault
        ? _refreshLocked(record!)
        : _refresh(id);
    _refreshFutures[id] = run;
    return run.whenComplete(() {
      if (identical(_refreshFutures[id], run)) _refreshFutures.remove(id);
      if (_refreshFutures.isEmpty &&
          !syncRecoveryRequired &&
          store is TabSyncState) {
        (store as TabSyncState).activeScan = false;
      }
      _releaseLockedIfIdle();
      _notify();
    });
  }

  Future<void> _refresh(String id) async {
    final session = sessions[id];
    final account = session?.account;
    if (session == null || account == null || session.loading) return;
    session.stop();
    session.manuallyStopped = false;
    final generation = session.generation;
    final epoch = _epoch;
    final cancellation = Cancellation();
    session.cancellation = cancellation;
    session.loading = true;
    if (store case final TabSyncState tab) tab.activeScan = true;
    session.error = null;
    session.failures = [];
    session.progress = SyncProgress(
      0,
      0,
      0,
      0,
      total: account.keys.fold<int>(
        0,
        (sum, key) => sum + key.derivations.length * 2 * preferences.gapLimit,
      ),
    );
    _notify();
    bool current() =>
        !_disposed &&
        epoch == _epoch &&
        generation == session.generation &&
        !suspended;
    try {
      final lastProgressUpdate = Stopwatch()..start();
      void progressChanged(SyncProgress progress) {
        if (current()) {
          final previous = session.progress;
          session.progress = progress;
          final boundary =
              previous?.checked != progress.checked &&
              (progress.checked == 1 ||
                  (progress.total > 0 && progress.checked == progress.total));
          if (previous?.phase != progress.phase ||
              boundary ||
              (kIsWeb
                  ? lastProgressUpdate.elapsedMilliseconds >= 150
                  : progress.checked % 5 == 0)) {
            lastProgressUpdate.reset();
            _notify();
          }
        }
      }

      final prefs = preferences;
      final sources = kIsWeb ? await umbrelSources(cancellation) : null;
      final electrum =
          sources == null && prefs.protocol == BlockchainProtocol.electrum
          ? ElectrumEndpoint.parse(prefs.electrumUrl)
          : null;
      Future<void> synchronizeAndSave() async {
        if (!kIsWeb &&
            store is NativeDeviceVault &&
            isOnionHost(
              prefs.protocol == BlockchainProtocol.electrum
                  ? ElectrumEndpoint.parse(prefs.electrumUrl).uri.host
                  : prefs.blockchain.primary.base.host,
            )) {
          await cancellation.bind(host.prepareOnion());
          await cancellation.waitIfPaused();
          if (!current()) return;
        }
        final network = sources != null
            ? sources.refresh(
                keys: account.keys,
                cancellation: cancellation,
                previous: account.snapshot,
                gapLimit: prefs.gapLimit,
                onProgress: progressChanged,
                transport: transport,
                localTransport: sources.chainCandidates.any(sources.isLocal)
                    ? _localMempoolReads
                    : transport,
              )
            : electrum != null
            ? ElectrumSync(
                electrum,
                allowFallback: prefs.fallback,
                factory: electrumFactory,
              ).refresh(
                keys: account.keys,
                cancellation: cancellation,
                gapLimit: prefs.gapLimit,
                previous: account.snapshot,
                onProgress: progressChanged,
              )
            : AccountSync(BlockchainRouter(prefs.blockchain, transport))
                  .refresh(
                    keys: account.keys,
                    cancellation: cancellation,
                    gapLimit: prefs.gapLimit,
                    previous: account.snapshot,
                    onProgress: progressChanged,
                  );
        // Cancel the network wait promptly, but always finish an ongoing write
        // before releasing its encrypted state or this job's pool slot.
        final result = await cancellation.bind(network);
        await cancellation.waitIfPaused();
        if (!current()) return;
        await _exclusive(() async {
          if (!current()) return;
          final updated = session._account!.withSnapshot(result.value);
          await _commit(_replacing(id, updated), epoch);
          if (!current()) return;
          session._account = updated;
          session.provider = result.provider;
          session.failures = result.previousFailures;
        });
      }

      if (electrum != null || sources != null) {
        // Bound browser workers as well as Electrum sessions. Include the
        // vault write so completed snapshots cannot accumulate behind it.
        await _scanPool.run(synchronizeAndSave, cancellation);
      } else {
        await synchronizeAndSave();
      }
    } catch (error) {
      if (current()) session.error = error;
    } finally {
      if (current()) {
        session.loading = false;
        session.progress = null;
        session.cancellation = null;
        _notify();
      }
    }
  }

  void cancelRefresh(String id) {
    sessions[id]?.manuallyStopped = true;
    sessions[id]?.stop();
    _notify();
  }

  Future<void> refreshQuote() async {
    if (!umbrelConfigured || quoteLoading || !showsCurrentRates) return;
    _quoteCancellation?.cancel();
    if (suspended ||
        document == null ||
        !preferences.fiat ||
        unlockedAccounts.isEmpty) {
      quote = null;
      _notify();
      return;
    }
    final token = Cancellation();
    _quoteCancellation = token;
    final epoch = _epoch;
    quoteLoading = true;
    quoteError = null;
    quoteFailures = [];
    _notify();
    bool current() =>
        !_disposed &&
        epoch == _epoch &&
        identical(_quoteCancellation, token) &&
        !suspended;
    try {
      final sources = kIsWeb ? await umbrelSources(token) : null;
      if (sources != null && sources.price == null) return;
      final result = sources != null
          ? await sources.quote(
              transport,
              preferences.currency,
              token,
              _now().toUtc(),
            )
          : await QuoteRouter(
              transport,
              preferences.quotes.candidates,
            ).fetch(preferences.currency, cancellation: token);
      if (current()) {
        quote = result.value;
        quoteProvider = result.provider;
        quoteFailures = result.previousFailures;
      }
    } catch (error) {
      if (current()) {
        // A temporary outage must not erase a still-recent verified quote.
        if (quote?.currency != preferences.currency ||
            _now().difference(quote!.retrievedAt).abs() >
                const Duration(hours: 1)) {
          quote = null;
        }
        quoteError = error;
      }
    } finally {
      if (current()) {
        quoteLoading = false;
        _notify();
      }
    }
  }

  String _backupFilename() {
    final t = _now().toLocal();
    final stamp = [
      t.month,
      t.day,
      t.hour,
      t.minute,
      t.second,
    ].map((n) => n.toString().padLeft(2, '0')).join();
    return 'TARA Wallet - Backup ${t.year.toString().padLeft(4, '0')}$stamp.tara';
  }

  Future<Map<String, dynamic>> _sourceSettings() async =>
      jsonObject(await transport.get(Uri.base.resolve('/api/settings')));

  Future<bool> exportBackup(String password) async {
    final epoch = _epoch;
    final bytes = await _exclusive(() async {
      _check(epoch);
      Map<String, dynamic>? sources;
      if (store is SharedDeviceVault) {
        final settings = await _sourceSettings();
        final priority = object(
          settings['priority'] ?? settings['suggestedPriority'],
        );
        final defaults = object(settings['defaultUrls']);
        sources = {
          'priority': {
            for (final kind in ['chain', 'price', 'history'])
              kind: [
                for (final row in (priority[kind] as List).map(object))
                  {
                    ...row,
                    if (row['url'] == null &&
                        ['custom', 'electrum'].contains(row['id']) &&
                        (defaults[kind][row['id']] as String?)?.isNotEmpty ==
                            true)
                      'url': defaults[kind][row['id']],
                  },
              ],
          },
          'backfill': settings['backfill'],
          if (settings['backfillUrl'] != null)
            'backfillUrl': settings['backfillUrl'],
        };
      }
      _check(epoch);
      if (appLocked) throw const VaultException('account_locked');
      final portable = document!.toJson(portable: true);
      if (sources == null) return encodeVaultJson(portable);
      final box = _appBox;
      return encodeVaultJson({
        'format': 'TARA-UMBREL-BACKUP',
        'version': 1,
        'password': box != null,
        'amountsHidden': amountsHidden,
        'sources': sources,
        'data': box == null ? portable : await _sealDocument(box, portable),
      });
    });
    try {
      final encrypted = await _encryptBackup(password, bytes);
      _check(epoch);
      if (appLocked) throw const VaultException('account_locked');
      return await store.exportBackup(encrypted, _backupFilename());
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  void deferBackup(Uint8List bytes) {
    pendingBackup = bytes;
    _notify();
  }

  void cancelImport() {
    pendingBackup = null;
    _notify();
  }

  Future<void> importBackup(Uint8List bytes, String password) async {
    final epoch = _epoch;
    _check(epoch);
    final envelope = decodeVaultJson(
      bytes,
      limit: VaultCipher.maxBackupFileBytes,
    );
    final contents = await _decryptBackup(envelope, password);
    final full = contents['format'] == 'TARA-UMBREL-BACKUP';
    if (full &&
        (contents['version'] != 1 ||
            contents['password'] is! bool ||
            (contents.containsKey('amountsHidden') &&
                contents['amountsHidden'] is! bool) ||
            (contents.containsKey('sources') &&
                contents['sources'] is! Map<String, dynamic>))) {
      throw const VaultException('invalid_file');
    }
    final protected = full && contents['password'] == true;
    final data = full ? object(contents['data']) : contents;
    if (protected) VaultCipher.validateEnvelope(data);
    final next = protected
        ? null
        : WalletDocument.fromJson(data, portable: true);
    final sources =
        full && store is SharedDeviceVault && contents.containsKey('sources')
        ? object(contents['sources'])
        : null;
    final revision = sources == null
        ? null
        : (await _sourceSettings())['revision'];
    await _exclusive(() async {
      _check(epoch);
      if (appLocked) throw const VaultException('account_locked');
      final replacedIds = document!.records.map((r) => r.id).toSet();
      final previousWatches = document!.records
          .map((r) => r.watchId)
          .whereType<String>()
          .toSet();
      final destinationBox = full ? null : _appBox;
      final wrapper = {
        'version': 1,
        'password': protected || destinationBox != null,
        'walletUnlockGuard': _walletGuard.toJson(),
        'amountsHidden': full
            ? (contents['amountsHidden'] ?? amountsHidden)
            : amountsHidden,
        'data': protected
            ? data
            : destinationBox == null
            ? next!.toJson()
            : await _sealDocument(destinationBox, next!.toJson()),
        if (sources != null)
          'restoreSources': {...sources, 'revision': revision},
      };
      final raw = encodeVaultJson(wrapper);
      try {
        await store.save(raw);
      } finally {
        raw.fillRange(0, raw.length, 0);
      }
      _check(epoch);
      _initialLocked = null;
      _epoch++;
      _quoteCancellation?.cancel();
      _quoteCancellation = null;
      quoteLoading = false;
      _cancelHistoryRequests();
      historicalPrices.clear();
      _lastAutomaticRefresh = null;
      _lastRefreshAttempt.clear();
      amountsHidden = wrapper['amountsHidden'] == true;
      if (sources != null) {
        _sourceGeneration++;
        marketSources = null;
        _currentRates = false;
        _priceHistory = false;
        umbrelConfigured = true;
      }
      if (protected) {
        for (final session in sessions.values) {
          session.lock();
        }
        sessions.clear();
        _appBox?.dispose();
        _appBox = null;
        document = null;
        appLocked = true;
      } else {
        if (full) {
          _appBox?.dispose();
          _appBox = null;
        }
        _install(next!);
      }
      _waitingForUnlock.clear();
      for (final handle in previousWatches.difference(
        (next?.records ?? <AccountRecord>[])
            .map((r) => r.watchId)
            .whereType<String>()
            .toSet(),
      )) {
        try {
          await _forgetWatch(handle);
        } catch (_) {
          // A watch cleanup request cannot undo a committed restore.
        }
      }
      if (store case final BiometricVault biometric) {
        for (final id in {
          ...replacedIds,
          ...(next?.records ?? <AccountRecord>[]).map((r) => r.id),
          if (full) 'app',
          ...biometricIds.where((id) => id != 'app'),
        }) {
          try {
            await biometric.biometricRemove(id);
          } catch (_) {
            // Restored encrypted data already invalidates previous passkeys.
          }
          biometricIds.remove(id);
        }
      }
      pendingBackup = null;
      quote = null;
      quoteError = null;
      _notify();
    });
    if (sources != null) {
      final generation = _sourceGeneration;
      try {
        final applied = await _sourceSettings();
        if (_disposed || generation != _sourceGeneration) return;
        final priority = object(applied['priority']);
        bool enabled(String group) =>
            (priority[group] as List).any((row) => row['enabled'] == true);
        _currentRates = enabled('price');
        _priceHistory = applied['backfill'] == true || enabled('history');
        _notify();
      } catch (_) {
        // Restore is already committed. Normal source discovery retries later.
      }
    }
    if (!suspended) unawaited(refreshAutomatically());
  }

  @override
  void dispose() {
    backgroundSync?.dispose();
    _disposed = true;
    _epoch++;
    for (final session in sessions.values) {
      session.lock();
    }
    _appBox?.dispose();
    _quoteCancellation?.cancel();
    _cancelHistoryRequests();
    _localMempoolTransport?.close();
    if (_ownsTransport) (transport as HttpReadTransport).close();
    super.dispose();
  }
}

// Separate top-level closures keep controllers, listeners and platform handles
// out of messages sent to worker isolates.
Future<OpenedBox> _createBox(
  String password,
  Uint8List bytes,
  String context,
) => host.runWork(() => host.createBox(password, bytes, context));
Future<OpenedBox> _openBox(
  Map<String, dynamic> envelope,
  String password,
  String context,
) => host.runWork(() => host.openBox(envelope, password, context));
Future<Uint8List> _encryptBackup(String password, Uint8List bytes) =>
    host.runWork(() async {
      final box = await host.createBox(password, bytes, 'backup');
      try {
        return encodeVaultJson(await host.sealBox(box, bytes));
      } finally {
        box.dispose();
      }
    });
Future<Map<String, dynamic>> _decryptBackup(
  Map<String, dynamic> envelope,
  String password,
) => host.runWork(() async {
  final box = await host.openBox(envelope, password, 'backup');
  try {
    return decodeVaultJson(box.data, limit: VaultCipher.maxBackupBytes);
  } finally {
    box.dispose();
  }
});
