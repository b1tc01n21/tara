import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'ui.dart';
import 'wallet_actions.dart';
import 'wallet_controller.dart';

class WalletBalanceCard extends StatelessWidget {
  const WalletBalanceCard(
    this.controller,
    this.record, {
    this.onTap,
    this.detail = false,
    super.key,
    required this.onLock,
    this.onMenu,
    this.reorderIndex,
  });
  final WalletController controller;
  final AccountRecord record;
  final bool detail;
  final VoidCallback? onTap;
  final VoidCallback onLock;
  final VoidCallback? onMenu;
  final int? reorderIndex;

  @override
  Widget build(BuildContext c) {
    final session = controller.sessions[record.id]!;
    final account = session.account;
    final snapshot = account?.snapshot;
    final locked = account == null;
    final quote = controller.quote;
    final webReorder = kIsWeb && reorderIndex != null;
    final walletIcon = Icon(
      record.privacy == AccountPrivacy.hidden
          ? Icons.visibility_off_outlined
          : Icons.account_balance_wallet_outlined,
      color: locked ? muted : mint,
      size: 22,
    );
    int? iconPointer;
    final details = <Widget>[
      const SizedBox(height: 16),
      if (locked)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            tr(c, 'Gesperrt', 'Locked'),
            style: const TextStyle(color: muted, fontSize: 20),
          ),
        )
      else ...[
        BalanceSwitcher(
          currentRatesEnabled: controller.showsCurrentRates,
          boldAmount: kIsWeb,
          sats: snapshot?.confirmedSats,
          preferences: controller.preferences,
          quote: quote,
          sizingBalances: controller.unlockedAccounts
              .map((a) => a.snapshot?.confirmedSats)
              .toList(),
          fontSize: 28,
        ),
        if (snapshot != null && snapshot.pendingDeltaSats != 0) ...[
          const SizedBox(height: 12),
          Text(
            '${tr(c, 'Ausstehend', 'Pending')}: ${privateAmount(c, amount(snapshot.pendingDeltaSats, controller.preferences, signed: true))}',
            style: const TextStyle(color: amber, fontSize: 12),
          ),
        ],
        if (snapshot != null && !session.loading && session.error == null)
          WalletActivityStatus(
            snapshot,
            since: kIsWeb ? account.activityStart : null,
          ),
        if (snapshot != null && !session.loading && session.error != null) ...[
          const SizedBox(height: 6),
          Text(
            '${tr(c, 'Stand', 'As of')} ${stamp(c, snapshot.fetchedAt)}',
            style: const TextStyle(color: muted, fontSize: 11),
          ),
        ],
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
            fetchedAt: snapshot?.fetchedAt,
            onCancel: () => controller.cancelRefresh(record.id),
          )
        else if (session.error != null) ...[
          SizedBox(height: kIsWeb ? 12 : 4),
          WalletRefreshError(session.error!, hasSnapshot: snapshot != null),
          if (!kIsWeb && snapshot != null)
            Text(
              tr(c, 'Letzter gespeicherter Stand.', 'Last saved balance.'),
              style: const TextStyle(color: amber, fontSize: 11),
            ),
        ] else if (snapshot == null) ...[
          const SizedBox(height: 16),
          Text(
            tr(c, 'Noch nicht synchronisiert', 'Not synced yet'),
            style: const TextStyle(color: muted, fontSize: 12),
          ),
        ],
        if (session.failures.isNotEmpty) ...[
          const SizedBox(height: 8),
          if (kIsWeb && session.provider != null)
            WalletStatusPanel.alternative(c, session.provider!)
          else
            Text(
              tr(c, 'Ersatzquelle aktiv', 'Fallback source active'),
              style: const TextStyle(color: amber, fontSize: 11),
            ),
        ],
      ],
    ];
    final card = Card(
      key: detail
          ? const ValueKey('wallet-balance-card')
          : ValueKey('wallet-${record.id}'),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: mint.withValues(alpha: locked ? .06 : .15)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 14, 22, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (!kIsWeb && reorderIndex != null)
                    ReorderableDragStartListener(
                      index: reorderIndex!,
                      child: Tooltip(
                        message: tr(c, 'Verschieben', 'Reorder'),
                        child: const SizedBox(
                          width: 28,
                          height: 48,
                          child: Icon(
                            Icons.drag_indicator_rounded,
                            size: 20,
                            color: muted,
                          ),
                        ),
                      ),
                    )
                  else if (webReorder)
                    MouseRegion(
                      cursor: SystemMouseCursors.grab,
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: (event) => iconPointer = event.pointer,
                        child: SizedBox(
                          width: 32,
                          height: 48,
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: walletIcon,
                          ),
                        ),
                      ),
                    )
                  else
                    walletIcon,
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      account?.name ?? record.label ?? '',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (locked)
                    IconButton(
                      style: walletActionStyle,
                      key: ValueKey('wallet-menu-${record.id}'),
                      tooltip: tr(c, 'Wallet verwalten', 'Manage wallet'),
                      onPressed: onMenu,
                      icon: const Icon(Icons.more_horiz_rounded, size: 20),
                    )
                  else
                    WalletRefreshButton(
                      controller,
                      record.id,
                      key: detail
                          ? const ValueKey('detail-refresh')
                          : ValueKey('wallet-refresh-${record.id}'),
                    ),
                  IconButton(
                    style: walletActionStyle,
                    key: ValueKey('wallet-lock-${record.id}'),
                    tooltip: locked
                        ? tr(c, 'Wallet entsperren', 'Unlock wallet')
                        : tr(c, 'Wallet sperren', 'Lock wallet'),
                    onPressed: onLock,
                    icon: Icon(
                      locked
                          ? Icons.lock_outline_rounded
                          : Icons.lock_open_rounded,
                      size: 20,
                      color: locked ? mint : muted,
                    ),
                  ),
                ],
              ),
              ...details,
            ],
          ),
        ),
      ),
    );
    if (!webReorder) return card;
    return Listener(
      behavior: HitTestBehavior.deferToChild,
      onPointerDown: (event) {
        if (event.buttons != kPrimaryButton) return;
        final list = SliverReorderableList.maybeOf(c);
        if (list == null) return;
        final immediate =
            event.kind == PointerDeviceKind.mouse ||
            iconPointer == event.pointer;
        iconPointer = null;
        final recognizer = immediate
            ? ImmediateMultiDragGestureRecognizer()
            : DelayedMultiDragGestureRecognizer();
        list.startItemDragReorder(
          index: reorderIndex!,
          event: event,
          recognizer: recognizer
            ..gestureSettings = MediaQuery.gestureSettingsOf(c),
        );
      },
      child: card,
    );
  }
}
