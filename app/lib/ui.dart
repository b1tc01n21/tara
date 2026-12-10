import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show PlatformException, TextInput;
import 'package:tara_wallet/tara_wallet.dart';

import 'activity_native.dart' if (dart.library.js_interop) 'activity_web.dart';
export 'activity_native.dart' if (dart.library.js_interop) 'activity_web.dart';

import 'localization.dart';
import 'platform_native.dart'
    if (dart.library.js_interop) 'platform_web.dart'
    show writeClipboard;
import 'umbrel_sources.dart' show LocalIndexFailure, LocalWalletAttempt;
import 'web_fonts.dart' show webBoldFontFamily;

const taraCopyright = '© b1tc01n21';

const ink = Color(0xff0b1417);
const panel = Color(0xff142125);
const mint = Color(0xffa5f3cf);
const muted = Color(0xffa5b7b7);
const amber = Color(0xffffcc8d);
const hiddenAmount = '****************';
const actionButtonShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(14)),
);

class WalletToggleRow extends StatelessWidget {
  const WalletToggleRow({
    required this.switchKey,
    required this.title,
    required this.value,
    required this.onChanged,
    required this.info,
  });
  final Key switchKey;
  final String title;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget info;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Row(
        children: [
          Expanded(
            child: ExcludeSemantics(
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            container: true,
            label: title,
            child: Switch.adaptive(
              key: switchKey,
              value: value,
              onChanged: onChanged,
            ),
          ),
          const SizedBox(width: 4),
          SizedBox(width: 48, child: Center(child: info)),
        ],
      ),
    );
  }
}

class WalletSectionHeader extends StatelessWidget {
  const WalletSectionHeader({
    required this.title,
    required this.badge,
    required this.expanded,
    required this.onTap,
    this.maskBadge = false,
    super.key,
  });
  final String title;
  final String badge;
  final bool maskBadge;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    expanded: expanded,
    child: InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: LayoutBuilder(
          builder: (context, box) {
            final titleStyle = Theme.of(context).textTheme.titleMedium!;
            const badgeStyle = TextStyle(color: muted, fontSize: 11);
            double width(String text, TextStyle style) {
              final painter = TextPainter(
                text: TextSpan(text: text, style: style),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
              )..layout();
              final result = painter.width;
              painter.dispose();
              return result;
            }

            final stacked =
                width(title, titleStyle) + width(badge, badgeStyle) + 60 >
                box.maxWidth;
            final titleWidget = Align(
              alignment: AlignmentDirectional.centerStart,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(title, style: titleStyle),
              ),
            );
            return Row(
              children: [
                Expanded(
                  child: stacked
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            titleWidget,
                            if (badge.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                maskBadge ? '•••' : badge,
                                style: badgeStyle,
                              ),
                            ],
                          ],
                        )
                      : titleWidget,
                ),
                if (!stacked && badge.isNotEmpty) ...[
                  const SizedBox(width: 12),
                  Text(maskBadge ? '•••' : badge, style: badgeStyle),
                ],
                const SizedBox(width: 12),
                Icon(
                  expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  color: muted,
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

/// Compact activity indicator in the toolbar, never over wallet balances.
class SyncActivityIndicator extends StatelessWidget {
  const SyncActivityIndicator({required this.active, super.key});
  final bool active;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 36,
    child: active
        ? Center(
            child: Tooltip(
              message: tr(context, 'Aktualisierung läuft', 'Updating'),
              child: const SizedBox.square(
                dimension: 16,
                child: TaraActivity(size: 16),
              ),
            ),
          )
        : null,
  );
}

class AmountVisibility extends InheritedWidget {
  const AmountVisibility({
    required this.hidden,
    required super.child,
    super.key,
  });
  final bool hidden;
  static bool of(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<AmountVisibility>()?.hidden ?? false;
  @override
  bool updateShouldNotify(AmountVisibility oldWidget) =>
      hidden != oldWidget.hidden;
}

String privateAmount(BuildContext c, String value) =>
    AmountVisibility.of(c) ? hiddenAmount : value;

Future<T?> showTopPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => showDialog<T>(
  context: context,
  animationStyle: kIsWeb ? AnimationStyle.noAnimation : null,
  builder: (c) => Dialog(
    alignment: Alignment.topCenter,
    backgroundColor: panel,
    surfaceTintColor: Colors.transparent,
    insetPadding: const EdgeInsets.all(16),
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(24),
      side: BorderSide(color: mint.withValues(alpha: .15)),
    ),
    child: ConstrainedBox(
      key: const ValueKey('top-panel-content'),
      constraints: const BoxConstraints(maxWidth: 560),
      child: SingleChildScrollView(child: builder(c)),
    ),
  ),
);

/// The same separated T bars as the app icon, drawn crisply at any scale.
class TaraMark extends StatelessWidget {
  const TaraMark({this.size = 32, super.key});
  final double size;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: _TaraMarkPainter()),
    ),
  );
}

class _TaraMarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = mint;
    canvas.drawRect(
      Rect.fromLTWH(
        size.width * .15,
        size.height * .18,
        size.width * .70,
        size.height * .16,
      ),
      paint,
    );
    canvas.drawRect(
      Rect.fromLTWH(
        size.width * .42,
        size.height * .40,
        size.width * .16,
        size.height * .42,
      ),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _TaraMarkPainter oldDelegate) => false;
}

class TaraWordmark extends StatelessWidget {
  const TaraWordmark({super.key});
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          color: mint.withValues(alpha: .06),
          border: Border.all(color: mint.withValues(alpha: .16)),
          borderRadius: BorderRadius.circular(12),
        ),
        child: const TaraMark(size: 28),
      ),
      const SizedBox(width: 10),
      const Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: 'TARA',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w700,
                letterSpacing: 2,
              ),
            ),
            TextSpan(
              text: ' Wallet',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w400,
                color: muted,
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

String tr(BuildContext context, String de, String en) =>
    localized(Localizations.localeOf(context).languageCode, de, en);

String groupDigits(String value) =>
    value.replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]}.');

