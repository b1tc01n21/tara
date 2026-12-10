import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:tara_wallet/tara_wallet.dart';

import 'account_page.dart';
import 'dashboard_summary.dart';
import 'donations.dart';
import 'import_account.dart';
import 'settings_page.dart';
import 'ui.dart';
import 'wallet_actions.dart';
import 'wallet_controller.dart';
import 'wallet_balance_card.dart';

class HomePage extends StatefulWidget {
  const HomePage(this.controller, {super.key});
  final WalletController controller;
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  WalletController get controller => widget.controller;
  List<String>? pendingOrder;

  List<AccountRecord> get displayedRecords {
    final records = controller.visibleRecords;
    final order = pendingOrder;
    if (order == null || order.length != records.length) return records;
    final byId = {for (final record in records) record.id: record};
    if (!order.every(byId.containsKey)) return records;
    return [for (final id in order) byId[id]!];
  }

  Future<void> reorder(List<AccountRecord> records, int from, int to) async {
    final ids = records.map((r) => r.id).toList();
    ids.insert(to, ids.removeAt(from));
    if (kIsWeb) setState(() => pendingOrder = ids);
    try {
      await controller.reorderWallets(ids);
    } catch (error) {
      if (mounted) toast(context, failureText(context, error));
    } finally {
      if (mounted && identical(pendingOrder, ids)) {
        setState(() => pendingOrder = null);
      }
    }
  }

  void open(BuildContext c, Widget page) {
    if (kIsWeb && (page is AccountPage || page is ImportAccountPage)) {
      final reduced = page is! AccountPage || MediaQuery.disableAnimationsOf(c);
      Navigator.push(
        c,
        PageRouteBuilder<void>(
          transitionDuration: reduced
              ? Duration.zero
              : const Duration(milliseconds: 150),
          reverseTransitionDuration: reduced
              ? Duration.zero
              : const Duration(milliseconds: 120),
          pageBuilder: (_, _, _) => page,
          transitionsBuilder: (_, animation, _, child) =>
              FadeTransition(opacity: animation, child: child),
        ),
      );
      return;
    }
    Navigator.push(c, MaterialPageRoute<void>(builder: (_) => page));
  }

  Future<bool> unlock(BuildContext c, [String? id]) async {
    if (!c.mounted) return false;
    return passwordAction(
      c,
      title: tr(c, 'Wallet entsperren', 'Unlock wallet'),
      action: (value) => controller.unlockAccount(value, id: id),
      lockedUntil: () => controller.walletLockedUntil,
    );
  }

  Future<void> toggleLock(BuildContext c, AccountRecord record) async {
    if (controller.sessions[record.id]?.account == null) {
      await unlock(c, record.id);
    } else if (record.privacy == AccountPrivacy.open) {
      await passwordAction(
        c,
        title: tr(c, 'Wallet schützen', 'Protect wallet'),
        create: true,
        action: (value) => controller.protectAccount(record.id, value),
      );
    } else {
      controller.lockAccount(record.id);
    }
  }

  Future<void> manageLockedWallet(BuildContext c, String id) async {
    final choice = await showWalletManagementMenu(c, controller, id);
    if (!c.mounted) return;
    if (choice == 'unlock') {
      await unlock(c, id);
    } else if (choice == 'delete') {
      await removeWalletWithConfirmation(c, controller, id);
    }
  }

