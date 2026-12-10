import 'package:flutter_test/flutter_test.dart';
import 'package:tara_wallet/tara_wallet.dart';
import 'package:tara_mobile/wallet_controller.dart';

import 'controller_test.dart' show MemoryVault, Offline, start, account;

void main() {
  test(
    'automatic refresh defaults on for old preferences and persists off',
    () {
      final old = const WalletPreferences().toJson()..remove('autoRefresh');
      expect(WalletPreferences.fromJson(old).autoRefresh, isTrue);
      expect(
        WalletPreferences.fromJson(
          const WalletPreferences(autoRefresh: false).toJson(),
        ).autoRefresh,
        isFalse,
      );
      expect(
        () => WalletPreferences.fromJson({...old, 'autoRefresh': 'false'}),
        throwsA(isA<VaultException>()),
      );
    },
  );
  test(
    'disabled automatic refresh survives restart while manual refresh works',
    () async {
      final store = MemoryVault();
      final c = await start(store);
      addTearDown(c.dispose);
      await c.setPreferences(
        const WalletPreferences(
          autoRefresh: false,
          protocol: BlockchainProtocol.esplora,
          fiat: false,
        ),
      );
      await c.addAccount(account(), AccountPrivacy.open, '');
      final network = Offline();
      final reopened = WalletController(store, transport: network);
      addTearDown(reopened.dispose);
      await reopened.initialize();
      await reopened.refreshAutomatically();
      reopened.suspend();
      reopened.resume();
      await Future<void>.delayed(Duration.zero);
      expect(reopened.preferences.autoRefresh, isFalse);
      expect(network.requests, 0);
      await reopened.refresh(reopened.visibleRecords.single.id);
      expect(network.requests, greaterThan(0));
    },
  );
}