String fiatAmount(double value) {
  final parts = value.abs().toStringAsFixed(2).split('.');
  return '${value < 0 ? '−' : ''}${groupDigits(parts.first)},${parts.last}';
}

String amount(int? sats, WalletPreferences prefs, {bool signed = false}) {
  if (sats == null) return '—';
  final prefix = sats < 0
      ? '−'
      : signed && sats > 0
      ? '+'
      : '';
  final value = sats.abs();
  if (prefs.unit == 'sats') {
    return '$prefix${groupDigits(value.toString())} sats';
  }
  final fraction = (value % 100000000).toString().padLeft(8, '0');
  return '$prefix${value ~/ 100000000}.$fraction BTC';
}

String stamp(BuildContext context, DateTime value) {
  final local = value.toLocal();
  final material = MaterialLocalizations.of(context);
  return '${material.formatShortDate(local)} · ${material.formatTimeOfDay(TimeOfDay.fromDateTime(local), alwaysUse24HourFormat: true)}:${local.second.toString().padLeft(2, '0')}';
}

String relativeAge(BuildContext c, DateTime value, {DateTime? now}) {
  final age = (now ?? DateTime.now()).difference(value);
  if (age.inMinutes < 1) return tr(c, 'gerade eben', 'just now');
  final (count, pattern) = switch (age) {
    _ when age.inHours < 1 => (
      age.inMinutes,
      age.inMinutes == 1
          ? tr(c, 'vor 1 Minute', '1 minute ago')
          : tr(c, 'vor {n} Minuten', '{n} minutes ago'),
    ),
    _ when age.inDays < 1 => (
      age.inHours,
      age.inHours == 1
          ? tr(c, 'vor 1 Stunde', '1 hour ago')
          : tr(c, 'vor {n} Stunden', '{n} hours ago'),
    ),
    _ when age.inDays < 7 => (
      age.inDays,
      age.inDays == 1
          ? tr(c, 'vor 1 Tag', '1 day ago')
          : tr(c, 'vor {n} Tagen', '{n} days ago'),
    ),
    _ when age.inDays < 30 => (
      age.inDays ~/ 7,
      age.inDays < 14
          ? tr(c, 'vor 1 Woche', '1 week ago')
          : tr(c, 'vor {n} Wochen', '{n} weeks ago'),
    ),
    _ when age.inDays < 365 => (
      age.inDays ~/ 30,
      age.inDays < 60
          ? tr(c, 'vor 1 Monat', '1 month ago')
          : tr(c, 'vor {n} Monaten', '{n} months ago'),
    ),
    _ => (
      age.inDays ~/ 365,
      age.inDays < 730
          ? tr(c, 'vor 1 Jahr', '1 year ago')
          : tr(c, 'vor {n} Jahren', '{n} years ago'),
    ),
  };
  return pattern.replaceAll('{n}', groupDigits('$count'));
}

String noTransactionsText(BuildContext c, DateTime? since) => since == null
    ? tr(c, 'Noch keine Transaktionen.', 'No transactions yet.')
    : tr(
        c,
        'Keine Transaktionen seit {date}.',
        'No transactions since {date}.',
      ).replaceAll(
        '{date}',
        MaterialLocalizations.of(c).formatCompactDate(since.toLocal()),
      );

String lastTransactionText(
  BuildContext c,
  AccountSnapshot snapshot, {
  DateTime? now,
  DateTime? since,
}) {
  if (snapshot.transactions.isEmpty) {
    return noTransactionsText(c, since);
  }
  final label = tr(c, 'Letzte Transaktion', 'Last transaction');
  if (snapshot.hasPendingTransactions) {
    return '$label · ${tr(c, 'Ausstehend', 'Pending')}';
  }
  final latest = snapshot.lastTransactionTime;
  if (since != null && (latest == null || latest.isBefore(since))) {
    return noTransactionsText(c, since);
  }
  return latest == null
      ? '$label · —'
      : '$label ${relativeAge(c, latest, now: now)}';
}

class WalletActivityStatus extends StatelessWidget {
  const WalletActivityStatus(this.snapshot, {super.key, this.since});
  final DateTime? since;
  final AccountSnapshot snapshot;

  @override
  Widget build(BuildContext c) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Column(
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${tr(c, 'Stand', 'As of')} ${stamp(c, snapshot.fetchedAt)}',
                      style: const TextStyle(color: muted, fontSize: 11),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      lastTransactionText(c, snapshot, since: since),
                      style: const TextStyle(color: muted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              // Keep the same text width as the sync row's stop button.
              // Finishing a sync must not change line wrapping or card height.
              const SizedBox(width: 48),
            ],
          ),
        ),
        const SizedBox(height: 3),
      ],
    ),
  );
}

// All cards measure the same set of candidate amounts before selecting a size.
// Changing units or wallet order cannot move the control or resize one card alone.
class BalanceSwitcher extends StatefulWidget {
  const BalanceSwitcher({
    required this.sats,
    required this.preferences,
    required this.quote,
    this.currentRatesEnabled = true,
    this.sizingBalances = const [],
    this.fontSize = 28,
    this.foregroundColor,
    this.boldAmount = false,
    super.key,
  });
  final int? sats;
  final WalletPreferences preferences;
  final FiatQuote? quote;
  final bool currentRatesEnabled;
  bool get offersFiat => currentRatesEnabled && preferences.fiat;
  final List<int?> sizingBalances;
  final double fontSize;
  final Color? foregroundColor;
  final bool boldAmount;
  @override
  State<BalanceSwitcher> createState() => _BalanceSwitcherState();
}

