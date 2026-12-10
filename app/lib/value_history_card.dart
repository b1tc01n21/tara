import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:tara_wallet/tara_wallet.dart';

import 'ui.dart';
import 'localization.dart';
import 'performance_date_picker.dart';
import 'history_scale.dart';
import 'history_change.dart';
import 'wallet_controller.dart';

const _historyColors = [Color(0xFF88B8FF), mint, amber];

double? _metricValue(WalletValuePoint point, int metric) => switch (metric) {
  1 => point.sats / 1e8,
  2 => point.price,
  _ => point.fiat,
};

class ValueHistoryCard extends StatefulWidget {
  const ValueHistoryCard(
    this.controller,
    this.snapshot, {
    super.key,
    this.walletId,
  });
  final String? walletId;
  final WalletController controller;
  final AccountSnapshot snapshot;
  @override
  State<ValueHistoryCard> createState() => _ValueHistoryCardState();
}

class _ValueHistoryCardState extends State<ValueHistoryCard>
    with AutomaticKeepAliveClientMixin<ValueHistoryCard> {
  @override
  bool get wantKeepAlive => true;
  final Set<int> metrics = {0, 1, 2};
  bool expanded = false;
  int? selected;
  String? requestedCurrency;
  // Snapshots are immutable. Reopening a wallet can reuse its chart until
  // its source data changes. The weak key also releases it on lock or removal.
  static final _history = Expando<_HistoryCache>();
  Animation<double>? _transition;
  bool _ready = !kIsWeb;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_ready) {
      final transition = ModalRoute.of(context)?.animation;
      if (transition == null || transition.isCompleted) {
        _ready = true;
      } else if (_transition != transition) {
        _transition?.removeStatusListener(_onTransition);
        _transition = transition..addStatusListener(_onTransition);
      }
    }
    load();
  }

  void _onTransition(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _transition?.removeStatusListener(_onTransition);
    _transition = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          ModalRoute.of(context)?.animation?.status ==
              AnimationStatus.reverse) {
        return;
      }
      setState(() => _ready = true);
      load();
    });
  }

  @override
  void dispose() {
    _transition?.removeStatusListener(_onTransition);
    super.dispose();
  }

  @override
  void didUpdateWidget(ValueHistoryCard old) {
    super.didUpdateWidget(old);
    if (old.snapshot != widget.snapshot) selected = null;
    load();
  }

  void load() {
    final currency = widget.controller.preferences.currency;
    if (!_ready ||
        !widget.controller.showsPriceHistory ||
        currency == requestedCurrency) {
      return;
    }
    requestedCurrency = currency;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.controller.ensureMarketData();
    });
  }

  bool savingStart = false;
  Future<void> saveStart(DateTime? date, bool enabled) async {
    setState(() => savingStart = true);
    try {
      await widget.controller.setPerformanceStart(
        widget.walletId!,
        date,
        enabled,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(failureText(context, error))));
      }
    } finally {
      if (mounted) setState(() => savingStart = false);
    }
  }

  Future<void> chooseStart(DateTime? current, DateTime? first) async {
    final now = DateTime.now();
    if (kIsWeb) {
      if (first == null) return;
      final choice = await showWalletStartCalendar(
        context,
        firstDate: first,
        today: now,
        selectedDate: current,
      );
      if (choice != null && mounted) {
        await saveStart(choice.date?.toUtc(), choice.date != null);
      }
      return;
    }
    final chosen = await showPerformanceDatePicker(
      context,
      initialDate: current?.toLocal() ?? now,
      firstDate: first,
      today: now,
    );
    if (chosen != null && mounted) await saveStart(chosen.toUtc(), true);
  }

  @override
  Widget build(BuildContext c) {
    super.build(c);
    final controller = widget.controller;
    final currency = controller.preferences.currency;
    final withRates = controller.showsPriceHistory;
    final prices = withRates ? controller.historicalPrices[currency] : null;
    final quote =
        withRates &&
            controller.showsCurrentRates &&
            controller.quote?.currency == currency
        ? controller.quote
        : null;
    final hidden = AmountVisibility.of(c);
    final nativeHidden = !kIsWeb && hidden;
    final account = controller.sessions[widget.walletId]?.account;
    final now = DateTime.now().toUtc();
    final first = kIsWeb && account != null
        ? widget.snapshot.firstConfirmedTransactionTime
        : null;
    final canChooseStart = !kIsWeb || (first != null && !first.isAfter(now));
    final savedStart = kIsWeb
        ? widget.snapshot.boundedPerformanceStart(account?.performanceStartDate)
        : account?.performanceStartDate;
    final startDate = canChooseStart && account?.performanceStartEnabled == true
        ? savedStart
        : null;
    final title = tr(c, 'Wertentwicklung', 'Value history');
    final locale = platformLocale(Localizations.localeOf(c)).toString();
    WalletSectionHeader header(WalletPerformance? performance) =>
        WalletSectionHeader(
          key: const ValueKey('toggle-value-history'),
          title: title,
          badge: nativeHidden
              ? '•••'
              : !kIsWeb && withRates && performance?.percent?.isFinite == true
              ? walletValueChange(performance?.percent, locale)
              : '',
          expanded: expanded,
          onTap: () => setState(() => expanded = !expanded),
        );
    Widget collapsed(WalletPerformance? performance) => Card(
      key: const ValueKey('wallet-value-history'),
      child: header(performance),
    );
    final ValueChanged<bool>? changeStart = savingStart || !canChooseStart
        ? null
        : (enabled) {
            if (enabled && savedStart == null) {
              chooseStart(null, first);
            } else {
              saveStart(savedStart, enabled);
            }
          };
    if (!_ready || (!expanded && (kIsWeb || nativeHidden || !withRates))) {
      return collapsed(null);
    }
    var cached = _history[widget.snapshot];
    if (cached == null ||
        !identical(cached.prices, prices) ||
        !identical(cached.quote, quote) ||
        now.difference(cached.time).abs() >= const Duration(minutes: 1)) {
      cached = _HistoryCache(widget.snapshot, prices, quote, now);
      _history[widget.snapshot] = cached;
    }
    final performance = withRates
        ? cached.performance(widget.snapshot, startDate)
        : null;
    if (!expanded) return collapsed(performance);
    final originalPoints = cached.history?.points ?? <WalletValuePoint>[];
    final points =
        !kIsWeb &&
            startDate != null &&
            originalPoints.isNotEmpty &&
            startDate.isBefore(originalPoints.first.time)
        ? [
            WalletValuePoint(startDate, 0, prices?.chartPriceAt(startDate)),
            ...originalPoints,
          ]
        : originalPoints;
    final missingPrices = points.any(
      (point) => point.price == null && point.sats > 0,
    );
    final active = withRates ? (metrics.toList()..sort()) : <int>[1];
    final scales = {
      for (final metric in active)
        metric: HistoryScale.forMaximum(
          _metricMaximum(points, metric),
          bitcoin: metric == 1,
        ),
    };
    final index = selected == null
        ? points.length - 1
        : selected!.clamp(0, math.max(0, points.length - 1)).toInt();
    final current = points.isEmpty ? null : points[index];
    final available = active.any(
      (metric) => points.any((p) => _metricValue(p, metric) != null),
    );
    final markerDate =
        !nativeHidden &&
            available &&
            startDate != null &&
            points.isNotEmpty &&
            !startDate.isBefore(points.first.time) &&
            !startDate.isAfter(points.last.time)
        ? startDate
        : null;
    final labels = [currency, 'BTC', tr(c, 'BTC-Kurs', 'BTC price')];
    final fullLabels = [
      tr(c, 'Wallet-Wert', 'Wallet value'),
      tr(c, 'BTC-Bestand', 'BTC balance'),
      tr(c, 'BTC-Kurs', 'BTC price'),
    ];
    final lastConfirmed = widget.snapshot.lastTransactionTime;
    final emptyPeriod =
        lastConfirmed == null ||
        (startDate != null && lastConfirmed.isBefore(startDate));
    String? missingDataHint() {
      if (!kIsWeb) return null;
      if (!controller.preferences.fiat) {
        return tr(
          c,
          'Fiatwerte sind ausgeschaltet. Der Verlauf zeigt den BTC-Bestand.',
          'Fiat values are turned off. The chart shows the BTC balance.',
        );
      }
      if (first == null) {
        return tr(
          c,
          'Die Wertentwicklung beginnt mit der ersten bestätigten Wallet-Transaktion.',
          'Performance starts with the first confirmed wallet transaction.',
        );
      }
      final sources = controller.marketSources;
      if (!withRates) {
        return tr(
          c,
          'Für den Kursverlauf fehlt eine Datenquelle. In den Einstellungen eine Quelle aktivieren.',
          'No price history source is enabled. You can enable one in settings.',
        );
      }
      if (emptyPeriod && startDate != null) {
        return noTransactionsText(c, startDate);
      }
      if (performance?.gain != null) return null;
      if (controller.historyLoading.contains(currency) ||
          controller.quoteLoading) {
        return tr(c, 'Kursverlauf wird geladen …', 'Loading price history…');
      }
      if (controller.historyErrors.containsKey(currency)) {
        return tr(
          c,
          'Der Kursverlauf konnte nicht geladen werden. Erneut abrufen oder die Kursquellen in den Einstellungen prüfen.',
          'Price history could not be loaded. Try again or check the price sources in Settings.',
        );
      }
      if (sources != null &&
          sources.price == null &&
          cached?.history?.currentPrice == null) {
        return tr(
          c,
          'Für die Berechnung fehlt ein aktueller Kurs. In den Einstellungen eine Quelle für aktuelle Wechselkurse aktivieren.',
          'To calculate the result, enable a current exchange rate source in settings.',
        );
      }
      if (prices != null && cached?.history != null) {
        return tr(
          c,
          'Für den gewählten Zeitraum fehlen Kurse. In den Einstellungen die Quellen für aktuelle und historische Kurse prüfen.',
          'Some prices are missing for this period. Check the current and historical price sources in Settings.',
        );
      }
      return null;
    }

    final hint = missingDataHint();
    final calculationTitle = tr(
      c,
      'So wird gerechnet',
      'How this is calculated',
    );
    final calculation = tr(
      c,
      'Der Bestand am Startdatum zählt zum damaligen Kurs. Spätere Ein- und Auszahlungen zählen als Geldbewegungen. Zugeordnete Netzwerkgebühren mindern das Ergebnis.\n\nFür die Prozentangabe zählen Betrag und Zeitpunkt jeder bestätigten Zahlung (Modified Dietz). Grundlage sind historische Tages- oder Wochenkurse. Fehlt ein benötigter Kurs, bleibt das Ergebnis offen.',
      'The opening balance is valued at the price on the start date. Later deposits and withdrawals are treated as transfers. Attributable network fees reduce the result.\n\nThe percentage accounts for the amount and timing of confirmed payments (Modified Dietz). It uses historical daily or weekly prices. A missing required price leaves the result unavailable.',
    );
    String protectedAmount(String value) => nativeHidden ? hiddenAmount : value;
    final periodGain = kIsWeb && emptyPeriod ? null : performance?.gain;
    final gain = Text(
      protectedAmount(
        periodGain == null
            ? '—'
            : '${periodGain >= 0 ? '+' : ''}${historyNumber(periodGain, currency, locale)}',
      ),
      key: const ValueKey('performance-gain'),
      style: const TextStyle(fontSize: 20),
    );
    return Card(
      key: const ValueKey('wallet-value-history'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header(performance),
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (account != null) ...[
                    if (kIsWeb)
                      PerformanceStartRow(
                        date: startDate ?? first,
                        calendar: IconButton(
                          key: const ValueKey('performance-start-date'),
                          tooltip: tr(c, 'Startdatum', 'Start date'),
                          icon: const Icon(
                            Icons.calendar_month_outlined,
                            size: 20,
                          ),
                          onPressed: savingStart || !canChooseStart
                              ? null
                              : () => chooseStart(startDate, first),
                        ),
                        info: WalletInfoButton(
                          title: tr(
                            c,
                            'Beginn der Auswertung',
                            'Analysis start',
                          ),
                          message: [
                            tr(
                              c,
                              'Das Startdatum legt fest, ab wann die Wertentwicklung zählt. Auch die Transaktionsliste und „Letzte Transaktion“ berücksichtigen bestätigte Zahlungen ab diesem Tag. Unbestätigte Zahlungen bleiben sichtbar.',
                              'The start date sets the period for measuring performance. The transaction list and latest transaction include confirmed payments from that day onward. Pending payments remain visible.',
                            ),
                            if (startDate == null && first != null)
                              tr(
                                c,
                                'Ohne gewähltes Startdatum beginnt die Auswertung mit der ersten bestätigten Wallet-Transaktion.',
                                'Performance starts with the first confirmed wallet transaction.',
                              ),
                            if (markerDate != null)
                              tr(
                                c,
                                'Die gestrichelte Linie markiert das Startdatum.',
                                'The dashed line marks the start date.',
                              ),
                          ].join('\n\n'),
                        ),
                      )
                    else
                      SwitchListTile.adaptive(
                        key: const ValueKey('performance-start-switch'),
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          tr(c, 'Eigenes Startdatum', 'Custom start date'),
                        ),
                        value: startDate != null,
                        onChanged: changeStart,
                      ),
                    if (!kIsWeb && startDate != null)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          key: const ValueKey('performance-start-date'),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 0,
                              vertical: 8,
                            ),
                            alignment: AlignmentDirectional.centerStart,
                          ),
                          onPressed: savingStart
                              ? null
                              : () => chooseStart(startDate, first),
                          icon: const Icon(
                            Icons.calendar_today_outlined,
                            size: 16,
                          ),
                          label: Text(
                            MaterialLocalizations.of(c)
                                .formatCompactDate(startDate.toLocal()),
                          ),
                        ),
                      ),
                  ],
                  if (kIsWeb)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _HistoryPrivacyRegion(
                        hidden: hidden,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 60),
                          child: Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Semantics(
                                    container: true,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (withRates) ...[
                                          Text(
                                            tr(
                                              c,
                                              'Ergebnis im Zeitraum',
                                              'Period result',
                                            ),
                                            style: const TextStyle(
                                              color: muted,
                                              fontSize: 12,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                        ],
                                        if (withRates &&
                                            (emptyPeriod || periodGain != null))
                                          gain
                                        else
                                          Text(
                                            hint ??
                                                tr(
                                                  c,
                                                  'Noch kein Verlauf',
                                                  'No history yet',
                                                ),
                                            style: const TextStyle(
                                              color: muted,
                                              fontSize: 13,
                                              height: 1.4,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                                if (withRates)
                                  WalletInfoButton(
                                    title: calculationTitle,
                                    message: emptyPeriod && hint != null
                                        ? '$hint\n\n$calculation'
                                        : calculation,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    )
                  else if (withRates) ...[
                    const SizedBox(height: 12),
                    gain,
                    const SizedBox(height: 12),
                  ],
                  if (withRates)
                    Row(
                      children: [
                        for (var metric = 0; metric < 3; metric++) ...[
                          if (metric > 0) const SizedBox(width: 6),
                          Expanded(
                            child: Semantics(
                              toggled: metrics.contains(metric),
                              child: OutlinedButton(
                                key: ValueKey('history-metric-$metric'),
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 12,
                                  ),
                                  foregroundColor: metrics.contains(metric)
                                      ? _historyColors[metric]
                                      : muted,
                                  backgroundColor: metrics.contains(metric)
                                      ? _historyColors[metric].withValues(
                                          alpha: .1,
                                        )
                                      : Colors.transparent,
                                  side: BorderSide(
                                    color: metrics.contains(metric)
                                        ? _historyColors[metric].withValues(
                                            alpha: .5,
                                          )
                                        : muted.withValues(alpha: .2),
                                  ),
                                ),
                                onPressed: () => setState(() {
                                  if (metrics.contains(metric)) {
                                    if (metrics.length > 1) {
                                      metrics.remove(metric);
                                    }
                                  } else {
                                    metrics.add(metric);
                                  }
                                }),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(labels[metric], maxLines: 1),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  const SizedBox(height: 12),
                  if (!kIsWeb) ...[
                    Text(
                      current == null
                          ? tr(c, 'Noch kein Verlauf', 'No history yet')
                          : MaterialLocalizations.of(c)
                                .formatCompactDate(current.time.toLocal()),
                      key: const ValueKey('history-selected-date'),
                      style: const TextStyle(color: muted, fontSize: 11),
                    ),
                    const SizedBox(height: 16),
                  ],
                  _HistoryPrivacyRegion(
                    hidden: kIsWeb && hidden,
                    showLock: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (nativeHidden)
                          SizedBox(
                            height: 200,
                            child: Center(
                              child: Icon(
                                Icons.visibility_off_outlined,
                                color: muted.withValues(alpha: .6),
                              ),
                            ),
                          )
                        else if (!available && hint == null)
                          SizedBox(
                            height: 200,
                            child: Center(
                              child:
                                  controller.historyLoading.contains(currency)
                                  ? Text(
                                      tr(
                                        c,
                                        'Kursverlauf wird geladen …',
                                        'Loading price history…',
                                      ),
                                      style: const TextStyle(color: muted),
                                    )
                                  : Text(
                                      tr(
                                        c,
                                        'Für diesen Zeitraum sind keine Verlaufsdaten verfügbar.',
                                        'No history data is available for this period.',
                                      ),
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: muted,
                                        height: 1.5,
                                      ),
                                    ),
                            ),
                          )
                        else if (available)
                          LayoutBuilder(
                            builder: (c, box) {
                              final primary = active.firstWhere(
                                (metric) => points.any(
                                  (p) => _metricValue(p, metric) != null,
                                ),
                              );
                              final axis = scales[primary]!;
                              final axisStyle = TextStyle(
                                fontFamily: Theme.of(c)
                                    .textTheme
                                    .bodySmall
                                    ?.fontFamily,
                                fontSize: MediaQuery.textScalerOf(c).scale(10),
                                color: _historyColors[primary],
                              );
                              final direction = Directionality.of(c);
                              var labelWidth = 0.0;
                              for (final tick in axis.ticks) {
                                final label = TextPainter(
                                  text: TextSpan(
                                    text: axis.label(tick),
                                    style: axisStyle,
                                  ),
                                  textDirection: direction,
                                )..layout();
                                labelWidth = math.max(labelWidth, label.width);
                                label.dispose();
                              }
                              final rightMetrics = active
                                  .where((m) => m != primary)
                                  .toList();
                              var rightWidth = 0.0;
                              for (final metric in rightMetrics) {
                                for (final text in [
                                  metric == 1
                                      ? 'BTC'
                                      : metric == 2
                                      ? '$currency/BTC'
                                      : currency,
                                  ...scales[metric]!.ticks.map(
                                    scales[metric]!.label,
                                  ),
                                ]) {
                                  final label = TextPainter(
                                    text: TextSpan(
                                      text: text,
                                      style: axisStyle,
                                    ),
                                    textDirection: direction,
                                  )..layout();
                                  rightWidth = math.max(
                                    rightWidth,
                                    label.width + 12,
                                  );
                                  label.dispose();
                                }
                              }
                              final paired = rightMetrics.length > 1;
                              final height = math.max(
                                220.0,
                                axisStyle.fontSize! * (paired ? 24 : 16),
                              );
                              final plot = Rect.fromLTRB(
                                math.min(labelWidth + 12, box.maxWidth * .3),
                                axisStyle.fontSize! * (paired ? 4.5 : 3),
                                box.maxWidth -
                                    math.min(
                                      rightWidth + 4,
                                      box.maxWidth * .34,
                                    ),
                                height -
                                    axisStyle.fontSize! * (paired ? 1.5 : 1),
                              );
                              void choose(double x) {
                                final first =
                                    points.first.time.millisecondsSinceEpoch;
                                final span =
                                    points.last.time.millisecondsSinceEpoch -
                                    first;
                                final time =
                                    first +
                                    span *
                                        ((x - plot.left) / plot.width).clamp(
                                          0,
                                          1,
                                        );
                                var nearest = 0;
                                for (var i = 1; i < points.length; i++) {
                                  if ((points[i].time.millisecondsSinceEpoch -
                                              time)
                                          .abs() <
                                      (points[nearest]
                                                  .time
                                                  .millisecondsSinceEpoch -
                                              time)
                                          .abs()) {
                                    nearest = i;
                                  }
                                }
                                setState(() => selected = nearest);
                              }

                              return Semantics(
                                label: tr(
                                  c,
                                  'Wertverlauf über den gesamten Zeitraum. Jede aktivierte Kurve hat eine farblich passende Skala. Berühren, um einen Zeitpunkt auszuwählen.',
                                  'Value chart over the full history. Touch to select a date.',
                                ),
                                child: GestureDetector(
                                  key: const ValueKey('history-chart'),
                                  onTapDown: (d) => choose(d.localPosition.dx),
                                  onHorizontalDragUpdate: (d) =>
                                      choose(d.localPosition.dx),
                                  child: SizedBox(
                                    height: height,
                                    width: double.infinity,
                                    child: RepaintBoundary(
                                      child: CustomPaint(
                                        painter: _HistoryPainter(
                                          points,
                                          active,
                                          selected == null ? null : index,
                                          scales,
                                          primary,
                                          currency,
                                          plot,
                                          axisStyle,
                                          direction,
                                          markerDate,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                  ),
                  _HistoryPrivacyRegion(
                    hidden: kIsWeb && hidden,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!nativeHidden && points.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                MaterialLocalizations.of(c).formatCompactDate(
                                  points.first.time.toLocal(),
                                ),
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 10,
                                ),
                              ),
                              Text(
                                MaterialLocalizations.of(
                                  c,
                                ).formatCompactDate(points.last.time.toLocal()),
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 16),
                        if (kIsWeb && !withRates)
                          Text(
                            '${fullLabels[1]} · ${protectedAmount(current == null ? '—' : historyNumber(current.sats / 100000000, 'BTC', locale))}',
                            style: const TextStyle(color: muted),
                          )
                        else
                          _ChartLegend(
                            children: [
                              for (final metric in active)
                                Semantics(
                                  container: true,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Container(
                                            width: 8,
                                            height: 8,
                                            decoration: BoxDecoration(
                                              color: _historyColors[metric],
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              fullLabels[metric],
                                              style: const TextStyle(
                                                fontSize: 12,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        protectedAmount(
                                          current == null ||
                                                  _metricValue(
                                                        current,
                                                        metric,
                                                      ) ==
                                                      null
                                              ? '—'
                                              : historyNumber(
                                                  _metricValue(
                                                    current,
                                                    metric,
                                                  )!,
                                                  metric == 1
                                                      ? 'BTC'
                                                      : currency,
                                                  locale,
                                                ),
                                        ),
                                        style: TextStyle(
                                          color: _historyColors[metric],
                                          fontSize: 18,
                                        ),
                                      ),
                                      if (!nativeHidden &&
                                          points.any(
                                            (p) =>
                                                _metricValue(p, metric) != null,
                                          ))
                                        Text(
                                          '${tr(c, 'Skala', 'Scale')}: 0 – ${scales[metric]!.label(scales[metric]!.maximum)} ${metric == 1 ? 'BTC' : currency}',
                                          style: const TextStyle(
                                            color: muted,
                                            fontSize: 10,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        if (!kIsWeb &&
                            !hidden &&
                            (active.length > 1 || markerDate != null))
                          Text(
                            [
                              if (active.length > 1)
                                tr(
                                  c,
                                  'Jede Kurve hat ihre eigene Skala und zeigt weiterhin den gesamten Verlauf.',
                                  'Each line has its own scale and still shows the full history.',
                                ),
                              if (markerDate != null)
                                tr(
                                  c,
                                  'Die gestrichelte Linie markiert das Startdatum.',
                                  'The dashed line marks the start date.',
                                ),
                            ].join(' '),
                            style: const TextStyle(
                              color: muted,
                              fontSize: 11,
                              height: 1.5,
                            ),
                          ),
                        if (kIsWeb &&
                            withRates &&
                            first != null &&
                            prices?.samples.isNotEmpty == true)
                          _PerformanceFactsView(
                            cached.facts(widget.snapshot, startDate),
                            currency,
                            tr(c, 'Kennzahlen', 'Statistics'),
                          ),
                        if (!kIsWeb && !hidden && withRates)
                          ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            expandedCrossAxisAlignment:
                                CrossAxisAlignment.stretch,
                            title: Text(calculationTitle),
                            children: [
                              Text(
                                calculation,
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 11,
                                  height: 1.5,
                                ),
                              ),
                            ],
                          ),
                        if ((controller.historyErrors.containsKey(currency) ||
                                missingPrices ||
                                (kIsWeb &&
                                    controller.quoteError != null &&
                                    performance?.gain == null)) &&
                            (!kIsWeb ||
                                (first != null &&
                                    controller.marketSources?.hasPriceHistory !=
                                        false)) &&
                            withRates)
                          TextButton.icon(
                            onPressed:
                                controller.historyLoading.contains(currency) ||
                                    controller.quoteLoading
                                ? null
                                : () => controller.ensureMarketData(
                                    forceHistory: true,
                                  ),
                            icon: const Icon(Icons.refresh, size: 16),
                            label: Text(
                              tr(
                                c,
                                'Kursverlauf erneut laden',
                                'Retry price history',
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _HistoryPrivacyRegion extends StatelessWidget {
  const _HistoryPrivacyRegion({
    required this.hidden,
    this.showLock = false,
    required this.child,
  });
  final bool hidden;
  final bool showLock;
  final Widget child;
  static final _blur = ImageFilter.blur(sigmaX: 12, sigmaY: 12);

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb) return child;
    return Stack(
      alignment: Alignment.center,
      children: [
        ExcludeSemantics(
          excluding: hidden,
          child: ExcludeFocus(
            excluding: hidden,
            child: IgnorePointer(
              ignoring: hidden,
              child: ClipRect(
                child: ImageFiltered(
                  enabled: hidden,
                  imageFilter: _blur,
                  child: child,
                ),
              ),
            ),
          ),
        ),
        if (hidden)
          Positioned.fill(
            child: ColoredBox(
              color: panel.withValues(alpha: .64),
              child: showLock
                  ? Center(
                      child: Icon(
                        Icons.lock_outline_rounded,
                        color: muted,
                        semanticLabel: tr(context, 'Gesperrt', 'Locked'),
                      ),
                    )
                  : null,
            ),
          ),
      ],
    );
  }
}

class _ChartLegend extends StatelessWidget {
  const _ChartLegend({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: LayoutBuilder(
      builder: (context, box) {
        const gap = 12.0;
        // A natural-width entry can take extra space or wrap onto the next row.
        final columnWidth = !kIsWeb
            ? box.maxWidth
            : box.maxWidth < 520
            ? 0.0
            : ((box.maxWidth - gap * (children.length - 1)) / children.length)
                  .floorToDouble();
        return Wrap(
          spacing: gap,
          runSpacing: 12,
          children: [
            for (final child in children)
              ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: columnWidth.clamp(0, box.maxWidth).toDouble(),
                ),
                child: child,
              ),
          ],
        );
      },
    ),
  );
}

typedef _PerformanceFact = ({
  String label,
  String value,
  String percent,
  String detail,
});

class _PerformanceFactsView extends StatelessWidget {
  const _PerformanceFactsView(this.facts, this.currency, this.title);
  final String title;
  final WalletPerformanceFacts? facts;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final facts = this.facts;
    if (facts == null) {
      return const SizedBox.shrink();
    }
    final locale = platformLocale(Localizations.localeOf(context)).toString();
    final numbers = NumberFormat.decimalPatternDigits(
      locale: locale,
      decimalDigits: 2,
    );
    final dates = MaterialLocalizations.of(context);
    String date(DateTime time) => dates.formatCompactDate(time.toLocal());
    _PerformanceFact extreme(
      String label,
      PerformanceObservation? observation,
    ) {
      if (observation == null) {
        return (label: label, value: '—', percent: '', detail: '');
      }
      final result = observation.result;
      final percent = result.percent;
      final value =
          '${result.gain! > 0 ? '+' : ''}${numbers.format(result.gain)} $currency';
      return (
        label: label,
        value: value,
        percent: percent == null ? '' : walletValueChange(percent, locale),
        detail: date(observation.time),
      );
    }

    _PerformanceFact period(String label, PerformancePeriod? run) {
      if (run == null) {
        return (label: label, value: '—', percent: '', detail: '');
      }
      final elapsed = run.end.difference(run.start);
      final String length;
      if (elapsed == Duration.zero) {
        length = tr(context, 'Ein einzelner Kursstand', 'Single observation');
      } else if (elapsed < const Duration(hours: 1)) {
        length = tr(context, 'Unter einer Stunde', 'Under one hour');
      } else {
        final inDays = elapsed.inDays > 0;
        final unit = inDays
            ? tr(context, 'Tage', 'days')
            : tr(context, 'Stunden', 'hours');
        length =
            '$unit · ${dates.formatDecimal(inDays ? elapsed.inDays : elapsed.inHours)}';
      }
      final first = date(run.start);
      final last = date(run.end);
      return (
        label: label,
        value: length,
        percent: '',
        detail: first == last ? first : '$first – $last',
      );
    }

    final items = [
      extreme(tr(context, 'Größter Gewinn', 'Highest gain'), facts.high),
      extreme(tr(context, 'Größter Verlust', 'Largest loss'), facts.low),
      period(
        tr(context, 'Längste Zeit im Gewinn', 'Longest time in profit'),
        facts.profit,
      ),
      period(
        tr(context, 'Längste Zeit im Verlust', 'Longest time in loss'),
        facts.loss,
      ),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ),
              WalletInfoButton(
                title: title,
                message: tr(
                  context,
                  'Größter Gewinn und größter Verlust sind das höchste und das niedrigste Ergebnis im gewählten Zeitraum. Die Dauer gibt an, wie lange das Ergebnis durchgehend über oder unter null lag. Fehlende Kurse unterbrechen eine solche Phase.',
                  'Highest gain and largest loss are the highest and lowest results in the period. Duration measures how long the result stayed above or below zero. Missing prices break a streak.',
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (c, box) {
              final compact = box.maxWidth < 500;
              final gap = compact ? 8.0 : 12.0;
              final paired =
                  box.maxWidth >=
                  2 * MediaQuery.textScalerOf(c).scale(118) + gap;
              Widget cell(int index) {
                final item = items[index];
                final content = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.label,
                      style: const TextStyle(color: muted, fontSize: 13),
                    ),
                    const SizedBox(height: 4),
                    Text(item.value, style: Theme.of(c).textTheme.titleMedium),
                    if (item.percent.isNotEmpty)
                      Text(
                        item.percent,
                        style: const TextStyle(color: muted, fontSize: 13),
                      ),
                    const SizedBox(height: 4),
                    Text(
                      item.detail,
                      style: const TextStyle(
                        color: muted,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                  ],
                );
                return Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: ink.withValues(alpha: .64),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Semantics(container: true, child: content),
                );
              }

              if (!paired) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [for (var i = 0; i < items.length; i++) cell(i)],
                );
              }
              return Column(
                spacing: gap,
                children: [
                  for (var i = 0; i < items.length; i += 2)
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: cell(i)),
                          SizedBox(width: gap),
                          Expanded(child: cell(i + 1)),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _HistoryCache {
  _HistoryCache(AccountSnapshot snapshot, this.prices, this.quote, this.time) {
    try {
      history = WalletValueHistory.build(
        snapshot,
        prices: prices,
        quote: quote,
        now: time,
      );
    } on SourceFailure {
      // An incomplete history cannot yield a reliable balance.
    }
  }

  final HistoricalPrices? prices;
  final FiatQuote? quote;
  final DateTime time;
  WalletValueHistory? history;
  DateTime? _start;
  WalletPerformance? _performance;
  WalletPerformanceFacts? _facts;
  WalletPerformanceFacts? facts(AccountSnapshot snapshot, DateTime? start) =>
      _facts ??= history?.facts(snapshot, startDate: start);

  WalletPerformance? performance(AccountSnapshot snapshot, DateTime? start) {
    if (_start != start || _performance == null) {
      _start = start;
      _facts = null;
      _performance = history?.performance(
        snapshot,
        prices: prices,
        startDate: start,
      );
    }
    return _performance;
  }
}

String historyNumber(double value, String unit, String locale) {
  final format = NumberFormat.decimalPatternDigits(
    locale: locale,
    decimalDigits: unit == 'BTC' ? 8 : 2,
  );
  return '${format.format(value)} $unit';
}

double _metricMaximum(List<WalletValuePoint> points, int metric) {
  final values = points.map((p) => _metricValue(p, metric)).whereType<double>();
  return values.isEmpty ? 0 : values.reduce(math.max);
}

class _HistoryPainter extends CustomPainter {
  _HistoryPainter(
    this.points,
    this.metrics,
    this.selected,
    this.scales,
    this.primary,
    this.currency,
    this.plot,
    this.axisStyle,
    this.direction,
    this.startDate,
  );
  final Map<int, HistoryScale> scales;
  final int primary;
  final String currency;
  final Rect plot;
  final TextStyle axisStyle;
  final TextDirection direction;
  final DateTime? startDate;
  final List<WalletValuePoint> points;
  final List<int> metrics;
  final int? selected;
  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    final start = points.first.time.millisecondsSinceEpoch;
    final span = math.max(1, points.last.time.millisecondsSinceEpoch - start);
    double x(int i) =>
        plot.left +
        (points[i].time.millisecondsSinceEpoch - start) / span * plot.width;
    final grid = Paint()
      ..color = muted.withValues(alpha: .14)
      ..strokeWidth = 1;
    final rightMetrics = metrics.where((m) => m != primary).toList();
    String unitFor(int metric) => metric == 1
        ? 'BTC'
        : metric == 2
        ? '$currency/BTC'
        : currency;
    void label(
      List<int> axes,
      List<String> texts,
      double x,
      double y,
      double width, {
      bool centered = false,
      bool alignRight = false,
    }) {
      if (axes.isEmpty || width <= 0) return;
      final text = TextPainter(
        text: TextSpan(
          children: [
            for (var i = 0; i < axes.length; i++)
              TextSpan(
                text: '${i == 0 ? '' : '\n'}${texts[i]}',
                style: axisStyle.copyWith(
                  color: _historyColors[axes[i]],
                  height: 1.2,
                ),
              ),
          ],
        ),
        textDirection: direction,
      )..layout();
      // Fit long tick values without truncating digits or widening the plot margins.
      final factor = math.min(1.0, width / math.max(1.0, text.width));
      canvas.save();
      canvas.translate(
        x + (alignRight ? width - text.width * factor : 0),
        y - (centered ? text.height * factor / 2 : 0),
      );
      canvas.scale(factor);
      text.paint(canvas, Offset.zero);
      canvas.restore();
      text.dispose();
    }

    label([primary], [unitFor(primary)], 0, 0, plot.left + 20);
    label(
      rightMetrics,
      rightMetrics.map(unitFor).toList(),
      plot.right + 8,
      0,
      size.width - plot.right - 8,
    );
    final axis = scales[primary]!;
    for (final tick in axis.ticks) {
      final y = plot.bottom - tick / axis.maximum * plot.height;
      canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), grid);
      label(
        [primary],
        [axis.label(tick)],
        0,
        y,
        plot.left - 8,
        centered: true,
        alignRight: true,
      );
    }
    for (var index = 0; index <= HistoryScale.intervals; index++) {
      final y = plot.bottom - index / HistoryScale.intervals * plot.height;
      label(
        rightMetrics,
        [
          for (final metric in rightMetrics)
            scales[metric]!.label(scales[metric]!.ticks[index]),
        ],
        plot.right + 8,
        y,
        size.width - plot.right - 8,
        centered: true,
      );
    }
    canvas.save();
    canvas.clipRect(plot);
    for (final metric in metrics) {
      final values = points.map((p) => _metricValue(p, metric)).toList();
      final maximum = scales[metric]!.maximum;
      Offset position(int i) =>
          Offset(x(i), plot.bottom - plot.height * values[i]! / maximum);
      final color = _historyColors[metric];
      final stroke = Paint()
        ..color = color
        ..strokeWidth = metric == 1 ? 2 : 1.7
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round;
      var i = 0;
      while (i < points.length) {
        if (values[i] == null) {
          i++;
          continue;
        }
        final first = position(i);
        final line = Path()..moveTo(first.dx, first.dy);
        var last = first;
        while (++i < points.length && values[i] != null) {
          final next = position(i);
          if (metric == 1) line.lineTo(next.dx, last.dy);
          line.lineTo(next.dx, next.dy);
          last = next;
        }
        if (metric == 1) {
          final area = Path.from(line)
            ..lineTo(last.dx, plot.bottom)
            ..lineTo(first.dx, plot.bottom)
            ..close();
          canvas.drawPath(area, Paint()..color = color.withValues(alpha: .07));
        }
        canvas.drawPath(line, stroke);
        if (last == first) canvas.drawCircle(first, 2, Paint()..color = color);
      }
      if (selected != null && values[selected!] != null) {
        canvas.drawCircle(position(selected!), 3, Paint()..color = color);
      }
    }
    if (startDate != null) {
      final markerX =
          plot.left +
          (startDate!.millisecondsSinceEpoch - start) / span * plot.width;
      final marker = Paint()
        ..color = Colors.white70
        ..strokeWidth = 1.5;
      for (var y = plot.top; y < plot.bottom; y += 8) {
        canvas.drawLine(
          Offset(markerX, y),
          Offset(markerX, math.min(y + 4, plot.bottom)),
          marker,
        );
      }
    }
    if (selected != null) {
      canvas.drawLine(
        Offset(x(selected!), plot.top),
        Offset(x(selected!), plot.bottom),
        Paint()
          ..color = muted.withValues(alpha: .6)
          ..strokeWidth = 1,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HistoryPainter old) =>
      !identical(points, old.points) ||
      !listEquals(metrics, old.metrics) ||
      selected != old.selected ||
      primary != old.primary ||
      currency != old.currency ||
      plot != old.plot ||
      axisStyle != old.axisStyle ||
      direction != old.direction ||
      startDate != old.startDate;
}
