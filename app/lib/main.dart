import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show TextInput;
import 'package:flutter/foundation.dart' show kIsWeb, listEquals;

import 'localization.dart';
import 'dashboard_summary.dart';
import 'web_fonts.dart';

import 'package:tara_wallet/tara_wallet.dart'
    show VaultException, AccountPrivacy, WalletAccount;

import 'umbrel_setup.dart';

import 'platform_native.dart'
    if (dart.library.js_interop) 'platform_web.dart'
    as host;
import 'wallet_controller.dart';
import 'home_page.dart';
import 'compact_licenses.dart';
import 'settings_page.dart';
import 'ui.dart';
import 'donations.dart';
import 'popup_backdrop.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kIsWeb) {
    registerWebLicenses();
    // The Umbrel build registers all web fonts in one CanvasKit operation.
    // Standalone flutter run builds still use Flutter's runtime font loader.
    if (!const bool.fromEnvironment('TARA_WEB_FONT_MANIFEST')) {
      try {
        await loadWebFonts().timeout(const Duration(seconds: 8));
      } catch (error) {
        debugPrint('Web font preload: $error');
      }
    }
  }
  runApp(TaraApp(controller: WalletController(host.createVault())));
}

class TaraApp extends StatefulWidget {
  const TaraApp({required this.controller, super.key});
  final WalletController controller;
  @override
  State<TaraApp> createState() => _TaraAppState();
}

class _TaraAppState extends State<TaraApp> with WidgetsBindingObserver {
  final navigator = GlobalKey<NavigatorState>();
  final popupObserver = PopupBackdropObserver();
  bool covered = false;
  Timer? peerTimer;
  VoidCallback? stopObservingBrowser;
  List<WalletAccount> dashboardAccounts = [];
  Map<String, dynamic>? dashboardFigures;
  String? lastDashboard;
  Record? lastDisplay;
  bool checkingDashboard = false;
  PageStorageBucket? pendingLicensePosition;

  void closeStalePages() {
    navigator.currentState?.popUntil((route) {
      if (route is LicensesRoute) pendingLicensePosition = route.position;
      return route.isFirst;
    });
    restoreLicensesWhenReady();
  }

