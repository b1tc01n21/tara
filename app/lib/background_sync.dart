import 'dart:async';

import 'package:flutter/services.dart';

/// Native lifetime only; there is no scheduled polling or new background scan.
class BackgroundSync {
  static const channel = MethodChannel('local.tara.wallet/sync');
  bool _active = false;
  bool _disposed = false;
  Future<void> _updates = Future.value();
  void Function()? onExpired;
  BackgroundSync() {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'expired') onExpired?.call();
    });
  }
  Future<bool> wasInterrupted() async {
    try {
      return await channel.invokeMethod<bool>('wasInterrupted') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> update({
    required bool active,
    required int checked,
    required int total,
    required bool userInitiated,
    required bool german,
  }) {
    _updates = _updates.then((_) async {
      if (_disposed) return;
      try {
        if (active && !_active) {
          _active = true;
          await channel.invokeMethod<void>('begin', {
            'userInitiated': userInitiated,
            'title': 'TARA',
            'subtitle': german ? 'Wallets synchronisieren' : 'Syncing wallets',
          });
        }
        if (active) {
          await channel.invokeMethod<void>('progress', {
            'checked': checked,
            'total': total,
          });
        } else if (_active) {
          _active = false;
          await channel.invokeMethod<void>('end');
        }
      } on PlatformException catch (_) {
        /* Foreground sync remains available. */
      } on MissingPluginException catch (_) {
        /* Test / unsupported host. */
      }
    });
    return _updates;
  }

  void dispose() {
    _disposed = true;
    channel.setMethodCallHandler(null);
    unawaited(channel.invokeMethod<void>('end').catchError((Object _) {}));
  }
}
