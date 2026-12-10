import 'donations.dart';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'import_account.dart';
import 'settings_page.dart';
import 'ui.dart';
import 'wallet_actions.dart';
import 'wallet_controller.dart';
import 'wallet_balance_card.dart';
import 'value_history_card.dart';

class AccountPage extends StatefulWidget {
  const AccountPage(this.controller, this.id, {this.address, super.key});
  final WalletController controller;
  final String id;
  final String? address;
  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  bool transactionsExpanded = false;
  List<BitcoinTransaction>? _source;
  String? _address;
  List<BitcoinTransaction> _transactions = const [];
  List<BitcoinTransaction>? _sorted;

  List<BitcoinTransaction> _ordered(List<BitcoinTransaction> source) {
    final sorted = [...source]
      ..sort((a, b) {
        if (a.confirmed != b.confirmed) return a.confirmed ? 1 : -1;
        final time = (b.blockTime?.millisecondsSinceEpoch ?? 0).compareTo(
          a.blockTime?.millisecondsSinceEpoch ?? 0,
        );
        return time != 0 ? time : a.txid.compareTo(b.txid);
      });
    return sorted;
  }

  // Navigation only displays the existing session. Refresh is explicit here;
  // existing snapshots are also reused when the app resumes or unlocks.
  Future<void> showWalletMenu() async {
    final choice = await showWalletManagementMenu(
      context,
      widget.controller,
      widget.id,
    );
    if (choice != null && mounted) await menu(choice);
  }

