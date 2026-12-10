import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/performance_date_picker.dart';

void main() {
  setUpAll(() async {
    final sdk =
        Platform.environment['FLUTTER_ROOT'] ??
        Platform.environment['TARA_FLUTTER_DIR'] ??
        (throw StateError('Flutter SDK path unavailable for font loading.'));
    final loader = FontLoader('Roboto');
    loader.addFont(
      File('$sdk/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf')
          .readAsBytes()
          .then((b) => ByteData.sublistView(b)),
    );
    await loader.load();
  });
  testWidgets('title, empty field and range follow the regional day order', (
    tester,
  ) async {
    for (final (locale, start, hint, range) in [
      (
        const Locale('de', 'DE'),
        'Beginn der Auswertung: 3.\u00a0Januar\u00a02026',
        'TT MM JJJJ',
        'Zeitraum: 23/02/2024 - 07/03/2026',
      ),
      (
        const Locale('en', 'US'),
        'Analysis start: January\u00a03,\u00a02026',
        'MM DD YYYY',
        'Date range: 02/23/2024 - 03/07/2026',
      ),
      (
        const Locale('en', 'GB'),
        'Analysis start: 3\u00a0January\u00a02026',
        'DD MM YYYY',
        'Date range: 23/02/2024 - 07/03/2026',
      ),
      (
        const Locale('fr'),
        'Début de l’analyse : 3\u00a0janvier\u00a02026',
        'JJ MM AAAA',
        'Période : 23/02/2024 - 07/03/2026',
      ),
      (
        const Locale('ja'),
        '分析開始日：2026年1月3日',
        'YYYY MM DD',
        '期間：2024/02/23 - 2026/03/07',
      ),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: [locale],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (c) => Scaffold(
              body: Column(
                children: [
                  Text(performanceStartLabel(c, DateTime(2026, 1, 3))),
                  TextButton(
                    onPressed: () => showWalletStartCalendar(
                      c,
                      firstDate: DateTime(2024, 2, 23),
                      today: DateTime(2026, 3, 7),
                    ),
                    child: const Text('Open'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(start), findsOneWidget);
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final input = tester.widget<TextField>(find.byType(TextField));
      final controller = input.controller!;
      final template = hint.replaceAll(' ', ' / ');
      expect(controller.text, template);
      expect(find.text(range), findsOneWidget);
      final render = tester
          .state<EditableTextState>(find.byType(EditableText))
          .renderEditable;
      Color? colorAt(int offset) => render.text!
          .getSpanForPosition(TextPosition(offset: offset))!
          .style
          ?.color;
      final hintColor = colorAt(0);
      expect(hintColor, isNotNull);
      expect(hintColor, isNot(Colors.transparent));
      final segments = RegExp(r'[^ /]+').allMatches(template).toList();
      Future<void> tapSegment(int index) async {
        final caret = render.getLocalRectForCaret(
          TextPosition(offset: segments[index].start + 1),
        );
        await tester.tapAt(render.localToGlobal(caret.center));
        await tester.pumpAndSettle();
        expect(controller.selection.extentOffset, segments[index].start);
        for (var i = 0; i < segments.length; i++) {
          expect(
            colorAt(segments[i].start),
            i == index ? Colors.transparent : hintColor,
          );
        }
      }

      await tapSegment(1);
      await tapSegment(2);
      await tapSegment(0);
      final values = hint
          .split(' ')
          .map(
            (part) => part.length == 4
                ? '2025'
                : part == 'MM'
                ? '08'
                : '20',
          )
          .toList();
      Future<void> typeDigits(String digits) async {
        for (final digit in digits.split('')) {
          final value = controller.value;
          tester.testTextInput.updateEditingValue(
            value
                .replaced(value.selection, digit)
                .copyWith(
                  selection: TextSelection.collapsed(
                    offset: value.selection.start + 1,
                  ),
                ),
          );
          await tester.pump();
        }
      }

      await typeDigits(values.first);
      expect(colorAt(segments[1].start), Colors.transparent);
      expect(colorAt(segments[2].start), hintColor);
      await typeDigits(values[1]);
      expect(colorAt(segments[2].start), Colors.transparent);
      await typeDigits(values[2]);
      expect(controller.text, values.join(' / '));
      // Replacing the month preserves both neighboring segments.
      final month = controller.text.indexOf('08');
      controller.selection = TextSelection(
        baseOffset: month,
        extentOffset: month + 2,
      );
      await typeDigits('11');
      expect(controller.text, values.join(' / ').replaceFirst('08', '11'));
      await tester.enterText(find.byType(TextField), '2024-02-29');
      expect(
        controller.text,
        hint
            .split(' ')
            .map(
              (p) => p.length == 4
                  ? '2024'
                  : p == 'MM'
                  ? '02'
                  : '29',
            )
            .join(' / '),
      );
      Navigator.of(tester.element(find.byType(TextField))).pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets(
    'start label fits the card at phone widths with both actions reachable',
    (tester) async {
      const calendarKey = ValueKey('edit');
      const infoKey = ValueKey('info');
      for (final locale in [
        const Locale('de'),
        const Locale('en', 'US'),
        const Locale('ar'),
      ]) {
        for (final width in [320.0, 375.0, 390.0, 430.0, 900.0]) {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 760);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          await tester.pumpWidget(
            MaterialApp(
              locale: locale,
              supportedLocales: [locale],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              theme: ThemeData(fontFamily: 'Roboto'),
              home: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 42),
                  child: PerformanceStartRow(
                    date: DateTime(2026, 9, 28),
                    calendar: IconButton(
                      key: calendarKey,
                      icon: const Icon(Icons.calendar_today),
                      onPressed: () {},
                    ),
                    info: IconButton(
                      key: infoKey,
                      icon: const Icon(Icons.info_outline),
                      onPressed: () {},
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final text = tester.widget<Text>(find.byType(Text));
          expect(text.maxLines, 1);
          expect(text.softWrap, false);
          final year = locale.languageCode == 'ar' ? '٢٠٢٦' : '2026';
          expect(text.semanticsLabel, contains(year));
          if (width >= 430) expect(text.data, contains(year));
          if (width == 320 && locale.languageCode == 'de') {
            expect(text.data, 'Beginn der Auswertung: 28.9.26');
          }
          if (!text.data!.contains(year)) {
            final shortDate = switch (locale.languageCode) {
              'ar' => '٢٨/٩/٢٦',
              'en' => '9/28/26',
              _ => '28.9.26',
            };
            expect(
              text.data!.replaceAll(RegExp(r'[\u200e\u200f]'), ''),
              contains(shortDate),
            );
          }
          if (width == 900) expect(text.data, text.semanticsLabel);
          final bounds = tester.getRect(find.byType(PerformanceStartRow));
          final label = tester.getRect(find.byType(Text));
          expect(label.left, greaterThanOrEqualTo(bounds.left - 0.1));
          expect(label.right, lessThanOrEqualTo(bounds.right + 0.1));
          for (final key in [calendarKey, infoKey]) {
            final button = tester.getRect(find.byKey(key));
            expect(label.overlaps(button), isFalse);
            expect(button.width, greaterThanOrEqualTo(40));
          }
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  for (final width in [340.0, 900.0]) {
    testWidgets(
      'segmented date validates, saves, cancels and clears at width $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        StartDateChoice? result;
        DateTime? saved = DateTime(2025, 8, 20);
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('de'),
            supportedLocales: const [Locale('de')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Builder(
              builder: (c) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    result = await showWalletStartCalendar(
                      c,
                      firstDate: DateTime(2024, 2, 23),
                      today: DateTime(2026, 3, 7),
                      selectedDate: saved,
                    );
                    if (result != null) saved = result!.date;
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        Future<void> tap(String label) async {
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }

        final field = find.byType(TextField).first;
        await tap('Open');
        expect(field, findsOneWidget);
        expect(find.byType(TextField), findsOneWidget);
        final input = tester.widget<TextField>(field);
        expect(input.decoration!.filled, isTrue);
        expect(
          input.decoration!.enabledBorder!.borderSide.style,
          BorderStyle.solid,
        );
        expect(find.byType(Divider), findsNothing);
        expect(input.controller!.text, '20 / 08 / 2025');
        expect(find.text('Zeitraum: 23/02/2024 - 07/03/2026'), findsOneWidget);
        expect(input.keyboardType, TextInputType.number);
        final labels = MaterialLocalizations.of(tester.element(field));
        final picker = find
            .ancestor(of: field, matching: find.byType(SingleChildScrollView))
            .first;
        final initialSize = tester.getSize(picker);
        for (final invalid in [
          '',
          '01 / 02 / 20',
          '31022024',
          '29 / 02 / 2025',
          '12 / 13 / 2025',
          '22 / 02 / 2024',
          '08 / 03 / 2026',
        ]) {
          await tester.enterText(field, invalid);
          await tap('OK');
          expect(field, findsOneWidget, reason: invalid);
          expect(result, isNull);
          final range = find.text('Zeitraum: 23/02/2024 - 07/03/2026');
          final error = find.text(
            invalid == '22 / 02 / 2024' || invalid == '08 / 03 / 2026'
                ? labels.dateOutOfRangeLabel
                : labels.invalidDateFormatLabel,
          );
          expect(range, findsOneWidget);
          expect(error, findsOneWidget);
          expect(
            tester.getBottomLeft(error).dy,
            lessThanOrEqualTo(tester.getTopLeft(range).dy),
          );
        }
        expect(find.textContaining(labels.dateOutOfRangeLabel), findsOneWidget);
        await tester.enterText(field, '29022024');
        await tester.pumpAndSettle();
        expect(tester.getSize(picker), initialSize);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(result?.date, DateTime(2024, 2, 29));
        await tap('Open');
        expect(
          tester.widget<TextField>(field).controller!.text,
          '29 / 02 / 2024',
        );
        await tester.enterText(field, '7.3.2026');
        await tap('OK');
        expect(result?.date, DateTime(2026, 3, 7));
        await tap('Open');
        await tester.enterText(field, '23/02/2024');
        await tap('Abbrechen');
        expect(result, isNull);
        await tap('Open');
        expect(
          tester.widget<TextField>(field).controller!.text,
          '07 / 03 / 2026',
        );
        await tap('Startdatum löschen');
        expect(result, isNotNull);
        expect(result!.date, isNull);
        await tap('Open');
        expect(
          tester.widget<TextField>(field).controller!.text,
          'TT / MM / JJJJ',
        );
        expect(find.text('Startdatum löschen'), findsNothing);
        await tap('Abbrechen');
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final platform in [TargetPlatform.macOS, TargetPlatform.iOS]) {
    testWidgets(
      'wallet start picker on ${platform.name} clamps legacy dates to the wallet day',
      (tester) async {
        final first = DateTime(2025, 4, 17, 14);
        final day = DateTime(2025, 4, 17);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: Builder(
              builder: (c) => Scaffold(
                body: TextButton(
                  onPressed: () => showPerformanceDatePicker(
                    c,
                    firstDate: first,
                    initialDate: DateTime(2020),
                    today: DateTime(2026, 12, 4),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        if (platform == TargetPlatform.iOS) {
          final picker = tester.widget<CupertinoDatePicker>(
            find.byType(CupertinoDatePicker),
          );
          expect(picker.minimumDate, day);
          expect(picker.initialDateTime, day);
        } else {
          final picker = tester.widget<CalendarDatePicker>(
            find.byType(CalendarDatePicker),
          );
          expect(picker.firstDate, day);
          expect(picker.initialDate, day);
        }
      },
    );
  }
  testWidgets(
    'iPhone wheels accept a date by scrolling, with 2008 lower bound',
    (tester) async {
      tester.view.physicalSize = const Size(320, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      DateTime? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          locale: const Locale('de'),
          supportedLocales: const [Locale('de')],
          localizationsDelegates: [
            ...GlobalMaterialLocalizations.delegates,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showPerformanceDatePicker(
                    context,
                    initialDate: DateTime(2024, 2, 29),
                    today: DateTime(2026, 10, 29),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final picker = tester.widget<CupertinoDatePicker>(
        find.byType(CupertinoDatePicker),
      );
      expect(picker.minimumYear, 2008);
      expect(picker.maximumDate, DateTime(2026, 10, 29));
      expect(find.byType(DropdownButtonFormField<int>), findsNothing);
      await tester.drag(
        find.byType(CupertinoPicker).first,
        const Offset(0, 64),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(result, isNotNull);
      expect(result, isNot(DateTime(2024, 2, 29)));
      expect(result!.isBefore(DateTime(2008)), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'date dialog stays centered, has no manual input and cancels without saving',
    (tester) async {
      DateTime? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          locale: const Locale('de'),
          supportedLocales: const [Locale('de')],
          localizationsDelegates: [
            ...GlobalMaterialLocalizations.delegates,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showPerformanceDatePicker(
                    context,
                    initialDate: DateTime(2026, 10, 29),
                    today: DateTime(2026, 10, 29),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Datum eingeben'), findsNothing);
      expect(find.byType(TextFormField), findsNothing);
      expect(
        tester.widget<AlertDialog>(find.byType(AlertDialog)).alignment,
        Alignment.center,
      );
      await tester.tap(find.text('Abbrechen'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      expect(tester.takeException(), isNull);
    },
  );
}
