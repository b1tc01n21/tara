import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import 'flexible_date.dart';
import 'localization.dart';
import 'ui.dart';

String performanceStartLabel(
  BuildContext c,
  DateTime? date, {
  String skeleton = 'yMMMMd',
}) {
  if (date == null) return tr(c, 'Beginn der Auswertung', 'Analysis start');
  final locale = platformLocale(Localizations.localeOf(c)).toString();
  // intl has no yyMd skeleton. Shorten only the year in the locale's numeric pattern.
  final pattern = skeleton == 'yyMd'
      ? DateFormat.yMd(locale).pattern!.replaceFirst(RegExp('y+'), 'yy')
      : skeleton;
  final value = DateFormat(
    pattern,
    locale,
  ).format(date.toLocal()).replaceAll(' ', '\u00a0');
  return tr(
    c,
    'Beginn der Auswertung: {date}',
    'Analysis start: {date}',
  ).replaceAll(
    '{date}',
    Directionality.of(c) == TextDirection.rtl ? '\u2068$value\u2069' : value,
  );
}

class PerformanceStartRow extends StatelessWidget {
  const PerformanceStartRow({
    super.key,
    required this.date,
    required this.calendar,
    required this.info,
  });
  final DateTime? date;
  final Widget calendar, info;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final style = Theme.of(context).textTheme.titleMedium!;
      final direction = Directionality.of(context);
      final scaler = MediaQuery.textScalerOf(context);
      const buttonWidth = 44.0;
      final space = box.maxWidth - 2 * buttonWidth - 4;
      bool fits(String label, TextStyle font) {
        final painter = TextPainter(
          text: TextSpan(text: label, style: font),
          textDirection: direction,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final width = painter.width;
        painter.dispose();
        return width.ceil() <= space;
      }

      final buttons = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final button in [calendar, info])
            SizedBox(
              width: buttonWidth,
              height: 48,
              child: Center(child: button),
            ),
        ],
      );
      final full = performanceStartLabel(context, date);
      final numeric = performanceStartLabel(context, date, skeleton: 'yMd');
      final smaller = style.copyWith(fontSize: 14);
      final compactScreen = MediaQuery.sizeOf(context).width < 600;
      // Reserve enough room for a two-digit day and month so changing dates
      // does not move the controls to a new row on a narrow phone.
      final sample = date == null
          ? full
          : performanceStartLabel(
              context,
              DateTime(2088, 12, 28),
              skeleton: compactScreen ? 'yyMd' : 'yMd',
            );
      final stacked = !fits(sample, smaller);
      var label = full;
      var font = style;
      if (!fits(full, style)) {
        final abbreviated = performanceStartLabel(
          context,
          date,
          skeleton: 'yMMMd',
        );
        label = fits(abbreviated, style) ? abbreviated : numeric;
        if (!fits(label, style)) {
          font = smaller;
          if (compactScreen && !fits(numeric, smaller)) {
            label = performanceStartLabel(context, date, skeleton: 'yyMd');
          }
        }
      }
      final text = Align(
        alignment: AlignmentDirectional.centerStart,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            style: font,
            maxLines: 1,
            softWrap: false,
            semanticsLabel: full,
          ),
        ),
      );
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: stacked
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  text,
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: buttons,
                  ),
                ],
              )
            : Row(
                children: [
                  Expanded(child: text),
                  const SizedBox(width: 4),
                  buttons,
                ],
              ),
      );
    },
  );
}

Future<DateTime?> showPerformanceDatePicker(
  BuildContext context, {
  required DateTime initialDate,
  required DateTime today,
  DateTime? firstDate,
}) {
  final first = DateUtils.dateOnly(firstDate?.toLocal() ?? DateTime(2008));
  final last = DateUtils.dateOnly(today);
  if (first.isAfter(last)) return Future.value(null);
  final initial = DateUtils.dateOnly(initialDate).clampTo(first, last);
  if (Theme.of(context).platform != TargetPlatform.iOS) {
    return showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
      initialEntryMode: DatePickerEntryMode.calendarOnly,
      calendarDelegate: const FlexibleDateDelegate(),
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          dialogTheme: Theme.of(context).dialogTheme
              .copyWith(alignment: Alignment.center),
        ),
        child: child!,
      ),
    );
  }
  return showDialog<DateTime>(
    context: context,
    builder: (_) =>
        _PerformanceDateDialog(initialDate: initial, first: first, today: last),
  );
}

class _PerformanceDateDialog extends StatefulWidget {
  const _PerformanceDateDialog({
    required this.initialDate,
    required this.first,
    required this.today,
  });
  final DateTime initialDate;
  final DateTime today;
  final DateTime first;