class _BalanceSwitcherState extends State<BalanceSwitcher>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  late String unit = widget.preferences.unit == 'fiat' && !widget.offersFiat
      ? 'BTC'
      : widget.preferences.unit;
  @override
  void didUpdateWidget(covariant BalanceSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.offersFiat && unit == 'fiat') unit = 'BTC';
  }

  String display(int? sats, String selected) {
    if (selected != 'fiat') {
      return amount(sats, WalletPreferences(unit: selected));
    }
    final quote = widget.quote;
    final value = sats == null || quote?.currency != widget.preferences.currency
        ? null
        : sats / 100000000 * quote!.perBitcoin;
    return '≈ ${value == null ? '—' : fiatAmount(value)} ${widget.preferences.currency}';
  }

  @override
  Widget build(BuildContext c) {
    super.build(c);
    void cycle() {
      final units = ['BTC', 'sats', if (widget.offersFiat) 'fiat'];
      setState(() => unit = units[(units.indexOf(unit) + 1) % units.length]);
    }

    final baseStyle = TextStyle(
      fontFamily: widget.boldAmount && kIsWeb ? webBoldFontFamily : null,
      fontWeight: widget.boldAmount ? FontWeight.bold : FontWeight.w500,
      fontFeatures: [FontFeature.tabularFigures()],
      letterSpacing: -.4,
    );
    return LayoutBuilder(
      builder: (c, constraints) {
        // Leave a little room for pixel rounding. Measure at the final size:
        // accessibility scaling may be nonlinear, so a width ratio is not safe.
        final width = math.max(1.0, constraints.maxWidth - 56 - 2);
        final textScaler = MediaQuery.textScalerOf(c);
        final textStyle = DefaultTextStyle.of(c).style
            .merge(baseStyle)
            .copyWith(color: widget.foregroundColor);
        var fontSize = widget.fontSize;
        final balances = widget.sizingBalances.isEmpty
            ? [widget.sats]
            : widget.sizingBalances;
        // A concealed balance has a fixed length and size, independent of the
        // real amount and selected unit.
        final labels = AmountVisibility.of(c)
            ? const [hiddenAmount, '0.00000000 BTC']
            : [
                for (final value in balances)
                  for (final candidate in [
                    'BTC',
                    'sats',
                    if (widget.offersFiat) 'fiat',
                  ])
                    display(value, candidate),
              ];
        for (final label in labels) {
          final painter = TextPainter(
            textDirection: TextDirection.ltr,
            textScaler: textScaler,
            maxLines: 1,
          );
          bool fits(double size) {
            painter.text = TextSpan(
              text: label,
              style: textStyle.copyWith(fontSize: size),
            );
            painter.layout();
            return painter.width <= width;
          }

          if (!fits(fontSize)) {
            var low = 0.1;
            var high = fontSize;
            for (var i = 0; i < 12; i++) {
              final middle = (low + high) / 2;
              if (fits(middle)) {
                low = middle;
              } else {
                high = middle;
              }
            }
            fontSize = low;
          }
          painter.dispose();
        }
        final amountLabel = ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Tooltip(
              message:
                  !AmountVisibility.of(c) &&
                      unit == 'fiat' &&
                      widget.quote?.currency == widget.preferences.currency
                  ? '${widget.preferences.currency} · ${stamp(c, widget.quote!.retrievedAt)}'
                  : '',
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  privateAmount(c, display(widget.sats, unit)),
                  textDirection: TextDirection.ltr,
                  textScaler: textScaler,
                  softWrap: false,
                  maxLines: 1,
                  style: textStyle.copyWith(fontSize: fontSize),
                ),
              ),
            ),
          ),
        );
        return Row(
          children: [
            Expanded(
              child: kIsWeb
                  ? amountLabel
                  : InkWell(
                      onTap: cycle,
                      borderRadius: BorderRadius.circular(10),
                      child: amountLabel,
                    ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 48,
              height: 48,
              child: IconButton(
                tooltip: tr(c, 'Einheit wechseln', 'Change unit'),
                onPressed: cycle,
                icon: Icon(
                  Icons.swap_horiz_rounded,
                  color: widget.foregroundColor ?? muted,
                  size: 20,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

String refreshFailureText(BuildContext c, Object error) {
  if (error is AllProvidersFailed && error.attempts.isNotEmpty) {
    if (!kIsWeb) return refreshFailureText(c, error.attempts.last.failure);
    return error.attempts
        .map((a) => '${a.provider} · ${refreshFailureText(c, a.failure)}')
        .join('\n');
  }
  if (error is LocalIndexFailure) {
    return switch (error.reason) {
      'index-unavailable' => tr(
        c,
        'Electrs kann noch keine Wallet-Adressen abfragen. In Electrs auf dem Umbrel den Synchronisierungsstand prüfen und danach erneut aktualisieren.',
        'The local address index is unavailable. Open Electrs on your Umbrel. If it is syncing, wait for it to finish and refresh the wallet again.',
      ),
      'wrong-network' => failureText(
        c,
        const SourceFailure(FailureKind.wrongNetwork),
      ),
      'invalid-response' => failureText(
        c,
        const SourceFailure(FailureKind.malformed),
      ),
      'interrupted' => failureText(
        c,
        const SourceFailure(FailureKind.cancelled),
      ),
      'connect-timeout' ||
      'connection-refused' ||
      'connection' ||
      'timeout' => tr(
        c,
        'Die Verbindung zu Electrs ist fehlgeschlagen. Auf dem Umbrel prüfen, ob Electrs läuft und erreichbar ist.',
        'Could not connect to Electrs. Check that Electrs is running and reachable on the Umbrel.',
      ),
      _ => _sourceHttpMessage(c, error.statusCode),
    };
  }
  if (error is SourceFailure) {
    return switch (error.kind) {
      FailureKind.http when error.statusCode == 429 => tr(
        c,
        'Abruf begrenzt. Bitte später erneut versuchen.',
        'Request limit reached. Please try again later.',
      ),
      FailureKind.connection => tr(
        c,
        'Keine Verbindung zur Datenquelle. Verbindung prüfen und erneut aktualisieren.',
        'No connection. Try again.',
      ),
      FailureKind.timeout => tr(
        c,
        'Die Datenquelle antwortet zu langsam. Später erneut aktualisieren.',
        'Timed out. Try again.',
      ),
      _ => failureText(c, error),
    };
  }
  return failureText(c, error);
}

class WalletRefreshError extends StatelessWidget {
  const WalletRefreshError(this.error, {this.hasSnapshot = false, super.key});
  final bool hasSnapshot;
  final Object error;

  @override
  Widget build(BuildContext c) {
    final problem = error;
    const style = TextStyle(color: amber, fontSize: 12, height: 1.4);
    if (!kIsWeb) return Text(refreshFailureText(c, problem), style: style);
    final attempts = switch (problem) {
      AllProvidersFailed(:final attempts) => attempts,
      _ => const <ProviderAttempt>[],
    };
    final local =
        attempts
            .whereType<LocalWalletAttempt>()
            .map((attempt) => attempt.failure)
            .whereType<LocalIndexFailure>()
            .firstOrNull ??
        (problem is LocalIndexFailure ? problem : null);
    final last = attempts.lastOrNull?.failure ?? problem;
    final message = refreshFailureText(c, local ?? last);
    return WalletStatusPanel(
      title: tr(c, 'Aktualisierung nicht abgeschlossen', 'Refresh incomplete'),
      action: attempts.isNotEmpty || problem is SourceFailure
          ? WalletInfoButton.details(
              title: tr(c, 'Technische Informationen', 'Technical information'),
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    tr(
                      c,
                      'Hier stehen die Antworten der abgefragten Datenquellen. Ein Code bezeichnet den gemeldeten Fehler, ein Methodenname die betroffene Abfrage.',
                      'These are the results from the data sources contacted. A code identifies the reported error and a method name identifies the affected request.',
                    ),
                    style: const TextStyle(height: 1.5),
                  ),
                  const SizedBox(height: 16),
                  for (final (index, attempt) in attempts.indexed) ...[
                    if (index > 0) const Divider(height: 28),
                    Text(
                      attempt.provider,
                      style: Theme.of(c).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 6),
                    _SourceFailureDetail(attempt.failure),
                  ],
                  if (attempts.isEmpty && problem is SourceFailure)
                    _SourceFailureDetail(problem),
                ],
              ),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(message, style: const TextStyle(fontSize: 14, height: 1.45)),
          if (hasSnapshot) ...[
            const SizedBox(height: 6),
            Text(
              tr(c, 'Letzter gespeicherter Stand.', 'Last saved balance.'),
              style: const TextStyle(color: muted, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }
}

class _SourceFailureDetail extends StatelessWidget {
  const _SourceFailureDetail(this.failure);
  final SourceFailure failure;

  @override
  Widget build(BuildContext c) {
    final f = failure;
    final status = f.statusCode;
    final reason = f is LocalIndexFailure ? f.reason : null;
    final code = [
      if (status != null) 'HTTP $status',
      if (reason == 'index-unavailable')
        'JSON-RPC −32603 · unavailable index'
      else if (reason != null)
        'Electrs · $reason',
      if (f is LocalIndexFailure && f.method != null) f.method!,
      if (f.retryAfter case final delay?) 'Retry-After: ${delay.inSeconds} s',
    ].join('   ·   ');
    final String? explanation;
    if (f is LocalIndexFailure) {
      explanation = switch (reason) {
        'index-unavailable' => tr(
          c,
          'Electrs hat geantwortet. Sein Adressindex ist noch nicht verfügbar.',
          'Electrs responded. Its address index is not available yet.',
        ),
        'interrupted' => failureText(
          c,
          const SourceFailure(FailureKind.cancelled),
        ),
        'connection-refused' => tr(
          c,
          'Electrs hat die Verbindung abgelehnt.',
          'The connection to Electrs was refused.',
        ),
        'connect-timeout' => tr(
          c,
          'Beim Verbindungsaufbau zu Electrs wurde das Zeitlimit erreicht.',
          'The connection to Electrs timed out.',
        ),
        _ => null,
      };
    } else {
      explanation = switch (status) {
        500 => tr(
          c,
          'Der Server konnte die Anfrage wegen eines internen Fehlers nicht verarbeiten.',
          'The server could not process the request because of an internal error.',
        ),
        502 => tr(
          c,
          'Der weiterleitende Server hat vom Zieldienst keine gültige Antwort erhalten.',
          'The gateway did not receive a valid response from the upstream service.',
        ),
        503 => tr(
          c,
          'Der Dienst ist vorübergehend nicht verfügbar.',
          'The service is temporarily unavailable.',
        ),
        504 => tr(
          c,
          'Der Zieldienst hat dem weiterleitenden Server nicht rechtzeitig geantwortet.',
          'The gateway timed out waiting for the upstream service.',
        ),
        _ => code.isEmpty ? refreshFailureText(c, f) : null,
      };
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (code.isNotEmpty) ...[
          Text(code, style: const TextStyle(color: muted, fontSize: 13)),
          const SizedBox(height: 4),
        ],
        if (explanation != null)
          Text(explanation, style: const TextStyle(height: 1.5)),
      ],
    );
  }
}

class WalletStatusPanel extends StatelessWidget {
  const WalletStatusPanel({
    required this.title,
    this.action,
    this.child,
    super.key,
  });
  factory WalletStatusPanel.alternative(
    BuildContext context,
    String provider,
  ) => WalletStatusPanel(
    title: tr(
      context,
      'Alternative Datenquelle aktiv: {source}',
      'Alternative data source active: {source}',
    ).replaceAll('{source}', provider),
  );
  final String title;
  final Widget? child, action;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Color.alphaBlend(amber.withValues(alpha: .055), ink),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: amber.withValues(alpha: .22)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            const Icon(Icons.warning_amber_rounded, color: amber, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  color: amber,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
            ),
            if (action != null) action!,
          ],
        ),
        if (child != null) ...[const SizedBox(height: 10), child!],
      ],
    ),
  );
}

class WalletSyncIndicator extends StatelessWidget {
  const WalletSyncIndicator({
    required this.progress,
    required this.firstSync,
    required this.onCancel,
    this.fetchedAt,
    this.paused = false,
    super.key,
  });
  final SyncProgress? progress;
  final bool firstSync;
  final VoidCallback onCancel;
  final DateTime? fetchedAt;
  final bool paused;

  @override
  Widget build(BuildContext c) {
    final total = progress?.total ?? 0;
    final checked = progress?.checked ?? 0;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (fetchedAt != null) ...[
                      Text(
                        '${tr(c, 'Stand', 'As of')} ${stamp(c, fetchedAt!)}',
                        style: const TextStyle(color: muted, fontSize: 11),
                      ),
                      const SizedBox(height: 4),
                    ],
                    Text(
                      total > 0
                          ? '${paused ? tr(c, 'Pausiert', 'Paused') : switch (progress?.phase) {
                                    SyncPhase.transactions => tr(c, 'Transaktionen laden', 'Loading transactions'),
                                    SyncPhase.verification => tr(c, 'Daten prüfen', 'Verifying data'),
                                    _ => tr(c, 'Wallet-Adressen prüfen', 'Checking wallet addresses'),
                                  }} · $checked/$total'
                          : progress?.phase == SyncPhase.verification
                          ? tr(c, 'Daten prüfen …', 'Verifying data…')
                          : tr(c, 'Verbinden …', 'Connecting…'),
                      style: const TextStyle(color: mint, fontSize: 12),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: tr(c, 'Stoppen', 'Stop'),
                onPressed: onCancel,
                icon: const Icon(Icons.close_rounded, size: 18, color: muted),
              ),
            ],
          ),
          LinearProgressIndicator(
            minHeight: 3,
            borderRadius: BorderRadius.circular(3),
            value: paused
                ? (total > 0 ? (checked / total).clamp(0, 1) : 0)
                : total > 0 && checked < total
                ? checked / total
                : null,
          ),
          if (firstSync)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                tr(
                  c,
                  'Die erste Synchronisierung kann länger dauern.',
                  'The first sync can take longer.',
                ),
                style: const TextStyle(color: muted, fontSize: 11, height: 1.4),
              ),
            ),
        ],
      ),
    );
  }
}

