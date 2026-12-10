import 'dart:convert';

import 'esplora.dart';
import 'quotes.dart';
import 'sync.dart';
import 'transport.dart';

class PriceSample {
  const PriceSample(this.time, this.price);
  final DateTime time;
  final double price;
}

/// Public market data only. No address, key, transaction or wallet dates leave
/// the device. Missing/nonpositive prices are gaps, never a zero valuation.
class HistoricalPrices {
  HistoricalPrices(this.currency, Iterable<PriceSample> samples)
      : samples = List.unmodifiable(
            samples.toList()..sort((a, b) => a.time.compareTo(b.time)));
  final String currency;
  final List<PriceSample> samples;
  static Uri endpoint(String currency) => Uri.https(
      'mempool.space', '/api/v1/historical-price', {'currency': currency});

  static Future<HistoricalPrices> fetch(
      ReadTransport transport, String currency,
      {Cancellation? cancellation,
      bool allowFallback = false,
      Uri? primaryEndpoint,
      Iterable<Uri>? primaryEndpoints,
      Uri Function(String currency, int interval)? backupEndpoint,
      DateTime? requiredFrom,
      DateTime? now,
      HistoricalPrices? previous,
      void Function(HistoricalPrices)? onPartial}) async {
    now ??= DateTime.now().toUtc();
    if (!RegExp(r'^[A-Z]{3}$').hasMatch(currency)) {
      throw ArgumentError('invalid_fiat_currency');
    }
    HistoricalPrices? primary;
    SourceFailure? failure;
    for (final uri
        in primaryEndpoints ?? [primaryEndpoint ?? endpoint(currency)]) {
      cancellation?.check();
      try {
        primary = _parseMempool(
            await transport.get(uri, cancellation: cancellation),
            currency,
            now);
        break;
      } on SourceFailure catch (error) {
        if (error.kind == FailureKind.cancelled) rethrow;
        failure = error;
      }
    }
    final cached = previous?.currency == currency ? previous : null;
    var result = _merge(
        currency, [if (cached != null) cached, if (primary != null) primary]);
    if (result.samples.isNotEmpty) onPartial?.call(result);
    final needsBackup = primary == null ||
        result.samples.isEmpty ||
        (requiredFrom != null && result.at(requiredFrom) == null) ||
        now.difference(result.samples.last.time) > const Duration(days: 1) ||
        result._hasGaps;
    if (allowFallback && needsBackup) {
      final backups = <HistoricalPrices>[];
      // Generic public market series only: no wallet dates in either request.
      for (final interval in [10080, 1440]) {
        cancellation?.check();
        try {
          final uri = backupEndpoint?.call(currency, interval) ??
              Uri.https('api.kraken.com', '/0/public/OHLC',
                  {'pair': 'XBT$currency', 'interval': '$interval'});
          backups.add(_parseKraken(
              await transport.get(uri, cancellation: cancellation),
              currency,
              interval,
              now));
        } on SourceFailure catch (error) {
          if (error.kind == FailureKind.cancelled) rethrow;
          failure ??= error;
        }
      }
      // Daily backup samples override weekly duplicates; primary observations
      // override backup duplicates. Existing verified history is not discarded.
      result = _merge(currency, [
        if (cached != null) cached,
        ...backups,
        if (primary != null) primary
      ]);
    }
    cancellation?.check();
    if (result.samples.isEmpty) {
      throw failure ?? const SourceFailure(FailureKind.malformed);
    }
    return result;
  }

  static HistoricalPrices _merge(
      String currency, List<HistoricalPrices> sources) {
    final samples = <DateTime, PriceSample>{};
    for (final source in sources) {
      for (final point in source.samples) {
        samples[point.time] = point;
      }
    }
    return HistoricalPrices(currency, samples.values);
  }

  bool get _hasGaps {
    for (var i = 1; i < samples.length; i++) {
      if (samples[i].time.difference(samples[i - 1].time) >
          const Duration(days: 8)) {
        return true;
      }
    }
    return false;
  }

