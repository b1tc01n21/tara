import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/device_vault.dart';
import 'package:tara_mobile/wallet_controller.dart';
import 'package:tara_wallet/tara_wallet.dart';

const xpub =
    'xpub6BgBgsespWvERF3LHQu6CnqdvfEvtMcQjYrcRzx53QJjSxarj2afYWcLteoGVky7D3UKDP9QyrLprQ3VCECoY49yfdDEHGCtMMj92pReUsQ';
const pass = 'test password only 2026';

class MemoryVault implements DeviceVault {
  Uint8List? bytes;
  Uint8List? exported;
  bool failSave = false;
  bool failLoad = false;
  @override
  Future<Uint8List?> load() async {
    if (failLoad) throw StateError('unavailable');
    return bytes == null ? null : Uint8List.fromList(bytes!);
  }

  @override
  Future<void> save(Uint8List value) async {
    if (failSave) throw StateError('full');
    bytes = Uint8List.fromList(value);
  }

  @override
  Future<Uint8List?> pickBackup() async => exported;
  @override
  Future<bool> exportBackup(Uint8List bytes, String name) async {
    exported = Uint8List.fromList(bytes);
    return true;
  }
}

class Offline implements ReadTransport {
  int requests = 0;
  @override
  Future<String> get(Uri uri, {Cancellation? cancellation}) async {
    requests++;
    cancellation?.check();
    throw const SourceFailure(FailureKind.connection);
  }
}

class OfflineElectrum implements ElectrumRpc {
  @override
  Future<List<Object?>> batch(
    List<ElectrumCall> calls,
    Cancellation cancellation,
  ) async {
    cancellation.check();
    throw const SourceFailure(FailureKind.connection);
  }

  @override
  void close() {}
}

class HeldTransport implements ReadTransport {
  final result = Completer<String>();
  final entered = Completer<void>();
  @override
  Future<String> get(Uri uri, {Cancellation? cancellation}) {
    if (!entered.isCompleted) entered.complete();
    return result.future;
  }
}

WalletAccount account({String name = 'Test account'}) => WalletAccount(
  name: name,
  keys: [WatchKey.parse(xpub, kind: AddressKind.taproot)],
  snapshot: AccountSnapshot(
    tipHash: 'a' * 64,
    fetchedAt: DateTime.utc(2026, 10, 26),
    transactions: [],
    addresses: [
      TrackedAddress(
        keyId: WatchKey.parse(xpub, kind: AddressKind.taproot).id,
        branch: 0,
        index: 0,
        address: WatchKey.parse(
          xpub,
          kind: AddressKind.taproot,
        ).address(branch: 0, index: 0),
        state: const AddressState(
          confirmedSats: 12000,
          pendingDeltaSats: -500,
          confirmedTransactions: 1,
          pendingTransactions: 1,
        ),
      ),
    ],
  ),
);
Future<WalletController> start(
  MemoryVault store, {
  ReadTransport? transport,
  ElectrumFactory? electrumFactory,
}) async {
  final controller = WalletController(
    store,
    transport: transport ?? Offline(),
    electrumFactory: electrumFactory ?? (_) => OfflineElectrum(),
  );
  controller.suspend();
  await controller.initialize();
  return controller;
}