  @override
  Widget build(BuildContext c) {
    final records = displayedRecords;
    return WalletScaffold(
      appBar: AppBar(
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: TaraWordmark(),
        ),
        actions: [
          SyncActivityIndicator(
            active:
                (!kIsWeb && controller.anyRunning) ||
                controller.quoteLoading ||
                controller.historyLoading.isNotEmpty,
          ),
          AmountVisibilityButton(controller),
          SettingsMenuButton(controller),
          const SizedBox(width: 8),
        ],
      ),
      body: RefreshIndicator.noSpinner(
        onRefresh: controller.refreshFromPull,
        child: SafeArea(
          top: false,
          child: ReorderableListView.builder(
            padding: const EdgeInsets.all(24),
            header: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (kIsWeb && controller.sharedOffline)
                  Notice(
                    tr(
                      c,
                      'Verbindung zum Umbrel unterbrochen. Anzeigen können veraltet sein.',
                      'Connection to your Umbrel interrupted. Displayed data may be out of date.',
                    ),
                  ),
                if (controller.preferences.showTotalBalance &&
                    (!kIsWeb || records.isNotEmpty)) ...[
                  TotalBalanceCard(controller),
                  const SizedBox(height: 16),
                ],
                if (kIsWeb &&
                    controller.syncRecoveryRequired &&
                    records.isNotEmpty)
                  Notice(
                    tr(
                      c,
                      'Der letzte Wallet-Abgleich wurde beim Neuladen unterbrochen. Über den runden Pfeil an der Wallet kannst du ihn erneut starten.',
                      'The last wallet refresh was interrupted by a reload. Use the refresh arrow on the wallet to start again.',
                    ),
                  ),
                if (controller.pendingBackup != null)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.file_download_outlined),
                      title: Text(
                        tr(c, 'Backup ausgewählt', 'Backup selected'),
                      ),
                      onTap: () => restoreBackup(
                        c,
                        controller,
                        controller.pendingBackup!,
                      ),
                      trailing: IconButton(
                        tooltip: tr(c, 'Verwerfen', 'Dismiss'),
                        onPressed: controller.cancelImport,
                        icon: const Icon(Icons.close),
                      ),
                    ),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        kIsWeb && records.length == 1
                            ? tr(c, 'Wallet', 'Wallet')
                            : tr(c, 'Wallets', 'Wallets'),
                        style: Theme.of(c).textTheme.titleLarge,
                      ),
                    ),
                    if (!kIsWeb ||
                        controller.document?.records.any(
                              (r) =>
                                  r.privacy == AccountPrivacy.hidden &&
                                  controller.sessions[r.id]?.account == null,
                            ) ==
                            true)
                      IconButton(
                        key: const ValueKey('unlock-hidden-wallet'),
                        tooltip: tr(c, 'Wallet entsperren', 'Unlock wallet'),
                        onPressed: () => unlock(c),
                        icon: const Icon(Icons.lock_open_rounded, size: 21),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                if (records.isEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      vertical: 48,
                      horizontal: 24,
                    ),
                    decoration: BoxDecoration(
                      color: panel,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Column(
                      children: [
                        const TaraMark(size: 56),
                        const SizedBox(height: 20),
                        Text(
                          tr(
                            c,
                            'Deine Bitcoin im Blick.',
                            'Your bitcoin at a glance.',
                          ),
                          textAlign: TextAlign.center,
                          style: Theme.of(c).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          tr(
                            c,
                            'Öffentlichen Wallet-Schlüssel hinzufügen.',
                            'Add your wallet’s public key.',
                          ),
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: muted, height: 1.5),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            footer: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () => open(c, ImportAccountPage(controller)),
                  icon: const Icon(Icons.add_rounded, size: 20),
                  label: Text(tr(c, 'Wallet hinzufügen', 'Add wallet')),
                ),
                if (kIsWeb && controller.document?.records.isEmpty == true) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => pickAndRestoreBackup(c, controller),
                    icon: const Icon(Icons.restore_rounded, size: 20),
                    label: Text(tr(c, 'Backup importieren', 'Import backup')),
                  ),
                ],
                const SizedBox(height: 24),
              ],
            ),

            physics: const AlwaysScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: records.length,
            onReorderItem: (from, to) => reorder(records, from, to),
            proxyDecorator: (child, index, animation) =>
                Material(color: Colors.transparent, child: child),
            // Actions retain the page context, not a lazily recycled list item.
            itemBuilder: (_, index) {
              final record = records[index];
              final card = WalletBalanceCard(
                key: ValueKey(record.id),
                controller,
                record,
                reorderIndex: records.length > 1 ? index : null,
                onLock: () => toggleLock(c, record),
                onMenu: () => manageLockedWallet(c, record.id),
                onTap: () async {
                  if (controller.sessions[record.id]?.account == null) {
                    final unlocked = await unlock(c, record.id);
                    if (!unlocked || !c.mounted) return;
                  }
                  if (c.mounted) open(c, AccountPage(controller, record.id));
                },
              );
              if (kIsWeb) return card;
              return ReorderableDelayedDragStartListener(
                key: ValueKey(record.id),
                index: index,
                enabled: records.length > 1,
                child: card,
              );
            },
          ),
        ),
      ),
    );
  }
}

class TotalBalanceCard extends StatelessWidget {
  const TotalBalanceCard(this.controller, {super.key});
  final WalletController controller;

  @override
  Widget build(BuildContext c) {
    final wallets = controller.unlockedAccounts;
    final balance = WalletController.balanceOf(wallets);
    final total = balance?.confirmed;
    final pending = balance?.pending;
    final showLatest = wallets.length > 1 && !AmountVisibility.of(c);
    final latest = showLatest ? latestWalletActivity(wallets) : null;
    return Card(
      key: const ValueKey('total-balance-card'),
      color: mint,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr(c, 'Gesamtkontostand', 'Total balance'),
              style: Theme.of(c).textTheme.titleMedium?.copyWith(color: ink),
            ),
            const SizedBox(height: 8),
            BalanceSwitcher(
              currentRatesEnabled: controller.showsCurrentRates,
              boldAmount: kIsWeb,
              sats: total,
              foregroundColor: ink,
              preferences: controller.preferences,
              quote: controller.quote,
            ),
            if (showLatest && (latest != null || total != null)) ...[
              const SizedBox(height: 8),
              if (latest == null)
                Text(
                  noTransactionsText(c, null),
                  style: const TextStyle(color: ink, fontSize: 12),
                )
              else
                Tooltip(
                  message: stamp(c, latest.time),
                  child: Text(
                    [
                      '${tr(c, 'Letzte Transaktion', 'Last transaction')} ${relativeAge(c, latest.time)}',
                      if (!latest.confirmed) tr(c, 'Unbestätigt', 'Pending'),
                    ].join(' · '),
                    style: const TextStyle(color: ink, fontSize: 12),
                  ),
                ),
            ],
            if (total == null) ...[
              const SizedBox(height: 4),
              Text(
                controller.unlockedAccounts.isEmpty
                    ? tr(c, 'Keine entsperrte Wallet', 'No unlocked wallet')
                    : tr(
                        c,
                        'Bestandsdaten noch unvollständig',
                        'Balance data incomplete',
                      ),
                style: const TextStyle(color: ink, fontSize: 12),
              ),
            ],
            if (pending != null && pending != 0) ...[
              const SizedBox(height: 8),
              Text(
                '${tr(c, 'Unbestätigt', 'Pending')}: ${privateAmount(c, amount(pending, controller.preferences, signed: true))}',
                style: const TextStyle(color: ink, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
