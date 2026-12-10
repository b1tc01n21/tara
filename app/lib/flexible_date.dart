import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

/// Locale order resolves ambiguous dates; explicit ISO dates are year-first.
class FlexibleDateDelegate extends GregorianCalendarDelegate {
  const FlexibleDateDelegate();

  @override
  DateTime? parseCompactDate(
    String? inputString,
    MaterialLocalizations localizations,
  ) {
    if (inputString == null) return null;
    final input = _digits(inputString.trim());
    final sample = _digits(
      localizations.formatCompactDate(DateTime(2001, 11, 22)),
    );
    final order = RegExp(r'\d+')
        .allMatches(sample)
        .map(
          (m) => switch (int.parse(m[0]!)) {
            2001 => 'y',
            11 => 'm',
            22 => 'd',
            _ => '?',
          },
        )
        .toList();
    final parts = RegExp(r'\d+').allMatches(input).map((m) => m[0]!).toList();
    List<String> values;
    List<String> fields;
    if (RegExp(r'^\d{8}$').hasMatch(input)) {
      final leading = int.parse(input.substring(0, 4));
      if (leading >= 1900 && leading <= 2100) {
        fields = ['y', 'm', 'd'];
        values = [
          input.substring(0, 4),
          input.substring(4, 6),
          input.substring(6),
        ];
      } else if (order.length == 3 && order.last == 'y') {
        fields = order;
        values = [
          input.substring(0, 2),
          input.substring(2, 4),
          input.substring(4),
        ];
      } else {
        fields = ['d', 'm', 'y'];
        values = [
          input.substring(0, 2),
          input.substring(2, 4),
          input.substring(4),
        ];
      }
    } else if (parts.length == 3 &&
        RegExp(r'^[\d\s./,\-年月日]+$').hasMatch(input)) {
      values = parts;
      fields = parts.first.length == 4
          ? ['y', 'm', 'd']
          : order.length == 3 && order.last == 'y'
          ? order
          : ['d', 'm', 'y'];
    } else {
      return super.parseCompactDate(inputString, localizations);
    }
    DateTime? parse(List<String> f) {
      final map = {for (var i = 0; i < 3; i++) f[i]: int.parse(values[i])};
      final y = map['y'], m = map['m'], d = map['d'];
      if (y == null || m == null || d == null || y < 1900 || y > 2100) {
        return null;
      }
      final result = DateTime(y, m, d);
      return result.year == y && result.month == m && result.day == d
          ? result
          : null;
    }

    final result = parse(fields);
    // Accept unambiguous foreign day/month order, but never silently repair an invalid date.
    if (result != null || fields.first == 'y') return result;
    return parse(fields.first == 'm' ? ['d', 'm', 'y'] : ['m', 'd', 'y']);
  }
}

String _digits(String value) => String.fromCharCodes(
  value.runes.map((rune) {
    for (final zero in [
      0x660,
      0x6f0,
      0x966,
      0x9e6,
      0xa66,
      0xae6,
      0xb66,
      0xbe6,
      0xc66,
      0xce6,
      0xd66,
      0xe50,
      0xed0,
      0xff10,
    ]) {
      if (rune >= zero && rune <= zero + 9) return 48 + rune - zero;
    }
    return rune;
  }),
);

/// The hint, displayed dates and parser use the same regional field order.
class RegionalDateEntry {
  RegionalDateEntry(String locale)
    : fields = [
        for (final part in RegExp('y+|[ML]+|d+').allMatches(
          DateFormat.yMd(locale).pattern!
              .replaceAll(RegExp("'(?:[^']|'')*'"), ''),
        ))
          switch (part[0]![0]) {
            'y' => 'yyyy',
            'd' => 'dd',
            _ => 'MM',
          },
      ],
      _locale = locale;

  final List<String> fields;
  final String _locale;

  String format(DateTime date) =>
      DateFormat(fields.join('/'), _locale).format(date);

  String formatForEditing(DateTime date) =>
      DateFormat(fields.join(RegionalDateMask.separator), 'en').format(date);