String shortId(String value) => value.length < 23
    ? value
    : '${value.substring(0, 10)}…${value.substring(value.length - 8)}';
String kindLabel(AddressKind kind) => switch (kind) {
  AddressKind.legacy => 'Legacy · 1…',
  AddressKind.nestedSegwit => 'Nested SegWit · 3…',
  AddressKind.nativeSegwit => 'Native SegWit · bc1q…',
  AddressKind.taproot => 'Taproot · bc1p…',
  AddressKind.automatic => 'Auto · 1… / 3… / bc1…',
};

String _sourceHttpMessage(BuildContext c, int? status) {
  if (status == 401 || status == 403) {
    return tr(
      c,
      'Die Datenquelle verweigert den Zugriff. Adresse und Zugriffsrechte der Quelle prüfen.',
      'The source denied access. Check its address and access permissions.',
    );
  }
  if (status == 404) {
    return tr(
      c,
      'Die Abfrageadresse wurde nicht gefunden. In den Einstellungen die Adresse der Datenquelle prüfen.',
      'The requested address was not found. Check the data source address in settings.',
    );
  }
  final reason = status != null && status >= 500 && status < 600
      ? tr(
          c,
          'Die Datenquelle ist vorübergehend nicht verfügbar.',
          'The service is temporarily unavailable.',
        )
      : "${tr(c, 'Datenquellen nicht verfügbar', 'Data sources unavailable')}.";
  return '$reason ${tr(c, 'Später erneut aktualisieren oder eine andere Datenquelle auswählen.', 'Try refreshing later or select another data source.')}';
}