  static Map<String, dynamic> _json(String raw) {
    try {
      return object(jsonDecode(raw));
    } on FormatException {
      throw const SourceFailure(FailureKind.malformed);
    }
  }

  static HistoricalPrices _parseMempool(
      String body, String currency, DateTime now) {
    final raw = _json(body);
    final rows = object(raw)['prices'];
    if (rows is! List || rows.isEmpty || rows.length > 250000) {
      throw const SourceFailure(FailureKind.malformed);
    }
    final byTime = <int, PriceSample>{};
    for (final value in rows) {
      final row = object(value);
      final time = row['time'];
      final price = row[currency];
      if (time is! int || time < 0 || time > 4102444800) {
        throw const SourceFailure(FailureKind.malformed);
      }
      // Do not use the response's current exchangeRates to reconstruct history.
      if (price is num &&
          price.isFinite &&
          price > 0 &&
          time <= now.millisecondsSinceEpoch ~/ 1000) {
        byTime[time] = PriceSample(
            DateTime.fromMillisecondsSinceEpoch(time * 1000, isUtc: true),
            price.toDouble());
      }
    }
    if (byTime.isEmpty) throw const SourceFailure(FailureKind.malformed);
    return HistoricalPrices(currency, byTime.values);
  }

  static HistoricalPrices _parseKraken(
      String body, String currency, int interval, DateTime now) {
    final raw = _json(body);
    final errors = raw['error'];
    if (errors is! List || errors.isNotEmpty) {
      throw const SourceFailure(FailureKind.malformed);
    }
    final result = object(raw['result']);
    final keys = result.keys.where((key) => key != 'last').toList();
    final accepted = {
      'XXBTZ$currency',
      'XXBT$currency',
      'XBT$currency',
      'BTC$currency',
      'BTC/$currency'
    };
    if (keys.length != 1 || !accepted.contains(keys.single)) {
      throw const SourceFailure(FailureKind.malformed);
    }
    final rows = result[keys.single];
    if (rows is! List || rows.length < 2 || rows.length > 721) {
      throw const SourceFailure(FailureKind.malformed);
    }
    final samples = <PriceSample>[];
    // Kraken's final row is the open candle: its close is not historical data.
    for (final row in rows.take(rows.length - 1)) {
      if (row is! List || row.length < 8 || row[0] is! int) {
        throw const SourceFailure(FailureKind.malformed);
      }
      final seconds = row[0] as int;
      final open = double.tryParse('${row[1]}');
      final close = double.tryParse('${row[4]}');
      if (seconds < 0 ||
          seconds > 4102444800 ||
          open == null ||
          close == null ||
          !open.isFinite ||
          !close.isFinite ||
          open <= 0 ||
          close <= 0) {
        throw const SourceFailure(FailureKind.malformed);
      }
      final start =
          DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
      final end = start.add(Duration(minutes: interval));
      if (end.isAfter(now)) continue;
      samples.add(PriceSample(start, open));
      samples.add(PriceSample(end, close));
    }
    if (samples.isEmpty) throw const SourceFailure(FailureKind.malformed);
    return HistoricalPrices(currency, samples);
  }

  /// Last observed price, up to eight days old for the provider's older weekly
  /// series. Never borrow a future price or fill larger gaps by interpolation.
  PriceSample? at(DateTime time) {
    var low = 0;
    var high = samples.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (samples[mid].time.isAfter(time)) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    if (low == 0) return null;
    final point = samples[low - 1];
    return time.difference(point.time) <= const Duration(days: 8)
        ? point
        : null;
  }

  /// Chart-only interpolation between known daily/weekly observations. Never
  /// invent prices before the series or bridge a genuine gap longer than 8 days.
  double? chartPriceAt(DateTime time) {
    final before = at(time);
    if (before == null) return null;
    var low = 0;
    var high = samples.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (!samples[mid].time.isAfter(time)) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low == samples.length) return before.price;
    final after = samples[low];
    final span = after.time.difference(before.time);
    if (span > const Duration(days: 8) || span.inMilliseconds <= 0) {
      return before.price;
    }
    final fraction =
        time.difference(before.time).inMilliseconds / span.inMilliseconds;
    return before.price + (after.price - before.price) * fraction;
  }
}

