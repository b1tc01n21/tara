import 'endpoint.dart';
import 'esplora.dart';
import 'quotes.dart';
import 'sync.dart';
import 'vault_cipher.dart';
import 'watch_key.dart';

enum AccountPrivacy { open, locked, hidden }

class WalletPreferences {
  const WalletPreferences({
    this.endpoint = BlockchainSettings.defaultUrl,
    this.protocol = BlockchainProtocol.electrum,
    this.electrumUrl = ElectrumEndpoint.defaultUrl,
    this.fallback = true,
    this.autoRefresh = true,
    this.showTotalBalance = false,
    this.gapLimit = 100,
    this.unit = 'BTC',
    this.fiat = true,
    this.currency = 'EUR',
    this.language = 'system',
    this.quoteUrl = QuoteSettings.defaultUrl,
    this.quoteFormat = QuoteFormat.coinbase,
    this.quoteFallback = true,
  });
  final String endpoint;
  final BlockchainProtocol protocol;
  final String electrumUrl;
  final bool fallback;
  final bool autoRefresh;
  final bool showTotalBalance;
  final int gapLimit;
  final String unit;
  final bool fiat;
  final String currency;
  final String language;
  final String quoteUrl;
  final QuoteFormat quoteFormat;
  final bool quoteFallback;

  QuoteSettings get quotes => QuoteSettings(
        url: quoteUrl,
        format: quoteFormat,
        allowFallback: quoteFallback,
      );

  BlockchainSettings get blockchain => BlockchainSettings(
        primary: ApiEndpoint.parse(endpoint),
        allowMempoolFallback: fallback,
      );

  Map<String, dynamic> toJson() => {
        'connectionDefaultsVersion': 3,
        'endpoint': endpoint,
        'protocol': protocol.name,
        'electrumUrl': electrumUrl,
        'fallback': fallback,
        'autoRefresh': autoRefresh,
        'showTotalBalance': showTotalBalance,
        'gapLimit': gapLimit,
        'unit': unit,
        'fiat': fiat,
        'currency': currency,
        'language': language,
        'quoteUrl': quoteUrl,
        'quoteFormat': quoteFormat.name,
        'quoteFallback': quoteFallback,
      };

  factory WalletPreferences.fromJson(Map<String, dynamic> json) {
    const defaults = WalletPreferences();
    // Only missing preference fields receive defaults. Present values, wallet
    // identities, keys and encrypted records still undergo full validation.
    json = {
      'endpoint': defaults.endpoint,
      'gapLimit': defaults.gapLimit,
      'unit': defaults.unit,
      'fiat': defaults.fiat,
      'currency': defaults.currency,
      'language': defaults.language,
      'fallback': defaults.fallback,
      ...json,
    };
    final defaultsRevision = json['connectionDefaultsVersion'];
    if (json.containsKey('connectionDefaultsVersion') &&
        (defaultsRevision is! int || defaultsRevision < 1)) {
      throw const VaultException('invalid_file');
    }
    final endpoint = _string(json['endpoint'], 2048);
    ApiEndpoint.parse(endpoint);
    var protocol = BlockchainProtocol.values
        .where((p) =>
            p.name ==
            (json.containsKey('protocol') ? json['protocol'] : 'esplora'))
        .firstOrNull;
    if (protocol == null) throw const VaultException('invalid_file');
    final electrumUrl = json.containsKey('electrumUrl')
        ? _string(json['electrumUrl'], 2048)
        : ElectrumEndpoint.defaultUrl;
    ElectrumEndpoint.parse(electrumUrl);
    // One-time upgrade of built-in REST defaults. Preserve own nodes and any
    // explicit REST selection saved after this revision.
    if ((defaultsRevision == null || (defaultsRevision as int) < 3) &&
        protocol == BlockchainProtocol.esplora &&
        {BlockchainSettings.defaultUrl, BlockchainSettings.blockstreamUrl}
            .contains(ApiEndpoint.parse(endpoint).toString()) &&
        electrumUrl == ElectrumEndpoint.defaultUrl) {
      protocol = BlockchainProtocol.electrum;
    }
    final gap = json['gapLimit'];
    final unit = json['unit'];
    final language = json['language'];
    final currency = _string(json['currency'], 3);
    // Older documents used the same three fixed sources. Preserve that policy
    // when restoring them; once configured, never re-enable a disabled backup.
    final quoteUrl = json.containsKey('quoteUrl')
        ? _string(json['quoteUrl'], 2048)
        : QuoteSettings.defaultUrl;
    final quoteFormat = QuoteFormat.values
        .where((format) =>
            format.name ==
            (json.containsKey('quoteFormat')
                ? json['quoteFormat']
                : QuoteFormat.coinbase.name))
        .firstOrNull;
    final quoteFallback =
        json.containsKey('quoteFallback') ? json['quoteFallback'] : true;
    if (quoteFormat == null || quoteFallback is! bool) {
      throw const VaultException('invalid_file');
    }
    QuoteSource(format: quoteFormat, url: quoteUrl);
    if (gap is! int ||
        gap < 1 ||
        gap > 10000 ||
        !['BTC', 'sats'].contains(unit) ||
        ![
          'system',
          'en',
          'zh',
          'hi',
          'es',
          'ar',
          'fr',
          'bn',
          'pt',
          'ru',
          'id',
          'ur',
          'de',
          'ja',
          'pcm',
          'arz',
          'mr',
          'vi',
          'te',
          'ha',
          'tr',
          'pnb',
          'sw',
          'tl',
          'ta',
          'yue'
        ].contains(language) ||
        !RegExp(r'^[A-Z]{3}$').hasMatch(currency) ||
        json['fallback'] is! bool ||
        json['fiat'] is! bool ||
        (json.containsKey('autoRefresh') && json['autoRefresh'] is! bool) ||
        (json.containsKey('showTotalBalance') &&
            json['showTotalBalance'] is! bool)) {
      throw const VaultException('invalid_file');
    }
    return WalletPreferences(
      endpoint: endpoint,
      autoRefresh: json['autoRefresh'] as bool? ?? true,
      showTotalBalance: json['showTotalBalance'] as bool? ?? false,
      protocol: protocol,
      electrumUrl: electrumUrl,
      fallback: json.containsKey('connectionDefaultsVersion')
          ? json['fallback'] as bool
          : true,
      gapLimit: gap,
      unit: unit as String,
      fiat: json['fiat'] as bool,
      currency: currency,
      language: language as String,
      quoteUrl: quoteUrl,
      quoteFormat: quoteFormat,
      quoteFallback:
          json.containsKey('connectionDefaultsVersion') ? quoteFallback : true,
    );
  }
}