void main() {
  test('rapid preference edits preserve each other and recover after a failed write', () async {
    final store = MemoryVault();
    final c = await start(store);
    addTearDown(c.dispose);
    await Future.wait([
      c.changePreference('currency', 'USD'),
      c.changePreference('language', 'es'),
      c.changePreference('gapLimit', 24),
    ]);
    store.failSave = true;
    await expectLater(c.changePreference('gapLimit', 20), throwsA(anything));
    store.failSave = false;
    await c.changePreference('showTotalBalance', true);
    final reopened = await start(store);
    addTearDown(reopened.dispose);
    final saved = reopened.preferences;
    expect(saved.currency, 'USD');
    expect(saved.language, 'es');
    expect(saved.gapLimit, 24);
    expect(saved.showTotalBalance, isTrue);
  });

  test('an update reads legacy wallets without dropping encrypted records or saved history', () async {
    final open = account(name: 'Everyday');
    final records = <AccountRecord>[
      AccountRecord(
        id: 'a' * 32,
        privacy: AccountPrivacy.open,
        label: open.name,
        account: open,
      ),
    ];
    for (final item in [
      (AccountPrivacy.locked, 'b', AddressKind.nativeSegwit),
      (AccountPrivacy.hidden, 'c', AddressKind.nestedSegwit),
    ]) {
      final wallet = WalletAccount(
        name: 'Private ${item.$2}',
        keys: [WatchKey.parse(xpub, kind: item.$3)],
      );
      final id = item.$2 * 32;
      final box = VaultCipher.create(
        'old-password',
        encodeVaultJson(wallet.toJson()),
        'account/$id',
      );
      try {
        records.add(
          AccountRecord(
            id: id,
            privacy: item.$1,
            label: item.$1 == AccountPrivacy.hidden ? null : wallet.name,
            encrypted: box.seal(box.data),
          ),
        );
      } finally {
        box.dispose();
      }
    }
    final legacy = WalletDocument(
      preferences: const WalletPreferences(
        language: 'de',
        currency: 'USD',
        gapLimit: 77,
        fallback: false,
        quoteFallback: false,
      ),
      records: records,
    ).toJson();
    (legacy['preferences'] as Map<String, dynamic>).remove(
      'connectionDefaultsVersion',
    );
    final store = MemoryVault()
      ..bytes = encodeVaultJson({
        'version': 1,
        'password': false,
        'data': legacy,
      });
    final original = Uint8List.fromList(store.bytes!);
    final c = await start(store);
    addTearDown(c.dispose);
    expect(store.bytes, original);
    expect(c.document!.records.map((r) => r.id), records.map((r) => r.id));
    expect(c.sessions['a' * 32]!.account!.toJson(), open.toJson());
    expect(c.visibleRecords.map((r) => r.id), ['a' * 32, 'b' * 32]);
    expect(c.preferences.gapLimit, 77);
    expect(c.preferences.currency, 'USD');
    expect(c.preferences.language, 'de');
    await c.unlockAccount('old-password', id: 'b' * 32);
    await c.unlockAccount('old-password', id: 'c' * 32);
    expect(c.sessions['b' * 32]!.account!.name, 'Private b');
    expect(c.sessions['c' * 32]!.account!.name, 'Private c');
    await c.renameAccount('a' * 32, 'Still here');
    final reopened = await start(store);
    addTearDown(reopened.dispose);
    expect(reopened.document!.records, hasLength(3));
    expect(
      reopened.sessions['a' * 32]!.account!.snapshot!.confirmedSats,
      12000,
    );
    expect(reopened.sessions['a' * 32]!.account!.name, 'Still here');
    expect(reopened.document!.records[1].encrypted, records[1].encrypted);
    expect(reopened.document!.records[2].encrypted, records[2].encrypted);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('an unknown saved version is reported and never overwritten with an empty wallet', () async {
    final store = MemoryVault()
      ..bytes = encodeVaultJson({
        'version': 999,
        'password': false,
        'data': <String, dynamic>{},
      });
    final original = Uint8List.fromList(store.bytes!);
    final c = await start(store);
    addTearDown(c.dispose);
    expect(c.storageError, isNotNull);
    expect(c.document, isNull);
    await expectLater(
      c.addAccount(account(), AccountPrivacy.open, ''),
      throwsA(isA<VaultException>()),
    );
    expect(store.bytes, original);
  });

  test(
    'wallet cooldown persists across restart and hidden unlock until expiry',
    () async {
      final store = MemoryVault();
      var now = DateTime.utc(2026, 10, 27, 12);
      Future<WalletController> open() async {
        final result = WalletController(
          store,
          transport: Offline(),
          now: () => now,
        );
        result.suspend();
        await result.initialize();
        addTearDown(result.dispose);
        return result;
      }

      final c = await open();
      for (var i = 0; i < 9; i++) {
        await expectLater(
          c.unlockAccount('wrong'),
          throwsA(isA<VaultException>()),
        );
        expect(c.walletLockedUntil, isNull);
      }
      await c.addAccount(account(), AccountPrivacy.hidden, pass);
      final id = c.visibleRecords.single.id;
      c.lockAccount(id);
      await expectLater(
        c.unlockAccount('wrong', id: id),
        throwsA(isA<WalletUnlockDelayed>()),
      );
      expect(c.walletLockedUntil, now.add(const Duration(minutes: 5)));
      final reopened = await open();
      final before = Uint8List.fromList(store.bytes!);
      await expectLater(
        reopened.unlockAccount(pass),
        throwsA(isA<WalletUnlockDelayed>()),
      );
      await expectLater(
        reopened.unlockAccount(pass, id: id),
        throwsA(isA<WalletUnlockDelayed>()),
      );
      expect(store.bytes, before);
      expect(reopened.visibleRecords, isEmpty);
      now = now.add(const Duration(minutes: 5));
      await reopened.unlockAccount(pass);
      expect(reopened.walletLockedUntil, isNull);
      expect(reopened.sessions[id]!.account!.snapshot!.confirmedSats, 12000);
      expect(decodeVaultJson(store.bytes!)['walletUnlockGuard'], {
        'attempts': 0,
      });
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('locked wallets can be removed without decrypting and failed saves preserve them', () async {
    final store = MemoryVault();
    final c = await start(store);
    addTearDown(c.dispose);
    await c.addAccount(
      account(name: 'Locked wallet'),
      AccountPrivacy.locked,
      pass,
    );
    final removedId = c.visibleRecords.single.id;
    c.lockAccount(removedId);
    await c.addAccount(account(name: 'Keep wallet'), AccountPrivacy.open, '');
    final keptId = c.visibleRecords.last.id;
    final before = Uint8List.fromList(store.bytes!);
    store.failSave = true;
    await expectLater(c.removeAccount(removedId), throwsStateError);
    expect(store.bytes, before);
    expect(c.visibleRecords, hasLength(2));
    expect(c.sessions[removedId]!.account, isNull);
    expect(c.sessions[removedId]!.box, isNull);
    store.failSave = false;
    await c.removeAccount(removedId);
    expect(c.visibleRecords.single.id, keptId);
    expect(c.sessions.containsKey(removedId), isFalse);
    final reopened = await start(store);
    addTearDown(reopened.dispose);
    expect(reopened.visibleRecords.single.id, keptId);
    expect(reopened.sessions[keptId]!.account!.snapshot!.confirmedSats, 12000);
  });

  test('removing a wallet password verifies it, preserves data and survives restart', () async {
    final store = MemoryVault();
    final c = await start(store);
    addTearDown(c.dispose);
    await c.addAccount(account(), AccountPrivacy.hidden, pass);
    final id = c.visibleRecords.single.id;
    final encrypted = Uint8List.fromList(store.bytes!);
    await expectLater(
      c.removeAccountPassword(id, 'wrong'),
      throwsA(isA<VaultException>()),
    );
    expect(
      decodeVaultJson(store.bytes!)['data'],
      decodeVaultJson(encrypted)['data'],
    );
    expect(decodeVaultJson(store.bytes!)['walletUnlockGuard'], {'attempts': 1});
    final afterFailure = Uint8List.fromList(store.bytes!);
    expect(c.visibleRecords.single.privacy, AccountPrivacy.hidden);
    store.failSave = true;
    await expectLater(c.removeAccountPassword(id, pass), throwsStateError);
    expect(c.visibleRecords.single.privacy, AccountPrivacy.hidden);
    expect(c.sessions[id]!.box, isNotNull);
    expect(store.bytes, afterFailure);
    store.failSave = false;
    await c.removeAccountPassword(id, pass);
    expect(c.visibleRecords.single.privacy, AccountPrivacy.open);
    expect(c.sessions[id]!.box, isNull);
    c.lockAccount(id);
    expect(c.sessions[id]!.account!.snapshot!.confirmedSats, 12000);
    final reopened = await start(store);
    addTearDown(reopened.dispose);
    expect(reopened.visibleRecords.single.privacy, AccountPrivacy.open);
    expect(reopened.sessions[id]!.account!.keys.single.canonicalXpub, xpub);
    expect(reopened.sessions[id]!.account!.snapshot!.confirmedSats, 12000);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('start refreshes cached wallets while quick resume and wallet unlock reuse snapshots', () async {
    final store = MemoryVault();
    final network = Offline();
    final c = await start(store, transport: network);
    addTearDown(c.dispose);
    await c.setPreferences(
      const WalletPreferences(
        protocol: BlockchainProtocol.esplora,
        fiat: false,
      ),
    );
    await c.addAccount(account(), AccountPrivacy.locked, pass);
    final id = c.visibleRecords.single.id;
    c.resume();
    await Future<void>.delayed(Duration.zero);
    c.suspend();
    c.resume();
    c.lockAccount(id);
    await c.unlockAccount(pass, id: id);
    await Future<void>.delayed(Duration.zero);
    expect(network.requests, 2);
    expect(c.sessions[id]!.account!.snapshot!.confirmedSats, 12000);
    await c.toggleAmounts();
    expect(c.amountsHidden, isTrue);
    // Test actual initialization with an open, old snapshot as well.
    await c.removeAccountPassword(id, pass);
    final reopened = WalletController(store, transport: network);
    addTearDown(reopened.dispose);
    await reopened.initialize();
    await Future<void>.delayed(Duration.zero);
    expect(network.requests, 4);
    expect(reopened.amountsHidden, isTrue);
    await reopened.setPreferences(
      const WalletPreferences(
        protocol: BlockchainProtocol.esplora,
        fiat: false,
        language: 'de',
      ),
    );
    final again = await start(store);
    addTearDown(again.dispose);
    expect(again.amountsHidden, isTrue);
    await again.toggleAmounts();
    final shown = await start(store);
    addTearDown(shown.dispose);
    expect(shown.amountsHidden, isFalse);

    await reopened.refresh(id);
    expect(network.requests, 6);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'renaming a hidden wallet keeps its password and snapshot after restart',
    () async {
      final store = MemoryVault();
      final c = await start(store);
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.hidden, pass);
      final id = c.visibleRecords.single.id;
      final startDate = DateTime.utc(2026, 1, 2);
      await c.setPerformanceStart(id, startDate, true);
      expect(
        utf8.decode(store.bytes!),
        isNot(contains('performanceStartDate')),
      );
      store.failSave = true;
      await expectLater(
        c.setPerformanceStart(id, startDate, false),
        throwsStateError,
      );
      expect(c.sessions[id]!.account!.performanceStartEnabled, isTrue);
      store.failSave = false;
      await c.renameAccount(id, '  New private label  ');
      expect(c.sessions[id]!.account!.name, 'New private label');
      expect(c.visibleRecords.single.label, isNull);
      expect(utf8.decode(store.bytes!), isNot(contains('New private label')));
      final reopened = await start(store);
      addTearDown(reopened.dispose);
      expect(reopened.visibleRecords, isEmpty);
      await reopened.unlockAccount(pass);
      expect(reopened.sessions[id]!.account!.name, 'New private label');
      expect(reopened.sessions[id]!.account!.performanceStartDate, startDate);
      expect(reopened.sessions[id]!.account!.performanceStartEnabled, isTrue);
      await reopened.setPerformanceStart(id, startDate, false);
      expect(reopened.sessions[id]!.account!.performanceStartDate, startDate);
      expect(reopened.sessions[id]!.account!.performanceStartEnabled, isFalse);

      expect(reopened.sessions[id]!.account!.snapshot!.confirmedSats, 12000);
      expect(reopened.sessions[id]!.account!.keys.single.canonicalXpub, xpub);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'invalid names and failed writes preserve the previous wallet name',
    () async {
      final store = MemoryVault();
      final c = await start(store);
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.open, '');
      final id = c.visibleRecords.single.id;
      final before = Uint8List.fromList(store.bytes!);
      await expectLater(
        c.renameAccount(id, '  '),
        throwsA(isA<VaultException>()),
      );
      await expectLater(
        c.renameAccount(id, 'a' * 81),
        throwsA(isA<VaultException>()),
      );
      store.failSave = true;
      await expectLater(c.renameAccount(id, 'New name'), throwsStateError);
      expect(c.sessions[id]!.account!.name, 'Test account');
      expect(c.visibleRecords.single.label, 'Test account');
      expect(store.bytes, before);
    },
  );

  test(
    'protecting an open wallet encrypts, locks and survives restart',
    () async {
      final store = MemoryVault();
      final c = await start(store);
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.open, '');
      final id = c.visibleRecords.single.id;
      await c.protectAccount(id, pass);
      expect(c.visibleRecords.single.privacy, AccountPrivacy.locked);
      expect(c.visibleRecords.single.account, isNull);
      expect(c.sessions[id]!.account, isNull);
      expect(utf8.decode(store.bytes!), isNot(contains(xpub)));
      final reopened = await start(store);
      addTearDown(reopened.dispose);
      expect(reopened.sessions[id]!.account, isNull);
      await expectLater(
        reopened.unlockAccount('wrong password', id: id),
        throwsA(isA<VaultException>()),
      );
      await reopened.unlockAccount(pass, id: id);
      expect(reopened.sessions[id]!.account!.snapshot!.confirmedSats, 12000);
      reopened.lockAccount(id);
      expect(reopened.sessions[id]!.account, isNull);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'failed protection write leaves the original wallet accessible',
    () async {
      final store = MemoryVault();
      final c = await start(store);
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.open, '');
      final before = Uint8List.fromList(store.bytes!);
      store.failSave = true;
      await expectLater(
        c.protectAccount(c.visibleRecords.single.id, pass),
        throwsStateError,
      );
      expect(c.visibleRecords.single.privacy, AccountPrivacy.open);
      expect(c.sessions.values.single.account!.snapshot!.confirmedSats, 12000);
      expect(store.bytes, before);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('failed persistence never publishes an unsaved account', () async {
    final store = MemoryVault()..failSave = true;
    final c = await start(store);
    addTearDown(c.dispose);
    await expectLater(
      c.addAccount(account(), AccountPrivacy.open, ''),
      throwsStateError,
    );
    expect(c.visibleRecords, isEmpty);
    expect(c.confirmedTotal, isNull);
    expect(store.bytes, isNull);
  });
  test('storage errors cannot silently reset a wallet', () async {
    final store = MemoryVault()..failLoad = true;
    final c = await start(store);
    addTearDown(c.dispose);
    expect(c.storageError, isNotNull);
    expect(c.document, isNull);
    await expectLater(
      c.addAccount(account(), AccountPrivacy.open, ''),
      throwsA(isA<VaultException>()),
    );
    expect(store.bytes, isNull);
  });
  test('offline refresh keeps cached amounts and exposes failures', () async {
    final c = await start(MemoryVault());
    addTearDown(c.dispose);
    await c.addAccount(account(), AccountPrivacy.open, '');
    c.suspended = false;
    await c.refresh(c.visibleRecords.single.id);
    expect(c.confirmedTotal, 12000);
    expect(c.pendingTotal, -500);
    expect(c.sessions.values.single.error, isA<AllProvidersFailed>());
    await c.refreshQuote();
    expect(c.quote, isNull);
    expect(c.quoteError, isNotNull);
    expect(c.confirmedTotal, 12000);
  });
  test(
    'failed settings save preserves lifecycle and previous preferences',
    () async {
      final store = MemoryVault();
      final c = await start(store);
      addTearDown(c.dispose);
      c.suspended = false;
      store.failSave = true;
      await expectLater(
        c.setPreferences(const WalletPreferences(gapLimit: 2)),
        throwsStateError,
      );
      expect(c.suspended, isFalse);
      expect(c.preferences.gapLimit, 100);
    },
  );
  test(
    'duplicate keys are rejected before changing persistent accounts',
    () async {
      final c = await start(MemoryVault());
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.open, '');
      await expectLater(
        c.addAccount(account(name: 'Duplicate'), AccountPrivacy.open, ''),
        throwsA(isA<VaultException>()),
      );
      expect(c.visibleRecords.length, 1);
    },
  );
  test('automatic imports cannot duplicate an existing typed key', () async {
    final c = await start(MemoryVault());
    addTearDown(c.dispose);
    await c.addAccount(account(), AccountPrivacy.open, '');
    final auto = WatchKey.parse(xpub);
    await expectLater(
      c.addAccount(
        WalletAccount(name: 'Auto', keys: [auto]),
        AccountPrivacy.open,
        '',
      ),
      throwsA(isA<VaultException>()),
    );
    await expectLater(
      c.addKey(c.visibleRecords.single.id, auto),
      throwsA(isA<VaultException>()),
    );
    expect(c.visibleRecords, hasLength(1));
    expect(c.sessions.values.single.account!.keys, hasLength(1));
  });
  test(
    'hidden account stays encrypted on disk, locks out of totals and discovery',
    () async {
      final store = MemoryVault();
      final c = await start(store);
      addTearDown(c.dispose);
      await c.addAccount(
        account(name: 'Hidden treasure'),
        AccountPrivacy.hidden,
        pass,
      );
      expect(c.confirmedTotal, 12000);
      final persisted = utf8.decode(store.bytes!);
      expect(persisted, isNot(contains('Hidden treasure')));
      expect(persisted, isNot(contains(xpub)));
      c.lock();
      expect(c.visibleRecords, isEmpty);
      expect(c.confirmedTotal, isNull);
      final reopened = await start(store);
      addTearDown(reopened.dispose);
      expect(reopened.visibleRecords, isEmpty);
      await expectLater(
        reopened.unlockAccount('wrong password'),
        throwsA(isA<VaultException>()),
      );
      expect(reopened.visibleRecords, isEmpty);
      await reopened.unlockAccount(pass);
      expect(reopened.visibleRecords.single.label, isNull);
      expect(reopened.confirmedTotal, 12000);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'late network failure after locking cannot repopulate protected state',
    () async {
      final transport = HeldTransport();
      final c = await start(MemoryVault(), transport: transport);
      await c.setPreferences(
        const WalletPreferences(protocol: BlockchainProtocol.esplora),
      );
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.locked, pass);
      final id = c.visibleRecords.single.id;
      c.suspended = false;
      final pending = c.refresh(id);
      await transport.entered.future;
      final generation = c.sessions[id]!.generation;
      final repeated = c.refresh(id);
      expect(
        c.sessions[id]!.generation,
        generation,
        reason: 'Repeated refresh must keep the in-flight scan',
      );
      c.lockAccount(id);
      transport.result.completeError(
        const SourceFailure(FailureKind.connection),
      );
      await Future.wait([pending, repeated]);
      expect(c.sessions[id]!.account, isNull);
      expect(c.sessions[id]!.error, isNull);
      expect(c.confirmedTotal, isNull);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'app password survives restart and cannot be removed with wrong password',
    () async {
      final store = MemoryVault();
      final c = await start(store);
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.open, '');
      await c.changeAppPassword(pass);
      expect(utf8.decode(store.bytes!), isNot(contains(xpub)));
      c.lock();
      expect(c.appLocked, isTrue);
      expect(c.document, isNull);
      final reopened = await start(store);
      addTearDown(reopened.dispose);
      expect(reopened.appLocked, isTrue);
      await reopened.unlockApp(pass);
      expect(reopened.confirmedTotal, 12000);
      await expectLater(
        reopened.changeAppPassword(null, currentPassword: 'wrong'),
        throwsA(isA<VaultException>()),
      );
      expect(reopened.hasAppPassword, isTrue);
      await reopened.changeAppPassword(null, currentPassword: pass);
      expect(reopened.hasAppPassword, isFalse);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'portable backup restores on a different device without local app password',
    () async {
      final source = MemoryVault();
      final c = await start(source);
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.open, '');
      await c.changeAppPassword(pass);
      expect(await c.exportBackup(pass), isTrue);
      expect(utf8.decode(source.exported!), isNot(contains(xpub)));
      final target = MemoryVault();
      final restored = await start(target);
      addTearDown(restored.dispose);
      await expectLater(
        restored.importBackup(source.exported!, 'wrong'),
        throwsA(isA<VaultException>()),
      );
      expect(restored.visibleRecords, isEmpty);
      await restored.importBackup(source.exported!, pass);
      expect(restored.confirmedTotal, 12000);
      expect(restored.hasAppPassword, isFalse);
      expect(
        restored.visibleRecords.single.account!.keys.single.canonicalXpub,
        xpub,
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
