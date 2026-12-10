import 'package:tara_wallet/tara_wallet.dart';
import 'package:test/test.dart';

void main() {
  test(
      'reserves ten attempts durably, then rejects until the five-minute boundary',
      () {
    final now = DateTime.utc(2026, 10, 27);
    var guard = const WalletUnlockGuard();
    for (var n = 1; n <= 10; n++) {
      guard = WalletUnlockGuard.fromJson(guard.reserve(now).toJson());
      expect(guard.attempts, n);
      expect(guard.lockedUntil(now),
          n < 10 ? isNull : now.add(const Duration(minutes: 5)));
    }
    expect(
        () => guard.reserve(now.add(const Duration(minutes: 4, seconds: 59))),
        throwsA(isA<WalletUnlockDelayed>()));
    final fresh = guard.reserve(now.add(const Duration(minutes: 5)));
    expect(fresh.attempts, 1);
    expect(fresh.until, isNull);
  });

  test(
      'legacy files start without a guard; malformed guards do not silently reset',
      () {
    expect(WalletUnlockGuard.fromJson(null).attempts, 0);
    for (final value in [
      <String, dynamic>{'attempts': -1},
      <String, dynamic>{'attempts': 11},
      <String, dynamic>{'attempts': 10},
      <String, dynamic>{'attempts': 2, 'until': 100},
      <String, dynamic>{'attempts': '0'},
    ]) {
      expect(() => WalletUnlockGuard.fromJson(value),
          throwsA(isA<VaultException>()));
    }
  });
}
