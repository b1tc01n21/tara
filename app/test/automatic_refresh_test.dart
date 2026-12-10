import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/wallet_controller.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart'
    show MemoryVault, Offline, OfflineElectrum, account;

void main() {
  test('startup checks cached wallets; resume throttles ten minutes and honors stops', () async {
    var now = DateTime.utc(2026, 10, 29);
    var attempts = 0;
    final c = WalletController(
      MemoryVault(),
      transport: Offline(),
      now: () => now,
      electrumFactory: (_) {
        attempts++;
        return OfflineElectrum();
      },
    );
    addTearDown(c.dispose);
    c.suspend();
    await c.initialize();
    await c.setPreferences(
      const WalletPreferences(fiat: false, fallback: false),
    );
    await c.addAccount(account(), AccountPrivacy.open, '');
    c.suspended = false;
    await c.refreshAutomatically();
    expect(attempts, 1);
    now = now.add(const Duration(minutes: 9, seconds: 59));
    await c.refreshAutomatically();
    expect(attempts, 1);
    now = now.add(const Duration(seconds: 1));
    await c.refreshAutomatically();
    expect(attempts, 2);
    c.sessions.values.single.manuallyStopped = true;
    now = now.add(const Duration(minutes: 10));
    await c.refreshAutomatically();
    expect(attempts, 2);
    c.sessions.values.single.manuallyStopped = false;
    c.syncRecoveryRequired = true;
    now = now.add(const Duration(minutes: 10));
    await c.refreshAutomatically();
    expect(attempts, 2);
  });
}