String failureText(BuildContext c, Object error) {
  if (error is WalletUnlockDelayed) {
    final seconds = math.max(
      0,
      error.until.difference(DateTime.now()).inSeconds + 1,
    );
    final time =
        '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
    return tr(
      c,
      'Zu viele Versuche. Weiter in {time}.',
      'Too many attempts. Try again in {time}.',
    ).replaceAll('{time}', time);
  }
  if (error is PlatformException) {
    switch (error.code) {
      case 'biometric_cancelled':
      case 'biometric_unavailable':
        return tr(
          c,
          'Biometrie nicht verfügbar. Bitte Passwort verwenden.',
          'Biometric unlock unavailable. Use your password.',
        );
      case 'storage_full':
        return tr(
          c,
          'Nicht genügend Speicherplatz. Bitte Speicher freigeben und erneut versuchen.',
          'Not enough storage space. Free some space and try again.',
        );
      case 'keychain_entitlement':
        return tr(
          c,
          'Dieser App-Version fehlt die Berechtigung für den geschützten Gerätespeicher. Bitte die korrigierte Version installieren.',
          'This app build lacks permission for protected device storage. Install the corrected build.',
        );
      case 'device_locked':
        return tr(
          c,
          'Bitte das Gerät entsperren und erneut versuchen.',
          'Unlock your device and try again.',
        );
      case 'keychain_failure':
        return tr(
          c,
          'Der geschützte Gerätespeicher ist nicht verfügbar. Bitte die App erneut öffnen.',
          'Protected device storage is unavailable. Reopen the app and try again.',
        );
    }
  }
  if (error is KeyImportException) {
    return switch (error.problem) {
      KeyProblem.paymentAddress => tr(
        c,
        'Bitte einen Wallet-Schlüssel importieren, keine einzelne Bitcoin-Adresse.',
        'Import a wallet public key, not a single Bitcoin address.',
      ),
      KeyProblem.addressKindRequired => tr(
        c,
        'Dieser Schlüssel muss mit der automatischen Adresssuche geprüft werden.',
        'This key requires automatic address discovery.',
      ),
      KeyProblem.addressKindMismatch => tr(
        c,
        'Der Adresstyp passt nicht zum Schlüssel. Den Adresstyp beim Export prüfen.',
        'The key and address type do not match.',
      ),
      KeyProblem.notAccountLevel => tr(
        c,
        'Bitte den öffentlichen Schlüssel auf Kontoebene exportieren (Tiefe 3).',
        'Export the public key at account level (depth 3).',
      ),
      _ => tr(
        c,
        'Kein gültiger xpub-, ypub- oder zpub-Wallet-Schlüssel. Niemals Seed oder private Schlüssel eingeben.',
        'Not a valid xpub, ypub or zpub wallet key. Never enter a seed or private key.',
      ),
    };
  }
  if (error is VaultException) {
    return switch (error.code) {
      'shared_changed' || 'legacy_changed' => tr(
        c,
        'Die Wallet wurde inzwischen geändert. Den aktuellen Stand prüfen und den Vorgang wiederholen.',
        'Another device updated the wallet. Review the latest data and try again.',
      ),
      'storage_unavailable' => tr(
        c,
        'Der Wallet-Speicher ist nicht erreichbar. Die Verbindung zum Umbrel prüfen und erneut versuchen.',
        'Could not open shared wallet storage. Check your connection to the Umbrel and try again.',
      ),
      'biometric_unavailable' || 'biometric_app_only' => tr(
        c,
        'Biometrisches Entsperren ist hier nicht verfügbar. Das Passwort verwenden.',
        'Biometric unlock unavailable. Use your password.',
      ),
      'export_cancelled' => tr(c, 'Export abgebrochen.', 'Cancelled.'),
      'invalid_date' => MaterialLocalizations.of(c).dateOutOfRangeLabel,
      'account_locked' =>
        '${tr(c, 'Wallet gesperrt oder entfernt.', 'Wallet locked or removed.')} ${tr(c, 'Wallet entsperren', 'Unlock wallet')}.',
      'invalid_wallet_name' => tr(
        c,
        'Bitte einen Namen mit 1–80 Zeichen eingeben.',
        'Enter a name with 1–80 characters.',
      ),
      'web_esplora_required' => tr(
        c,
        'Wähle für den Browser eine Esplora-API über HTTPS in den Blockchain-Einstellungen.',
        'Choose an HTTPS Esplora API in blockchain settings for browser sync.',
      ),
      'invalid_gap' => tr(
        c,
        'Suchabstand muss zwischen 1 und 10.000 liegen.',
        'Gap limit must be between 1 and 10,000.',
      ),
      'password_length' => tr(
        c,
        'Bitte ein Passwort eingeben (maximal 1.024 Bytes).',
        'Enter a password (at most 1,024 bytes).',
      ),
      'password_mismatch' => tr(
        c,
        'Die Passwörter stimmen nicht überein. Beide Eingaben prüfen.',
        'The passwords do not match.',
      ),
      'duplicate_public_key' => tr(
        c,
        'Dieser Schlüssel ist bereits in einer entsperrten Wallet enthalten.',
        'This key already belongs to an unlocked wallet.',
      ),
      'wrong_password_or_damaged_file' => tr(
        c,
        'Entsperren fehlgeschlagen. Passwort prüfen. Bei richtigem Passwort sind die verschlüsselten Daten möglicherweise beschädigt.',
        'Incorrect password or damaged encrypted data.',
      ),
      'operation_cancelled' => tr(
        c,
        'Vorgang durch Sperren beendet. Bitte erneut öffnen.',
        'Operation ended when locked. Please open it again.',
      ),
      'invalid_account' => tr(
        c,
        'Wallet-Name und mindestens einen gültigen Schlüssel angeben. Maximal 20 Schlüssel je Wallet.',
        'Enter a wallet name and at least one valid key. Maximum 20 keys per wallet.',
      ),
      'file_too_large' => tr(
        c,
        'Die Datei überschreitet die zulässige Größe. Die ausgewählte Backup-Datei prüfen.',
        'The file is too large.',
      ),
      'invalid_file' || 'unsupported_file' => tr(
        c,
        'Datei nicht lesbar oder Version nicht unterstützt. Eine von TARA exportierte Backup-Datei auswählen.',
        'The file or its version is not supported.',
      ),
      _ => tr(
        c,
        'Wallet-Daten konnten nicht gelesen oder gespeichert werden. Erneut versuchen.',
        'Data could not be read or saved securely. Please try again.',
      ),
    };
  }
  if (error is AllProvidersFailed) {
    if (error.attempts.isEmpty) {
      return tr(
        c,
        'Mindestens eine Datenquelle auswählen.',
        'Select at least one source.',
      );
    }
    return error.attempts
        .map((a) => '${a.provider}: ${failureText(c, a.failure)}')
        .join('\n');
  }
  if (error is SourceFailure) {
    return switch (error.kind) {
      FailureKind.timeout => tr(
        c,
        'Die Datenquelle antwortet zu langsam. Später erneut versuchen.',
        'Timed out. Try again.',
      ),
      FailureKind.http when error.statusCode == 429 => tr(
        c,
        'Die Datenquelle begrenzt Anfragen (429). Bitte einige Minuten warten und erneut aktualisieren.',
        'The data source is limiting requests (429). Wait a few minutes and refresh again.',
      ),
      FailureKind.http => _sourceHttpMessage(c, error.statusCode),
      FailureKind.wrongNetwork => tr(
        c,
        'Falsches Bitcoin-Netzwerk. Eine Datenquelle für das Bitcoin-Hauptnetz auswählen.',
        'Not Bitcoin mainnet.',
      ),
      FailureKind.incompleteHistory => tr(
        c,
        'Der Verlauf ist unvollständig. Erneut aktualisieren oder eine andere Quelle wählen.',
        'History incomplete; refresh discarded.',
      ),
      FailureKind.chainChanged => tr(
        c,
        'Blockchain wird neu abgeglichen. Bitte erneut versuchen.',
        'Blockchain reconciliation needed. Please try again.',
      ),
      FailureKind.cancelled => tr(c, 'Abfrage abgebrochen.', 'Cancelled.'),
      FailureKind.redirect => tr(
        c,
        'Weiterleitung abgelehnt. API-URL prüfen.',
        'Redirect rejected. Check the API URL.',
      ),
      FailureKind.malformed => tr(
        c,
        'Die Antwort der Datenquelle ist unvollständig oder ungültig. Adresse prüfen oder eine andere Quelle wählen.',
        'Invalid or missing data.',
      ),
      FailureKind.connection => tr(
        c,
        'Keine Verbindung zur Datenquelle. Verbindung prüfen und erneut aktualisieren.',
        'No connection. Try again.',
      ),
    };
  }
  if (error is FormatException && error.message == 'invalid_onion_address') {
    return tr(
      c,
      'Die Onion-Adresse ist ungültig. Bitte die vollständige v3-Adresse deiner Node kopieren.',
      'Invalid onion address. Copy the complete v3 address of your node.',
    );
  }
  if (error is FormatException &&
      error.message.toString().contains('electrum')) {
    return tr(
      c,
      'Bitte eine Electrum-Adresse mit Port eingeben: ssl://host:50002. TCP ist für lokale IP-Adressen und gültige Onion-Adressen erlaubt.',
      'Enter an Electrum address with a port: ssl://host:50002. TCP is allowed for local IP addresses and valid onion addresses.',
    );
  }
  if (error is FormatException) {
    return tr(
      c,
      'Bitte eine gültige HTTPS-API-Adresse ohne Zugangsdaten eingeben.',
      'Enter a valid HTTPS API URL without credentials.',
    );
  }
  return tr(
    c,
    'Daten konnten nicht sicher gelesen oder gespeichert werden. Bitte erneut versuchen.',
    'Data could not be read or saved securely. Please try again.',
  );
}