  @override
  State<_PerformanceDateDialog> createState() => _PerformanceDateDialogState();
}

class _PerformanceDateDialogState extends State<_PerformanceDateDialog> {
  DateTime get first => widget.first;
  late final last = DateUtils.dateOnly(widget.today);
  late DateTime selected = clamp(DateUtils.dateOnly(widget.initialDate));

  DateTime clamp(DateTime date) => date.isBefore(first)
      ? first
      : date.isAfter(last)
      ? last
      : date;

  @override
  Widget build(BuildContext context) {
    final labels = MaterialLocalizations.of(context);
    return AlertDialog(
      alignment: Alignment.center,
      insetPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 24),
      title: Text(tr(context, 'Startdatum', 'Start date')),
      contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 216,
                child: CupertinoTheme(
                  data: CupertinoThemeData(
                    brightness: Theme.of(context).brightness,
                    primaryColor: mint,
                    textTheme: CupertinoTextThemeData(
                      dateTimePickerTextStyle: TextStyle(
                        fontSize: 18,
                        fontFamily: Theme.of(context)
                            .textTheme
                            .bodyLarge
                            ?.fontFamily,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                  child: CupertinoDatePicker(
                    mode: CupertinoDatePickerMode.date,
                    initialDateTime: selected,
                    minimumDate: first,
                    maximumDate: last,
                    minimumYear: first.year,
                    maximumYear: last.year,
                    onDateTimeChanged: (date) => selected = date,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(labels.cancelButtonLabel),
        ),
        FilledButton(
          onPressed: () {
            Navigator.pop(context, selected);
          },
          child: Text(labels.okButtonLabel),
        ),
      ],
    );
  }
}

extension on DateTime {
  DateTime clampTo(DateTime first, DateTime last) => isBefore(first)
      ? first
      : isAfter(last)
      ? last
      : this;
}

// Dismissing returns null. A confirmed choice with no date restores all history.
typedef StartDateChoice = ({DateTime? date});

Future<StartDateChoice?> showWalletStartCalendar(
  BuildContext context, {
  required DateTime firstDate,
  required DateTime today,
  DateTime? selectedDate,
}) {
  final first = DateUtils.dateOnly(firstDate.toLocal());
  final last = DateUtils.dateOnly(today);
  if (first.isAfter(last)) return Future.value(null);
  final compact = MediaQuery.sizeOf(context).width < 600;
  final entry = RegionalDateEntry(
    platformLocale(Localizations.localeOf(context)).toString(),
  );
  final hints = entry.fields
      .map(
        (field) => switch (field) {
          'dd' => tr(context, 'TT', 'DD'),
          'MM' => tr(context, 'MM', 'MM'),
          _ => tr(context, 'JJJJ', 'YYYY'),
        },
      )
      .join(RegionalDateMask.separator);
  final picker = _WalletDateEntry(
    first: first,
    last: last,
    selectedDate: selectedDate?.toLocal(),
    format: entry,
    mask: hints,
  );
  if (compact) {
    return showModalBottomSheet<StartDateChoice>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
        child: picker,
      ),
    );
  }
  return showDialog<StartDateChoice>(
    context: context,
    builder: (_) => Dialog(
      alignment: Alignment.center,
      child: SizedBox(width: 432, child: picker),
    ),
  );
}

class _WalletDateEntry extends StatefulWidget {
  const _WalletDateEntry({
    required this.first,
    required this.last,
    required this.selectedDate,
    required this.format,
    required this.mask,
  });
  final DateTime first, last;
  final DateTime? selectedDate;
  final RegionalDateEntry format;
  final String mask;

  @override
  State<_WalletDateEntry> createState() => _WalletDateEntryState();
}