class WalletAccount {
  WalletAccount(
      {required this.name,
      required List<WatchKey> keys,
      this.snapshot,
      this.performanceStartDate,
      this.performanceStartEnabled = false})
      : keys = List.unmodifiable(keys) {
    if ((performanceStartEnabled && performanceStartDate == null) ||
        name.trim().isEmpty ||
        name.length > 80 ||
        keys.isEmpty ||
        WatchKey.hasOverlaps(keys)) {
      throw const VaultException('invalid_account');
    }
  }
  final String name;
  final List<WatchKey> keys;
  final AccountSnapshot? snapshot;
  final DateTime? performanceStartDate;
  final bool performanceStartEnabled;

  late final DateTime? activityStart = performanceStartEnabled
      ? snapshot?.boundedPerformanceStart(performanceStartDate)
      : null;

  late final List<BitcoinTransaction> visibleTransactions =
      _visibleTransactions();
  List<BitcoinTransaction> _visibleTransactions() {
    final all = snapshot?.transactions ?? const <BitcoinTransaction>[];
    final start = activityStart;
    if (start == null) return all;
    return List.unmodifiable(all.where((tx) =>
        !tx.confirmed ||
        (tx.blockTime != null && !tx.blockTime!.isBefore(start))));
  }

  late final ({int received, int sent}) visiblePaymentCounts = snapshot == null
      ? (received: 0, sent: 0)
      : activityStart == null
          ? snapshot!.paymentCounts
          : snapshot!.countPayments(visibleTransactions);

  WalletAccount withSnapshot(AccountSnapshot snapshot) => WalletAccount(
      name: name,
      keys: keys,
      snapshot: snapshot,
      performanceStartDate: performanceStartDate,
      performanceStartEnabled: performanceStartEnabled);

  Map<String, dynamic> toJson() => {
        'name': name,
        'performanceStartEnabled': performanceStartEnabled,
        if (performanceStartDate != null)
          'performanceStartDate':
              performanceStartDate!.toUtc().toIso8601String(),
        'keys': keys
            .map((key) => {'key': key.canonicalXpub, 'kind': key.kind.name})
            .toList(),
        if (snapshot != null) 'snapshot': snapshotToJson(snapshot!),
      };