  Future<void> menu(String choice) async {
    final c = widget.controller;
    if (choice == 'changePassword') {
      await passwordAction(
        context,
        create: true,
        title: tr(context, 'Passwort ändern', 'Change password'),
        changePassword: (old, next) =>
            c.changeAccountPassword(widget.id, old, next),
        lockedUntil: () => c.walletLockedUntil,
      );
    } else if (choice == 'unprotect') {
      await passwordAction(
        context,
        title: tr(context, 'Passwortsperre entfernen', 'Remove password lock'),
        explanation: tr(
          context,
          'Mit dem aktuellen Wallet-Passwort bestätigen. Die Wallet bleibt danach ohne eigene Sperre sichtbar.',
          'Confirm with the current wallet password. The wallet will stay visible without its own lock.',
        ),
        action: (password) => c.removeAccountPassword(widget.id, password),
        lockedUntil: () => c.walletLockedUntil,
      );
    } else if (choice == 'protect') {
      final protected = await passwordAction(
        context,
        create: true,
        title: tr(context, 'Wallet schützen', 'Protect wallet'),
        action: (password) => c.protectAccount(widget.id, password),
      );
      if (protected && mounted) Navigator.pop(context);
    } else if (choice == 'rename') {
      final name = c.sessions[widget.id]?.account?.name;
      if (name == null) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _RenameWalletDialog(c, widget.id, name),
      );
    } else if (choice == 'info') {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => WalletInfoPage(c, widget.id)),
      );
    } else if (choice == 'key') {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ImportAccountPage(c, accountId: widget.id),
        ),
      );
    } else if (choice == 'lock') {
      c.lockAccount(widget.id);
      if (mounted) Navigator.pop(context);
    } else if (choice == 'delete') {
      final removed = await removeWalletWithConfirmation(context, c, widget.id);
      if (removed && mounted) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: kIsWeb && !TickerMode.valuesOf(context).enabled
        ? const AlwaysStoppedAnimation(false)
        : widget.controller,
    builder: (c, _) {
      final controller = widget.controller;
      final session = controller.sessions[widget.id];
      final account = session?.account;
      if (session == null || account == null) {
        return WalletScaffold(
          appBar: AppBar(),
          body: Center(
            child: Text(
              tr(
                c,
                'Wallet gesperrt oder entfernt.',
                'Wallet locked or removed.',
              ),
            ),
          ),
        );
      }
      late final record = controller.document!.records.firstWhere(
        (r) => r.id == widget.id,
      );
      final sharedCard = kIsWeb && widget.address == null;
      final snapshot = account.snapshot;
      final address = widget.address;
      final all = kIsWeb
          ? account.visibleTransactions
          : snapshot?.transactions ?? const <BitcoinTransaction>[];
      if (!identical(_source, all) || _address != address) {
        _source = all;
        _address = address;
        _sorted = null;
        _transactions = address == null
            ? all
            : all
                  .where(
                    (tx) =>
                        tx.outputs.any((o) => o.address == address) ||
                        tx.spentOutputs.any((o) => o.address == address),
                  )
                  .toList();
      }
      final transactions = transactionsExpanded
          ? (_sorted ??= _ordered(_transactions))
          : _transactions;
      late final owned = address == null ? snapshot!.ownedAddresses : {address};
      final tracked = address == null
          ? null
          : snapshot?.addresses.where((a) => a.address == address).firstOrNull;
      final balanceLabel = Text(
        tr(c, 'Guthaben', 'Balance'),
        style: const TextStyle(color: muted, fontSize: 13),
      );
      return WalletScaffold(
        appBar: AppBar(
          title: Text(
            widget.address == null
                ? (sharedCard ? tr(c, 'Kontostand', 'Balance') : account.name)
                : tr(c, 'Adressverlauf', 'Address history'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            SyncActivityIndicator(
              active:
                  (!sharedCard && session.loading && !session.paused) ||
                  controller.quoteLoading ||
                  controller.historyLoading.isNotEmpty,
            ),
            if (kIsWeb) AmountVisibilityButton(controller),
            if (!kIsWeb && widget.address == null)
              WalletRefreshButton(
                controller,
                widget.id,
                iconSize: null,
                key: const ValueKey('detail-refresh'),
              ),
            if (widget.address == null)
              IconButton(
                style: walletActionStyle,
                tooltip: tr(c, 'Wallet verwalten', 'Manage wallet'),
                onPressed: showWalletMenu,
                icon: const Icon(Icons.more_horiz_rounded),
              ),
            if (kIsWeb) SettingsMenuButton(controller),
            if (kIsWeb) const SizedBox(width: 8),
          ],
        ),
        body: SafeArea(
          top: false,
          child: RefreshIndicator.noSpinner(
            onRefresh: () => controller.refreshWallet(widget.id),
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
              itemCount: (transactionsExpanded ? transactions.length : 0) + 1,
              itemBuilder: (c, index) {
                if (index != 0) {
                  return _TransactionTile(
                    transactions[index - 1],
                    owned,
                    controller.preferences,
                    tipHeight: snapshot?.tipHeight,
                    grouped: kIsWeb,
                    last: index == transactions.length,
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.address != null) ...[
                      SelectableText(
                        widget.address!,
                        style: const TextStyle(color: muted),
                      ),
                      TextButton.icon(
                        onPressed: () => copyText(c, widget.address!),
                        icon: const Icon(Icons.copy, size: 16),
                        label: Text(tr(c, 'Adresse kopieren', 'Copy address')),
                      ),
                    ],
                    if (sharedCard)
                      WalletBalanceCard(
                        controller,
                        record,
                        detail: true,
                        onLock: () => menu(
                          record.privacy == AccountPrivacy.open
                              ? 'protect'
                              : 'lock',
                        ),
                      )
                    else ...[
                      Card(
                        key: const ValueKey('wallet-balance-card'),
                        color: panel,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                          side: BorderSide(color: mint.withValues(alpha: .15)),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(22),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              balanceLabel,
                              const SizedBox(height: 6),
                              BalanceSwitcher(
                                currentRatesEnabled:
                                    controller.showsCurrentRates,
                                boldAmount: kIsWeb,
                                sats: widget.address == null
                                    ? snapshot?.confirmedSats
                                    : tracked?.state.confirmedSats,
                                preferences: controller.preferences,
                                quote: controller.quote,
                              ),
                              if ((widget.address == null
                                      ? snapshot?.pendingDeltaSats
                                      : tracked?.state.pendingDeltaSats)
                                  case final int pending when pending != 0) ...[
                                const SizedBox(height: 6),
                                Text(
                                  '${tr(c, 'Ausstehend', 'Pending')}: ${privateAmount(c, amount(pending, controller.preferences, signed: true))}',
                                  style: const TextStyle(
                                    color: amber,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                              if (snapshot != null)
                                WalletActivityStatus(
                                  snapshot,
                                  since: kIsWeb ? account.activityStart : null,
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (session.paused)
                        Text(
                          tr(c, 'Pausiert', 'Paused'),
                          style: const TextStyle(color: amber),
                        ),
                      if (session.loading)
                        WalletSyncIndicator(
                          paused: session.paused,
                          progress: session.progress,
                          firstSync: snapshot == null,
                          onCancel: () => controller.cancelRefresh(widget.id),
                        ),
                      if (session.error != null)
                        if (kIsWeb)
                          WalletRefreshError(
                            session.error!,
                            hasSnapshot: snapshot != null,
                          )
                        else
                          Notice(refreshFailureText(c, session.error!)),
                      if (session.failures.isNotEmpty)
                        if (kIsWeb && session.provider != null)
                          WalletStatusPanel.alternative(c, session.provider!)
                        else
                          Notice(
                            tr(
                              c,
                              'Ersatzquelle aktiv',
                              'Fallback source active',
                            ),
                          ),
                    ],
                    if (widget.address == null && snapshot != null)
                      ValueHistoryCard(
                        controller,
                        snapshot,
                        walletId: widget.id,
                      ),
                    Card(
                      margin:
                          kIsWeb &&
                              transactionsExpanded &&
                              transactions.isNotEmpty
                          ? const EdgeInsets.only(top: 6)
                          : null,
                      shape:
                          kIsWeb &&
                              transactionsExpanded &&
                              transactions.isNotEmpty
                          ? const RoundedRectangleBorder(
                              borderRadius: BorderRadius.vertical(
                                top: Radius.circular(20),
                              ),
                            )
                          : null,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          WalletSectionHeader(
                            key: const ValueKey('toggle-transactions'),
                            title: tr(c, 'Transaktionen', 'Transactions'),
                            badge: '${transactions.length}',
                            expanded: transactionsExpanded,
                            onTap: () => setState(
                              () =>
                                  transactionsExpanded = !transactionsExpanded,
                            ),
                          ),
                          if (sharedCard &&
                              transactionsExpanded &&
                              snapshot != null)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
                              child: Wrap(
                                spacing: 20,
                                runSpacing: 4,
                                children: [
                                  Text(
                                    '${tr(c, 'Empfangen', 'Received')} · ${account.visiblePaymentCounts.received}',
                                  ),
                                  Text(
                                    '${tr(c, 'Gesendet', 'Sent')} · ${account.visiblePaymentCounts.sent}',
                                  ),
                                ],
                              ),
                            ),
                          if (transactionsExpanded && transactions.isEmpty)
                            Padding(
                              key: const ValueKey('empty-transactions'),
                              padding: const EdgeInsets.symmetric(
                                vertical: 20,
                                horizontal: kIsWeb ? 18 : 0,
                              ),
                              child: Text(
                                snapshot == null
                                    ? tr(
                                        c,
                                        'Noch nicht synchronisiert.',
                                        'Not synced yet.',
                                      )
                                    : noTransactionsText(
                                        c,
                                        kIsWeb ? account.activityStart : null,
                                      ),
                                style: const TextStyle(
                                  color: muted,
                                  height: 1.5,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
    },
  );
}

class _TransactionTile extends StatelessWidget {
  const _TransactionTile(
    this.tx,
    this.owned,
    this.preferences, {
    this.tipHeight,
    this.grouped = false,
    this.last = false,
  });
  final int? tipHeight;
  final bool grouped;
  final bool last;
  final BitcoinTransaction tx;
  final Set<String> owned;
  final WalletPreferences preferences;
  @override
  Widget build(BuildContext c) {
    final delta = tx.deltaFor(owned);
    final internal = tx.internalTo(owned);
    final title = internal
        ? tr(c, 'Intern', 'Internal')
        : delta >= 0
        ? tr(c, 'Eingang', 'Received')
        : tr(c, 'Ausgang', 'Sent');
    final tile = ListTile(
      shape: grouped ? actionButtonShape : null,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      leading: Icon(
        !tx.confirmed
            ? Icons.schedule_rounded
            : internal
            ? Icons.swap_horiz_rounded
            : delta >= 0
            ? Icons.south_west_rounded
            : Icons.north_east_rounded,
        color: !tx.confirmed
            ? amber
            : delta >= 0
            ? mint
            : muted,
      ),
      title: Text(
        privateAmount(c, amount(delta, preferences, signed: true)),
        style: TextStyle(fontSize: 15, color: tx.confirmed ? null : amber),
      ),
      subtitle: Text(
        '$title · ${tx.confirmed ? stamp(c, tx.blockTime!) : tr(c, 'Ausstehend', 'Pending')}',
        style: TextStyle(color: tx.confirmed ? muted : amber, fontSize: 12),
      ),
      onTap: () => showTopPanel<void>(
        context: c,
        builder: (context) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: Theme.of(c).textTheme.headlineSmall,
                      ),
                    ),
                    if (kIsWeb) const CloseButton(),
                  ],
                ),
                const SizedBox(height: 18),
                Text(
                  privateAmount(c, amount(delta, preferences, signed: true)),
                  style: const TextStyle(fontSize: 24),
                ),
                const SizedBox(height: 12),
                Text(
                  tx.confirmed
                      ? '${tr(c, 'Bestätigt', 'Confirmed')} · ${stamp(c, tx.blockTime!)}\n${tr(c, 'Block', 'Block')} ${tx.blockHeight}'
                      : tr(c, 'Noch nicht bestätigt', 'Not yet confirmed'),
                  style: const TextStyle(color: muted),
                ),
                const SizedBox(height: 12),
                Text(
                  '${tr(c, 'Netzwerkgebühr der gesamten Transaktion', 'Network fee for the entire transaction')}: ${privateAmount(c, '${groupDigits('${tx.feeSats}')} sats')}',
                  style: const TextStyle(color: muted),
                ),
                if (kIsWeb) ...[
                  const SizedBox(height: 16),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: ink,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        children: [
                          if (tx.confirmed &&
                              tx.blockHeight != null &&
                              tipHeight != null &&
                              tipHeight! >= tx.blockHeight!)
                            _TransactionFact(
                              tr(
                                c,
                                'Bestätigungen beim letzten Abgleich',
                                'Confirmations at last sync',
                              ),
                              groupDigits(
                                '${tipHeight! - tx.blockHeight! + 1}',
                              ),
                            ),
                          if (tx.spentOutputs.isNotEmpty)
                            _TransactionFact(
                              tr(c, 'Eingänge', 'Transaction inputs'),
                              groupDigits('${tx.spentOutputs.length}'),
                            ),
                          _TransactionFact(
                            tr(c, 'Ausgänge', 'Transaction outputs'),
                            groupDigits('${tx.outputs.length}'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                heading(c, tr(c, 'Transaktions-ID', 'Transaction ID')),
                SelectableText(tx.txid, style: const TextStyle(fontSize: 13)),
                const SizedBox(height: 18),
                OutlinedButton.icon(
                  onPressed: () => copyText(c, tx.txid),
                  icon: const Icon(Icons.copy, size: 18),
                  label: Text(tr(c, 'ID kopieren', 'Copy ID')),
                ),
                const SizedBox(height: 18),
              ],
            ),
          ),
        ),
      ),
    );
    if (grouped) {
      return Container(
        margin: EdgeInsets.only(bottom: last ? 6 : 0),
        decoration: BoxDecoration(
          color: panel,
          borderRadius: BorderRadius.vertical(
            bottom: last ? const Radius.circular(20) : Radius.zero,
          ),
        ),
        padding: EdgeInsets.fromLTRB(8, 0, 8, last ? 8 : 0),
        child: Column(
          children: [
            const Divider(height: 1, indent: 10, endIndent: 10),
            Material(color: Colors.transparent, child: tile),
          ],
        ),
      );
    }
    return Card(
      color: tx.confirmed ? panel : amber.withValues(alpha: .07),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: tx.confirmed
              ? Colors.transparent
              : amber.withValues(alpha: .2),
        ),
      ),
      child: tile,
    );
  }
}

class _TransactionFact extends StatelessWidget {
  const _TransactionFact(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: const TextStyle(color: muted)),
        ),
        const SizedBox(width: 12),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
      ],
    ),
  );
}

class _RenameWalletDialog extends StatefulWidget {
  const _RenameWalletDialog(this.controller, this.id, this.name);
  final WalletController controller;
  final String id;
  final String name;
  @override
  State<_RenameWalletDialog> createState() => _RenameWalletDialogState();
}

class _RenameWalletDialogState extends State<_RenameWalletDialog> {
  late final name = TextEditingController(text: widget.name);
  bool busy = false;
  Object? error;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> save() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.controller.renameAccount(widget.id, name.text);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      backgroundColor: panel,
      title: Text(tr(c, 'Wallet umbenennen', 'Rename wallet')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              autofocus: true,
              maxLength: 80,
              enabled: !busy,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: tr(c, 'Name', 'Name')),
              onSubmitted: (_) {
                if (!busy) save();
              },
            ),
            if (error != null) Notice(failureText(c, error!)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(c),
          child: Text(tr(c, 'Abbrechen', 'Cancel')),
        ),
        FilledButton(
          onPressed: busy ? null : save,
          child: Text(tr(c, 'Speichern', 'Save')),
        ),
      ],
    ),
  );
}