class WalletInfoButton extends StatelessWidget {
  const WalletInfoButton({
    super.key,
    required this.title,
    required String this.message,
    this.dismissLabel,
  }) : body = null;
  const WalletInfoButton.details({
    required this.title,
    required Widget this.body,
    super.key,
  }) : message = null,
       dismissLabel = null;
  final String title;
  final String? message;
  final Widget? body;
  final String? dismissLabel;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: '${tr(context, 'Informationen', 'Information')} · $title',
    icon: const Icon(Icons.info_outline_rounded, size: 20),
    onPressed: () => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: Theme.of(c).textTheme.titleLarge),
              const SizedBox(height: 16),
              body ?? Text(message!, style: const TextStyle(height: 1.6)),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: () => Navigator.pop(c),
                child: Text(dismissLabel ?? tr(c, 'Verstanden', 'Got it')),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class Notice extends StatelessWidget {
  const Notice(this.text, {this.warning = true, super.key});
  final String text;
  final bool warning;
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.symmetric(vertical: 8),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: (warning ? amber : mint).withValues(alpha: .08),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          warning ? Icons.info_outline_rounded : Icons.shield_outlined,
          size: 19,
          color: warning ? amber : mint,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(color: warning ? amber : mint, height: 1.4),
          ),
        ),
      ],
    ),
  );
}

