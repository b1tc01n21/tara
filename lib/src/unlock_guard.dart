import 'vault_cipher.dart';

/// Device-local, shared by visible and hidden wallets. Reserving an attempt
/// before checking a password prevents restarting the app from resetting it.
class WalletUnlockGuard {
  const WalletUnlockGuard({this.attempts = 0, this.until});
  static const maxAttempts = 10;
  static const delay = Duration(minutes: 5);
  final int attempts;
  final DateTime? until;

  DateTime? lockedUntil(DateTime now) =>
      until != null && now.isBefore(until!) ? until : null;

  WalletUnlockGuard reserve(DateTime now) {
    final locked = lockedUntil(now);
    if (locked != null) throw WalletUnlockDelayed(locked);
    final count = until == null ? attempts + 1 : 1;
    return WalletUnlockGuard(
      attempts: count,
      until: count >= maxAttempts ? now.add(delay) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'attempts': attempts,
        if (until != null) 'until': until!.millisecondsSinceEpoch,
      };

  factory WalletUnlockGuard.fromJson(Object? value) {
    if (value == null) return const WalletUnlockGuard();
    if (value is! Map<String, dynamic> ||
        value['attempts'] is! int ||
        (value['attempts'] as int) < 0 ||
        (value['attempts'] as int) > maxAttempts ||
        (value['attempts'] == maxAttempts) != (value['until'] is int) ||
        (value['until'] != null && value['until'] is! int)) {
      throw const VaultException('invalid_file');
    }
    return WalletUnlockGuard(
      attempts: value['attempts'] as int,
      until: value['until'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(value['until'] as int,
              isUtc: true),
    );
  }
}

class WalletUnlockDelayed implements Exception {
  const WalletUnlockDelayed(this.until);
  final DateTime until;
}
