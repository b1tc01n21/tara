import 'donations.dart';

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'platform_native.dart'
    if (dart.library.js_interop) 'platform_web.dart'
    as host;
import 'ui.dart';
import 'settings_page.dart' show pickAndRestoreBackup;
import 'wallet_controller.dart';

enum UmbrelSourceGroup {
  chain,
  price,
  history;

  String title(BuildContext c) => switch (this) {
    chain => tr(c, 'Blockchain-Daten', 'Blockchain data'),
    price => tr(c, 'Bitcoin Kurs', 'Bitcoin price'),
    history => tr(c, 'Kursverlauf', 'Price history'),
  };
  String help(BuildContext c) => switch (this) {
    chain => tr(
      c,
      'Die Blockchain-Quelle liefert die Transaktionen von und zu den Adressen einer Wallet. Daraus berechnet TARA den Kontostand in Bitcoin oder Sats.',
      'The blockchain source provides incoming and outgoing transactions for a wallet’s addresses. TARA uses these to calculate the balance in bitcoin or sats.',
    ),
    price => tr(
      c,
      'TARA rechnet den Bitcoin-Bestand mit dem aktuellen Bitcoin-Kurs in die gewählte Währung um. Der angezeigte Gegenwert ist ein Näherungswert.',
      'TARA uses the current bitcoin price to convert the balance into the selected currency. The displayed value is an estimate.',
    ),
    history => tr(
      c,
      'Historische Bitcoin-Kurse zeigen, was eine Wallet an einem bestimmten Tag in der gewählten Währung wert war. Daraus stellt TARA den Wertverlauf dar.',
      'Historical bitcoin prices show what a wallet was worth in the selected currency on a given day. TARA uses them to chart its value over time.',
    ),
  };
}

class UmbrelSetupPage extends StatefulWidget {
  const UmbrelSetupPage(
    this.controller, {
    this.firstRun = false,
    this.group,
    super.key,
  });
  final WalletController controller;
  final bool firstRun;
  final UmbrelSourceGroup? group;
  @override
  State<UmbrelSetupPage> createState() => _UmbrelSetupPageState();
}