class PageBody extends StatelessWidget {
  const PageBody({required this.children, this.padding = 24, super.key});
  final List<Widget> children;
  final double padding;
  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.all(padding),
      children: children,
    ),
  );
}

Widget heading(BuildContext context, String text, {Widget? action}) => Padding(
  padding: const EdgeInsets.only(top: 22, bottom: 12),
  child: Row(
    children: [
      Expanded(
        child: Text(text, style: Theme.of(context).textTheme.titleLarge),
      ),
      if (action != null) action,
    ],
  ),
);

class PasswordField extends StatefulWidget {
  const PasswordField({
    required this.controller,
    required this.label,
    this.autofocus = false,
    this.autofillHints,
    this.enabled = true,
    this.textInputAction,
    this.onSubmitted,
    super.key,
  });
  final TextEditingController controller;
  final String label;
  final bool autofocus;
  final Iterable<String>? autofillHints;
  final bool enabled;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool hidden = true;
  @override
  Widget build(BuildContext c) => TextField(
    controller: widget.controller,
    enabled: widget.enabled,
    obscureText: hidden,
    autofillHints: widget.autofillHints,
    autofocus: widget.autofocus,
    autocorrect: false,
    smartDashesType: SmartDashesType.disabled,
    smartQuotesType: SmartQuotesType.disabled,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    keyboardType: TextInputType.visiblePassword,
    textInputAction: widget.textInputAction,
    onSubmitted: widget.onSubmitted,
    decoration: InputDecoration(
      labelText: widget.label,
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: mint.withValues(alpha: .45)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: mint, width: 1.5),
      ),
      disabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: muted.withValues(alpha: .2)),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      suffixIcon: IconButton(
        tooltip: tr(
          c,
          hidden ? 'Passwort anzeigen' : 'Passwort verbergen',
          hidden ? 'Show password' : 'Hide password',
        ),
        icon: Icon(
          hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined,
        ),
        onPressed: widget.enabled
            ? () => setState(() => hidden = !hidden)
            : null,
      ),
    ),
  );
}

void toast(BuildContext c, String text) {
  ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(text)));
}