class _WalletDateEntryState extends State<_WalletDateEntry> {
  late final text = _DateFieldController(
    widget.mask,
    widget.selectedDate == null
        ? widget.mask
        : widget.format.formatForEditing(widget.selectedDate!),
  );
  final form = GlobalKey<FormState>();
  bool attempted = false;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  void apply() {
    setState(() => attempted = true);
    if (!form.currentState!.validate()) return;
    Navigator.pop<StartDateChoice>(context, (
      date: widget.format.parse(text.text)!,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final labels = MaterialLocalizations.of(context);
    final entry = widget.format;
    final labelsByPart = entry.fields
        .map(
          (field) => switch (field) {
            'dd' => tr(context, 'Tag', 'Day'),
            'MM' => tr(context, 'Monat', 'Month'),
            _ => tr(context, 'Jahr', 'Year'),
          },
        )
        .toList();
    String rangeDate(DateTime date) {
      final value = entry.format(date);
      return Directionality.of(context) == TextDirection.rtl
          ? '\u2066$value\u2069'
          : value;
    }

    final range =
        tr(context, 'Zeitraum: {start} - {end}', 'Date range: {start} - {end}')
            .replaceAll('{start}', rangeDate(widget.first))
            .replaceAll('{end}', rangeDate(widget.last));
    final compact = MediaQuery.sizeOf(context).width < 600;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, compact ? 0 : 20, 20, 16),
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr(context, 'Startdatum', 'Start date'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 22),
              TextFormField(
                controller: text,
                focusNode: text.focus,
                selectAllOnFocus: false,
                onTap: text.alignCaret,
                onTapAlwaysCalled: true,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                textDirection: TextDirection.ltr,
                autocorrect: false,
                enableSuggestions: false,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                inputFormatters: [
                  RegionalDateMask(
                    entry,
                    widget.mask,
                    firstDate: widget.first,
                    lastDate: widget.last,
                  ),
                ],
                decoration: InputDecoration(
                  labelText: labelsByPart.join(RegionalDateMask.separator),
                  floatingLabelBehavior: FloatingLabelBehavior.always,
                  filled: true,
                  fillColor: Color.alphaBlend(
                    Colors.white.withValues(alpha: .04),
                    panel,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: mint.withValues(alpha: .45)),
                  ),
                  errorMaxLines: 2,
                ),
                autovalidateMode: attempted
                    ? AutovalidateMode.onUserInteraction
                    : AutovalidateMode.disabled,
                validator: (value) {
                  final date = entry.parse(value ?? '');
                  if (date == null) return labels.invalidDateFormatLabel;
                  if (date.isBefore(widget.first) ||
                      date.isAfter(widget.last)) {
                    return labels.dateOutOfRangeLabel;
                  }
                  return null;
                },
                onFieldSubmitted: (_) => apply(),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(22, 4, 22, 0),
                child: Text(
                  range,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: muted),
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 4,
                runSpacing: 4,
                children: [
                  if (widget.selectedDate != null)
                    TextButton(
                      onPressed: () =>
                          Navigator.pop<StartDateChoice>(context, (date: null)),
                      child: Text(
                        tr(context, 'Startdatum löschen', 'Clear start date'),
                      ),
                    ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(labels.cancelButtonLabel),
                  ),
                  FilledButton(
                    onPressed: apply,
                    child: Text(labels.okButtonLabel),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Keeps the placeholders at the same offsets as the keyboard's editing mask.
class _DateFieldController extends TextEditingController {
  _DateFieldController(this.mask, String initialText)
    : super.fromValue(
        TextEditingValue(
          text: initialText,
          selection: const TextSelection.collapsed(offset: 0),
        ),
      ) {
    focus.addListener(notifyListeners);
  }

  final String mask;
  final focus = FocusNode();
  late final segments = RegExp(r'[^ /]+')
      .allMatches(mask)
      .map((m) => TextRange(start: m.start, end: m.end))
      .toList();

  TextRange segmentAt(int offset) =>
      segments.firstWhere((s) => offset <= s.end, orElse: () => segments.last);

  void alignCaret() {
    if (!selection.isValid ||
        !selection.isCollapsed ||
        text.length != mask.length) {
      return;
    }
    final offset = selection.extentOffset;
    final segment = text == mask && offset == mask.length
        ? segments.first
        : segmentAt(offset);
    var position = segment.start;
    while (position < offset &&
        position < segment.end &&
        text[position] != mask[position]) {
      position++;
    }
    if (position != offset) {
      selection = TextSelection.collapsed(offset: position);
    }
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (!value.composing.isCollapsed || text.length != mask.length) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final active = focus.hasFocus && selection.isValid
        ? segmentAt(selection.extentOffset)
        : null;
    final placeholder = TextStyle(color: muted.withValues(alpha: .78));
    final spans = <TextSpan>[];
    for (final run in RegExp(r'([^ /0-9]+)|[ /0-9]+').allMatches(text)) {
      TextStyle? runStyle;
      if (run[1] != null) {
        final editing =
            active != null &&
            run.start >= active.start &&
            run.start < active.end;
        runStyle = editing
            ? const TextStyle(color: Colors.transparent)
            : placeholder;
      }
      spans.add(TextSpan(text: run[0], style: runStyle));
    }
    return TextSpan(style: style, children: spans);
  }

  @override
  void dispose() {
    focus.removeListener(notifyListeners);
    focus.dispose();
    super.dispose();
  }
}
