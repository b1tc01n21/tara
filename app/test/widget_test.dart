import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/main.dart';
import 'package:tara_mobile/home_page.dart';
import 'package:tara_mobile/ui.dart';
import 'package:tara_mobile/wallet_controller.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart'
    show MemoryVault, Offline, OfflineElectrum, account, xpub;

class _DelayedVault extends MemoryVault {
  Completer<void>? releaseWrite;
  final writing = Completer<void>();

  @override
  Future<void> save(Uint8List value) async {
    if (releaseWrite case final gate?) {
      if (!writing.isCompleted) writing.complete();
      await gate.future;
    }
    await super.save(value);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  WidgetController.hitTestWarningShouldBeFatal = true;
  if (binding is AutomatedTestWidgetsFlutterBinding) {
    binding.defaultTestTimeout = const Timeout(Duration(minutes: 1));
  }
  setUpAll(() async {
    final sdk =
        Platform.environment['FLUTTER_ROOT'] ??
        Platform.environment['TARA_FLUTTER_DIR'] ??
        "${Platform.environment['HOME']}/flutter";
    final fonts = '$sdk/bin/cache/artifacts/material_fonts';
    // Load text and icon faces for readable captures instead of test glyphs.
    for (final family in ['Roboto', 'MaterialIcons']) {
      final loader = FontLoader(family);
      final files = family == 'MaterialIcons'
          ? ['MaterialIcons-Regular.otf']
          : ['Roboto-Regular.ttf'];
      for (final name in files) {
        final font = File('$fonts/$name');
        if (await font.exists()) {
          loader.addFont(
            font.readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
          );
        }
      }
      await loader.load();
    }
  });
  Future<WalletController> pumpWallet(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double scale = 1,
    MemoryVault? store,
    GlobalKey? capture,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final controller = WalletController(
      store ?? MemoryVault(),
      transport: Offline(),
      electrumFactory: (_) => OfflineElectrum(),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: TaraApp(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  Future<MemoryVault> walletStore({int count = 1}) async {
    final store = MemoryVault();
    await store.save(
      encodeVaultJson({
        'version': 1,
        'password': false,
        'data': WalletDocument(
          preferences: const WalletPreferences(),
          records: [
            for (var i = 0; i < count; i++)
              AccountRecord(
                id: (i == 0 ? 'a' : 'b') * 32,
                privacy: AccountPrivacy.open,
                label: i == 0 ? 'Savings' : 'Everyday',
                account: account(name: i == 0 ? 'Savings' : 'Everyday'),
              ),
          ],
        ).toJson(),
      }),
    );
    return store;
  }

  Future<void> reveal(WidgetTester tester, Finder target) async {
    await tester.scrollUntilVisible(
      target,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    // ensureVisible changes the scroll offset synchronously, but its new
    // geometry is not available for hit testing until a frame has been drawn.
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(target.hitTestable(), findsOneWidget);
  }

  testWidgets(
    'settings sections stay readable and save remains last on a narrow phone',
    (tester) async {
      final capture = GlobalKey();
      final c = await pumpWallet(
        tester,
        size: const Size(320, 850),
        capture: capture,
      );
      await c.setPreferences(const WalletPreferences(language: 'de'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Einstellungen'));
      await tester.pumpAndSettle();
      Future<void> record(String name) async {
        if (!const bool.fromEnvironment('TARA_CAPTURE')) return;
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            final file = File('../.tooling/previews/$name.png');
            await file.parent.create(recursive: true);
            await file.writeAsBytes(data!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }

      await record('settings-build13-top');
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('save-settings')),
        400,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await record('settings-build13-bottom');
      expect(find.text('Einstellungen speichern'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('empty overview has no invented zero balance and no overflow', (
    tester,
  ) async {
    final capture = GlobalKey();
    await pumpWallet(tester, capture: capture);
    expect(find.text('Your bitcoin at a glance.'), findsOneWidget);
    expect(find.text('TARA Wallet'), findsOneWidget);
    expect(find.text('—'), findsNothing);
    expect(find.text('0.00000000 BTC'), findsNothing);
    expect(find.text('Add wallet'), findsOneWidget);
    expect(tester.takeException(), isNull);
    if (const bool.fromEnvironment('TARA_CAPTURE')) {
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      // Image encoding and filesystem IO need real asynchronous scheduling;
      // a widget test normally runs under a simulated clock.
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File('../.tooling/previews/overview.png');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
      expect(tester.takeException(), isNull);
    }
  });
  testWidgets('small phone and large accessibility text remain scrollable', (
    tester,
  ) async {
    await pumpWallet(tester, size: const Size(320, 568), scale: 1.5);
    expect(tester.takeException(), isNull);
    final add = find.widgetWithText(FilledButton, 'Add wallet');
    await reveal(tester, add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.text('Import wallet'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await reveal(tester, find.widgetWithText(FilledButton, 'Add wallet'));
    expect(tester.takeException(), isNull);
  });
  testWidgets('payment address is rejected with useful import help', (
    tester,
  ) async {
    await pumpWallet(tester);
    final add = find.widgetWithText(FilledButton, 'Add wallet');
    await reveal(tester, add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'Test');
    await tester.enterText(
      find.byType(TextField).at(1),
      '1BoatSLRHtKNngkdXEeobR76b53LETtpyT',
    );
    tester.testTextInput.hide();
    await tester.pump();
    final button = find.widgetWithText(FilledButton, 'Add wallet');
    await reveal(tester, button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(Notice).last);
    await tester.pumpAndSettle();
    expect(
      find.text('Import a wallet public key, not a single Bitcoin address.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('late import completion keeps the underlying wallet overview', (
    tester,
  ) async {
    final store = _DelayedVault();
    final c = await pumpWallet(tester, store: store);
    final add = find.widgetWithText(FilledButton, 'Add wallet');
    await reveal(tester, add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Saved wallet');
    await tester.enterText(
      find.byKey(const ValueKey('public-key-input')),
      xpub,
    );
    tester.testTextInput.hide();
    await tester.pump();
    await reveal(tester, add);
    store.releaseWrite = Completer<void>();
    await tester.tap(add);
    await tester.pump();
    expect(store.writing.isCompleted, isTrue);
    await tester.pageBack();
    store.releaseWrite!.complete();
    await tester.pumpAndSettle();
    expect(c.visibleRecords.single.label, 'Saved wallet');
    expect(find.byType(HomePage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('xpub import works without an address-type selector', (
    tester,
  ) async {
    final store = MemoryVault();
    final c = await pumpWallet(tester, store: store);
    final add = find.widgetWithText(FilledButton, 'Add wallet');
    await reveal(tester, add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.text('Address type'), findsNothing);
    expect(find.byType(DropdownButtonFormField<AddressKind?>), findsNothing);
    await tester.enterText(find.byType(TextField).at(0), 'Automatic account');
    await tester.enterText(find.byType(TextField).at(1), '  \n$xpub\t  ');
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('public-key-input')))
          .controller!
          .text,
      xpub,
    );
    tester.testTextInput.hide();
    await tester.pump();
    await reveal(tester, add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.text('Import wallet'), findsNothing);
    expect(c.visibleRecords, hasLength(1));
    expect(
      c.sessions.values.single.account!.keys.single.kind,
      AddressKind.automatic,
    );
    expect(store.bytes, isNotNull);
    expect(tester.takeException(), isNull);
  });
  testWidgets('source failures explain what to check or retry', (tester) async {
    await pumpWallet(tester);
    final context = tester.element(find.text('Your bitcoin at a glance.'));
    for (final (code, action) in [
      (403, 'access permissions'),
      (404, 'address in settings'),
      (500, 'select another data source'),
      (502, 'select another data source'),
      (504, 'select another data source'),
    ]) {
      final error = SourceFailure(FailureKind.http, statusCode: code);
      expect(refreshFailureText(context, error), contains(action));
      expect(refreshFailureText(context, error), isNot(contains('$code')));
    }
    expect(
      refreshFailureText(context, AllProvidersFailed([])),
      'Select at least one source.',
    );
  });

  testWidgets('native storage errors have distinct actionable messages', (
    tester,
  ) async {
    await pumpWallet(tester);
    final context = tester.element(find.text('Your bitcoin at a glance.'));
    expect(
      failureText(context, PlatformException(code: 'storage_full')),
      contains('Not enough storage space'),
    );
    expect(
      failureText(context, PlatformException(code: 'keychain_entitlement')),
      contains('Install the corrected build'),
    );
    expect(
      failureText(context, PlatformException(code: 'device_locked')),
      contains('Unlock your device'),
    );
    expect(
      failureText(
        context,
        const SourceFailure(FailureKind.http, statusCode: 429),
      ),
      contains('limiting requests (429)'),
    );
  });

  testWidgets(
    'public key paste keeps the whole key and trims outer whitespace',
    (tester) async {
      await pumpWallet(tester);
      final add = find.widgetWithText(FilledButton, 'Add wallet');
      await reveal(tester, add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('public-key-input'));
      await reveal(tester, field);
      expect(tester.widget<TextField>(field).maxLength, isNull);
      final longInput = '$xpub${'A' * 100}';
      await tester.enterText(field, longInput);
      expect(tester.widget<TextField>(field).controller!.text, longInput);
      tester.testTextInput.hide();
      await tester.pump();
      var reads = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            reads++;
            return {'text': '  \n$xpub\t  '};
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final paste = find.byTooltip('Paste');
      await reveal(tester, paste);
      expect(reads, 0);
      await tester.tap(paste);
      await tester.pumpAndSettle();
      expect(reads, 1);
      expect(tester.widget<TextField>(field).controller!.text, xpub);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'selected fiat exposes its retrieval time without a second balance',
    (tester) async {
      final c = await pumpWallet(tester, store: await walletStore());
      final retrieved = DateTime(2026, 10, 27, 9, 15, 7);
      c.quoteProvider = 'api.coinbase.com';
      c.quote = FiatQuote(
        currency: 'EUR',
        perBitcoin: 90000,
        retrievedAt: retrieved,
      );
      tester.element(find.byType(HomePage)).markNeedsBuild();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Change unit'));
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(HomePage));
      expect(
        find.byTooltip('EUR · ${stamp(context, retrieved)}'),
        findsOneWidget,
      );
      expect(stamp(context, retrieved), endsWith('09:15:07'));
      expect(find.textContaining('api.coinbase.com'), findsNothing);
      expect(find.textContaining('market timestamp'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('settings defaults enable provider fallback', (tester) async {
    final controller = await pumpWallet(tester);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    final protocol = find.byKey(const ValueKey('blockchain-protocol'));
    await reveal(tester, protocol);
    expect(controller.preferences.protocol, BlockchainProtocol.electrum);
    expect(controller.preferences.electrumUrl, ElectrumEndpoint.defaultUrl);
    expect(find.text('Blockstream · TLS'), findsWidgets);
    expect(controller.preferences.fallback, isTrue);
    expect(controller.preferences.quoteFallback, isTrue);
    // Esplora remains available, including custom URL editing.
    await tester.tap(protocol);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Esplora · HTTPS').last);
    await tester.pumpAndSettle();
    final source = find.byKey(const ValueKey('blockchain-source'));
    await reveal(tester, source);
    expect(find.text('mempool.space'), findsWidgets);
    expect(find.byKey(const ValueKey('blockchain-url')), findsNothing);
    expect(find.text('Restore default'), findsNothing);
    await tester.tap(source);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom').last);
    await tester.pumpAndSettle();
    final endpoint = find.byKey(const ValueKey('blockchain-url'));
    await reveal(tester, endpoint);
    await tester.enterText(endpoint, 'https://node.example/api');
    await tester.tap(source);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Blockstream').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('blockchain-url')), findsNothing);
    final fallback = find.byKey(const ValueKey('blockchain-fallback'));
    await tester.ensureVisible(fallback);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(fallback).value, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('quote source and fallback can be saved independently', (
    tester,
  ) async {
    final store = MemoryVault();
    final controller = await pumpWallet(tester, store: store);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Currency display'), findsNothing);
    expect(find.text('BTC → sats → EUR'), findsNothing);
    expect(find.text('API format'), findsNothing);
    final format = find.byKey(const ValueKey('quote-source'));
    await reveal(tester, format);
    await tester.tap(format);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Blockchain.com').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quote-url')), findsNothing);
    await tester.tap(format);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom').last);
    await tester.pumpAndSettle();
    final url = find.byKey(const ValueKey('quote-url'));
    await reveal(tester, url);
    await tester.enterText(url, 'https://rates.example/ticker');
    final fallback = find.byKey(const ValueKey('quote-fallback'));
    await reveal(tester, fallback);
    await tester.tap(fallback);
    await tester.pumpAndSettle();
    final save = find.widgetWithText(FilledButton, 'Save settings');
    await reveal(tester, save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(controller.preferences.quoteUrl, 'https://rates.example/ticker');
    expect(controller.preferences.quoteFormat, QuoteFormat.automatic);
    expect(controller.preferences.quoteFallback, isFalse);
    expect(controller.preferences.endpoint, BlockchainSettings.defaultUrl);
    expect(controller.preferences.fallback, isTrue);
    final stored =
        decodeVaultJson(store.bytes!)['data'] as Map<String, dynamic>;
    final restored = WalletDocument.fromJson(stored);
    expect(restored.preferences.toJson(), controller.preferences.toJson());
    expect(tester.takeException(), isNull);
  });
  testWidgets('German labels use saved locale and background preserves sync', (
    tester,
  ) async {
    final store = MemoryVault();
    await store.save(
      encodeVaultJson({
        'version': 1,
        'password': false,
        'data': WalletDocument(
          preferences: const WalletPreferences(language: 'de'),
          records: [],
        ).toJson(),
      }),
    );
    final c = await pumpWallet(tester, store: store);
    expect(find.text('Deine Bitcoin im Blick.'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(c.suspended, isFalse);
    expect(c.backgrounded, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(c.suspended, isFalse);
    expect(c.backgrounded, isFalse);
    expect(tester.takeException(), isNull);
  });
  testWidgets('cached account is visibly stale after a source failure', (
    tester,
  ) async {
    final store = MemoryVault();
    final a = account();
    await store.save(
      encodeVaultJson({
        'version': 1,
        'password': false,
        'data': WalletDocument(
          preferences: const WalletPreferences(fiat: false),
          records: [
            AccountRecord(
              id: 'a' * 32,
              privacy: AccountPrivacy.open,
              label: a.name,
              account: a,
            ),
          ],
        ).toJson(),
      }),
    );
    await pumpWallet(tester, store: store);
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('0.00012000 BTC'), findsOneWidget);
    expect(find.textContaining('Last saved balance.'), findsOneWidget);
    expect(find.textContaining('No connection. Try again.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long press on wallet title reorders and persists wallets', (
    tester,
  ) async {
    final store = await walletStore(count: 2);
    final c = await pumpWallet(tester, store: store);
    final initial = c.visibleRecords.map((r) => r.id).toList();
    final firstTitle = find.text(c.sessions[initial.first]!.account!.name);
    final secondCard = find.byKey(ValueKey('wallet-${initial.last}'));
    final start = tester.getCenter(firstTitle);
    final destination = Offset(
      start.dx,
      tester.getBottomLeft(secondCard).dy - 16,
    );
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    // Cross the insertion area through intermediate pointer events, as a
    // real drag does. One large jump can skip the list gap entirely.
    for (var step = 1; step <= 20; step++) {
      await gesture.moveTo(Offset.lerp(start, destination, step / 20)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(c.visibleRecords.map((r) => r.id), initial.reversed);
    final doc = WalletDocument.fromJson(
      decodeVaultJson(store.bytes!)['data'] as Map<String, dynamic>,
    );
    expect(doc.records.map((r) => r.id), initial.reversed);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh belongs to each wallet and pulling down refreshes all', (
    tester,
  ) async {
    final c = await pumpWallet(tester, store: await walletStore(count: 2));
    final first = 'a' * 32;
    final second = 'b' * 32;
    expect(find.byTooltip('Refresh'), findsNWidgets(2));
    // Automatic startup attempted both wallets against the offline fixture.
    expect(c.sessions[first]!.error, isNotNull);
    expect(c.sessions[second]!.error, isNotNull);
    c.sessions[first]!.error = null;
    c.sessions[second]!.error = null;
    final refreshSecond = find.byKey(ValueKey('wallet-refresh-$second'));
    await reveal(tester, refreshSecond);
    await tester.tap(refreshSecond);
    await tester.pumpAndSettle();
    expect(c.sessions[first]!.error, isNull);
    expect(c.sessions[second]!.error, isNotNull);
    await tester.drag(find.byType(ReorderableListView), const Offset(0, 600));
    await tester.pumpAndSettle();
    expect(c.sessions[first]!.error, isNotNull);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'wallet cards show a single balance with no fiat subtitle or aggregate',
    (tester) async {
      final c = await pumpWallet(tester, store: await walletStore(count: 2));
      c.quote = FiatQuote(
        currency: 'EUR',
        perBitcoin: 90000,
        retrievedAt: DateTime.now(),
      );
      for (final session in c.sessions.values) {
        session.error = null;
      }
      tester.element(find.byType(HomePage)).markNeedsBuild();
      await tester.pumpAndSettle();
      expect(find.text('0.00012000 BTC'), findsNWidgets(2));
      expect(find.text('0.00024000 BTC'), findsNothing);
      expect(find.textContaining('≈'), findsNothing);
      expect(find.text('Confirmed balance'), findsNothing);
      expect(find.byTooltip('Lock wallet'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('single wallet progress and protection fit small screens', (
    tester,
  ) async {
    final c = await pumpWallet(
      tester,
      size: const Size(320, 568),
      scale: 1.5,
      store: await walletStore(),
    );
    final session = c.sessions.values.single;
    session.account = WalletAccount(
      name: 'Savings',
      keys: session.account!.keys,
    );
    session.error = null;
    session.loading = true;
    session.progress = const SyncProgress(0, 0, 4, 5, checked: 5, total: 200);
    tester.element(find.byType(HomePage)).markNeedsBuild();
    await tester.pump();
    expect(find.text('Checking wallet addresses · 5/200'), findsOneWidget);
    expect(find.text('The first sync can take longer.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // No new password is persisted just by opening the protection dialog.
    final lock = find.byTooltip('Lock wallet');
    await tester.ensureVisible(lock);
    await tester.pump();
    await tester.tap(lock);
    // The toolbar keeps animating while this synthetic sync is active.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Protect wallet'), findsOneWidget);
    expect(find.text('Repeat password'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(c.visibleRecords.single.privacy, AccountPrivacy.open);
    expect(tester.takeException(), isNull);
    session.stop();
  });

  test('satoshi formatting retains precision and pending sign', () {
    expect(amount(1, const WalletPreferences()), '0.00000001 BTC');
    expect(
      amount(-1, const WalletPreferences(), signed: true),
      '−0.00000001 BTC',
    );
    expect(
      amount(1000, const WalletPreferences(unit: 'sats'), signed: true),
      '+1.000 sats',
    );
    expect(amount(null, const WalletPreferences()), '—');
  });
}