Future<void> copyText(
  BuildContext c,
  String value, {
  String? successMessage,
}) async {
  try {
    await writeClipboard(value);
  } catch (_) {
    if (c.mounted) {
      toast(
        c,
        tr(
          c,
          'Kein Zugriff auf die Zwischenablage. Markiere den Text und kopiere ihn manuell.',
          'Clipboard unavailable. Select the text and copy it manually.',
        ),
      );
    }
    return;
  }
  if (c.mounted) {
    toast(
      c,
      successMessage ??
          tr(c, 'In die Zwischenablage kopiert.', 'Copied to clipboard.'),
    );
  }
}

Future<bool> confirm(
  BuildContext c,
  String title,
  String message,
  String action,
) async =>
    await showDialog<bool>(
      context: c,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr(c, 'Abbrechen', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

Future<bool> passwordAction(
  BuildContext c, {
  required String title,
  Future<void> Function(String)? action,
  bool create = false,
  bool appAutofill = false,
  Future<void> Function(String, String)? changePassword,
  String? explanation,
  String? submitLabel,
  DateTime? Function()? lockedUntil,
}) async =>
    await showDialog<bool>(
      context: c,
      barrierDismissible: false,
      builder: (_) => _PasswordDialog(
        title: title,
        action: action,
        create: create,
        appAutofill: appAutofill,
        changePassword: changePassword,
        explanation: explanation,
        submitLabel: submitLabel,
        lockedUntil: lockedUntil,
      ),
    ) ??
    false;

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({
    required this.title,
    required this.action,
    required this.create,
    required this.appAutofill,
    this.changePassword,
    this.explanation,
    this.submitLabel,
    this.lockedUntil,
  });
  final String title;
  final Future<void> Function(String)? action;
  final bool create;
  final bool appAutofill;
  final Future<void> Function(String, String)? changePassword;
  final String? explanation;
  final String? submitLabel;
  final DateTime? Function()? lockedUntil;
  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final password = TextEditingController();
  final repeated = TextEditingController();
  final current = TextEditingController();
  bool busy = false;
  Object? error;
  Timer? timer;
  bool wasLocked = false;
  DateTime? get lockedUntil => widget.lockedUntil?.call();
  @override
  void initState() {
    super.initState();
    if (widget.lockedUntil != null) {
      wasLocked = lockedUntil != null;
      timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted &&
            (lockedUntil != null ||
                wasLocked ||
                error is WalletUnlockDelayed)) {
          setState(() {
            wasLocked = lockedUntil != null;
            if (lockedUntil == null && error is WalletUnlockDelayed) {
              error = null;
            }
          });
        }
      });
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    password.clear();
    repeated.clear();
    password.dispose();
    repeated.dispose();
    current.clear();
    current.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (busy || lockedUntil != null) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (widget.create) {
        VaultCipher.validateNewPassword(password.text);
        if (password.text != repeated.text) {
          throw const VaultException('password_mismatch');
        }
      }
      if (widget.changePassword case final change?) {
        await change(current.text, password.text);
      } else {
        await widget.action!(password.text);
      }
      if (widget.appAutofill) TextInput.finishAutofillContext(shouldSave: true);
      if (mounted) Navigator.pop(context, true);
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
      alignment: Alignment.center,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      constraints: BoxConstraints.tightFor(
        width: math.min(420, MediaQuery.sizeOf(c).width - 32),
      ),
      contentPadding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      scrollable: true,
      title: Text(widget.title),
      content: AutofillGroup(
        onDisposeAction: AutofillContextAction.cancel,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.explanation != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: Text(widget.explanation!),
              ),
            if (widget.changePassword != null) ...[
              PasswordField(
                controller: current,
                label: widget.appAutofill
                    ? tr(c, 'Aktuelles App-Passwort', 'Current app password')
                    : tr(
                        c,
                        'Aktuelles Wallet-Passwort',
                        'Current wallet password',
                      ),
                autofillHints: widget.appAutofill
                    ? const [AutofillHints.password]
                    : null,
                enabled: !busy,
                autofocus: true,
                textInputAction: TextInputAction.next,
                onSubmitted: (_) => FocusScope.of(c).nextFocus(),
              ),
              const SizedBox(height: 16),
            ],
            PasswordField(
              controller: password,
              autofillHints: widget.appAutofill
                  ? [
                      widget.create
                          ? AutofillHints.newPassword
                          : AutofillHints.password,
                    ]
                  : null,
              label: widget.changePassword == null
                  ? tr(c, 'Passwort', 'Password')
                  : widget.appAutofill
                  ? tr(c, 'Neues App-Passwort', 'New app password')
                  : tr(c, 'Neues Wallet-Passwort', 'New wallet password'),
              autofocus: widget.changePassword == null,
              enabled: !busy && lockedUntil == null,
              textInputAction: widget.create
                  ? TextInputAction.next
                  : TextInputAction.done,
              onSubmitted: (_) =>
                  widget.create ? FocusScope.of(c).nextFocus() : submit(),
            ),
            if (widget.create) ...[
              const SizedBox(height: 16),
              PasswordField(
                controller: repeated,
                autofillHints: widget.appAutofill
                    ? const [AutofillHints.newPassword]
                    : null,
                label: tr(c, 'Passwort wiederholen', 'Repeat password'),
                enabled: !busy && lockedUntil == null,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => submit(),
              ),
              const SizedBox(height: 12),
              Text(
                tr(
                  c,
                  'Ohne Passwort ist keine Wiederherstellung möglich.',
                  'Recovery is impossible without the password.',
                ),
                style: const TextStyle(color: muted),
              ),
            ],
            if (lockedUntil case final until?)
              Notice(failureText(c, WalletUnlockDelayed(until)))
            else if (error != null)
              Notice(failureText(c, error!)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(c, false),
          child: Text(tr(c, 'Abbrechen', 'Cancel')),
        ),
        FilledButton(
          onPressed: busy || lockedUntil != null ? null : submit,
          child: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: TaraActivity(size: 16),
                )
              : Text(widget.submitLabel ?? tr(c, 'Weiter', 'Continue')),
        ),
      ],
    ),
  );
}