class WalletValuePoint {
  const WalletValuePoint(this.time, this.sats, this.price);
  final DateTime time;
  final int sats;
  final double? price;
  double? get fiat => sats == 0
      ? 0
      : price == null
          ? null
          : sats / 1e8 * price!;
}

class TransactionValue {
  TransactionValue(
      this.transaction, this.deltaSats, this.balanceSats, this.price)
      : remainingSats = deltaSats > 0 ? deltaSats : 0;
  final BitcoinTransaction transaction;
  final int deltaSats;
  final int balanceSats;
  final PriceSample? price;
  int remainingSats;
  double? get valueThen =>
      price == null ? null : deltaSats / 1e8 * price!.price;
  double? gain(double? currentPrice) =>
      deltaSats <= 0 || price == null || currentPrice == null
          ? null
          : remainingSats / 1e8 * (currentPrice - price!.price);
}

/// Cash-flow-adjusted fiat result; percentage is a Modified Dietz estimate.
/// This measures market value since wallet receipt, not tax acquisition cost.
class WalletPerformance {
  const WalletPerformance(this.gain, this.percent);
  final double? gain;
  final double? percent;
}

typedef PerformanceObservation = ({DateTime time, WalletPerformance result});
typedef PerformancePeriod = ({DateTime start, DateTime end});

class WalletPerformanceFacts {
  const WalletPerformanceFacts(this.high, this.low, this.profit, this.loss);
  final PerformanceObservation? high, low;
  final PerformancePeriod? profit, loss;
}

// Advances in chain order. The first moment of cash flows gives the same
// Modified Dietz denominator at any observation without rescanning the history.
class _PerformanceWindow {
  _PerformanceWindow(
      this.history, this.owned, this.start, HistoricalPrices? prices) {
    final events = history._events;
    while (index < events.length && events[index].time.isBefore(start)) {
      balance = events[index++].sats;
    }
    hasHoldings = balance != 0;
    if (hasHoldings) {
      final price = prices?.at(start)?.price;
      if (price == null) valid = false;
      opening = balance / 1e8 * (price ?? 0);
    }
  }

  final WalletValueHistory history;
  final Set<String> owned;
  final DateTime start;
  int index = 0, balance = 0;
  bool valid = true;
  bool hasHoldings = false;
  double opening = 0, flows = 0, flowTime = 0;

  WalletPerformance at(DateTime time, double? price) {
    final events = history._events;
    while (index < events.length && !events[index].time.isAfter(time)) {
      final event = events[index];
      final row = history.transactions[events.length - 1 - index];
      index++;
      hasHoldings |= event.sats != 0 || row.deltaSats != 0;
      balance = event.sats;
      final tx = row.transaction;
      final fee = tx.spentOutputs.isNotEmpty &&
              tx.spentOutputs.every((input) => owned.contains(input.address))
          ? tx.feeSats
          : 0;
      final external = row.deltaSats + fee;
      if (external == 0) continue;
      if (row.price == null) valid = false;
      final flow = external / 1e8 * (row.price?.price ?? 0);
      flows += flow;
      flowTime += flow * event.time.difference(start).inMicroseconds;
    }
    if (!hasHoldings || !valid || (balance != 0 && price == null)) {
      return const WalletPerformance(null, null);
    }
    final gain = balance / 1e8 * (price ?? 0) - opening - flows;
    final elapsed = time.difference(start).inMicroseconds;
    final capital = opening + flows - (elapsed > 0 ? flowTime / elapsed : 0);
    final percent = capital > 0 ? gain / capital * 100 : null;
    return WalletPerformance(
        gain, percent != null && percent.isFinite ? percent : null);
  }
}