  void restoreLicensesWhenReady() {
    final position = pendingLicensePosition;
    if (position == null) return;
    final c = widget.controller;
    bool canRestore() =>
        !covered &&
        !c.backgrounded &&
        !c.appLocked &&
        c.ready &&
        c.document != null &&
        c.storageError == null &&
        c.umbrelConfigured;
    if (!canRestore()) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final nav = navigator.currentState;
      if (!mounted ||
          nav == null ||
          pendingLicensePosition != position ||
          !canRestore()) {
        return;
      }
      pendingLicensePosition = null;
      nav.push(settingsRoute(c));
      nav.push(webLicensesRoute(position));
    });
  }

  void publishDashboard({bool heartbeat = false}) {
    final c = widget.controller;
    final pref = c.preferences;
    final locale = walletDisplayLocale(
      pref.language,
      WidgetsBinding.instance.platformDispatcher.locales,
    );
    final quote = c.quote;
    final display = {
      'language': locale.languageCode,
      'locale': locale.toLanguageTag(),
      'currency': pref.currency,
      'fiat': c.showsCurrentRates,
      if (c.showsCurrentRates &&
          quote != null &&
          quote.currency == pref.currency) ...{
        'rate': quote.perBitcoin,
        'rateAt': quote.retrievedAt.millisecondsSinceEpoch,
      },
    };
    if (c.ready && !c.appLocked && !c.backgrounded && c.storageError == null) {
      final current = (locale, pref.currency, c.showsCurrentRates, quote);
      if (heartbeat || current != lastDisplay) {
        lastDisplay = current;
        host.updateWidgetDisplay(jsonEncode(display));
      }
    }
    final visible =
        c.ready &&
        c.umbrelConfigured &&
        !c.appLocked &&
        !c.backgrounded &&
        !c.suspended &&
        !c.amountsHidden &&
        c.storageError == null;
    if (!visible || !host.getWidgetDemand()) {
      if (lastDashboard != null) unawaited(host.updateDashboard('', true));
      dashboardAccounts = [];
      dashboardFigures = null;
      lastDashboard = null;
      return;
    }
    final accounts = c.unlockedAccounts;
    if (dashboardFigures == null || !listEquals(dashboardAccounts, accounts)) {
      dashboardFigures = dashboardSummary(accounts);
      dashboardAccounts = accounts;
    }
    final json = jsonEncode({
      'summary': dashboardFigures,
      'unit': pref.unit,
      ...display,
      'empty': c.document?.records.isEmpty == true,
    });
    if (lastDashboard == json && !heartbeat) return;
    lastDashboard = json;
    unawaited(
      host.updateDashboard(json, c.anyLoading || c.authenticating).then((
        refresh,
      ) {
        if (mounted && refresh && lastDashboard == json) {
          unawaited(c.refreshForWidgets());
        }
      }),
    );
  }

  Future<void> checkPeers() async {
    if (checkingDashboard) return;
    checkingDashboard = true;
    late bool stale;
    try {
      stale = await widget.controller.refreshSharedVault();
      if (mounted) publishDashboard(heartbeat: true);
    } finally {
      checkingDashboard = false;
    }
    if (mounted && stale) {
      closeStalePages();
    }
  }

  @override
  void initState() {
    super.initState();
    if (kIsWeb) {
      widget.controller.addListener(publishDashboard);
      widget.controller.addListener(restoreLicensesWhenReady);
      peerTimer = Timer.periodic(
        const Duration(seconds: 3),
        (_) => unawaited(checkPeers()),
      );
      stopObservingBrowser = host.observeBrowserPresence(_applyPresence);
    }
    WidgetsBinding.instance.addObserver(this);
    unawaited(widget.controller.initialize());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!kIsWeb) _applyPresence(state);
  }

  void _applyPresence(AppLifecycleState state) {
    final c = widget.controller;
    if (kIsWeb && !host.isMobileBrowser) {
      host.coverDesktop(state != AppLifecycleState.resumed);
    }
    if (state == AppLifecycleState.resumed) {
      if (covered) setState(() => covered = false);
      if (!kIsWeb || c.backgrounded || c.suspended) c.resume();
      if (kIsWeb) unawaited(checkPeers());
    } else {
      if (!covered) setState(() => covered = true);
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.hidden) {
        final closeRoutes =
            !kIsWeb ||
            c.hasAppPassword ||
            (c.document?.records.any(
                  (r) =>
                      r.privacy != AccountPrivacy.open &&
                      c.sessions[r.id]?.account != null,
                ) ??
                false);
        c.enterBackground();
        if (closeRoutes) {
          closeStalePages();
        }
      } else if (state == AppLifecycleState.detached) {
        c.lock();
      }
    }
  }

  @override
  void dispose() {
    if (kIsWeb) {
      widget.controller.removeListener(publishDashboard);
      widget.controller.removeListener(restoreLicensesWhenReady);
      if (lastDashboard != null) unawaited(host.updateDashboard('', true));
    }
    stopObservingBrowser?.call();
    peerTimer?.cancel();
    popupObserver.dispose();
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.dispose();
    super.dispose();
  }

  late final ThemeData theme = _makeTheme();
  ThemeData _makeTheme() {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: mint,
          brightness: Brightness.dark,
        ).copyWith(
          primary: mint,
          onPrimary: ink,
          surface: ink,
          onSurface: const Color(0xfff1f4ec),
          secondary: mint,
        );
    return ThemeData(
      useMaterial3: true,
      fontFamily: kIsWeb ? 'Roboto' : null,
      fontFamilyFallback: kIsWeb ? webFontFamilies : null,
      colorScheme: scheme,
      scaffoldBackgroundColor: ink,
      appBarTheme: const AppBarTheme(
        backgroundColor: ink,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
      ),
      listTileTheme: kIsWeb
          ? const ListTileThemeData(shape: actionButtonShape)
          : null,
      expansionTileTheme: kIsWeb
          ? const ExpansionTileThemeData(
              shape: actionButtonShape,
              collapsedShape: actionButtonShape,
              clipBehavior: Clip.antiAlias,
            )
          : null,
      cardTheme: CardThemeData(
        clipBehavior: kIsWeb ? Clip.antiAlias : null,
        color: panel,
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      dialogTheme: DialogThemeData(
        alignment: Alignment.topCenter,
        backgroundColor: panel,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: mint.withValues(alpha: .15)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: panel,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: mint),
        ),
        contentPadding: const EdgeInsets.all(18),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: actionButtonShape,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: actionButtonShape,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(shape: actionButtonShape),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(shape: actionButtonShape),
      ),
      dividerTheme: DividerThemeData(color: muted.withValues(alpha: .16)),
      textTheme: const TextTheme(
        labelLarge: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        headlineLarge: TextStyle(
          fontSize: 36,
          height: 1.15,
          letterSpacing: -1.2,
          fontWeight: FontWeight.w500,
        ),
        titleLarge: TextStyle(fontSize: 21, fontWeight: FontWeight.w500),
      ),
    );
  }

  Record? _webShellState;
  Widget? _webShell;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      final language = c.preferences.language;
      final state = (
        c,
        language,
        c.ready,
        c.storageError,
        c.document == null,
        c.amountsHidden,
        c.appLocked,
        c.hasAppPassword,
        c.umbrelConfigured,
        c.backgrounded,
        covered,
        c.biometricIds.contains('app'),
        c.biometricName,
      );
      if (kIsWeb && state == _webShellState) return _webShell!;
      final desktopWeb = kIsWeb && !host.isMobileBrowser;
      final shielded =
          (covered || c.backgrounded) && (desktopWeb || c.hasAppPassword);
      final app = MaterialApp(
        title: 'TARA Wallet',
        debugShowCheckedModeBanner: false,
        navigatorKey: navigator,
        navigatorObservers: [if (kIsWeb) popupObserver],
        locale: language == 'system'
            ? null
            : walletDisplayLocale(
                language,
                WidgetsBinding.instance.platformDispatcher.locales,
              ),
        localeListResolutionCallback: (preferred, supported) => kIsWeb
            ? walletDisplayLocale(language, preferred ?? const [])
            : resolveWalletLocale(preferred, supported),
        supportedLocales: walletLanguages.keys
            .map((code) => Locale(code))
            .toList(),
        localizationsDelegates: const [
          WalletMaterialDelegate(),
          WalletCupertinoDelegate(),
          WalletWidgetsDelegate(),
        ],
        theme: theme,
        builder: (context, child) => Stack(
          children: [
            AmountVisibility(
              hidden: c.amountsHidden,
              child: kIsWeb
                  ? Offstage(
                      offstage: shielded && (!desktopWeb || c.backgrounded),
                      child: ExcludeSemantics(
                        excluding: shielded,
                        child: TickerMode(
                          enabled: !covered && !c.backgrounded,
                          child: _WebViewport(child: child!),
                        ),
                      ),
                    )
                  : Column(
                      children: [
                        Expanded(
                          child: MediaQuery.removePadding(
                            context: context,
                            removeBottom:
                                !c.appLocked &&
                                (c.document?.records.isNotEmpty ?? false) &&
                                MediaQuery.viewInsetsOf(context).bottom == 0,
                            child: child!,
                          ),
                        ),
                        if (!c.appLocked &&
                            (c.document?.records.isNotEmpty ?? false) &&
                            MediaQuery.viewInsetsOf(context).bottom == 0)
                          DonationFooter(
                            open: () => navigator.currentState?.push(
                              MaterialPageRoute<void>(
                                builder: (_) => const DonationPage(),
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
            if (covered &&
                !desktopWeb &&
                (!host.isMobileBrowser || c.hasAppPassword))
              Positioned.fill(
                child: ColoredBox(
                  color: ink,
                  child: kIsWeb
                      ? Center(
                          child: Icon(
                            Icons.lock_outline,
                            color: muted,
                            size: 40,
                            semanticLabel: tr(
                              context,
                              'Sichtschutz aktiv',
                              'Privacy screen active',
                            ),
                          ),
                        )
                      : null,
                ),
              ),
          ],
        ),
        home: !c.ready
            ? const Scaffold(
                body: Center(
                  child: kIsWeb
                      ? TaraMark(size: 50)
                      : CircularProgressIndicator(),
                ),
              )
            : c.storageError != null && c.document == null
            ? _StorageError(c)
            : c.appLocked
            ? _UnlockApp(c)
            : kIsWeb && !c.umbrelConfigured
            ? UmbrelSetupPage(c, firstRun: true)
            : kIsWeb
            ? Builder(
                builder: (routeContext) => ListenableBuilder(
                  listenable: TickerMode.valuesOf(routeContext).enabled
                      ? c
                      : const AlwaysStoppedAnimation(false),
                  builder: (_, _) => HomePage(c),
                ),
              )
            : HomePage(c),
      );
      if (kIsWeb) {
        _webShellState = state;
        _webShell = app;
      }
      return app;
    },
  );
}

class _WebViewport extends StatelessWidget {
  const _WebViewport({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final width = media.size.width.clamp(0.0, 896.0).toDouble();
    return ColoredBox(
      color: const Color(0xff070e10),
      child: Center(
        child: SizedBox(
          width: width,
          height: double.infinity,
          child: MediaQuery(
            data: media.copyWith(size: Size(width, media.size.height)),
            child: ListenableBuilder(
              listenable: WidgetsBinding.instance.mouseTracker,
              builder: (context, navigator) => TooltipVisibility(
                visible: !WidgetsBinding.instance.mouseTracker.mouseIsConnected,
                child: navigator!,
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class _StorageError extends StatelessWidget {
  const _StorageError(this.controller);
  final WalletController controller;
  @override
  Widget build(BuildContext c) => WalletScaffold(
    body: SafeArea(
      child: PageBody(
        children: [
          const SizedBox(height: 72),
          const Icon(Icons.lock_outline, color: amber, size: 48),
          heading(c, tr(c, 'Wallet-Speicher', 'Wallet storage')),
          if (controller.storageError case VaultException(
            code: 'legacy_conflict',
          )) ...[
            Text(
              tr(
                c,
                'Auf dem Umbrel und in diesem Browser gibt es unterschiedliche Wallets. Sichere den früheren Browserbestand, bevor du den gemeinsamen Stand öffnest.',
                'This browser and your Umbrel contain different wallets. Export the old browser wallet before opening the shared wallet.',
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () async {
                try {
                  String? oldPassword;
                  if (await controller.legacyPasswordRequired()) {
                    if (!c.mounted ||
                        !await passwordAction(
                          c,
                          title: tr(
                            c,
                            'Bisheriges App-Passwort',
                            'Previous app password',
                          ),
                          action: (p) async {
                            oldPassword = p;
                          },
                        )) {
                      return;
                    }
                  }
                  if (!c.mounted ||
                      !await passwordAction(
                        c,
                        create: true,
                        title: tr(c, 'Backup verschlüsseln', 'Encrypt backup'),
                        action: (p) async {
                          if (!await controller.exportLegacy(p, oldPassword)) {
                            throw const VaultException('export_cancelled');
                          }
                        },
                      )) {
                    return;
                  }
                  if (!c.mounted ||
                      !await confirm(
                        c,
                        tr(
                          c,
                          'Ist die Backup-Datei gesichert?',
                          'Have you saved the backup file?',
                        ),
                        tr(
                          c,
                          'Erst nach deiner Bestätigung wird der alte Wallet-Eintrag aus diesem Browser entfernt. Der Umbrel-Bestand bleibt erhalten.',
                          'Confirming removes the old wallet record from this browser. The shared wallet stays on your Umbrel.',
                        ),
                        tr(c, 'Gesichert und weiter', 'Saved, continue'),
                      )) {
                    return;
                  }
                  await controller.finishLegacyExport();
                } catch (error) {
                  if (c.mounted) toast(c, failureText(c, error));
                }
              },
              child: Text(
                tr(c, 'Browserbestand sichern', 'Export old browser wallet'),
              ),
            ),
          ] else ...[
            Text(
              kIsWeb
                  ? tr(
                      c,
                      (controller.storageError is VaultException &&
                              (controller.storageError as VaultException)
                                      .code ==
                                  'legacy_busy')
                          ? 'Schließe andere TARA-Tabs in diesem Browser, damit die bisherige Wallet auf den Umbrel übertragen werden kann.'
                          : 'Der gemeinsame Wallet-Speicher konnte nicht geöffnet werden. Prüfe die Verbindung zum Umbrel und versuche es erneut.',
                      (controller.storageError is VaultException &&
                              (controller.storageError as VaultException)
                                      .code ==
                                  'legacy_busy')
                          ? 'Close other TARA tabs in this browser to transfer the previous wallet to your Umbrel.'
                          : 'Could not open shared wallet storage. Check your connection to the Umbrel and try again.',
                    )
                  : tr(
                      c,
                      'TARA konnte den geschützten Speicher nicht öffnen. Vorhandene Daten wurden nicht zurückgesetzt. Entsperre dein Gerät und versuche es erneut.',
                      'TARA could not open protected storage. Existing data has not been reset. Unlock your device and try again.',
                    ),
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: controller.initialize,
              child: Text(tr(c, 'Erneut versuchen', 'Try again')),
            ),
          ],
        ],
      ),
    ),
  );
}

class _UnlockApp extends StatefulWidget {
  const _UnlockApp(this.controller);
  final WalletController controller;
  @override
  State<_UnlockApp> createState() => _UnlockAppState();
}

class _UnlockAppState extends State<_UnlockApp> with WidgetsBindingObserver {
  final password = TextEditingController();
  bool busy = false;
  bool automaticAttempted = false;
  bool returnedFromBackground = false;
  Object? error;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    scheduleBiometrics();
  }

  void scheduleBiometrics() {
    if (kIsWeb) return; // WebAuthn starts from the unlock button.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || busy || automaticAttempted) return;
      final c = widget.controller;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (c.backgrounded ||
          !c.appLocked ||
          c.authenticating ||
          !c.biometricIds.contains('app') ||
          (lifecycle != null && lifecycle != AppLifecycleState.resumed)) {
        return;
      }
      automaticAttempted = true;
      unawaited(unlock(biometric: true));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Face ID itself makes the app inactive. Only a real background visit
    // permits a new automatic prompt; cancelling must not open a prompt loop.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      returnedFromBackground = true;
    } else if (state == AppLifecycleState.resumed) {
      if (returnedFromBackground) automaticAttempted = false;
      returnedFromBackground = false;
      scheduleBiometrics();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    password.clear();
    password.dispose();
    super.dispose();
  }

  Future<void> unlock({bool biometric = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (biometric) {
        await widget.controller.unlockWithBiometrics('app');
      } else {
        await widget.controller.unlockApp(password.text);
        if (kIsWeb) TextInput.finishAutofillContext(shouldSave: true);
      }
    } catch (e) {
      if (mounted) setState(() => error = e);
    } finally {
      if (mounted) {
        setState(() => busy = false);
        if (biometric && !automaticAttempted) scheduleBiometrics();
      }
    }
  }

  @override
  Widget build(BuildContext c) => WalletScaffold(
    showDonationFooter: false,
    body: SafeArea(
      child: LayoutBuilder(
        builder: (c, constraints) => SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - 48).clamp(0, double.infinity),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: Card(
                  key: const ValueKey('app-unlock-panel'),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Center(child: TaraMark(size: 48)),
                        const SizedBox(height: 16),
                        Text(
                          'TARA Wallet',
                          textAlign: TextAlign.center,
                          style: Theme.of(c).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 24),
                        if (widget.controller.biometricIds.contains('app')) ...[
                          OutlinedButton.icon(
                            onPressed: busy
                                ? null
                                : () => unlock(biometric: true),
                            icon: Icon(
                              widget.controller.biometricName == 'Face ID'
                                  ? Icons.face_rounded
                                  : Icons.fingerprint_rounded,
                              size: 21,
                            ),
                            label: Text(
                              tr(
                                c,
                                'Mit Face ID entsperren',
                                'Unlock with Face ID',
                              ).replaceAll(
                                'Face ID',
                                widget.controller.biometricName,
                              ),
                            ),
                          ),
                          const SizedBox(height: 18),
                        ],
                        AutofillGroup(
                          onDisposeAction: AutofillContextAction.cancel,
                          child: PasswordField(
                            autofocus: true,
                            autofillHints: kIsWeb
                                ? const [AutofillHints.password]
                                : null,
                            controller: password,
                            label: tr(c, 'App-Passwort', 'App password'),
                            enabled: !busy,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => unlock(),
                          ),
                        ),
                        if (error != null) Notice(failureText(c, error!)),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: busy ? null : unlock,
                          child: Text(
                            tr(
                              c,
                              busy ? 'Entsperrt …' : 'Entsperren',
                              busy ? 'Unlocking…' : 'Unlock',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
