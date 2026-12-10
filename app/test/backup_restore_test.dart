import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'package:tara_mobile/device_vault.dart';
import 'package:tara_mobile/wallet_controller.dart';

import 'controller_test.dart' show MemoryVault, Offline, account, start, xpub;

class SharedFixture extends MemoryVault implements SharedDeviceVault {
  String? filename;
  @override
  Future<bool> exportBackup(Uint8List bytes, String name) {
    filename = name;
    return super.exportBackup(bytes, name);
  }

  @override
  Future<bool> changed() async => false;
  @override
  Future<Uint8List> legacyBytes() => throw UnimplementedError();
  @override
  Future<void> discardExportedLegacy() => throw UnimplementedError();
}

class SourceFixture extends Offline {
  @override
  Future<String> get(Uri uri, {Cancellation? cancellation}) async {
    expect(uri.path, '/api/settings');
    return jsonEncode({
      'revision': 7,
      'backfill': true,
      'backfillUrl': 'https://example.test/ohlc',
      'priority': {
        'chain': [
          {'id': 'custom', 'enabled': true},
        ],
        'price': [
          {'id': 'coinbase', 'enabled': false},
        ],
        'history': [
          {'id': 'local', 'enabled': true},
        ],
      },
      'defaultUrls': {
        'chain': {'custom': 'https://example.test/local'},
        'price': <String, String>{},
        'history': <String, String>{},
      },
    });
  }
}

