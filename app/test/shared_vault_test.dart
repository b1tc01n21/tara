import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/device_vault.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart' show account, HeldTransport, MemoryVault, pass, start;

class SharedFile {
  int revision = 0;
  Uint8List? bytes;
}

class Client extends MemoryVault implements SharedDeviceVault {
  Client(this.file);
  final SharedFile file;
  int revision = 0;

  @override
  Future<bool> changed() async => revision != file.revision;

  @override
  Future<Uint8List?> load() async {
    revision = file.revision;
    return file.bytes == null ? null : Uint8List.fromList(file.bytes!);
  }

  @override
  Future<void> save(Uint8List bytes) async {
    if (await changed()) throw const VaultException('shared_changed');
    file.bytes = Uint8List.fromList(bytes);
    revision = ++file.revision;
  }

  @override
  Future<Uint8List> legacyBytes() => throw UnimplementedError();

  @override
  Future<void> discardExportedLegacy() => throw UnimplementedError();
}

void main() {
  test('unlocking the same Umbrel vault keeps its active scan', () async {
    final network = HeldTransport();
    final c = await start(Client(SharedFile()), transport: network);
    addTearDown(c.dispose);
    await c.setPreferences(const WalletPreferences(
      protocol: BlockchainProtocol.esplora, autoRefresh: false, fiat: false,
    ));
    await c.addAccount(account(), AccountPrivacy.open, '');
    await c.changeAppPassword(pass);
    final id = c.visibleRecords.single.id;
    c.resume();
    final done = c.refresh(id);
    await network.entered.future;
    final pending = c.sessions[id]!.cancellation;
    c.enterBackground();
    c.resume();
    expect(c.appLocked, isTrue);
    await expectLater(c.unlockApp('incorrect'), throwsA(isA<VaultException>()));
    expect(c.appLocked, isTrue);
    await c.unlockApp(pass);
    expect(c.appLocked, isFalse);
    expect(c.sessions[id]!.loading, isTrue);
    expect(c.sessions[id]!.cancellation, same(pending));
    c.cancelRefresh(id);
    network.result.complete('cancelled');
    await done;
  });

  test('shared start date begins at the first confirmed movement, including its local calendar day', () async {
    final c = await start(Client(SharedFile()));
    addTearDown(c.dispose);
    final sample = account();
    await c.addAccount(sample, AccountPrivacy.open, '');
    final id = c.visibleRecords.single.id;
    final first = DateTime(2025, 2, 10, 17, 15).toUtc();
    final tooEarly = DateTime(2025, 2, 9);
    final invalid = throwsA(
      isA<VaultException>().having((e) => e.code, 'code', 'invalid_date'),
    );
    await expectLater(c.setPerformanceStart(id, first, true), invalid);
    BitcoinTransaction movement(String digit, DateTime time, bool confirmed) =>
        BitcoinTransaction(
          txid: digit * 64,
          confirmed: confirmed,
          blockHeight: confirmed ? 1 : null,
          blockTime: time,
          feeSats: 0,
          spentOutputs: [],
          outputs: [],
        );
    final original = sample.snapshot!;
    final snapshot = AccountSnapshot(
      tipHash: original.tipHash,
      fetchedAt: original.fetchedAt,
      addresses: original.addresses,
      transactions: [
        movement('a', first.add(const Duration(days: 3)), true),
        movement('b', tooEarly, false),
        movement('c', first, true),
      ],
    );
    c.sessions[id]!.account = sample.withSnapshot(snapshot);
    expect(snapshot.boundedPerformanceStart(tooEarly), first);
    await expectLater(c.setPerformanceStart(id, tooEarly, true), invalid);
    await c.setPerformanceStart(id, DateTime(2025, 2, 10), true);
    expect(c.sessions[id]!.account!.performanceStartDate, first);
  });

  test(
    'shared wallets preserve password boundaries across live peer updates',
    () async {
      final shared = SharedFile();
      final mac = await start(Client(shared));
      final phone = await start(Client(shared));
      addTearDown(mac.dispose);
      addTearDown(phone.dispose);
      await mac.addAccount(account(), AccountPrivacy.hidden, pass);
      final id = mac.document!.records.single.id;
      await phone.refreshSharedVault();
      expect(phone.document!.records.single.id, id);
      expect(phone.visibleRecords, isEmpty);
      await phone.unlockAccount(pass, id: id);
      await mac.refreshSharedVault();
      await mac.toggleAmounts();
      await phone.refreshSharedVault();
      expect(phone.sessions[id]?.account?.name, 'Test account');
      expect(phone.amountsHidden, true);
      await mac.changeAppPassword(pass);
      expect(await phone.refreshSharedVault(), isTrue);
      expect(phone.appLocked, isTrue);
      expect(phone.document, isNull);
      await phone.unlockApp(pass);
      expect(phone.visibleRecords, isEmpty);
      await mac.toggleAmounts();
      await phone.refreshSharedVault();
      expect(phone.appLocked, isFalse);
      expect(phone.amountsHidden, isFalse);
      await mac.changeAppPassword('replacement', currentPassword: pass);
      await phone.refreshSharedVault();
      expect(phone.appLocked, isTrue);
      expect(phone.document, isNull);
      await phone.unlockApp('replacement');
      expect(phone.document!.records.single.id, id);
    },
  );
}