  /// Parts of a pasted date in display order, retaining invalid days for validation.
  List<String>? splitInput(String input) {
    final text = _digits(input)
        .replaceAll(RegExp(r'[\u061c\u200e\u200f\u2066-\u2069]'), '')
        .trim();
    // An explicitly year-first ISO date is unambiguous in every region.
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) {
      final iso = text.split('-');
      return [
        for (final field in fields)
          iso[const ['yyyy', 'MM', 'dd'].indexOf(field)],
      ];
    }
    final List<String> parts;
    if (RegExp(r'^\d{8}$').hasMatch(text)) {
      var index = 0;
      parts = [];
      for (final field in fields) {
        final end = index + field.length;
        parts.add(text.substring(index, end));
        index = end;
      }
    } else {
      parts = text.split(RegExp(r'\s*[./-]\s*|\s+'));
    }
    if (parts.length != fields.length) return null;
    return parts;
  }

  DateTime? parse(String input) {
    final parts = splitInput(input);
    if (parts == null) return null;
    for (var i = 0; i < fields.length; i++) {
      final allowed = fields[i] == 'yyyy'
          ? RegExp(r'^\d{4}$')
          : RegExp(r'^\d{1,2}$');
      if (!allowed.hasMatch(parts[i])) return null;
    }
    return DateFormat(fields.join('/'), 'en').tryParseStrict(parts.join('/'));
  }
}

/// Three fixed segments share one native editing connection so that rapid
/// typing and mobile keyboards never lose a digit to a change of focus.
class RegionalDateMask extends TextInputFormatter {
  RegionalDateMask(
    this.entry,
    this.template, {
    required this.firstDate,
    required this.lastDate,
  });
  static const separator = ' / ';
  final RegionalDateEntry entry;
  final String template;
  final DateTime firstDate, lastDate;
  late final _segments = RegExp(r'[^ /]+')
      .allMatches(template)
      .map((m) => TextRange(start: m.start, end: m.end))
      .toList();

  // Only digits up to the caret constrain the field being edited. Later
  // digits in that field may still belong to the value being overwritten.
  bool _canComplete(List<String> cells, int segment, String prefix) {
    final parts = cells.join().split(separator);
    parts[segment] = prefix.padRight(entry.fields[segment].length, '?');
    List<int> matching(String field, int min, int max) {
      final mask = parts[entry.fields.indexOf(field)];
      final pattern = RegExp(mask.replaceAll(RegExp(r'[^0-9]'), '.'));
      return [
        for (var n = min; n <= max; n++)
          if (pattern.hasMatch(n.toString().padLeft(mask.length, '0'))) n,
      ];
    }

    final days = matching('dd', 1, 31);
    final months = matching('MM', 1, 12);
    for (final year in matching('yyyy', firstDate.year, lastDate.year)) {
      for (final month in months) {
        if ((year == firstDate.year && month < firstDate.month) ||
            (year == lastDate.year && month > lastDate.month)) {
          continue;
        }
        final firstDay = year == firstDate.year && month == firstDate.month
            ? firstDate.day
            : 1;
        final lastDay = year == lastDate.year && month == lastDate.month
            ? lastDate.day
            : DateUtils.getDaysInMonth(year, month);
        if (days.any((day) => day >= firstDay && day <= lastDay)) return true;
      }
    }
    return false;
  }