void main() {
  for (final version in ['0.1.74', '1.0.0']) {
    test('restores a fixed encrypted backup exported by $version', () async {
      final store = SharedFixture();
      final controller = await start(store, transport: SourceFixture());
      addTearDown(controller.dispose);
      final archive = await File('test/fixtures/umbrel-$version.tara')
          .readAsBytes();
      await controller.importBackup(archive, 'fixture password');
      expect(
        controller.document!.records.single.label,
        'Release compatibility wallet',
      );
      expect(controller.preferences.gapLimit, 21);
      expect(controller.preferences.currency, 'CAD');
    });
  }

  test('absent optional features and additional metadata preserve wallets and the target source policy', () async {
    final store = SharedFixture();
    final controller = await start(store, transport: SourceFixture());
    addTearDown(controller.dispose);
    final document = WalletDocument.empty().toJson();
    document['preferences'] = {'currency': 'CAD', 'obsoleteTheme': 'midnight'};
    document['accounts'] = [
      AccountRecord(
        id: 'a' * 32,
        privacy: AccountPrivacy.open,
        label: 'Test',
        account: account(),
      ).toJson(),
    ];
    final bytes = encodeVaultJson({
      'format': 'TARA-UMBREL-BACKUP',
      'version': 1,
      'password': false,
      'data': document,
      'retiredFeature': {'enabled': true},
    });
    final box = VaultCipher.create('fixture password', bytes, 'backup');
    addTearDown(box.dispose);
    await controller.importBackup(
      encodeVaultJson(box.seal(bytes)),
      'fixture password',
    );
    expect(controller.document!.records.single.account!.keys, hasLength(1));
    expect(controller.preferences.currency, 'CAD');
    expect(controller.preferences.unit, 'BTC');
    expect(
      decodeVaultJson(store.bytes!).containsKey('restoreSources'),
      isFalse,
    );
  });
  test('a full backup also restores the absence of an app password', () async {
    final source = SharedFixture();
    final from = await start(source, transport: SourceFixture());
    addTearDown(from.dispose);
    await from.setPreferences(
      const WalletPreferences(language: 'fr', autoRefresh: false),
    );
    await from.exportBackup('archive password');
    final target = SharedFixture();
    final to = await start(target, transport: SourceFixture());
    addTearDown(to.dispose);
    await to.changeAppPassword('previous device password');
    final before = Uint8List.fromList(target.bytes!);
    final broken = Uint8List.fromList(source.exported!);
    broken[broken.length ~/ 2] ^= 1;
    await expectLater(
      to.importBackup(broken, 'archive password'),
      throwsA(anything),
    );
    expect(target.bytes, orderedEquals(before));
    expect(to.hasAppPassword, true);
    await to.importBackup(source.exported!, 'archive password');
    expect(to.hasAppPassword, false);
    expect(decodeVaultJson(target.bytes!)['password'], false);
    expect(to.preferences.language, 'fr');
  });
  test('a fresh Umbrel restores every wallet, both locks, source choices and dates', () async {
    const appPassword = 'test original app password';
    const backupPassword = 'test distinct backup password';
    final source = SharedFixture();
    final dates = DateTime.utc(2025, 6, 12);
    final wallet = WalletController(
      source,
      transport: SourceFixture(),
      now: () => DateTime(2026, 12, 31, 23, 59, 59),
    )..suspend();
    await wallet.initialize();
    await wallet.changePreference('language', 'de');
    await wallet.changePreference('currency', 'CHF');
    await wallet.changePreference('autoRefresh', false);
    await wallet.toggleAmounts();
    final ids = <AccountPrivacy, String>{};
    for (final (privacy, kind) in [
      (AccountPrivacy.open, AddressKind.legacy),
      (AccountPrivacy.locked, AddressKind.nativeSegwit),
      (AccountPrivacy.hidden, AddressKind.taproot),
    ]) {
      await wallet.addAccount(
        WalletAccount(
          name: 'fixture-${privacy.name}',
          keys: [WatchKey.parse(xpub, kind: kind)],
          performanceStartDate: dates,
          performanceStartEnabled: privacy != AccountPrivacy.open,
        ),
        privacy,
        'test wallet ${privacy.name}',
      );
      ids[privacy] = wallet.document!.records.last.id;
      if (privacy != AccountPrivacy.open) wallet.lockAccount(ids[privacy]!);
    }
    await wallet.changeAppPassword(appPassword);
    final prefs = wallet.preferences.toJson();
    expect(await wallet.exportBackup(backupPassword), isTrue);
    expect(source.filename, 'TARA Wallet - Backup 20261231235959.tara');
    final bytes = source.exported!;
    wallet.dispose();
    for (final secret in [
      xpub,
      'fixture-',
      'example.test',
      'test wallet',
      appPassword,
      backupPassword,
    ]) {
      expect(utf8.decode(bytes), isNot(contains(secret)));
    }
    final fresh = SharedFixture();
    final restored = await start(fresh, transport: SourceFixture());
    final original = fresh.bytes;
    await expectLater(
      restored.importBackup(bytes, 'incorrect'),
      throwsA(isA<VaultException>()),
    );
    expect(fresh.bytes, original);
    await restored.importBackup(bytes, backupPassword);
    expect(restored.appLocked, isTrue);
    final wrapper = decodeVaultJson(fresh.bytes!);
    expect(wrapper['password'], true);
    final sources = wrapper['restoreSources'];
    expect(sources['revision'], 7);
    expect(
      sources['priority']['chain'].single['url'],
      'https://example.test/local',
    );
    expect(sources['priority']['price'].single['enabled'], false);
    expect(sources['backfillUrl'], 'https://example.test/ohlc');
    restored.dispose();
    final reopened = await start(fresh, transport: SourceFixture());
    addTearDown(reopened.dispose);
    expect(reopened.appLocked, isTrue);
    await reopened.unlockApp(appPassword);
    expect(reopened.preferences.toJson(), prefs);
    expect(reopened.amountsHidden, isTrue);
    expect(reopened.document!.records.map((r) => r.id), ids.values);
    for (final privacy in AccountPrivacy.values) {
      final id = ids[privacy]!;
      if (privacy != AccountPrivacy.open) {
        expect(reopened.sessions[id]!.account, isNull);
        await reopened.unlockAccount(
          'test wallet ${privacy.name}',
          id: privacy == AccountPrivacy.hidden ? null : id,
        );
      }
      final account = reopened.sessions[id]!.account!;
      expect(account.performanceStartEnabled, privacy != AccountPrivacy.open);
      expect(account.performanceStartDate, dates);
    }
  }, timeout: const Timeout(Duration(minutes: 4)));

  test(
    'portable backup preserves hidden wallets and the destination app lock',
    () async {
      const backupPassword = 'separate backup passphrase';
      const walletPassword = 'separate hidden wallet passphrase';
      const devicePassword = 'separate destination passphrase';
      final source = MemoryVault();
      final wallet = await start(source);
      addTearDown(wallet.dispose);
      await wallet.changePreference('autoRefresh', false);
      await wallet.addAccount(
        account(name: 'Hidden fixture'),
        AccountPrivacy.hidden,
        walletPassword,
      );
      expect(await wallet.exportBackup(backupPassword), isTrue);
      final backup = source.exported!;

      final destination = MemoryVault();
      final restored = await start(destination);
      addTearDown(restored.dispose);
      await restored.addAccount(
        account(name: 'Original fixture'),
        AccountPrivacy.open,
        '',
      );
      await restored.changeAppPassword(devicePassword);
      final before = Uint8List.fromList(destination.bytes!);

      final damaged = decodeVaultJson(backup);
      final encrypted = base64Decode(damaged['ciphertext'] as String);
      encrypted[encrypted.length - 1] ^= 1;
      damaged['ciphertext'] = base64Encode(encrypted);
      for (final (bytes, password) in [
        (encodeVaultJson(damaged), backupPassword),
        (backup, walletPassword),
      ]) {
        await expectLater(
          restored.importBackup(bytes, password),
          throwsA(
            isA<VaultException>().having(
              (e) => e.code,
              'code',
              'wrong_password_or_damaged_file',
            ),
          ),
        );
        expect(destination.bytes, orderedEquals(before));
        expect(restored.visibleRecords.single.label, 'Original fixture');
      }

      await restored.importBackup(backup, backupPassword);
      expect(restored.visibleRecords, isEmpty);
      expect(restored.document!.records.single.privacy, AccountPrivacy.hidden);
      expect(restored.preferences.autoRefresh, isFalse);
      final reopened = await start(destination);
      addTearDown(reopened.dispose);
      expect(reopened.appLocked, isTrue);
      await reopened.unlockApp(devicePassword);
      expect(reopened.visibleRecords, isEmpty);
      await reopened.unlockAccount(walletPassword);
      expect(reopened.confirmedTotal, 12000);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