class WalletInfoPage extends StatelessWidget {
  const WalletInfoPage(this.controller, this.id, {super.key});
  final WalletController controller;
  final String id;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (c, _) {
      final account = controller.appLocked
          ? null
          : controller.sessions[id]?.account;
      return WalletScaffold(
        appBar: AppBar(
          title: Text(
            tr(c, 'Technische Informationen', 'Technical information'),
          ),
        ),
        body: account == null
            ? Center(
                child: Text(
                  tr(
                    c,
                    'Wallet gesperrt oder entfernt.',
                    'Wallet locked or removed.',
                  ),
                ),
              )
            : PageBody(
                children: [
                  Text(
                    tr(
                      c,
                      'Aus den öffentlichen Schlüsseln entstehen die Empfangs- und Wechselgeldadressen dieser Wallet. Mit diesen Schlüsseln lassen sich Zahlungen einsehen, aber keine Bitcoin ausgeben.',
                      'Public keys generate this wallet’s receiving and change addresses. They reveal payments but cannot authorize spending.',
                    ),
                    style: const TextStyle(color: muted, height: 1.4),
                  ),
                  const SizedBox(height: 16),
                  for (var i = 0; i < account.keys.length; i++)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.key_rounded, color: mint),
                        title: Text(
                          '${i + 1}. ${kindLabel(account.keys[i].kind)}',
                        ),
                        subtitle: kIsWeb
                            ? SelectableText(
                                account.keys[i].canonicalXpub,
                                semanticsLabel: account.keys[i].canonicalXpub,
                                textDirection: TextDirection.ltr,
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 14,
                                  height: 1.45,
                                ),
                              )
                            : Text(
                                shortId(account.keys[i].canonicalXpub),
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 12,
                                ),
                              ),
                        trailing: kIsWeb
                            ? IconButton(
                                tooltip: tr(
                                  c,
                                  'Öffentlichen Schlüssel kopieren',
                                  'Copy public key',
                                ),
                                icon: const Icon(Icons.copy_rounded),
                                onPressed: () =>
                                    copyText(c, account.keys[i].canonicalXpub),
                              )
                            : null,
                      ),
                    ),
                  const SizedBox(height: 16),
                  TextButton.icon(
                    onPressed: () => Navigator.push(
                      c,
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            ImportAccountPage(controller, accountId: id),
                      ),
                    ),
                    icon: const Icon(Icons.add_rounded),
                    label: Text(
                      tr(
                        c,
                        'Öffentlichen Schlüssel ergänzen',
                        'Add public key',
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: account.snapshot == null
                        ? null
                        : () => Navigator.push(
                            c,
                            MaterialPageRoute<void>(
                              builder: (_) => AddressesPage(controller, id),
                            ),
                          ),
                    icon: const Icon(Icons.list_alt_rounded),
                    label: Text(
                      tr(c, 'Abgeleitete Adressen', 'Derived addresses'),
                    ),
                  ),
                ],
              ),
      );
    },
  );
}

