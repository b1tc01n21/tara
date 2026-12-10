import 'dart:convert';

import 'package:tara_wallet/tara_wallet.dart';

import 'scan_derivation_stub.dart'
    if (dart.library.js_interop) 'scan_derivation_web.dart';

class LocalIndexFailure extends SourceFailure {
  const LocalIndexFailure(this.reason, {this.method, super.statusCode = 424})
    : super(FailureKind.http);
  final String? reason, method;
}

class LocalWalletAttempt extends ProviderAttempt {
  const LocalWalletAttempt(super.provider, super.failure);
}

class UmbrelSource {
  UmbrelSource._(this.api, this.label, this.format, this.electrum);
  final ApiEndpoint api;
  final String label;
  final String format;
  final ElectrumEndpoint? electrum;

  factory UmbrelSource.fromJson(Uri origin, Object? raw) {
    final map = object(raw);
    final id = map['id'];
    final label = map['label'];
    final format = map['format'];
    if (id is! String ||
        !RegExp(r'^[a-f0-9]{24}$').hasMatch(id) ||
        label is! String ||
        format is! String) {
      throw const SourceFailure(FailureKind.malformed);
    }
    return UmbrelSource._(
      ApiEndpoint.parse(
        origin.resolve('/api/$id').toString(),
        allowInsecureLan: true,
      ),
      label,
      format,
      format == 'electrum'
          ? ElectrumEndpoint.parse(
              map['endpoint'] as String,
              allowLocalNames: true,
            )
          : null,
    );
  }
}

class UmbrelSources {
  UmbrelSources(
    this.chain,
    this.price,
    this.history, {
    this.backup,
    this.backfillSource,
    this.orderedBackups,
    this.localChainId,
    this.localIndexer,
    this.historyBackups = const [],
    this.localMempool = false,
    this.backfill = false,
    this.priceBackups = const [],
  });
  final UmbrelSource? backup, backfillSource;
  final List<UmbrelSource>? orderedBackups;
  final String? localChainId;
  final UmbrelSource? localIndexer;
  final List<UmbrelSource> historyBackups;
  List<UmbrelSource> get chainCandidates => [
    chain,
    ...?orderedBackups,
    if (orderedBackups == null && backup != null) backup!,
  ];
  bool isLocal(UmbrelSource source) =>
      (source == chain && localMempool) ||
      (localChainId != null &&
          source.api.base.pathSegments.last == localChainId);
  final bool localMempool;
  final bool backfill;
  bool get hasPriceHistory =>
      history != null || historyBackups.isNotEmpty || backfill;
  final List<UmbrelSource> priceBackups;
  final UmbrelSource chain;
  final UmbrelSource? price, history;

  static Future<UmbrelSources> load(
    Uri origin,
    ReadTransport transport,
    Cancellation cancellation,
  ) async {
    final data = jsonObject(
      await transport.get(
        origin.resolve('/api/sources'),
        cancellation: cancellation,
      ),
    );
    return UmbrelSources(
      UmbrelSource.fromJson(origin, data['chain']),
      data['price'] == null
          ? null
          : UmbrelSource.fromJson(origin, data['price']),
      data['history'] == null
          ? null
          : UmbrelSource.fromJson(origin, data['history']),
      backfillSource: data['backfillSource'] == null
          ? null
          : UmbrelSource.fromJson(origin, data['backfillSource']),
      backup: data['backup'] == null
          ? null
          : UmbrelSource.fromJson(origin, data['backup']),
      orderedBackups: data['chainBackups'] == null
          ? null
          : [
              for (final item in data['chainBackups'] as List)
                UmbrelSource.fromJson(origin, item),
            ],
      historyBackups: [
        for (final item in data['historyBackups'] as List? ?? const [])
          UmbrelSource.fromJson(origin, item),
      ],
      localChainId: data['localChainId'] as String?,
      localIndexer: data['localIndexer'] == null
          ? null
          : UmbrelSource.fromJson(origin, data['localIndexer']),
      localMempool: data['localMempool'] == true,
      backfill: data['backfill'] == true,
      priceBackups: [
        for (final item in data['priceBackups'] as List? ?? const [])
          UmbrelSource.fromJson(origin, item),
      ],
    );
  }

  BlockchainSettings get blockchain =>
      BlockchainSettings(primary: chain.api, backupEndpoint: backup?.api);
  Uri backfillUri(String currency, int interval) => (backfillSource ?? history)!
      .api
      .resource('v1/ohlc')
      .replace(
        queryParameters: {'currency': currency, 'interval': '$interval'},
      );
  Uri historyUri(String currency) => history!.api
      .resource('v1/historical-price')
      .replace(queryParameters: {'currency': currency});

  Iterable<Uri> historyEndpoints(String currency) =>
      [if (history case final h?) h, ...historyBackups].map(
        (source) => source.api
            .resource('v1/historical-price')
            .replace(queryParameters: {'currency': currency}),
      );