class WalletValueHistory {
  WalletValueHistory._(this._events, this.transactions, this.currentPrice,
      this._now, this._prices, this._quoteTime);
  final List<WalletValuePoint> _events;
  final DateTime _now;
  final DateTime? _quoteTime;
  final HistoricalPrices? _prices;
  // The collapsed section only needs the cash flows and closing price.
  late final List<WalletValuePoint> points = _chartPoints();
  final List<TransactionValue> transactions;
  final double? currentPrice;

  WalletPerformance performance(AccountSnapshot snapshot,
      {HistoricalPrices? prices, DateTime? startDate}) {
    if (_events.isEmpty) return const WalletPerformance(null, null);
    final start = _start(startDate);
    if (start.isAfter(_end)) return const WalletPerformance(null, null);
    final window = _PerformanceWindow(
        this, snapshot.ownedAddresses, start, prices ?? _prices);
    return window.at(_end, currentPrice);
  }

  DateTime get _end =>
      _events.last.time.isAfter(_now) ? _events.last.time : _now;
  DateTime _start(DateTime? requested) =>
      requested != null && requested.isAfter(_events.first.time)
          ? requested
          : _events.first.time;

  WalletPerformanceFacts facts(AccountSnapshot snapshot,
      {DateTime? startDate}) {
    const empty = WalletPerformanceFacts(null, null, null, null);
    if (_events.isEmpty) return empty;
    final start = _start(startDate);
    final end = _end;
    if (start.isAfter(end)) return empty;
    final window =
        _PerformanceWindow(this, snapshot.ownedAddresses, start, _prices);
    PerformanceObservation? high, low;
    PerformancePeriod? profit, loss;
    DateTime? runStart, previous;
    var sign = 0;
    void observe(DateTime time, double? price) {
      final result = window.at(time, price);
      final gain = result.gain;
      // Ignore floating-point cancellation around an exactly flat result.
      final nextSign =
          gain == null || gain.abs() < 1e-8 ? 0 : gain.sign.toInt();
      if (nextSign != sign ||
          previous == null ||
          time.difference(previous!) > const Duration(days: 8)) {
        runStart = time;
      }
      sign = nextSign;
      previous = time;
      if (nextSign == 0) return;
      final observation = (time: time, result: result);
      final run = (start: runStart!, end: time);
      final length = time.difference(run.start);
      if (sign > 0) {
        if (high == null || gain! > high!.result.gain!) high = observation;
        if (profit == null || length > profit!.end.difference(profit!.start)) {
          profit = run;
        }
      } else {
        if (low == null || gain! < low!.result.gain!) low = observation;
        if (loss == null || length > loss!.end.difference(loss!.start)) {
          loss = run;
        }
      }
    }

    // Only observed prices establish an extremum or extend a streak. All
    // intervening confirmed flows are applied by the window at their own rates.
    for (final sample in _prices?.samples ?? const <PriceSample>[]) {
      if (sample.time.isBefore(start)) continue;
      if (sample.time.isAfter(end)) break;
      if (sample.time != _quoteTime) observe(sample.time, sample.price);
    }
    final quoteTime = _quoteTime;
    if (quoteTime != null &&
        !quoteTime.isBefore(start) &&
        !quoteTime.isAfter(end) &&
        (previous == null || !quoteTime.isBefore(previous!))) {
      observe(quoteTime, currentPrice);
    }
    return WalletPerformanceFacts(high, low, profit, loss);
  }

