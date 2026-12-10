import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/main.dart';
import 'package:tara_mobile/value_history_card.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart'
    show MemoryVault, Offline, OfflineElectrum, account;

import 'package:tara_mobile/wallet_controller.dart';

void main() {
  setUpAll(() async {
    final sdk =
        Platform.environment['FLUTTER_ROOT'] ??
        Platform.environment['TARA_FLUTTER_DIR'] ??
        "${Platform.environment['HOME']}/flutter";
    for (final name in ['Roboto', 'MaterialIcons']) {
      final loader = FontLoader(name);
      final file = File(
        '$sdk/bin/cache/artifacts/material_fonts/${name == 'Roboto' ? 'Roboto-Regular.ttf' : 'MaterialIcons-Regular.otf'}',
      );
      if (await file.exists()) {
        loader.addFont(file.readAsBytes().then((v) => ByteData.sublistView(v)));
      }
      await loader.load();
    }
  });
  testWidgets(
    'dual currency axes and percentage fit a small phone with large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = WalletController(
        MemoryVault(),
        transport: Offline(),
        electrumFactory: (_) => OfflineElectrum(),
      );
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: TaraApp(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      await c.setPreferences(const WalletPreferences(language: 'de'));
      final base = account().snapshot!;
      final now = DateTime.now().toUtc();
      final first = now.subtract(const Duration(days: 14));
      final snapshot = AccountSnapshot(
        tipHash: base.tipHash,
        fetchedAt: now,
        addresses: base.addresses,
        transactions: [
          BitcoinTransaction(
            txid: 'a' * 64,
            confirmed: true,
            spentOutputs: [],
            outputs: [
              TxOutput(
                sats: 12000,
                script: '',
                address: base.addresses.single.address,
              ),
            ],
            feeSats: 0,
            blockTime: first,
            blockHeight: 1,
          ),
        ],
      );
      c.historicalPrices['EUR'] = HistoricalPrices('EUR', [
        for (var i = 0; i <= 14; i++)
          PriceSample(first.add(Duration(days: i)), 50000 + i * 1500),
      ]);
      c.quote = FiatQuote(currency: 'EUR', perBitcoin: 71000, retrievedAt: now);
      await c.addAccount(account(), AccountPrivacy.open, '');
      final walletId = c.visibleRecords.single.id;
      final baseline = DateTime(now.year, now.month, now.day - 7).toUtc();
      await c.setPerformanceStart(walletId, baseline, false);
      final context = tester.element(find.byType(Scaffold).first);
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: SafeArea(
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [ValueHistoryCard(c, snapshot, walletId: walletId)],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('MAX'), findsNothing);
      expect(find.textContaining('Wertänderung bis heute'), findsNothing);
      expect(find.text('+42,00%'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('toggle-value-history')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('history-chart')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('performance-start-switch')));
      await tester.pumpAndSettle();
      expect(c.sessions[walletId]!.account!.performanceStartEnabled, isTrue);
      expect(
        find.byKey(const ValueKey('performance-start-date')),
        findsOneWidget,
      );
      expect(find.text('+42,00%'), findsNothing);
      if (const bool.fromEnvironment('TARA_CAPTURE')) {
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            final file = File('../.tooling/previews/history-build13.png');
            await file.parent.create(recursive: true);
            await file.writeAsBytes(data!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pump();
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = const Size(280, 850);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (const bool.fromEnvironment('TARA_CAPTURE')) {
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            await File('../.tooling/previews/history-build16-small.png')
                .writeAsBytes(data!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }
      // Toggling the wallet-value metric leaves the BTC and price scales.

      await tester.tap(find.byKey(const ValueKey('history-metric-0')));
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}