class _UmbrelSetupPageState extends State<UmbrelSetupPage> {
  final token = Cancellation();
  Map<String, dynamic>? settings;
  final priority = <String, List<Map<String, dynamic>>>{};
  bool busy = false;
  bool leaveAfterSave = false;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    token.cancel();
    super.dispose();
  }

  Future<void> load() async {
    setState(() {
      settings = null;
      error = null;
    });
    try {
      final raw = await widget.controller.transport.get(
        Uri.base.resolve('/api/settings'),
        cancellation: token,
      );
      final data = jsonObject(raw);
      if (!mounted) return;
      final saved = object(data['priority'] ?? data['suggestedPriority']);
      for (final kind in ['chain', 'price', 'history']) {
        priority[kind] = [
          for (final enabled in [true, false])
            for (final row in saved[kind] as List)
              if (object(row)['enabled'] == enabled)
                Map<String, dynamic>.from(object(row)),
        ];
      }
      if (widget.firstRun && data['needsSelection'] == false) {
        await applySources(widget.controller, data, changed: false);
      } else {
        setState(() => settings = data);
      }
    } catch (_) {
      if (mounted) setState(() => error = 'load');
    }
  }

  Future<void> applySources(
    WalletController controller,
    Map<String, dynamic> data, {
    required bool changed,
  }) => controller.useUmbrelSettings(
    changed: changed,
    currentRates: priority['price']!.any((row) => row['enabled'] == true),
    priceHistory:
        data['backfill'] == true ||
        priority['history']!.any((row) => row['enabled'] == true),
  );

  Future<void> save() async {
    if (busy) return;
    final s = settings!;
    final controller = widget.controller;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final status = await host.saveUmbrelSettings(
        jsonEncode({
          'revision': s['revision'],
          'priority': priority,
          'backfill': s['backfill'],
          if (s['backfillUrl'] != null) 'backfillUrl': s['backfillUrl'],
        }),
      );
      if (status == 409) {
        if (!mounted) return;
        await load();
        if (mounted) setState(() => error = 'conflict');
        return;
      }
      if (status != 200) throw StateError('save');
      s['revision'] = (s['revision'] as int) + 1;
      await applySources(controller, s, changed: true);
      if (mounted && leaveAfterSave) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted && !widget.firstRun) await load();
      if (mounted) setState(() => error = 'save');
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          leaveAfterSave = false;
        });
      }
    }
  }

  String label(String value) => switch (value) {
    'local' => tr(
      context,
      'Lokaler mempool auf deinem Umbrel',
      'Local mempool on your Umbrel',
    ),
    'auto' => tr(context, 'Automatisch', 'Automatic'),
    'custom' => tr(context, 'Eigene API', 'Custom API'),
    'electrum' => tr(
      context,
      'Eigener Electrum-Server',
      'Custom Electrum server',
    ),
    'electrum-blockstream' => 'Electrum · Blockstream',
    'electrum-bluewallet' => 'Electrum · BlueWallet',
    'blockstream' => 'Blockstream · Esplora',
    'coingecko' => 'CoinGecko',
    'coinbase' => 'Coinbase',
    _ => value,
  };

  String defaultUrl(String kind, String id) {
    final defaults = settings?['defaultUrls'];
    if (defaults == null) return '';
    if (kind == 'backfill') return defaults[kind] as String? ?? '';
    return defaults[kind][id] as String? ?? '';
  }

  Future<String?> editUrl(String kind, String id, String? saved) {
    final fallback = defaultUrl(kind, id);
    final electrum = id.startsWith('electrum');
    var input = saved ?? fallback;
    String? errorText;
    return showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (c, update) {
          void submit() {
            final text = input.trim();
            if (text.isEmpty || text == fallback) {
              Navigator.pop(c, '');
              return;
            }
            try {
              if (text.length > 2048) throw const FormatException();
              final url = electrum
                  ? ElectrumEndpoint.parse(
                      text,
                      allowLocalNames: true,
                    ).toString()
                  : ApiEndpoint.parse(
                      text,
                      allowInsecureLan: true,
                    ).base.toString();
              Navigator.pop(c, url);
            } on FormatException catch (error) {
              final example = electrum
                  ? 'ssl://host:50002'
                  : 'https://host/api';
              update(
                () => errorText = error.message == 'invalid_onion_address'
                    ? failureText(c, error)
                    : "${tr(c, 'Adresse und Protokoll prüfen.', 'Check the address and protocol.')} $example",
              );
            }
          }

          return AlertDialog(
            title: Text(kind == 'backfill' ? 'Kraken' : label(id)),
            content: SizedBox(
              width: 480,
              child: TextFormField(
                autofocus: true,
                initialValue: input,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'URL',
                  errorText: errorText,
                  errorMaxLines: 3,
                  helperMaxLines: 3,
                  helperText: electrum
                      ? tr(
                          c,
                          'Electrum mit ssl:// oder tcp:// im Heimnetz oder über Tor.',
                          'Use ssl:// for Electrum, or tcp:// on your LAN or over Tor.',
                        )
                      : tr(
                          c,
                          'API-Adresse im Format dieser Quelle. Onion-Adressen sind möglich.',
                          'Enter an API URL compatible with this source. Onion addresses are supported.',
                        ),
                ),
                onChanged: (v) => update(() {
                  input = v;
                  errorText = null;
                }),
                onFieldSubmitted: (_) => submit(),
              ),
            ),
            actions: [
              if (fallback.isNotEmpty)
                TextButton.icon(
                  onPressed: saved != null || input.trim() != fallback
                      ? () => Navigator.pop(c, '')
                      : null,
                  icon: const Icon(Icons.restore_rounded, size: 18),
                  label: Text(
                    tr(
                      c,
                      'Standardadresse wiederherstellen',
                      'Restore default URL',
                    ),
                  ),
                ),
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: Text(tr(c, 'Abbrechen', 'Cancel')),
              ),
              FilledButton(
                onPressed: submit,
                child: Text(tr(c, 'Übernehmen', 'Apply')),
              ),
            ],
          );
        },
      ),
    );
  }

  void moveToBoundary(String kind, Map<String, dynamic> row, bool enabled) {
    final rows = priority[kind]!;
    rows.remove(row);
    final boundary = rows.where((r) => r['enabled'] == true).length;
    row['enabled'] = enabled;
    rows.insert(boundary, row);
  }

  Future<void> changeUrl(
    String kind,
    Map<String, dynamic> row, {
    bool activate = false,
  }) async {
    final id = row['id'] as String;
    final value = await editUrl(kind, id, row['url'] as String?);
    if (!mounted ||
        value == null ||
        (!activate && value == (row['url'] ?? ''))) {
      return;
    }
    change(() {
      if (value.isEmpty) {
        row.remove('url');
        if (defaultUrl(kind, id).isEmpty) {
          if (row['enabled'] == true) moveToBoundary(kind, row, false);
          return;
        }
      } else {
        row['url'] = value;
      }
      if (activate) moveToBoundary(kind, row, true);
    });
  }

  void change(VoidCallback edit) {
    setState(edit);
    if (!widget.firstRun) save();
  }

  void toggle(String kind, Map<String, dynamic> row, bool enabled) {
    if (enabled &&
        row['url'] == null &&
        defaultUrl(kind, row['id'] as String).isEmpty) {
      changeUrl(kind, row, activate: true);
    } else {
      change(() => moveToBoundary(kind, row, enabled));
    }
  }

  void reorder(List<Map<String, dynamic>> rows, int from, int to) {
    change(() {
      final row = rows.removeAt(from);
      final boundary = rows.where((r) => r['enabled'] == true).length;
      final index = row['enabled'] == true
          ? to.clamp(0, boundary)
          : to.clamp(boundary, rows.length);
      rows.insert(index, row);
    });
  }

  Widget sourceList(UmbrelSourceGroup group, {Widget? extra}) {
    final c = context;
    final kind = group.name;
    final rows = priority[kind]!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.group == null)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    group.title(c),
                    style: Theme.of(c).textTheme.titleMedium,
                  ),
                ),
                WalletInfoButton(title: group.title(c), message: group.help(c)),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(switch (group) {
            UmbrelSourceGroup.chain => tr(
              c,
              'Externe Quellen sehen die abgefragten Wallet-Adressen oder deren Script-Hashes. TARA nutzt die nächste aktivierte Quelle erst, wenn die vorherige ausfällt. Für einen rein lokalen Abgleich dürfen nur Quellen auf dem eigenen Umbrel aktiviert sein.',
              'External sources see the wallet addresses or script hashes being checked. TARA tries the next enabled source if the previous one fails. Enable only sources on your Umbrel to keep checks local.',
            ),
            UmbrelSourceGroup.price => tr(
              c,
              'Externe Kursanbieter sehen die Kursabfrage und je nach Quelle die angefragte Währung. Wallet-Adressen und Kontostände werden dabei nicht übertragen.',
              'External price providers see the price request and, depending on the source, the requested currency. These requests contain no wallet addresses or balances.',
            ),
            UmbrelSourceGroup.history => tr(
              c,
              'Externe Kursanbieter sehen die Abfrage historischer Kurse und je nach Quelle die Währung und den Zeitraum. Wallet-Adressen und Kontostände werden dabei nicht übertragen.',
              'External price providers see the historical price request and, depending on the source, the currency and period. These requests contain no wallet addresses or balances.',
            ),
          }, style: Theme.of(c).textTheme.bodyMedium?.copyWith(color: muted)),
        ),
        Card(
          margin: const EdgeInsets.only(bottom: 16),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ReorderableListView.builder(
                  key: ValueKey('priority-$kind'),
                  shrinkWrap: true,
                  primary: false,
                  physics: const NeverScrollableScrollPhysics(),
                  buildDefaultDragHandles: false,
                  itemCount: rows.length,
                  onReorderItem: (from, to) => reorder(rows, from, to),
                  proxyDecorator: (child, _, _) => Material(
                    color: panel,
                    elevation: 5,
                    shape: actionButtonShape,
                    child: child,
                  ),
                  itemBuilder: (_, index) {
                    final row = rows[index];
                    final id = row['id'] as String;
                    return Row(
                      key: ValueKey('$kind-$id'),
                      children: [
                        Expanded(
                          child: CheckboxListTile(
                            value: row['enabled'] as bool,
                            onChanged:
                                busy ||
                                    (!widget.firstRun &&
                                        kind == 'chain' &&
                                        row['enabled'] == true &&
                                        rows
                                                .where(
                                                  (r) => r['enabled'] == true,
                                                )
                                                .length ==
                                            1)
                                ? null
                                : (value) => toggle(kind, row, value!),
                            controlAffinity: ListTileControlAffinity.leading,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8,
                            ),
                            title: Text(label(id)),
                            subtitle: row['url'] == null
                                ? null
                                : Text(
                                    row['url'] as String,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                          ),
                        ),
                        IconButton(
                          tooltip: tr(c, 'URL bearbeiten', 'Edit URL'),
                          onPressed: busy ? null : () => changeUrl(kind, row),
                          icon: const Icon(Icons.edit_outlined, size: 18),
                        ),
                        ReorderableDragStartListener(
                          index: index,
                          enabled: !busy,
                          child: MouseRegion(
                            cursor: SystemMouseCursors.grab,
                            child: Tooltip(
                              message: tr(c, 'Verschieben', 'Reorder'),
                              child: const SizedBox(
                                width: 48,
                                height: 48,
                                child: Icon(
                                  Icons.drag_indicator_rounded,
                                  color: muted,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
                if (kind == 'chain' &&
                    !rows.any((row) => row['enabled'] == true))
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      tr(
                        c,
                        'Wähle mindestens eine Quelle aus.',
                        'Select at least one source.',
                      ),
                      style: const TextStyle(color: amber),
                    ),
                  ),
                if (extra != null) extra,
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    final s = settings;
    return PopScope<bool>(
      canPop: !busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && busy && !widget.firstRun) leaveAfterSave = true;
      },
      child: WalletScaffold(
        appBar: AppBar(
          title: Text(
            widget.group?.title(c) ?? tr(c, 'Datenquellen', 'Data sources'),
          ),
        ),
        bottomNavigationBar: !widget.firstRun || s == null
            ? null
            : Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed:
                        busy ||
                            !priority['chain']!.any(
                              (row) => row['enabled'] == true,
                            )
                        ? null
                        : save,
                    child: Text(
                      tr(
                        c,
                        'Speichern und Wallet öffnen',
                        'Save and open wallet',
                      ),
                    ),
                  ),
                ),
              ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              if (!widget.firstRun && error != null && s != null)
                Notice(
                  error == 'conflict'
                      ? tr(
                          c,
                          'Die Auswahl wurde in einem anderen Fenster geändert. Prüfe die aktuellen Werte.',
                          'Another window changed the selection. Review its current values.',
                        )
                      : tr(
                          c,
                          'Speichern auf dem Umbrel fehlgeschlagen. Versuche es erneut.',
                          'Could not save on the Umbrel. Please try again.',
                        ),
                ),
              if (s == null && error == null)
                const Center(child: TaraActivity()),
              if (s != null) ...[
                if (widget.firstRun) ...[
                  Text(
                    tr(
                      c,
                      'Woher soll TARA die Wallet-Daten laden?',
                      'Where should TARA get wallet data?',
                    ),
                    style: Theme.of(c).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    tr(
                      c,
                      'Diese Auswahl gilt für alle Wallets auf diesem Umbrel. Du kannst sie in TARA unter Einstellungen ändern.',
                      'This choice applies to every wallet on this Umbrel. You can change it in TARA settings.',
                    ),
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      icon: const Icon(Icons.restore_rounded),
                      label: Text(tr(c, 'Backup importieren', 'Import backup')),
                      onPressed: busy
                          ? null
                          : () => pickAndRestoreBackup(c, widget.controller),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Text(
                    tr(
                      c,
                      'Nur markierte Quellen werden verwendet. Die oberste hat Vorrang. Antwortet sie nicht, folgt die nächste markierte Quelle.',
                      'Only checked sources are used. The first has priority. If it does not respond, the next checked source is tried.',
                    ),
                    style: const TextStyle(color: muted),
                  ),
                ),
                if (widget.group == null ||
                    widget.group == UmbrelSourceGroup.chain)
                  sourceList(UmbrelSourceGroup.chain),
                if (widget.group == null ||
                    widget.group == UmbrelSourceGroup.price)
                  sourceList(UmbrelSourceGroup.price),
                if (widget.group == null ||
                    widget.group == UmbrelSourceGroup.history)
                  sourceList(
                    UmbrelSourceGroup.history,
                    extra: Column(
                      children: [
                        const Divider(height: 24),
                        CheckboxListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                          ),
                          controlAffinity: ListTileControlAffinity.leading,
                          secondary: IconButton(
                            tooltip: tr(c, 'URL bearbeiten', 'Edit URL'),
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            onPressed: busy
                                ? null
                                : () async {
                                    final url = await editUrl(
                                      'backfill',
                                      'kraken',
                                      s['backfillUrl'] as String?,
                                    );
                                    if (mounted && url != null) {
                                      change(() {
                                        if (url.isEmpty) {
                                          s.remove('backfillUrl');
                                        } else {
                                          s['backfillUrl'] = url;
                                        }
                                      });
                                    }
                                  },
                          ),
                          subtitle: s['backfillUrl'] == null
                              ? null
                              : Text(
                                  s['backfillUrl'] as String,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                          value: s['backfill'] as bool,
                          onChanged: busy
                              ? null
                              : (v) => change(() => s['backfill'] = v!),
                          title: Text(
                            tr(
                              c,
                              'Kurslücken mit Kraken ergänzen',
                              'Fill price history gaps with Kraken',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 20),
              ],
              if (error != null && (widget.firstRun || s == null))
                Notice(switch (error) {
                  'load' => tr(
                    c,
                    'Die Quellen-Einstellungen auf dem Umbrel sind nicht erreichbar.',
                    'Cannot reach source settings on this Umbrel.',
                  ),
                  'conflict' => tr(
                    c,
                    'Die Auswahl wurde in einem anderen Fenster geändert. Prüfe die aktuellen Werte.',
                    'Another window changed the selection. Review its current values.',
                  ),
                  _ => tr(
                    c,
                    'Speichern auf dem Umbrel fehlgeschlagen. Versuche es erneut.',
                    'Could not save on the Umbrel. Please try again.',
                  ),
                }),
              if (s == null && error != null)
                OutlinedButton(
                  onPressed: load,
                  child: Text(tr(c, 'Erneut versuchen', 'Try again')),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
