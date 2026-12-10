import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/device_vault.dart';
import 'package:tara_mobile/localization.dart';
import 'package:tara_mobile/ui.dart';
import 'package:tara_mobile/translations.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart' show MemoryVault, Offline, account, start;

class RecordingQuotes implements ReadTransport {
  final calls = <Uri>[];
  @override
  Future<String> get(Uri uri, {Cancellation? cancellation}) async {
    cancellation?.check();
    calls.add(uri);
    if (uri.host != 'rates.example') {
      throw StateError(
        'Changing quote preferences must not fetch blockchain data',
      );
    }
    return jsonEncode({
      'EUR': {'last': 90000},
    });
  }
}

class Biometrics extends MemoryVault implements BiometricVault {
  final keys = <String, Uint8List>{};
  bool authorized = true;
  bool failAvailability = false;
  int loadCalls = 0;
  Completer<Uint8List?>? delayed;
  @override
  Future<bool> biometricAvailable() async {
    if (failAvailability) {
      throw StateError('Authentication service unavailable');
    }
    return true;
  }

  @override
  Future<bool> biometricHas(String id) async => keys.containsKey(id);
  @override
  Future<void> biometricSave(String id, Uint8List key) async {
    keys[id] = Uint8List.fromList(key);
  }

  @override
  Future<Uint8List?> biometricLoad(String id) async {
    loadCalls++;
    if (delayed != null) return delayed!.future;
    return authorized && keys[id] != null
        ? Uint8List.fromList(keys[id]!)
        : null;
  }

  @override
  Future<void> biometricRemove(String id) async {
    final key = keys.remove(id);
    key?.fillRange(0, key.length, 0);
  }
}