  // Recover the replaced range before formatting so edits in one segment do
  // not shift the digits of the following segment.
  TextRange _changedRange(TextEditingValue old, TextEditingValue next) {
    final selection = old.selection;
    if (selection.isValid && selection.end <= old.text.length) {
      final left = old.text.substring(0, selection.start);
      final right = old.text.substring(selection.end);
      if (next.text.length >= left.length + right.length &&
          next.text.startsWith(left) &&
          next.text.endsWith(right)) {
        return selection;
      }
    }
    final removed = old.text.length - next.text.length;
    final cursor = next.selection.extentOffset;
    if (removed > 0 &&
        cursor >= 0 &&
        cursor + removed <= old.text.length &&
        old.text.replaceRange(cursor, cursor + removed, '') == next.text) {
      return TextRange(start: cursor, end: cursor + removed);
    }
    return TextRange(start: 0, end: old.text.length);
  }

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (!newValue.composing.isCollapsed) return newValue;
    if (!oldValue.composing.isCollapsed) {
      oldValue = TextEditingValue.empty;
    } else if (newValue.text == oldValue.text) {
      return newValue;
    }
    if (newValue.text.isEmpty) {
      return TextEditingValue(
        text: template,
        selection: const TextSelection.collapsed(offset: 0),
      );
    }
    final range = _changedRange(oldValue, newValue);
    final input = _digits(
      newValue.text.substring(
        range.start,
        newValue.text.length - (oldValue.text.length - range.end),
      ),
    );
    final cells =
        (oldValue.text.length == template.length ? oldValue.text : template)
            .split('');
    bool isSlot(int i) => template[i] != ' ' && template[i] != '/';
    var cursor = range.start;
    final fullDate = entry.splitInput(input);
    if (fullDate != null &&
        fullDate.every((p) => RegExp(r'^\d+$').hasMatch(p))) {
      final segments = <String>[];
      for (var i = 0; i < fullDate.length; i++) {
        final width = entry.fields[i].length;
        if (fullDate[i].length > width) return oldValue;
        final hint = template.split(separator)[i];
        segments.add(
          width == 2
              ? fullDate[i].padLeft(2, '0')
              : fullDate[i] + hint.substring(fullDate[i].length),
        );
      }
      final display = segments.join(separator);
      return TextEditingValue(
        text: display,
        selection: TextSelection.collapsed(offset: display.length),
      );
    }
    // Accept a complete replacement from an IME or undo, including a partial mask.
    if (range.start == 0 &&
        range.end == oldValue.text.length &&
        input.length == template.length &&
        List.generate(
          template.length,
          (i) =>
              input[i] == template[i] ||
              (isSlot(i) && RegExp('[0-9]').hasMatch(input[i])),
        ).every((v) => v)) {
      return newValue.copyWith(text: input);
    }
    if (!RegExp(r'^[0-9 ./-]*$').hasMatch(input)) return oldValue;
    var erasedSlot = false;
    for (var i = range.start; i < range.end; i++) {
      if (isSlot(i)) {
        cells[i] = template[i];
        erasedSlot = true;
      }
    }
    if (input.isEmpty && !erasedSlot && oldValue.selection.isCollapsed) {
      final backwards = range.start < oldValue.selection.extentOffset;
      var i = backwards ? range.start - 1 : range.end;
      while (i >= 0 && i < cells.length && !isSlot(i)) {
        i += backwards ? -1 : 1;
      }
      if (i >= 0 && i < cells.length) {
        cells[i] = template[i];
        cursor = i;
      }
    }
    for (final char in input.split('')) {
      if (RegExp('[0-9]').hasMatch(char)) {
        while (cursor < cells.length && !isSlot(cursor)) {
          cursor++;
        }
        if (cursor >= cells.length) return oldValue;
        final segment = _segments.indexWhere((s) => cursor < s.end);
        final field = _segments[segment];
        final prefix = cells.getRange(field.start, cursor).join() + char;
        if (_canComplete(cells, segment, prefix)) {
          cells[cursor++] = char;
        } else if (cursor == field.start &&
            field.end - field.start == 2 &&
            _canComplete(cells, segment, '0$char')) {
          cells[cursor++] = '0';
          cells[cursor++] = char;
        } else {
          return oldValue;
        }
        while (cursor < cells.length && !isSlot(cursor)) {
          cursor++;
        }
      } else if (cursor > 0 && cursor < cells.length && isSlot(cursor - 1)) {
        // A manually typed separator also accepts a one-digit day or month.
        final segment = _segments.indexWhere((s) => cursor <= s.end);
        final field = _segments[segment];
        if (field.end - field.start != 2 ||
            cursor != field.start + 1 ||
            !_canComplete(cells, segment, '0${cells[field.start]}')) {
          return oldValue;
        }
        cells[field.end - 1] = cells[field.start];
        cells[field.start] = '0';
        cursor = field.end;
        while (cursor < cells.length && !isSlot(cursor)) {
          cursor++;
        }
      }
    }
    final display = cells.join();
    return TextEditingValue(
      text: display,
      selection: TextSelection.collapsed(offset: cursor),
    );
  }
}
