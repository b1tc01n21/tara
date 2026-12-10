import 'endpoint.dart';
import 'esplora.dart';
import 'transport.dart';

enum QuoteFormat { coinbase, blockchainInfo, coinGecko, automatic }

/// One configurable feed, with optional public backups in a fixed order.
class QuoteSettings {
  const QuoteSettings({
    this.url = defaultUrl,
    this.format = QuoteFormat.coinbase,
    this.allowFallback = true,
  });

  static const defaultUrl = 'https://api.coinbase.com/v2/exchange-rates';
  final String url;
  final QuoteFormat format;
  final bool allowFallback;

  QuoteSource get primary => QuoteSource(format: format, url: url);

  List<QuoteSource> get backups {
    final selected = primary;
    // Do not retry the selected provider through its standard URL. A custom
    // compatible server still gets two independent formats/providers as backups.
    return QuoteSource.defaults()
        .where(
            (source) => source.format != format && source.base != selected.base)
        .take(2)
        .toList();
  }

  List<QuoteSource> get candidates => [
        primary,
        if (allowFallback) ...backups,
      ];
}

class QuoteSource {
  QuoteSource({required this.format, required String url})
      : base = _validate(url);
  final QuoteFormat format;
  final Uri base;

  static Uri _validate(String input) {
    // A quote source must be a public HTTPS JSON API, never a wallet endpoint.
    final endpoint = ApiEndpoint.parse(input);
    if (endpoint.base.scheme != 'https') {
      throw const FormatException('https_required');
    }
    return endpoint.base;
  }

  Uri request(String currency) => switch (format) {
        QuoteFormat.coinbase =>
          base.replace(queryParameters: {'currency': 'BTC'}),
        QuoteFormat.blockchainInfo || QuoteFormat.automatic => base,
        QuoteFormat.coinGecko => base.replace(
            queryParameters: {
              'ids': 'bitcoin',
              'vs_currencies': currency.toLowerCase(),
              'include_last_updated_at': 'true',
            },
          ),
      };

  static List<QuoteSource> defaults() => [
        QuoteSource(
          format: QuoteFormat.coinbase,
          url: QuoteSettings.defaultUrl,
        ),
        QuoteSource(
          format: QuoteFormat.blockchainInfo,
          url: 'https://blockchain.info/ticker',
        ),
        QuoteSource(
          format: QuoteFormat.coinGecko,
          url: 'https://api.coingecko.com/api/v3/simple/price',
        ),
      ];
}

class FiatQuote {
  const FiatQuote({
    required this.currency,
    required this.perBitcoin,
    required this.retrievedAt,
    this.sourceUpdatedAt,
  });
  final String currency;

  /// Fiat display is approximate. On-chain amounts always remain integer sats.
  final double perBitcoin;
  final DateTime retrievedAt;

  /// Null means the feed did not report its own update time. Do not relabel the
  /// retrieval time as the market data timestamp.
  final DateTime? sourceUpdatedAt;
}

class QuoteRouter {
  QuoteRouter(this.transport, List<QuoteSource> sources)
      : sources = List.unmodifiable(sources) {
    if (sources.isEmpty || sources.length > 3) {
      throw ArgumentError('one_to_three_quote_sources_required');
    }
    if (sources.map((s) => s.base).toSet().length != sources.length) {
      throw ArgumentError('quote_sources_must_differ');
    }
  }
  final ReadTransport transport;
  final List<QuoteSource> sources;

  Future<ProviderResult<FiatQuote>> fetch(
    String currency, {
    required Cancellation cancellation,
  }) async {
    if (!RegExp(r'^[A-Z]{3}$').hasMatch(currency)) {
      throw ArgumentError('invalid_fiat_currency');
    }
    final failures = <ProviderAttempt>[];
    for (final source in sources) {
      cancellation.check();
      try {
        final quote = await _fetchSource(source, currency, cancellation);
        cancellation.check();
        return ProviderResult(
          quote,
          source.base.host,
          failures,
        );
      } on SourceFailure catch (failure) {
        if (failure.kind == FailureKind.cancelled) rethrow;
        failures.add(ProviderAttempt(source.base.host, failure));
      }
    }
    throw AllProvidersFailed(failures);
  }

  Future<FiatQuote> _fetchSource(
      QuoteSource source, String currency, Cancellation cancellation) async {
    final formats = source.format == QuoteFormat.automatic
        ? [
            QuoteFormat.coinbase,
            QuoteFormat.blockchainInfo,
            QuoteFormat.coinGecko
          ]
        : [source.format];
    SourceFailure? last;
    for (final requestFormat in formats) {
      cancellation.check();
      try {
        final request =
            QuoteSource(format: requestFormat, url: source.base.toString())
                .request(currency);
        final json = jsonObject(
            await transport.get(request, cancellation: cancellation));
        return parseQuote(json, source.format, currency);
      } on SourceFailure catch (failure) {
        // Only vary the request on format/parameter errors. Never triple a
        // timeout, rate limit, authorization error or cancelled request.
        if (failure.kind != FailureKind.malformed &&
            !(failure.kind == FailureKind.http &&
                (failure.statusCode == 400 || failure.statusCode == 422))) {
          rethrow;
        }
        last = failure;
      }
    }
    throw last ?? const SourceFailure(FailureKind.malformed);
  }

  static FiatQuote parseQuote(
      Map<String, dynamic> json, QuoteFormat format, String currency) {
    if (format == QuoteFormat.automatic) {
      format = json['data'] is Map
          ? QuoteFormat.coinbase
          : json['bitcoin'] is Map
              ? QuoteFormat.coinGecko
              : QuoteFormat.blockchainInfo;
    }
    Object? raw;
    DateTime? updated;
    switch (format) {
      case QuoteFormat.automatic:
        throw const SourceFailure(FailureKind.malformed);
      case QuoteFormat.coinbase:
        final data = object(json['data']);
        if (data['currency'] != 'BTC') {
          throw const SourceFailure(FailureKind.malformed);
        }
        raw = object(data['rates'])[currency];
      case QuoteFormat.blockchainInfo:
        raw = object(json[currency])['last'];
      case QuoteFormat.coinGecko:
        final data = object(json['bitcoin']);
        raw = data[currency.toLowerCase()];
        updated = DateTime.fromMillisecondsSinceEpoch(
          integer(data['last_updated_at']) * 1000,
          isUtc: true,
        );
    }
    final rate = raw is num
        ? raw.toDouble()
        : raw is String
            ? double.tryParse(raw)
            : null;
    if (rate == null || !rate.isFinite || rate <= 0) {
      throw const SourceFailure(FailureKind.malformed);
    }
    final now = DateTime.now().toUtc();
    if (updated != null &&
        (now.difference(updated) > const Duration(hours: 1) ||
            updated.difference(now) > const Duration(minutes: 5))) {
      throw const SourceFailure(FailureKind.malformed);
    }
    return FiatQuote(
        currency: currency,
        perBitcoin: rate,
        retrievedAt: now,
        sourceUpdatedAt: updated);
  }
}