class AddressesPage extends StatefulWidget {
  const AddressesPage(this.controller, this.id, {super.key});
  final WalletController controller;
  final String id;
  @override
  State<AddressesPage> createState() => _AddressesPageState();
}

class _AddressesPageState extends State<AddressesPage> {
  String query = '';
  bool usedOnly = true;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (c, _) {
      final account = widget.controller.appLocked
          ? null
          : widget.controller.sessions[widget.id]?.account;
      final addresses =
          account?.snapshot?.addresses
              .where(
                (a) =>
                    (!usedOnly || a.state.used) &&
                    a.address.toLowerCase().contains(query.toLowerCase()),
              )
              .toList() ??
          <TrackedAddress>[];
      return WalletScaffold(
        appBar: AppBar(title: Text(tr(c, 'Adressen', 'Addresses'))),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                child: TextField(
                  onChanged: (value) => setState(() => query = value),
                  decoration: InputDecoration(
                    labelText: tr(c, 'Adresse suchen', 'Search address'),
                    prefixIcon: const Icon(Icons.search),
                  ),
                ),
              ),
              SwitchListTile.adaptive(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                title: Text(
                  tr(c, 'Nur benutzte Adressen', 'Used addresses only'),
                ),
                value: usedOnly,
                onChanged: (value) => setState(() => usedOnly = value),
              ),
              if (addresses.isEmpty)
                Expanded(
                  child: Center(
                    child: Text(
                      tr(
                        c,
                        'Keine passenden Adressen.',
                        'No matching addresses.',
                      ),
                    ),
                  ),
                )
              else
                Expanded(
                  child: ListView.builder(
                    padding: const EdgeInsets.all(24),
                    itemCount: addresses.length,
                    itemBuilder: (c, index) {
                      final a = addresses[index];
                      final keyNumber =
                          account!.keys.indexWhere((k) => k.id == a.keyId) + 1;
                      return Card(
                        child: ListTile(
                          title: Text(
                            kIsWeb ? a.address : shortId(a.address),
                            textDirection: TextDirection.ltr,
                            style: const TextStyle(fontSize: 14),
                          ),
                          subtitle: Text(
                            '${tr(c, 'Schlüssel', 'Key')} $keyNumber · ${a.branch == 0 ? tr(c, 'Empfang', 'Receive') : tr(c, 'Wechselgeld', 'Change')} #${a.index}\n${privateAmount(c, amount(a.state.confirmedSats, widget.controller.preferences))}',
                            style: const TextStyle(color: muted, fontSize: 12),
                          ),
                          isThreeLine: true,
                          trailing: const Icon(
                            Icons.info_outline_rounded,
                            size: 18,
                          ),
                          onTap: () => showTopPanel<void>(
                            context: c,
                            builder: (_) => _AddressSheet(
                              widget.controller,
                              widget.id,
                              a.address,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _AddressSheet extends StatelessWidget {
  const _AddressSheet(this.controller, this.id, this.address);
  final WalletController controller;
  final String id;
  final String address;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (c, _) {
      final account = controller.appLocked
          ? null
          : controller.sessions[id]?.account;
      final snapshot = account?.snapshot;
      if (account == null || snapshot == null) return const SizedBox.shrink();
      final tracked = snapshot.addresses
          .where((a) => a.address == address)
          .firstOrNull;
      final transactions =
          (kIsWeb ? account.visibleTransactions : snapshot.transactions)
              .where(
                (tx) =>
                    tx.outputs.any((o) => o.address == address) ||
                    tx.spentOutputs.any((o) => o.address == address),
              )
              .toList()
            ..sort((a, b) {
              if (a.confirmed != b.confirmed) return a.confirmed ? 1 : -1;
              final time = (b.blockTime?.millisecondsSinceEpoch ?? 0).compareTo(
                a.blockTime?.millisecondsSinceEpoch ?? 0,
              );
              return time != 0 ? time : a.txid.compareTo(b.txid);
            });
      return SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(c).height * .78,
          child: ListView.builder(
            padding: const EdgeInsets.all(24),
            itemCount: transactions.length + 1,
            itemBuilder: (c, index) {
              if (index > 0) {
                return _TransactionTile(
                  transactions[index - 1],
                  {address},
                  controller.preferences,
                  tipHeight: snapshot.tipHeight,
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tr(c, 'Adresse', 'Address'),
                    style: Theme.of(c).textTheme.titleLarge,
                  ),
                  Text(account.name, style: const TextStyle(color: muted)),
                  const SizedBox(height: 8),
                  Text(
                    tr(
                      c,
                      'Der Betrag gehört zu dieser einzelnen Adresse. Die Liste enthält Zahlungen, bei denen die Adresse Bitcoin empfangen oder ausgegeben hat.',
                      'The balance belongs to this address alone. The list shows payments that received or spent bitcoin at this address.',
                    ),
                    style: const TextStyle(color: muted),
                  ),
                  const SizedBox(height: 16),
                  SelectableText(
                    address,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontSize: 13, color: muted),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () => copyText(c, address),
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: Text(tr(c, 'Adresse kopieren', 'Copy address')),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    tr(c, 'Guthaben', 'Balance'),
                    style: const TextStyle(color: muted, fontSize: 13),
                  ),
                  BalanceSwitcher(
                    currentRatesEnabled: controller.showsCurrentRates,
                    sats: tracked?.state.confirmedSats,
                    preferences: controller.preferences,
                    quote: controller.quote,
                  ),
                  Text(
                    stamp(c, snapshot.fetchedAt),
                    style: const TextStyle(color: muted, fontSize: 11),
                  ),
                  heading(
                    c,
                    '${tr(c, 'Transaktionen', 'Transactions')} · ${transactions.length}',
                  ),
                  if (transactions.isEmpty)
                    Text(
                      noTransactionsText(
                        c,
                        kIsWeb ? account.activityStart : null,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
    },
  );
}