  factory WalletAccount.fromJson(Map<String, dynamic> json) {
    final enabled = json['performanceStartEnabled'] ?? false;
    final rawDate = json['performanceStartDate'];
    final date = rawDate is String ? DateTime.tryParse(rawDate) : null;
    if (enabled is! bool ||
        (rawDate != null && date == null) ||
        (date != null && (date.year < 2009 || date.year > 2100))) {
      throw const VaultException('invalid_file');
    }
    final keys = _list(json['keys']).map((value) {
      final item = _map(value);
      final kind = AddressKind.values
          .where((kind) => kind.name == item['kind'])
          .firstOrNull;
      if (kind == null) throw const VaultException('invalid_file');
      return WatchKey.parse(_string(item['key']), kind: kind);
    }).toList();
    return WalletAccount(
      name: _string(json['name'], 80),
      performanceStartDate: date,
      performanceStartEnabled: enabled,
      keys: keys,
      snapshot: json['snapshot'] == null
          ? null
          : snapshotFromJson(_map(json['snapshot'])),
    );
  }
}

/// Protected records expose only a visible label; hidden records have no label.
class AccountRecord {
  AccountRecord(
      {required this.id,
      required this.privacy,
      required this.label,
      this.account,
      this.encrypted,
      this.watchId});
  final String id;
  final AccountPrivacy privacy;
  final String? label;
  final WalletAccount? account;
  final String? watchId;
  final Map<String, dynamic>? encrypted;

  Map<String, dynamic> toJson({bool portable = false}) => {
        'id': id,
        'privacy': privacy.name,
        'label': label,
        if (account != null) 'account': account!.toJson(),
        if (encrypted != null) 'encrypted': encrypted,
        if (!portable && watchId != null) 'watchId': watchId,
      };

  factory AccountRecord.fromJson(Map<String, dynamic> json,
      {bool portable = false}) {
    final id = _string(json['id'], 32);
    final privacy = AccountPrivacy.values
        .where((v) => v.name == json['privacy'])
        .firstOrNull;
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id) || privacy == null) {
      throw const VaultException('invalid_file');
    }
    if (privacy == AccountPrivacy.open) {
      if (json['encrypted'] != null) throw const VaultException('invalid_file');
      final account = WalletAccount.fromJson(_map(json['account']));
      return AccountRecord(
          id: id, privacy: privacy, label: account.name, account: account);
    }
    if (json['account'] != null ||
        (privacy == AccountPrivacy.hidden && json['label'] != null)) {
      throw const VaultException('invalid_file');
    }
    final label =
        privacy == AccountPrivacy.hidden ? null : _string(json['label'], 80);
    final encrypted = _map(json['encrypted']);
    if (portable) VaultCipher.validateEnvelope(encrypted);
    return AccountRecord(
        id: id,
        privacy: privacy,
        label: label,
        encrypted: encrypted,
        watchId: portable || json['watchId'] == null
            ? null
            : hashString(json['watchId']));
  }
}

class WalletDocument {
  WalletDocument(
      {required this.preferences, required List<AccountRecord> records})
      : records = List.unmodifiable(records) {
    if (records.length > 100 ||
        records.map((r) => r.id).toSet().length != records.length) {
      throw const VaultException('invalid_file');
    }
  }
  factory WalletDocument.empty() =>
      WalletDocument(preferences: const WalletPreferences(), records: []);
  final WalletPreferences preferences;
  final List<AccountRecord> records;

  Map<String, dynamic> toJson({bool portable = false}) => {
        'format': 'TARA-WALLET',
        'version': 1,
        'preferences': preferences.toJson(),
        'accounts': records.map((r) => r.toJson(portable: portable)).toList(),
      };

  factory WalletDocument.fromJson(Map<String, dynamic> json,
      {bool portable = false}) {
    if (json['format'] != 'TARA-WALLET' || json['version'] != 1) {
      throw const VaultException('unsupported_file');
    }
    return WalletDocument(
      preferences: WalletPreferences.fromJson(json.containsKey('preferences')
          ? _map(json['preferences'])
          : const {}),
      records: _list(json['accounts'], 100)
          .map((value) =>
              AccountRecord.fromJson(_map(value), portable: portable))
          .toList(),
    );
  }
}

