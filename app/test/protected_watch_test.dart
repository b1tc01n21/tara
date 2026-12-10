import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/device_vault.dart';
import 'package:tara_mobile/wallet_controller.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart'
    show MemoryVault, Offline, OfflineElectrum, account, pass;

class _Service extends MemoryVault implements WatchVault {
  final tokens = <String, String>{};
  final started = Completer<void>();
  final released = Completer<void>();
  final stamp = DateTime.utc(2027);
  @override
  Future<Map<String, dynamic>> watch(
    String operation,
    Map<String, dynamic> request,
  ) async {
    final token = request['token'] as String?;
    switch (operation) {
      case 'register':
        final id = tokens.putIfAbsent(
          token!,
          () => (tokens.length + 1).toRadixString(16).padLeft(64, '0'),
        );
        return {'id': id};
      case 'read':
        if (!tokens.containsKey(token)) throw StateError('unknown capability');
        return {
          'snapshot': released.isCompleted
              ? snapshotToJson(
                  AccountSnapshot(
                    tipHash: 'a' * 64,
                    fetchedAt: stamp,
                    addresses: [],
                    transactions: [],
                  ),
                )
              : null,
        };
      case 'refresh':
        expect(tokens.containsValue(request['id']), isTrue);
        started.complete();
        return {'state': 'running'};
      case 'status':
        await released.future;
        return {'state': 'done'};
      case 'forget':
        tokens.removeWhere((_, handle) => handle == request['id']);
        return {};
      default:
        throw StateError(operation);
    }
  }
}

class _OrderedRefresh extends WalletController {
  _OrderedRefresh() : super(_Service(), transport: Offline());
  final started = <String>[];
  final first = Completer<void>();
  final second = Completer<void>();

  @override
  Future<void> refresh(String id) async {
    started.add(id);
    if (id == 'first') await first.future;
    if (id == 'second') await second.future;
  }
}

void main() {
  test(
    'startup finishes every unlocked wallet before starting a locked wallet',
    () async {
      final controller = _OrderedRefresh();
      addTearDown(controller.dispose);
      final open = account();
      controller.document = WalletDocument(
        preferences: const WalletPreferences(autoRefresh: true, fiat: false),
        records: [
          AccountRecord(
            id: 'locked',
            privacy: AccountPrivacy.locked,
            label: 'Locked',
            watchId: 'watch',
          ),
          for (final id in ['first', 'second', 'third'])
            AccountRecord(
              id: id,
              privacy: AccountPrivacy.open,
              label: id,
              account: open,
            ),
        ],
      );
      for (final record in controller.document!.records) {
        controller.sessions[record.id] = AccountSession(record.account);
      }
      final run = controller.refreshAutomatically();
      expect(controller.started, ['first', 'second']);
      controller.second.complete();
      await Future<void>.delayed(Duration.zero);
      expect(controller.started, ['first', 'second', 'third']);
      controller.first.complete();
      await run;
      expect(controller.started.last, 'locked');
    },
  );
  test('locked wallet syncs, opens during the scan and takes the newest result; rotating its password revokes the old access', () async {
    final store = _Service();
    final controller = WalletController(
      store,
      transport: Offline(),
      electrumFactory: (_) => OfflineElectrum(),
    );
    addTearDown(controller.dispose);
    controller.suspend();
    await controller.initialize();
    await controller.setPreferences(
      const WalletPreferences(autoRefresh: false, fiat: false, gapLimit: 1),
    );
    await controller.addAccount(account(), AccountPrivacy.hidden, pass);
    final id = controller.document!.records.single.id;
    controller.lockAccount(id);
    controller.suspended = false;
    final run = controller.refreshAll();
    await store.started.future.timeout(const Duration(seconds: 2));
    expect(controller.visibleRecords, isEmpty);
    expect(controller.confirmedTotal, isNull);
    await controller
        .unlockAccount(pass, id: id)
        .timeout(const Duration(seconds: 15));
    expect(controller.sessions[id]!.account, isNotNull);
    expect(store.released.isCompleted, isFalse);
    store.released.complete();
    await run;
    expect(controller.sessions[id]!.account!.snapshot!.fetchedAt, store.stamp);
    final oldHandle = controller.document!.records.single.watchId;
    await expectLater(
      controller.changeAccountPassword(id, 'wrong', 'new pass'),
      throwsA(isA<VaultException>()),
    );
    expect(controller.document!.records.single.watchId, oldHandle);
    await controller.changeAccountPassword(id, pass, 'new pass');
    expect(store.tokens.containsValue(oldHandle), isFalse);
    final encoded = utf8.decode(store.bytes!);
    expect(encoded, isNot(contains('xpub')));
    expect(encoded, isNot(contains(account().name)));
    controller.lockAccount(id);
    await expectLater(
      controller.unlockAccount(pass, id: id),
      throwsA(isA<VaultException>()),
    );
    await controller.unlockAccount('new pass', id: id);
    expect(controller.sessions[id]!.account!.snapshot!.fetchedAt, store.stamp);
    expect(controller.document!.records.single.privacy, AccountPrivacy.hidden);
  });
}