  Future<ProviderResult<AccountSnapshot>> refresh({
    required List<WatchKey> keys,
    required Cancellation cancellation,
    required int gapLimit,
    required ReadTransport transport,
    required ReadTransport localTransport,
    required void Function(SyncProgress) onProgress,
    AccountSnapshot? previous,
    bool serverWorker = false,
  }) {
    Future<ProviderResult<AccountSnapshot>> scan(AddressBatch? derive) async {
      final failures = <ProviderAttempt>[];
      for (final source in chainCandidates) {
        final routeFailures = <ProviderAttempt>[];
        await cancellation.waitIfPaused();
        var checked = 0;
        void progress(SyncProgress value) {
          checked = value.checked;
          onProgress(value);
        }

        final local = isLocal(source);
        final reader = local ? localTransport : transport;
        final routes = [
          if (local && localIndexer != null) localIndexer!,
          source,
        ];
        for (final route in routes) {
          try {
            final endpoint = route.electrum;
            final result = endpoint == null
                ? await AccountSync(
                    BlockchainRouter(
                      BlockchainSettings(primary: route.api),
                      reader,
                    ),
                    deriveAddresses: derive,
                    includeTipHeight: true,
                  ).refresh(
                    keys: keys,
                    cancellation: cancellation,
                    previous: previous,
                    gapLimit: gapLimit,
                    onProgress: progress,
                  )
                : await ElectrumSync(
                    endpoint,
                    deriveAddresses: derive,
                    factory: (_) => UmbrelElectrumRpc(route, reader),
                  ).refresh(
                    keys: keys,
                    cancellation: cancellation,
                    previous: previous,
                    gapLimit: gapLimit,
                    onProgress: progress,
                  );
            cancellation.check();
            return ProviderResult(result.value, source.label, failures);
          } on AllProvidersFailed catch (error) {
            cancellation.check();
            final label = route == source ? source.label : 'Electrs · Umbrel';
            routeFailures.addAll(
              error.attempts.map(
                (a) => local
                    ? LocalWalletAttempt(label, a.failure)
                    : ProviderAttempt(label, a.failure),
              ),
            );
          }
        }
        // Only report the two local routes if both failed.
        failures.addAll(routeFailures);
        // Older installations retain the original early-failure-only policy.
        if (orderedBackups == null && checked > 0) break;
      }
      throw AllProvidersFailed(failures);
    }

    return serverWorker ? scan(null) : withScanDerivation(cancellation, scan);
  }

  Future<ProviderResult<FiatQuote>> quote(
    ReadTransport transport,
    String currency,
    Cancellation cancellation,
    DateTime now,
  ) async {
    final failures = <ProviderAttempt>[];
    for (final candidate in [if (price case final p?) p, ...priceBackups]) {
      cancellation.check();
      try {
        final value = await _quote(
          candidate,
          transport,
          currency,
          cancellation,
          now,
        );
        return ProviderResult(value, candidate.label, failures);
      } on SourceFailure catch (error) {
        if (error.kind == FailureKind.cancelled || priceBackups.isEmpty) {
          rethrow;
        }
        failures.add(ProviderAttempt(candidate.label, error));
      }
    }
    throw AllProvidersFailed(failures);
  }

  Future<FiatQuote> _quote(
    UmbrelSource price,
    ReadTransport transport,
    String currency,
    Cancellation cancellation,
    DateTime now,
  ) async {
    final row = jsonObject(
      await transport.get(
        price.api
            .resource('v1/prices')
            .replace(queryParameters: {'currency': currency}),
        cancellation: cancellation,
      ),
    );
    if (price.format != 'mempool') {
      final format = switch (price.format) {
        'coinbase' => QuoteFormat.coinbase,
        'blockchain.info' => QuoteFormat.blockchainInfo,
        'coingecko' => QuoteFormat.coinGecko,
        _ => throw const SourceFailure(FailureKind.malformed),
      };
      return QuoteRouter.parseQuote(row, format, currency);
    }
    final rate = row[currency];
    final time = row['time'];
    if (rate is! num ||
        !rate.isFinite ||
        rate <= 0 ||
        time is! int ||
        time <= 0 ||
        time > 4102444800) {
      throw const SourceFailure(FailureKind.malformed);
    }
    final updated = DateTime.fromMillisecondsSinceEpoch(
      time * 1000,
      isUtc: true,
    );
    if (now.difference(updated) > const Duration(hours: 1) ||
        updated.difference(now) > const Duration(minutes: 5)) {
      throw const SourceFailure(FailureKind.malformed);
    }
    return FiatQuote(
      currency: currency,
      perBitcoin: rate.toDouble(),
      retrievedAt: now,
      sourceUpdatedAt: updated,
    );
  }
}

class UmbrelElectrumRpc implements ElectrumRpc {
  UmbrelElectrumRpc(this.source, this.transport);
  final UmbrelSource source;
  final ReadTransport transport;

  @override
  Future<List<Object?>> batch(
    List<ElectrumCall> calls,
    Cancellation cancellation,
  ) async {
    final uri = source.api
        .resource('rpc')
        .replace(
          queryParameters: {
            'calls': jsonEncode([
              for (final call in calls) [call.method, call.params],
            ]),
          },
        );
    final body = await transport.get(uri, cancellation: cancellation);
    Object? result;
    try {
      result = jsonDecode(body);
    } on FormatException {
      throw const SourceFailure(FailureKind.malformed);
    }
    if (result case {
      'electrsError': final String reason,
      'method': final String? method,
    }) {
      throw LocalIndexFailure(reason, method: method, statusCode: null);
    }
    if (result is! List || result.length != calls.length) {
      throw const SourceFailure(FailureKind.malformed);
    }
    return result;
  }

  @override
  void close() {} // The relay closes the upstream socket at the end of each batch.
}