Map<String, dynamic> snapshotToJson(AccountSnapshot snapshot) => {
      if (snapshot.sourceUrl != null) 'source': snapshot.sourceUrl,
      'tip': snapshot.tipHash,
      if (snapshot.tipHeight != null) 'tipHeight': snapshot.tipHeight,
      'time': snapshot.fetchedAt.toUtc().toIso8601String(),
      'addresses': snapshot.addresses
          .map((a) => {
                'key': a.keyId,
                'branch': a.branch,
                'index': a.index,
                'address': a.address,
                'confirmed': a.state.confirmedSats,
                'pending': a.state.pendingDeltaSats,
                'confirmedTx': a.state.confirmedTransactions,
                'pendingTx': a.state.pendingTransactions,
              })
          .toList(),
      'transactions': snapshot.transactions
          .map((tx) => {
                'txid': tx.txid,
                'confirmed': tx.confirmed,
                'height': tx.blockHeight,
                'time': tx.blockTime?.toUtc().toIso8601String(),
                if (!tx.confirmed)
                  'seen':
                      snapshot.pendingSince[tx.txid]!.toUtc().toIso8601String(),
                'fee': tx.feeSats,
                'inputs': tx.spentOutputs.map(_outputToJson).toList(),
                'outputs': tx.outputs.map(_outputToJson).toList(),
              })
          .toList(),
    };

Map<String, dynamic> _outputToJson(TxOutput output) => {
      'value': output.sats,
      'scriptpubkey': output.script,
      'scriptpubkey_address': output.address,
    };

AccountSnapshot snapshotFromJson(Map<String, dynamic> json) {
  final addresses = _list(json['addresses'], 100000).map((value) {
    final a = _map(value);
    final confirmed = _amount(a['confirmed']);
    final pending = _amount(a['pending'], signed: true);
    if (confirmed + pending < 0 || ![0, 1].contains(a['branch'])) {
      throw const VaultException('invalid_file');
    }
    final index = _amount(a['index']);
    if (index >= 0x80000000) throw const VaultException('invalid_file');
    return TrackedAddress(
      keyId: hashString(a['key']),
      branch: a['branch'] as int,
      index: index,
      address: _string(a['address'], 90),
      state: AddressState(
          confirmedSats: confirmed,
          pendingDeltaSats: pending,
          confirmedTransactions: _amount(a['confirmedTx']),
          pendingTransactions: _amount(a['pendingTx'])),
    );
  }).toList();
  final pendingSince = <String, DateTime>{};
  final transactions = _list(json['transactions'], 100000).map((value) {
    final tx = _map(value);
    final confirmed = tx['confirmed'];
    if (confirmed is! bool) throw const VaultException('invalid_file');
    final id = hashString(tx['txid']);
    if (!confirmed && tx['seen'] != null) {
      pendingSince[id] = DateTime.parse(_string(tx['seen'], 40));
    }
    return BitcoinTransaction(
      txid: id,
      confirmed: confirmed,
      blockHeight: confirmed ? _amount(tx['height']) : null,
      blockTime: confirmed ? DateTime.parse(_string(tx['time'], 40)) : null,
      feeSats: _amount(tx['fee']),
      spentOutputs: _list(tx['inputs'], 100000)
          .map((v) => TxOutput.fromJson(_map(v)))
          .toList(),
      outputs: _list(tx['outputs'], 100000)
          .map((v) => TxOutput.fromJson(_map(v)))
          .toList(),
    );
  }).toList();
  if (addresses.map((a) => a.address).toSet().length != addresses.length ||
      transactions.map((tx) => tx.txid).toSet().length != transactions.length) {
    throw const VaultException('invalid_file');
  }
  return AccountSnapshot(
    previouslySeen: pendingSince,
    sourceUrl: json['source'] == null
        ? null
        : _snapshotSource(_string(json['source'], 2048)),
    tipHeight: json['tipHeight'] == null ? null : _amount(json['tipHeight']),
    tipHash: hashString(json['tip']),
    fetchedAt: DateTime.parse(_string(json['time'], 40)),
    addresses: addresses,
    transactions: transactions,
  );
}

Map<String, dynamic> _map(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const VaultException('invalid_file');
  }
  return value;
}

List<dynamic> _list(Object? value, [int? max]) {
  if (value is! List || (max != null && value.length > max)) {
    throw const VaultException('invalid_file');
  }
  return value;
}

String _string(Object? value, [int? max]) {
  if (value is! String ||
      value.isEmpty ||
      (max != null && value.length > max)) {
    throw const VaultException('invalid_file');
  }
  return value;
}

int _amount(Object? value, {bool signed = false}) {
  if (value is! int ||
      (!signed && value < 0) ||
      value.abs() > 2100000000000000) {
    throw const VaultException('invalid_file');
  }
  return value;
}

String _snapshotSource(String value) =>
    value.startsWith('ssl:') || value.startsWith('tcp:')
        ? ElectrumEndpoint.parse(value).toString()
        : ApiEndpoint.parse(value, allowInsecureLan: true).toString();