  factory WalletValueHistory.build(AccountSnapshot snapshot,
      {HistoricalPrices? prices, FiatQuote? quote, required DateTime now}) {
    final owned = snapshot.ownedAddresses;
    final txs = snapshot.transactions
        .where((t) => t.confirmed && t.blockTime != null)
        .toList()
      ..sort((a, b) {
        final height = (a.blockHeight ?? 0).compareTo(b.blockHeight ?? 0);
        if (height != 0) return height;
        // Inputs can spend an output created earlier in the same block. The
        // stored model has no input outpoints; credit same-block receipts first.
        final incoming = (b.deltaFor(owned) > 0 ? 1 : 0)
            .compareTo(a.deltaFor(owned) > 0 ? 1 : 0);
        return incoming != 0 ? incoming : a.txid.compareTo(b.txid);
      });
    final rows = <TransactionValue>[];
    if (txs.any((tx) =>
        tx.blockTime!.isBefore(DateTime.utc(2009, 1, 3)) ||
        tx.blockTime!.isAfter(now.add(const Duration(hours: 2))))) {
      throw const SourceFailure(FailureKind.malformed);
    }
    final receipts = <TransactionValue>[];
    final events = <WalletValuePoint>[];
    var balance = 0;
    var receiptIndex = 0;
    DateTime? lastTime;
    for (final tx in txs) {
      // Block timestamps need not be monotonic. Preserve chain order and never
      // make a same-block ordering artefact appear to be a price movement.
      final time = lastTime != null && tx.blockTime!.isBefore(lastTime)
          ? lastTime
          : tx.blockTime!;
      lastTime = time;
      final delta = tx.deltaFor(owned);
      balance += delta;
      final row =
          TransactionValue(tx, delta, balance, prices?.at(tx.blockTime!));
      rows.add(row);
      if (delta > 0) receipts.add(row);
      var spent = delta < 0 ? -delta : 0;
      while (spent > 0 && receiptIndex < receipts.length) {
        final lot = receipts[receiptIndex];
        final used = spent < lot.remainingSats ? spent : lot.remainingSats;
        lot.remainingSats -= used;
        spent -= used;
        if (lot.remainingSats == 0) receiptIndex++;
      }
      events.add(WalletValuePoint(time, balance, null));
    }
    if (balance != snapshot.confirmedSats || balance < 0) {
      throw const SourceFailure(FailureKind.incompleteHistory);
    }
    if (events.isEmpty) {
      return WalletValueHistory._([], rows, null, now, prices, null);
    }
    final usableQuote = quote != null &&
        (prices == null || quote.currency == prices.currency) &&
        now.difference(quote.retrievedAt).abs() <= const Duration(hours: 1);
    final latest = prices?.samples.lastOrNull;
    final currentPrice = usableQuote
        ? quote.perBitcoin
        : latest != null &&
                !latest.time.isAfter(now) &&
                now.difference(latest.time).abs() <= const Duration(days: 1)
            ? latest.price
            : null;
    return WalletValueHistory._(events, List.unmodifiable(rows.reversed),
        currentPrice, now, prices, usableQuote ? quote.retrievedAt : null);
  }

  List<WalletValuePoint> _chartPoints() {
    final events = _events;
    final now = _now;
    final prices = _prices;
    if (events.isEmpty) return const [];
    // Daily market samples keep drawing bounded; transaction changes are kept.
    final daily = <String, DateTime>{};
    for (final sample in prices?.samples ?? <PriceSample>[]) {
      if (sample.time.isBefore(events.first.time) || sample.time.isAfter(now)) {
        continue;
      }
      daily[sample.time.toIso8601String().substring(0, 10)] = sample.time;
    }
    final dates = {...daily.values, ...events.map((p) => p.time), now}.toList();
    for (var day = DateTime.utc(events.first.time.year, events.first.time.month,
                events.first.time.day)
            .add(const Duration(days: 1));
        day.isBefore(now);
        day = day.add(const Duration(days: 1))) {
      dates.add(day);
    }
    dates.sort();
    var index = 0;
    var sats = 0;
    final points = <WalletValuePoint>[
      WalletValuePoint(events.first.time.subtract(const Duration(seconds: 1)),
          0, prices?.chartPriceAt(events.first.time)),
    ];
    for (final date in dates) {
      final previousSats = sats;
      final beforeIndex = index;
      while (index < events.length && !events[index].time.isAfter(date)) {
        sats = events[index++].sats;
      }
      if (beforeIndex != index && date != dates.first) {
        points.add(
            WalletValuePoint(date, previousSats, prices?.chartPriceAt(date)));
      }
      points.add(WalletValuePoint(
          date, sats, date == now ? currentPrice : prices?.chartPriceAt(date)));
    }
    return List.unmodifiable(points);
  }
}
