import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:tara_wallet/tara_wallet.dart';

import 'ui.dart';
import 'wallet_controller.dart';

// Size the whole button so the glyph, hover circle and tap share one center.
const walletActionStyle = kIsWeb
    ? ButtonStyle(
        fixedSize: WidgetStatePropertyAll(Size.square(44)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: WidgetStatePropertyAll(CircleBorder()),
        alignment: Alignment.center,
      )
    : null;

class AmountVisibilityButton extends StatelessWidget {
  const AmountVisibilityButton(this.controller, {super.key});
  final WalletController controller;

  @override
  Widget build(BuildContext c) => IconButton(
    key: const ValueKey('toggle-amounts'),
    style: walletActionStyle,
    tooltip: controller.amountsHidden
        ? tr(c, 'Beträge anzeigen', 'Show amounts')
        : tr(c, 'Beträge verbergen', 'Hide amounts'),
    onPressed: () async {
      try {
        await controller.toggleAmounts();
      } catch (_) {
        if (c.mounted) {
          toast(
            c,
            tr(
              c,
              'Sichtschutz konnte nicht gespeichert werden.',
              'Could not save amount visibility.',
            ),
          );
        }
      }
    },
    icon: Icon(
      controller.amountsHidden
          ? Icons.visibility_off_outlined
          : Icons.visibility_outlined,
      size: 21,
    ),
  );
}

class WalletRefreshButton extends StatelessWidget {
  const WalletRefreshButton(
    this.controller,
    this.walletId, {
    this.iconSize = 20,
    super.key,
  });
  final WalletController controller;
  final String walletId;
  final double? iconSize;

  @override
  Widget build(BuildContext c) {
    final session = controller.sessions[walletId]!;
    return IconButton(
      style: walletActionStyle,
      tooltip: session.loading
          ? session.paused
                ? tr(c, 'Fortsetzen', 'Resume')
                : tr(c, 'Pausieren', 'Pause')
          : tr(c, 'Aktualisieren', 'Refresh'),
      onPressed: session.loading
          ? () => controller.togglePause(walletId)
          : () => controller.refreshWallet(walletId),
      icon: kIsWeb && session.loading && !session.paused
          ? TaraActivity(size: iconSize ?? 20, arrow: true)
          : Icon(
              session.loading
                  ? session.paused
                        ? Icons.play_arrow_rounded
                        : Icons.pause_rounded
                  : Icons.refresh_rounded,
              size: iconSize,
            ),
    );
  }
}

Future<String?> showWalletManagementMenu(
  BuildContext context,
  WalletController controller,
  String id,
) async {
  return showTopPanel<String>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: controller,
      builder: (c, _) {
        final account = controller.sessions[id]?.account;
        final record = controller.document?.records
            .where((r) => r.id == id)
            .firstOrNull;
        if (record == null) return const SizedBox(height: 1);
        Widget option(
          String value,
          IconData icon,
          String label, {
          bool destructive = false,
        }) {
          final color = destructive ? const Color(0xffffb4ab) : mint;
          return ListTile(
            key: ValueKey('wallet-action-$value'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            leading: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: color.withValues(alpha: .08),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(icon, size: 20, color: color),
            ),
            title: Text(
              label,
              style: TextStyle(fontSize: 16, color: destructive ? color : null),
            ),
            trailing: destructive
                ? null
                : const Icon(
                    Icons.chevron_right_rounded,
                    size: 19,
                    color: muted,
                  ),
            onTap: () => Navigator.of(c, rootNavigator: true).pop(value),
          );
        }

        return Padding(
          padding: const EdgeInsets.only(top: 20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                  child: Text(
                    tr(c, 'Wallet verwalten', 'Manage wallet'),
                    style: Theme.of(c).textTheme.titleLarge,
                  ),
                ),
                if (account == null)
                  option(
                    'unlock',
                    Icons.lock_open_rounded,
                    tr(c, 'Wallet entsperren', 'Unlock wallet'),
                  ),
                if (account != null) ...[
                  option(
                    'rename',
                    Icons.edit_outlined,
                    tr(c, 'Wallet umbenennen', 'Rename wallet'),
                  ),
                  option(
                    'info',
                    Icons.info_outline_rounded,
                    tr(c, 'Technische Informationen', 'Technical information'),
                  ),
                  if (kIsWeb && record.privacy != AccountPrivacy.open)
                    option(
                      'changePassword',
                      Icons.password_rounded,
                      tr(c, 'Passwort ändern', 'Change password'),
                    ),
                  option(
                    record.privacy == AccountPrivacy.open
                        ? 'protect'
                        : 'unprotect',
                    record.privacy == AccountPrivacy.open
                        ? Icons.lock_outline_rounded
                        : Icons.lock_open_rounded,
                    record.privacy == AccountPrivacy.open
                        ? tr(c, 'Wallet schützen', 'Protect wallet')
                        : tr(
                            c,
                            'Passwortsperre entfernen',
                            'Remove password lock',
                          ),
                  ),
                  if (record.privacy != AccountPrivacy.open)
                    option(
                      'lock',
                      Icons.lock_outline_rounded,
                      tr(c, 'Wallet sperren', 'Lock wallet'),
                    ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                    child: Divider(height: 1),
                  ),
                ],
                option(
                  'delete',
                  Icons.delete_outline_rounded,
                  tr(c, 'Wallet entfernen', 'Remove wallet'),
                  destructive: true,
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    ),
  );
}

Future<bool> removeWalletWithConfirmation(
  BuildContext context,
  WalletController controller,
  String id,
) async {
  final record = controller.document?.records
      .where((r) => r.id == id)
      .firstOrNull;
  if (record == null) return false;
  final name = controller.sessions[id]?.account?.name ?? record.label;
  final message = tr(
    context,
    'Nur die lokale Beobachtung wird entfernt. Deine Bitcoin werden nicht bewegt. Sichere bei Bedarf zuerst ein Backup.',
    'Only local tracking is removed. Your bitcoin will not move. Create a backup first if needed.',
  );
  final yes = await confirm(
    context,
    tr(context, 'Wallet entfernen?', 'Remove wallet?'),
    name == null ? message : '$name\n\n$message',
    tr(context, 'Entfernen', 'Remove'),
  );
  if (!yes || !context.mounted) return false;
  try {
    await controller.removeAccount(id);
    return true;
  } catch (error) {
    if (context.mounted) toast(context, failureText(context, error));
    return false;
  }
}
