import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/flexible_date.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const delegate = FlexibleDateDelegate();
  test(
    'locale order, compact input, ISO, foreign separators and digits',
    () async {
      for (final locale in [
        const Locale('de'),
        const Locale('en', 'US'),
        const Locale('en', 'GB'),
        const Locale('fr'),
        const Locale('ja'),
        const Locale('ar'),
        const Locale('hi'),
      ]) {
        final local = await GlobalMaterialLocalizations.delegate.load(locale);
        final date = DateTime(2025, 9, 1);
        expect(
          delegate.parseCompactDate(local.formatCompactDate(date), local),
          date,
          reason: '$locale',
        );
        for (final text in [
          '2025-09-01',
          '20250901',
          '2025/9/1',
          '٢٠٢٥/٩/١',
          '२०२५/९/१',
          '２０２５/９/１',
        ]) {
          expect(
            delegate.parseCompactDate(text, local),
            date,
            reason: '$locale: $text',
          );
        }
        for (final text in [
          '31.02.2025',
          '2025-02-29',
          '2025-13-01',
          '00000000',
        ]) {
          expect(
            delegate.parseCompactDate(text, local),
            isNull,
            reason: '$locale: $text',
          );
        }
      }
      final de = await GlobalMaterialLocalizations.delegate.load(
        const Locale('de'),
      );
      final us = await GlobalMaterialLocalizations.delegate.load(
        const Locale('en', 'US'),
      );
      expect(delegate.parseCompactDate('01092025', de), DateTime(2025, 9, 1));
      expect(delegate.parseCompactDate('01092025', us), DateTime(2025, 1, 9));
      expect(delegate.parseCompactDate('09/01/2025', us), DateTime(2025, 9, 1));
      expect(
        delegate.parseCompactDate('25/09/2025', us),
        DateTime(2025, 9, 25),
      );
      expect(
        delegate.parseCompactDate('02.29.2024', de),
        DateTime(2024, 2, 29),
      );
    },
  );

  test(
    'regional input has one order for display, separated and compact entry',
    () async {
      for (final (locale, display, compact) in [
        (const Locale('de', 'DE'), '03/01/2026', '03012026'),
        (const Locale('en', 'GB'), '03/01/2026', '03012026'),
        (const Locale('en', 'US'), '01/03/2026', '01032026'),
        (const Locale('ja', 'JP'), '2026/01/03', '20260103'),
      ]) {
        await GlobalMaterialLocalizations.delegate.load(locale);
        final format = RegionalDateEntry(locale.toString());
        final date = DateTime(2026, 1, 3);
        expect(format.format(date), display);
        for (final value in [
          display,
          display.replaceAll('/', ' '),
          display.replaceAll('/', ' / '),
          compact,
          '2026-01-03',
        ]) {
          expect(format.parse(value), date, reason: '$locale $value');
        }
      }
      await GlobalMaterialLocalizations.delegate.load(const Locale('ar'));
      final format = RegionalDateEntry('ar');
      expect(format.parse('٠٣ / ٠١ / ٢٠٢٦'), DateTime(2026, 1, 3));
      expect(format.parse('٣٠/٠٢/٢٠٢٤'), isNull);
    },
  );
  test(
    'backspace across a separator and native-digit paste preserve segments',
    () async {
      await GlobalMaterialLocalizations.delegate.load(const Locale('de'));
      final mask = RegionalDateMask(
        RegionalDateEntry('de'),
        'TT / MM / JJJJ',
        firstDate: DateTime(2010),
        lastDate: DateTime(2026, 12, 31),
      );
      const before = TextEditingValue(
        text: '20 / 08 / 2015',
        selection: TextSelection.collapsed(offset: 5),
      );
      const backspace = TextEditingValue(
        text: '20 /08 / 2015',
        selection: TextSelection.collapsed(offset: 4),
      );
      final deleted = mask.formatEditUpdate(before, backspace);
      expect(deleted.text, '2T / 08 / 2015');
      expect(deleted.selection.extentOffset, 1);
      final replaced = mask.formatEditUpdate(
        deleted,
        deleted.replaced(deleted.selection, '1'),
      );
      expect(replaced.text, '21 / 08 / 2015');
      const pasted = TextEditingValue(
        text: '٢٠٠٨٢٠١٥',
        selection: TextSelection.collapsed(offset: 8),
      );
      expect(
        mask.formatEditUpdate(TextEditingValue.empty, pasted).text,
        '20 / 08 / 2015',
      );
    },
  );

  test(
    'date shortcuts advance only for a valid unambiguous day or month',
    () async {
      RegionalDateMask mask(
        String locale,
        String template,
        DateTime first,
        DateTime last,
      ) => RegionalDateMask(
        RegionalDateEntry(locale),
        template,
        firstDate: first,
        lastDate: last,
      );
      TextEditingValue type(
        RegionalDateMask mask,
        String keys, [
        TextEditingValue? initial,
      ]) {
        var value =
            initial ??
            TextEditingValue(
              text: mask.template,
              selection: const TextSelection.collapsed(offset: 0),
            );
        for (final char in keys.split('')) {
          value = mask.formatEditUpdate(
            value,
            value
                .replaced(value.selection, char)
                .copyWith(
                  selection: TextSelection.collapsed(
                    offset: value.selection.start + 1,
                  ),
                ),
          );
        }
        return value;
      }

      for (final locale in [
        const Locale('de'),
        const Locale('en', 'US'),
        const Locale('ja'),
      ]) {
        await GlobalMaterialLocalizations.delegate.load(locale);
      }
      final de = mask(
        'de',
        'TT / MM / JJJJ',
        DateTime(2024),
        DateTime(2026, 12, 31),
      );
      final seven = type(de, '٧');
      expect(seven.text, '07 / MM / JJJJ');
      expect(seven.selection.extentOffset, 5);
      expect(type(de, '78').selection.extentOffset, 10);
      expect(type(de, '782025').text, '07 / 08 / 2025');
      expect(type(de, '2').text, '2T / MM / JJJJ');
      expect(type(de, '3').selection.extentOffset, 1);
      expect(type(de, '20082025').text, '20 / 08 / 2025');
      expect(type(de, '2/1/2025').text, '02 / 01 / 2025');
      expect(type(de, '00').text, '0T / MM / JJJJ');
      expect(type(de, '32').text, '3T / MM / JJJJ');
      expect(type(de, '3104').text, '31 / 0M / JJJJ');
      expect(type(de, '29022025').text, '29 / 02 / 202J');
      expect(type(de, '29022024').text, '29 / 02 / 2024');

      final limited = mask(
        'de',
        de.template,
        DateTime(2025, 3, 5),
        DateTime(2025, 3, 12),
      );
      expect(type(limited, '2').text, limited.template);
      expect(type(limited, '1').selection.extentOffset, 1);
      expect(type(limited, '13').text, '1T / MM / JJJJ');
      expect(type(limited, '1/').text, '1T / MM / JJJJ');
      expect(type(limited, '73').text, '07 / 03 / JJJJ');
      expect(type(limited, '732026').text, '07 / 03 / 202J');
      final us = mask(
        'en_US',
        'MM / DD / YYYY',
        DateTime(2024),
        DateTime(2026, 12, 31),
      );
      expect(type(us, '23').text, '02 / 03 / YYYY');
      expect(type(us, '2292024').text, '02 / 29 / 2024');
      final jp = mask(
        'ja',
        'YYYY / MM / DD',
        DateTime(2024),
        DateTime(2026, 12, 31),
      );
      expect(type(jp, '202423').text, '2024 / 02 / 03');
      expect(type(jp, '2025229').text, '2025 / 02 / 2D');
      expect(type(jp, '2024229').text, '2024 / 02 / 29');

      // Both endpoints and all valid padded dates remain reachable across a year boundary.
      final first = DateTime(2025, 12, 27);
      final last = DateTime(2026, 1, 12);
      for (final regional in [de, us, jp]) {
        final narrow = RegionalDateMask(
          regional.entry,
          regional.template,
          firstDate: first,
          lastDate: last,
        );
        for (
          var date = first;
          !date.isAfter(last);
          date = DateTime(date.year, date.month, date.day + 1)
        ) {
          final display = narrow.entry.formatForEditing(date);
          expect(
            type(
              narrow,
              display.replaceAll(RegionalDateMask.separator, ''),
            ).text,
            display,
          );
        }
      }
    },
  );

  testWidgets('calendar offers year selection and accepts compact typed date', (
    tester,
  ) async {
    DateTime? result;
    var input = false;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('de'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('de')],
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showDatePicker(
                  context: context,
                  initialDate: DateTime(2026, 10, 29),
                  firstDate: DateTime(2009, 1, 3),
                  lastDate: DateTime(2026, 10, 29),
                  initialDatePickerMode: DatePickerMode.year,
                  initialEntryMode: input
                      ? DatePickerEntryMode.input
                      : DatePickerEntryMode.calendar,
                  calendarDelegate: delegate,
                );
              },
              child: const Text('Choose'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Choose'));
    await tester.pumpAndSettle();
    expect(find.byType(YearPicker), findsOneWidget);
    await tester.tap(find.text('2025'));
    await tester.pumpAndSettle();
    expect(find.byType(YearPicker), findsNothing);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(result?.year, 2025);
    input = true;
    await tester.tap(find.text('Choose'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '01092025');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(result, DateTime(2025, 9, 1));
  });
}