void main() {
  test(
    'all bundled catalogs have the same entries and keep named placeholders',
    () {
      final reference = translations['es']!.keys.toSet();
      final placeholders = RegExp(r'\{[a-z]+\}');
      for (final language in walletLanguages.keys.where(
        (v) => v != 'de' && v != 'en',
      )) {
        final entries = translations[language]!;
        expect(entries.keys.toSet(), reference, reason: language);
        for (final entry in entries.entries) {
          expect(
            entry.value.trim(),
            isNotEmpty,
            reason: '$language ${entry.key}',
          );
          final expected = placeholders
              .allMatches(entry.key)
              .map((m) => m[0]!)
              .toSet();
          final actual = placeholders
              .allMatches(entry.value)
              .map((m) => m[0]!)
              .toSet();
          expect(actual, expected, reason: '$language ${entry.key}');
        }
      }
    },
  );

  test(
    'a failed biometric probe preserves password access to the app',
    () async {
      final store = Biometrics();
      final original = await start(store);
      addTearDown(original.dispose);
      await original.addAccount(account(), AccountPrivacy.open, '');
      await original.changeAppPassword('x');
      store.failAvailability = true;
      final reopened = await start(store);
      addTearDown(reopened.dispose);
      expect(reopened.storageError, isNull);
      expect(reopened.appLocked, isTrue);
      expect(reopened.biometricsAvailable, isFalse);
      await reopened.unlockApp('x');
      expect(reopened.appLocked, isFalse);
      expect(reopened.visibleRecords.single.label, 'Test account');
      await reopened.changeAppPassword(null, currentPassword: 'x');
      final withoutPassword = await start(store);
      addTearDown(withoutPassword.dispose);
      expect(withoutPassword.storageError, isNull);
      expect(withoutPassword.hasAppPassword, isFalse);
      expect(withoutPassword.visibleRecords, hasLength(1));
    },
  );
  testWidgets(
    'wallet cooldown disables submission and expires without reopening',
    (tester) async {
      DateTime? until = DateTime.now().add(const Duration(minutes: 5));
      var submissions = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: TextButton(
                onPressed: () => passwordAction(
                  c,
                  title: 'Unlock wallet',
                  lockedUntil: () => until,
                  action: (_) async {
                    submissions++;
                  },
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final button = find.widgetWithText(FilledButton, 'Continue');
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      expect(find.textContaining('Too many attempts.'), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
      until = null;
      await tester.pump(const Duration(seconds: 1));
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      expect(find.textContaining('Too many attempts.'), findsNothing);
      await tester.enterText(find.byType(TextField), 'test');
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(submissions, 1);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'last activity selects useful relative units and handles pending',
    (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('de'),
          supportedLocales: const [Locale('de')],
          localizationsDelegates: const [
            WalletMaterialDelegate(),
            WalletCupertinoDelegate(),
            WalletWidgetsDelegate(),
          ],
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final now = DateTime.utc(2026, 10, 27, 12);
      for (final entry in <Duration, String>{
        const Duration(seconds: -30): 'gerade eben',
        const Duration(seconds: 30): 'gerade eben',
        const Duration(minutes: 1): 'vor 1 Minute',
        const Duration(minutes: 5): 'vor 5 Minuten',
        const Duration(hours: 1): 'vor 1 Stunde',
        const Duration(hours: 3): 'vor 3 Stunden',
        const Duration(days: 1): 'vor 1 Tag',
        const Duration(days: 3): 'vor 3 Tagen',
        const Duration(days: 7): 'vor 1 Woche',
        const Duration(days: 21): 'vor 3 Wochen',
        const Duration(days: 30): 'vor 1 Monat',
        const Duration(days: 90): 'vor 3 Monaten',
        const Duration(days: 365): 'vor 1 Jahr',
        const Duration(days: 1095): 'vor 3 Jahren',
      }.entries) {
        expect(
          relativeAge(context, now.subtract(entry.key), now: now),
          entry.value,
        );
      }
      BitcoinTransaction transaction(int id, {DateTime? time}) =>
          BitcoinTransaction(
            txid: '$id' * 64,
            confirmed: time != null,
            blockHeight: time == null ? null : 1,
            blockTime: time,
            feeSats: 0,
            spentOutputs: [],
            outputs: [],
          );
      AccountSnapshot snapshot(List<BitcoinTransaction> txs) => AccountSnapshot(
        tipHash: 'a' * 64,
        fetchedAt: now,
        addresses: [],
        transactions: txs,
      );
      expect(
        lastTransactionText(context, snapshot([]), now: now),
        'Noch keine Transaktionen.',
      );
      final latest = transaction(
        1,
        time: now.subtract(const Duration(days: 21)),
      );
      final old = transaction(2, time: now.subtract(const Duration(days: 800)));
      final periodStart = now.subtract(const Duration(days: 20));
      final dateLabel = MaterialLocalizations.of(context)
          .formatCompactDate(periodStart.toLocal());
      expect(
        lastTransactionText(
          context,
          snapshot([old, latest]),
          now: now,
          since: periodStart,
        ),
        'Keine Transaktionen seit $dateLabel.',
      );
      expect(
        lastTransactionText(
          context,
          snapshot([old, latest]),
          now: now,
          since: latest.blockTime,
        ),
        'Letzte Transaktion vor 3 Wochen',
      );
      expect(
        lastTransactionText(
          context,
          snapshot([old, transaction(3)]),
          now: now,
          since: periodStart,
        ),
        'Letzte Transaktion · Ausstehend',
      );
      expect(
        lastTransactionText(context, snapshot([old, latest]), now: now),
        'Letzte Transaktion vor 3 Wochen',
      );
      expect(
        lastTransactionText(
          context,
          snapshot([old, latest, transaction(3)]),
          now: now,
        ),
        'Letzte Transaktion · Ausstehend',
      );
    },
  );

  testWidgets('completed activity uses the space reserved for sync status', (
    tester,
  ) async {
    final snapshot = account().snapshot!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 280,
            child: Column(
              children: [
                WalletActivityStatus(snapshot),
                WalletSyncIndicator(
                  progress: const SyncProgress(
                    0,
                    0,
                    0,
                    0,
                    checked: 5,
                    total: 201,
                  ),
                  firstSync: false,
                  fetchedAt: snapshot.fetchedAt,
                  onCancel: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    expect(
      tester.getSize(find.byType(WalletActivityStatus)).height,
      tester.getSize(find.byType(WalletSyncIndicator)).height,
    );
    expect(tester.takeException(), isNull);
  });

  test('face authentication unlocks only the app, wallet still requires its password', () async {
    final store = Biometrics();
    final c = await start(store);
    addTearDown(c.dispose);
    await c.addAccount(account(), AccountPrivacy.locked, '1');
    final id = c.visibleRecords.single.id;
    await expectLater(
      c.setBiometrics(id, true),
      throwsA(isA<VaultException>()),
    );
    // Simulate enrollment from an older app version. It must be revoked.
    store.keys[id] = c.sessions[id]!.box!.biometricUnlockKey();
    await c.changeAppPassword('2');
    await c.setBiometrics('app', true);
    c.lock();
    store.authorized = false;
    expect(await c.unlockWithBiometrics('app'), isFalse);
    expect(c.appLocked, isTrue);
    store.authorized = true;
    expect(await c.unlockWithBiometrics('app'), isTrue);
    expect(c.sessions[id]!.account, isNull);
    expect(store.keys.containsKey(id), isFalse);
    store.authorized = false;
    expect(await c.unlockWithBiometrics(id), isFalse);
    expect(c.sessions[id]!.account, isNull);
    store.authorized = true;
    expect(await c.unlockWithBiometrics(id), isFalse);
    await c.unlockAccount('1', id: id);
    expect(c.sessions[id]!.account!.snapshot!.confirmedSats, 12000);
    await c.changeAppPassword(null, currentPassword: '2');
    expect(store.keys.containsKey('app'), isFalse);
    await c.removeAccount(id);
    expect(store.keys.containsKey(id), isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('locking the app cancels a pending biometric unlock', () async {
    final store = Biometrics();
    final c = await start(store);
    addTearDown(c.dispose);
    await c.addAccount(account(), AccountPrivacy.locked, '1');
    await c.changeAppPassword('2');
    await c.setBiometrics('app', true);
    c.lock();
    store.delayed = Completer<Uint8List?>();
    final unlocking = c.unlockWithBiometrics('app');
    c.lock();
    store.delayed!.complete(Uint8List.fromList(store.keys['app']!));
    await expectLater(unlocking, throwsA(isA<VaultException>()));
    expect(c.appLocked, isTrue);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'unchanged and display-only settings do not restart blockchain requests',
    () async {
      final network = Offline();
      final c = await start(MemoryVault(), transport: network);
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.open, '');
      c.suspended = false;
      await c.setPreferences(c.preferences);
      await c.setPreferences(const WalletPreferences(language: 'fr'));
      await Future<void>.delayed(Duration.zero);
      expect(network.requests, 0);
    },
  );

  test(
    'wallet order is persisted and failed saves leave it unchanged',
    () async {
      final store = MemoryVault();
      final c = await start(store);
      addTearDown(c.dispose);
      // Locked wallets may legitimately carry overlapping keys until unlocked.
      await c.addAccount(account(name: 'One'), AccountPrivacy.locked, '1');
      final first = c.visibleRecords.single.id;
      c.lockAccount(first);
      await c.addAccount(account(name: 'Two'), AccountPrivacy.locked, '2');
      final second = c.visibleRecords.last.id;
      await c.reorderWallets([second, first]);
      final reopened = await start(store);
      addTearDown(reopened.dispose);
      expect(reopened.visibleRecords.map((r) => r.id), [second, first]);
      store.failSave = true;
      await expectLater(c.reorderWallets([first, second]), throwsStateError);
      expect(c.visibleRecords.map((r) => r.id), [second, first]);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'changing a quote source refreshes only the rate and persists the policy',
    () async {
      final store = MemoryVault();
      final network = RecordingQuotes();
      final c = await start(store, transport: network);
      addTearDown(c.dispose);
      await c.addAccount(account(), AccountPrivacy.open, '');
      c.suspended = false;
      await c.setPreferences(
        const WalletPreferences(
          quoteUrl: 'https://rates.example/ticker',
          quoteFormat: QuoteFormat.blockchainInfo,
          quoteFallback: false,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(network.calls.single.toString(), 'https://rates.example/ticker');
      expect(c.quote!.perBitcoin, 90000);
      expect(c.quoteError, isNull);
      expect(c.sessions.values.single.account!.snapshot!.confirmedSats, 12000);
      final reopened = await start(store);
      addTearDown(reopened.dispose);
      expect(reopened.preferences.quoteUrl, 'https://rates.example/ticker');
      expect(reopened.preferences.quoteFallback, isFalse);
    },
  );

  testWidgets(
    '555 BTC, grouped sats and billions fit narrow cards in every unit',
    (tester) async {
      const balances = [647732, 55500000000];
      for (final width in [200.0, 256.0, 280.0]) {
        for (final scale in [1.0, 1.5, 2.0]) {
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('$width/$scale'),
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: Scaffold(
                  body: SizedBox(
                    width: width,
                    child: Column(
                      children: [
                        for (final balance in balances)
                          BalanceSwitcher(
                            sats: balance,
                            sizingBalances: balances,
                            preferences: const WalletPreferences(),
                            // Synthetic stress-test rate, not a market quote.
                            quote: FiatQuote(
                              currency: 'EUR',
                              perBitcoin: 2000000,
                              retrievedAt: DateTime.utc(2026),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          final controls = find.byTooltip('Change unit');
          final positions = [
            tester.getTopLeft(controls.first),
            tester.getTopLeft(controls.last),
          ];
          double? sharedSize;
          for (var unit = 0; unit < 3; unit++) {
            final texts = find.descendant(
              of: find.byType(BalanceSwitcher),
              matching: find.byType(Text),
            );
            expect(texts, findsNWidgets(2));
            for (var i = 0; i < 2; i++) {
              final text = tester.widget<Text>(texts.at(i));
              sharedSize ??= text.style!.fontSize;
              expect(text.style!.fontSize, sharedSize);
              final rect = tester.getRect(texts.at(i));
              expect(rect.right, lessThanOrEqualTo(positions[i].dx - 8));
              expect(rect.left, greaterThanOrEqualTo(0));
              expect(tester.getTopLeft(controls.at(i)), positions[i]);
            }
            if (unit == 1) {
              expect(find.text('647.732 sats'), findsOneWidget);
              expect(find.text('55.500.000.000 sats'), findsOneWidget);
            }
            if (unit == 2) {
              expect(find.text('≈ 1.110.000.000,00 EUR'), findsOneWidget);
            }
            await tester.tap(controls.first);
            await tester.tap(controls.last);
            await tester.pump();
            expect(tester.takeException(), isNull);
          }
        }
      }
    },
  );

  testWidgets(
    'large balances share typography and a fixed unit-control position',
    (tester) async {
      const balances = [1, 2100000000000000];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 280,
              child: Column(
                children: [
                  for (final sats in balances)
                    BalanceSwitcher(
                      sats: sats,
                      sizingBalances: balances,
                      preferences: const WalletPreferences(),
                      quote: FiatQuote(
                        currency: 'EUR',
                        perBitcoin: 100000,
                        retrievedAt: DateTime.utc(2026),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      final controls = find.byTooltip('Change unit');
      final before = tester.getTopLeft(controls.first);
      await tester.tap(controls.first);
      await tester.tap(controls.last);
      await tester.pump();
      final small = tester.widget<Text>(find.text('1 sats'));
      final large = tester.widget<Text>(
        find.text('2.100.000.000.000.000 sats'),
      );
      expect(small.style!.fontSize, large.style!.fontSize);
      expect(tester.getTopLeft(controls.first), before);
      await tester.tap(controls.last);
      await tester.pump();
      expect(find.text('≈ 2.100.000.000.000,00 EUR'), findsOneWidget);
      expect(tester.getTopLeft(controls.last).dx, before.dx);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('all 25 language delegates load with the right text direction', (
    tester,
  ) async {
    expect(walletLanguages, hasLength(25));
    expect(walletCurrencies.toSet(), hasLength(25));
    for (final language in walletLanguages.keys) {
      late BuildContext view;
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(language),
          supportedLocales: walletLanguages.keys.map(Locale.new),
          localizationsDelegates: const [
            WalletMaterialDelegate(),
            WalletCupertinoDelegate(),
            WalletWidgetsDelegate(),
          ],
          home: Builder(
            builder: (c) {
              view = c;
              return Scaffold(
                body: Text(tr(c, 'Wallet hinzufügen', 'Add wallet')),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        Directionality.of(view),
        ['ar', 'arz', 'ur', 'pnb'].contains(language)
            ? TextDirection.rtl
            : TextDirection.ltr,
      );
      if (language != 'en' && language != 'de') {
        expect(
          tr(view, 'Wallet hinzufügen', 'Add wallet'),
          translations[language]!['Add wallet'],
        );
      }
      expect(tester.takeException(), isNull, reason: language);
    }
  });
}
