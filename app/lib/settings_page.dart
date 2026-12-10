import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:tara_wallet/tara_wallet.dart';

import 'ui.dart';
import 'donations.dart';
import 'localization.dart';
import 'wallet_controller.dart';
import 'wallet_actions.dart' show walletActionStyle;
import 'umbrel_sources.dart';
import 'umbrel_setup.dart';
import 'privacy_page.dart';
import 'source_page.dart';
import 'compact_licenses.dart';
import 'publisher_links.dart';

String quoteFormatLabel(QuoteFormat format) => switch (format) {
  QuoteFormat.coinbase => 'Coinbase',
  QuoteFormat.blockchainInfo => 'Blockchain.com',
  QuoteFormat.coinGecko => 'CoinGecko',
  QuoteFormat.automatic => 'Custom',
};

Future<void> pickAndRestoreBackup(
  BuildContext c,
  WalletController controller,
) async {
  final navigator = Navigator.of(c, rootNavigator: true);
  if (controller.pendingBackup != null) controller.cancelImport();
  var cancelled = false;
  final reading = DialogRoute<void>(
    context: c,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      content: Row(
        children: [
          const TaraActivity(size: 20),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              tr(context, 'Backup wird gelesen …', 'Reading backup…'),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            cancelled = true;
            Navigator.pop(context);
          },
          child: Text(tr(context, 'Abbrechen', 'Cancel')),
        ),
      ],
    ),
  );
  unawaited(navigator.push(reading));
  final Uint8List? bytes;
  try {
    bytes = await controller.store.pickBackup();
  } catch (error) {
    if (reading.isCurrent && navigator.mounted) {
      navigator.removeRoute(reading);
      toast(navigator.context, failureText(navigator.context, error));
    }
    return;
  }
  if (!navigator.mounted || cancelled) return;
  final interrupted = !reading.isCurrent;
  if (reading.isActive) navigator.removeRoute(reading);
  if (bytes == null) return;
  // A system file picker can background a protected app and close its routes.
  // Keep only the encrypted file so the user can resume after unlocking.
  if (controller.appLocked || controller.backgrounded || interrupted) {
    controller.deferBackup(bytes);
    return;
  }
  await restoreBackup(navigator.context, controller, bytes);
}

Future<void> restoreBackup(
  BuildContext c,
  WalletController controller,
  Uint8List bytes,
) async {
  if (identical(bytes, controller.pendingBackup)) controller.cancelImport();
  final navigator = Navigator.of(c, rootNavigator: true);
  final restored = await passwordAction(
    c,
    title: tr(c, 'Backup entsperren', 'Unlock backup'),
    submitLabel: tr(c, 'Backup importieren', 'Import backup'),
    action: (password) => controller.importBackup(bytes, password),
    explanation: tr(
      c,
      kIsWeb
          ? 'Der Import ersetzt deine Wallets und Einstellungen. Deine Wallet-Passwörter gelten weiterhin. Enthält das Backup ein App-Passwort, entsperrst du TARA anschließend damit.'
          : 'Die Wallets und Einstellungen in dieser Datei ersetzen alle aktuellen Wallets und Einstellungen. Erstelle vorher bei Bedarf ein Backup. Separate Wallet-Passwörter bleiben erforderlich; dein lokales App-Passwort bleibt bestehen.',
      kIsWeb
          ? 'Restoring replaces your wallets and settings. Your wallet passwords still apply. If the backup includes an app password, use it to unlock TARA afterwards.'
          : 'Wallets and settings in this file replace all current wallets and settings. Create a backup first if needed. Separate wallet passwords are still required; your local app password is retained.',
    ),
  );
  if (!restored || !navigator.mounted) return;
  if (controller.appLocked) navigator.popUntil((route) => route.isFirst);
  final context = navigator.context;
  toast(context, tr(context, 'Backup wiederhergestellt.', 'Backup restored.'));
}

const _displayVersion = kIsWeb
    ? String.fromEnvironment('TARA_RELEASE_VERSION', defaultValue: 'dev')
    : '0.1.0';

Route<void> settingsRoute(WalletController controller) => kIsWeb
    ? PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => SettingsPage(controller),
      )
    : MaterialPageRoute<void>(builder: (_) => SettingsPage(controller));

LicensesRoute webLicensesRoute(PageStorageBucket position) =>
    LicensesRoute(_displayVersion, position);

class SettingsMenuButton extends StatelessWidget {
  const SettingsMenuButton(this.controller, {super.key});
  final WalletController controller;

  @override
  Widget build(BuildContext context) => IconButton(
    style: walletActionStyle,
    tooltip: tr(context, 'Einstellungen', 'Settings'),
    icon: const Icon(Icons.tune_rounded, size: 21),
    onPressed: () =>
        Navigator.of(context).push<void>(settingsRoute(controller)),
  );
}

class SettingsPage extends StatefulWidget {
  const SettingsPage(this.controller, {super.key});
  final WalletController controller;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController endpoint;
  late final TextEditingController electrumUrl;
  late BlockchainProtocol protocol;
  late String electrumSource;
  late String customElectrumUrl;
  late final TextEditingController gap;
  late final TextEditingController quoteUrl;
  late bool fallback;
  late bool autoRefresh;
  late bool showTotalBalance;
  late bool quoteFallback;
  late QuoteFormat quoteFormat;
  late String unit;
  late String currency;
  late String language;
  late String quoteSource;
  late String blockchainSource;
  late String customQuoteUrl;
  late String customEndpoint;
  static const blockchainSources = {
    BlockchainSettings.defaultUrl: 'mempool.space',
    BlockchainSettings.blockstreamUrl: 'Blockstream',
  };
  final sourceRequest = Cancellation();
  Future<UmbrelSources>? activeSources;
  late bool currencyVisible;

  bool get hasCurrency =>
      widget.controller.showsCurrentRates ||
      widget.controller.showsPriceHistory;

  void updateCurrencyVisibility() {
    final visible = hasCurrency;
    if (currencyVisible != visible) setState(() => currencyVisible = visible);
  }

  @override
  void didUpdateWidget(SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (kIsWeb && oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(updateCurrencyVisibility);
      currencyVisible = hasCurrency;
      widget.controller.addListener(updateCurrencyVisibility);
    }
  }

  bool busy = false;
  Object? error;
  @override
  void initState() {
    super.initState();
    if (kIsWeb) {
      currencyVisible = hasCurrency;
      widget.controller.addListener(updateCurrencyVisibility);
      activeSources = widget.controller.umbrelSources(sourceRequest);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) prepareWebLicenses();
      });
    }
    final prefs = widget.controller.preferences;
    autoRefresh = prefs.autoRefresh;
    showTotalBalance = prefs.showTotalBalance;
    endpoint = TextEditingController(text: prefs.endpoint);
    electrumUrl = TextEditingController(text: prefs.electrumUrl);
    protocol = prefs.protocol;
    electrumSource =
        {
          ElectrumEndpoint.defaultUrl,
          ElectrumEndpoint.backupUrl,
        }.contains(prefs.electrumUrl)
        ? prefs.electrumUrl
        : 'custom';
    customElectrumUrl = electrumSource == 'custom' ? prefs.electrumUrl : '';
    gap = TextEditingController(text: '${prefs.gapLimit}');
    quoteUrl = TextEditingController(text: prefs.quoteUrl);
    quoteSource =
        QuoteSource.defaults().any(
          (source) => source.base.toString() == prefs.quoteUrl,
        )
        ? prefs.quoteUrl
        : 'custom';
    quoteFormat = quoteSource == 'custom'
        ? QuoteFormat.automatic
        : QuoteSource.defaults()
              .firstWhere((source) => source.base.toString() == quoteSource)
              .format;
    blockchainSource = blockchainSources.containsKey(prefs.endpoint)
        ? prefs.endpoint
        : 'custom';
    customQuoteUrl = quoteSource == 'custom' ? prefs.quoteUrl : '';
    customEndpoint = blockchainSource == 'custom' ? prefs.endpoint : '';
    quoteFallback = prefs.quoteFallback;
    fallback = prefs.fallback;
    unit = prefs.unit;
    currency = prefs.currency;
    language = prefs.language;
  }

  bool get onionSelected =>
      (protocol == BlockchainProtocol.electrum
              ? electrumUrl.text
              : endpoint.text)
          .toLowerCase()
          .contains('.onion');

  Timer? gapTimer;
  bool invalidGap = false;
  final pendingEdits = <String, int>{};

  Future<void> autoSave(String field, Object value) async {
    if (!kIsWeb) return;
    final controller = widget.controller;
    final sequence = (pendingEdits[field] ?? 0) + 1;
    pendingEdits[field] = sequence;
    try {
      await controller.changePreference(field, value);
    } catch (e) {
      if (!mounted || pendingEdits[field] != sequence) return;
      final saved = controller.preferences;
      setState(() {
        if (field == 'language') language = saved.language;
        if (field == 'currency') currency = saved.currency;
        if (field == 'showTotalBalance') {
          showTotalBalance = saved.showTotalBalance;
        }
        if (field == 'autoRefresh') autoRefresh = saved.autoRefresh;
        if (field == 'gapLimit') gap.text = '${saved.gapLimit}';
      });
      toast(context, failureText(context, e));
    }
  }

  void gapChanged(String text) {
    gapTimer?.cancel();
    final value = int.tryParse(text);
    final valid = value != null && value >= 1 && value <= 10000;
    setState(() => invalidGap = !valid);
    if (valid) {
      gapTimer = Timer(
        const Duration(milliseconds: 450),
        () => autoSave('gapLimit', value),
      );
    }
  }

  @override
  void dispose() {
    if (gapTimer?.isActive == true) {
      gapTimer!.cancel();
      autoSave('gapLimit', int.parse(gap.text));
    }
    if (kIsWeb) widget.controller.removeListener(updateCurrencyVisibility);
    sourceRequest.cancel();
    endpoint.dispose();
    electrumUrl.dispose();
    gap.dispose();
    quoteUrl.dispose();
    super.dispose();
  }

  Future<void> save() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final limit = int.tryParse(gap.text);
      if (limit == null || limit < 1 || limit > 10000) {
        throw const VaultException('invalid_gap');
      }
      final entered =
          (protocol == BlockchainProtocol.electrum
                  ? electrumUrl.text
                  : endpoint.text)
              .trim();
      final scheme = Uri.tryParse(entered)?.scheme;
      final savedProtocol = {'http', 'https'}.contains(scheme)
          ? BlockchainProtocol.esplora
          : {'tcp', 'ssl'}.contains(scheme)
          ? BlockchainProtocol.electrum
          : protocol;
      final parsedEndpoint = ApiEndpoint.parse(
        savedProtocol == BlockchainProtocol.esplora
            ? entered
            : widget.controller.preferences.endpoint,
      );
      final parsedElectrum = ElectrumEndpoint.parse(
        savedProtocol == BlockchainProtocol.electrum
            ? entered
            : widget.controller.preferences.electrumUrl,
      );
      final onion = isOnionHost(
        savedProtocol == BlockchainProtocol.electrum
            ? parsedElectrum.uri.host
            : parsedEndpoint.base.host,
      );
      await widget.controller.setPreferences(
        WalletPreferences(
          autoRefresh: autoRefresh,
          showTotalBalance: showTotalBalance,
          endpoint: parsedEndpoint.toString(),
          protocol: savedProtocol,
          electrumUrl: parsedElectrum.toString(),
          fallback: onion ? false : fallback,
          gapLimit: limit,
          unit: unit,
          fiat: true,
          currency: currency,
          language: language,
          quoteUrl: quoteUrl.text.trim(),
          quoteFormat: quoteFormat,
          quoteFallback: quoteFallback,
        ),
      );
      if (mounted) {
        setState(() {
          protocol = savedProtocol;
          endpoint.text = parsedEndpoint.toString();
          electrumUrl.text = parsedElectrum.toString();
          if (onion) fallback = false;
          if (!blockchainSources.containsKey(endpoint.text)) {
            blockchainSource = 'custom';
          }
          if (!{
            ElectrumEndpoint.defaultUrl,
            ElectrumEndpoint.backupUrl,
          }.contains(electrumUrl.text)) {
            electrumSource = 'custom';
          }
        });
        toast(
          context,
          tr(context, 'Einstellungen gespeichert.', 'Settings saved.'),
        );
      }
    } catch (e) {
      if (mounted) setState(() => error = e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> export() async {
    bool saved = false;
    final completed = await passwordAction(
      context,
      create: true,
      title: tr(context, 'Backup verschlüsseln', 'Encrypt backup'),
      explanation: tr(
        context,
        'Das Backup enthält alle Wallets, auch verborgene. Separate Wallet-Passwörter bleiben zusätzlich nötig. Wähle danach einen Speicherort.',
        'The backup includes all wallets, including hidden wallets. Separate wallet passwords are still needed. Choose a save location next.',
      ),
      action: (password) async {
        saved = await widget.controller.exportBackup(password);
      },
    );
    if (mounted && completed) {
      toast(
        context,
        tr(
          context,
          saved ? 'Backup gespeichert.' : 'Export abgebrochen.',
          saved ? 'Backup saved.' : 'Export cancelled.',
        ),
      );
    }
  }

  Future<void> chooseImport() =>
      pickAndRestoreBackup(context, widget.controller);

  Future<void> password({bool remove = false}) async {
    final controller = widget.controller;
    if (!controller.hasAppPassword) {
      await passwordAction(
        context,
        create: true,
        appAutofill: kIsWeb,
        title: tr(context, 'App-Passwort festlegen', 'Set app password'),
        action: controller.changeAppPassword,
      );
    } else if (kIsWeb && !remove) {
      await passwordAction(
        context,
        create: true,
        appAutofill: true,
        title: tr(context, 'App-Passwort ändern', 'Change app password'),
        changePassword: (current, next) =>
            controller.changeAppPassword(next, currentPassword: current),
      );
    } else {
      final yes = await confirm(
        context,
        tr(context, 'App-Passwort entfernen?', 'Remove app password?'),
        tr(
          context,
          'Der geschützte Gerätespeicher bleibt aktiv. Separate Wallet-Passwörter bleiben bestehen.',
          'Protected device storage remains active. Separate wallet passwords are retained.',
        ),
        tr(context, 'Weiter', 'Continue'),
      );
      if (mounted && yes) {
        await passwordAction(
          context,
          title: tr(context, 'Aktuelles App-Passwort', 'Current app password'),
          action: (value) =>
              controller.changeAppPassword(null, currentPassword: value),
        );
      }
    }
    if (mounted) setState(() {});
  }

  Widget displayChoice({
    required String label,
    required String value,
    required Map<String, String> options,
    required ValueChanged<String> onChanged,
  }) => DropdownButtonFormField<String>(
    isExpanded: true,
    initialValue: value,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final option in options.entries)
        DropdownMenuItem(value: option.key, child: Text(option.value)),
    ],
    // A closed Flutter dropdown lays out its entire IndexedStack. Only the
    // selected text needs shaping here, especially with multilingual fonts.
    selectedItemBuilder: kIsWeb
        ? (_) => [
            for (final option in options.entries)
              if (option.key == value)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(option.value),
                )
              else
                const SizedBox.shrink(),
          ]
        : null,
    onChanged: (v) {
      if (v != null) onChanged(v);
    },
  );

  Future<void> editSources(UmbrelSourceGroup group) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => UmbrelSetupPage(widget.controller, group: group),
      ),
    );
    if (mounted) {
      setState(
        () => activeSources = widget.controller.umbrelSources(sourceRequest),
      );
    }
  }

  Widget displayFields(BuildContext c) {
    final languageField = displayChoice(
      label: tr(c, 'Sprache', 'Language'),
      value: language,
      options: {'system': tr(c, 'System', 'System'), ...walletLanguages},
      onChanged: (v) {
        setState(() => language = v);
        autoSave('language', v);
      },
    );
    if (kIsWeb && !currencyVisible) {
      return languageField;
    }
    final currencyField = displayChoice(
      label: tr(c, 'Währung', 'Currency'),
      value: currency,
      options: {
        for (final code in walletCurrencies) code: code,
        currency: currency,
      },
      onChanged: (v) {
        setState(() => currency = v);
        autoSave('currency', v);
      },
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (kIsWeb &&
            constraints.maxWidth >=
                560 * MediaQuery.textScalerOf(context).scale(1)) {
          return Row(
            children: [
              Expanded(child: languageField),
              const SizedBox(width: 16),
              Expanded(child: currencyField),
            ],
          );
        }
        return Column(
          children: [
            languageField,
            SizedBox(height: kIsWeb ? 16 : 20),
            currencyField,
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext c) => WalletScaffold(
    appBar: AppBar(title: Text(tr(c, 'Einstellungen', 'Settings'))),
    body: PageBody(
      children: [
        if (kIsWeb)
          _MenuHeading(tr(c, 'Anzeige', 'Display'), first: true)
        else
          _SettingsSection(
            title: tr(c, 'Anzeige', 'Display'),
            id: 'display',
            message: tr(
              c,
              'Wähle die Sprache und die Währung für angezeigte Geldbeträge. „System“ übernimmt die Gerätesprache; nicht unterstützte Sprachen verwenden Englisch. Sprache und Währung werden mit „Einstellungen speichern“ übernommen.\n\nEin anderes App-Symbol wählst du auf der nächsten Seite. Es wird dort sofort angewendet; der App-Name bleibt TARA. Das Symbol ersetzt keinen Passwortschutz.',
              'Choose the language and display currency. System follows your device language, with English as the fallback. Apply language and currency with Save settings.\n\nChoose an alternative app icon on the next page. It applies immediately; the app name stays TARA. An icon is not a password lock.',
            ),
          ),
        displayFields(c),
        SizedBox(height: kIsWeb ? 12 : 20),
        ...[
          if (!kIsWeb)
            Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => Navigator.push(
                  c,
                  MaterialPageRoute<void>(builder: (_) => const PrivacyPage()),
                ),
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: tr(c, 'Aussehen', 'Appearance'),
                    floatingLabelBehavior: FloatingLabelBehavior.always,
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.apps_rounded),
                      const SizedBox(width: 12),
                      Expanded(child: Text(tr(c, 'App-Icon', 'App icon'))),
                      const Icon(Icons.chevron_right_rounded),
                    ],
                  ),
                ),
              ),
            ),
          if (kIsWeb)
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: _menuInset,
                  vertical: 4,
                ),
                child: WalletToggleRow(
                  switchKey: const ValueKey('show-total-balance'),
                  title: tr(
                    c,
                    'Gesamtkontostand anzeigen',
                    'Show total balance',
                  ),
                  value: showTotalBalance,
                  onChanged: (value) {
                    setState(() => showTotalBalance = value);
                    autoSave('showTotalBalance', value);
                  },
                  info: WalletInfoButton(
                    key: const ValueKey('settings-info-total-balance'),
                    title: tr(
                      c,
                      'Gesamtkontostand anzeigen',
                      'Show total balance',
                    ),
                    message: tr(
                      c,
                      'Der Gesamtkontostand addiert die Guthaben aller entsperrten Wallets. Er erscheint ganz oben auf der TARA-Startseite in einer hellen Karte.',
                      'The total balance adds up the balances of all unlocked wallets. It appears in a light card at the top of the TARA home screen.',
                    ),
                  ),
                ),
              ),
            )
          else
            SwitchListTile.adaptive(
              key: const ValueKey('show-total-balance'),
              contentPadding: EdgeInsets.zero,
              title: Text(
                tr(c, 'Gesamtkontostand anzeigen', 'Show total balance'),
              ),
              subtitle: Text(
                tr(c, 'Nur entsperrte Wallets', 'Unlocked wallets only'),
              ),
              value: showTotalBalance,
              onChanged: (value) {
                setState(() => showTotalBalance = value);
              },
            ),
          if (!kIsWeb) ...[
            _SettingsSection(
              title: tr(c, 'Wechselkurse', 'Exchange rates'),
              id: 'quotes',
              message: tr(
                c,
                'Die Datenquelle liefert den aktuellen Bitcoin-Kurs in deiner gewählten Währung. Mit „Ersatzquelle erlauben“ darf TARA bei einem Fehler andere Kursanbieter versuchen. Die Reihenfolge steht unter dem Schalter.\n\nDer historische Kursverlauf kommt von mempool.space. Wenn Ersatzquellen erlaubt sind, ergänzt Kraken fehlende Zeiträume. Fehlende Preise werden nicht als Null dargestellt. Kursabfragen enthalten keine Wallet-Schlüssel oder Wallet-Adressen.',
                'The source provides the current Bitcoin price in your selected currency. Allow fallback lets TARA try other price providers after a failure; their order appears under the switch.\n\nHistorical prices come from mempool.space, supplemented by Kraken when fallback is enabled. Missing prices are not treated as zero. Price requests contain no wallet keys or addresses.',
              ),
            ),
            DropdownButtonFormField<String>(
              key: const ValueKey('quote-source'),
              isExpanded: true,
              initialValue: quoteSource,
              decoration: InputDecoration(
                labelText: tr(c, 'Datenquelle', 'Data source'),
              ),
              items: [
                for (final source in QuoteSource.defaults())
                  DropdownMenuItem(
                    value: source.base.toString(),
                    child: Text(quoteFormatLabel(source.format)),
                  ),
                DropdownMenuItem(
                  value: 'custom',
                  child: Text(tr(c, 'Eigene', 'Custom')),
                ),
              ],
              onChanged: (value) => setState(() {
                if (value == null) return;
                if (quoteSource == 'custom') customQuoteUrl = quoteUrl.text;
                quoteSource = value;
                quoteFormat = value == 'custom'
                    ? QuoteFormat.automatic
                    : QuoteSource.defaults()
                          .firstWhere(
                            (source) => source.base.toString() == value,
                          )
                          .format;
                quoteUrl.text = value == 'custom' ? customQuoteUrl : value;
              }),
            ),
            if (quoteSource == 'custom') ...[
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('quote-url'),
                controller: quoteUrl,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: tr(c, 'Datenquelle (URL)', 'Data source (URL)'),
                ),
              ),
            ],
            Material(
              color: ink,
              clipBehavior: Clip.hardEdge,
              child: SwitchListTile.adaptive(
                key: const ValueKey('quote-fallback'),
                contentPadding: EdgeInsets.zero,
                value: quoteFallback,
                onChanged: (v) => setState(() => quoteFallback = v),
                title: Text(tr(c, 'Ersatzquelle erlauben', 'Allow fallback')),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      QuoteSource.defaults()
                          .where(
                            (source) =>
                                source.format != quoteFormat &&
                                source.base.toString() != quoteUrl.text.trim(),
                          )
                          .take(2)
                          .map((source) => quoteFormatLabel(source.format))
                          .join(' → '),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
        if (kIsWeb)
          _MenuHeading(tr(c, 'Blockchain-Daten', 'Blockchain data'))
        else ...[
          _SettingsSection(
            title: tr(c, 'Blockchain-Daten', 'Blockchain data'),
            id: 'blockchain',
            message: tr(
              c,
              'Die automatische Aktualisierung startet beim Öffnen und nach mindestens zehn Minuten bei der Rückkehr zur App. Ausgeschaltet aktualisierst du deine Wallets manuell durch Herunterziehen. Laufende Aktualisierungen werden durch Ausschalten nicht abgebrochen.\n\nHier wählst du den Server für Bestände und Transaktionen. Electrum und Esplora sind zwei unterschiedliche Schnittstellen. Öffentliche Electrum-Server nutzen ssl://host:port; im eigenen Netzwerk ist auch tcp://192.168.1.10:50001 möglich. Esplora benötigt die HTTP(S)-Adresse der API. Bitcoin-Core-RPC wird nicht unterstützt.\n\nEine gültige Onion-Adresse verbindet sich automatisch über Tor. Bei Electrum ist ohne Port 50001 voreingestellt. Bei Tor bleiben öffentliche Ersatzserver deaktiviert. Für eine eigene Node ohne Tor schalte die Ersatzquelle aus, wenn nur diese Node kontaktiert werden soll. Kursanbieter sind davon unabhängig.\n\nDer Server sieht die angefragten Adressen oder Script-Hashes. Bei direkten Verbindungen sieht er auch deine IP-Adresse. TARA sendet keinen Wallet-Schlüssel.\n\nDer Adress-Suchabstand bestimmt, wie viele unbenutzte Adressen in Folge pro Empfangs- und Wechselgeldzweig geprüft werden. Standard: 100. Ein größerer Wert braucht mehr Zeit; Adressen hinter größeren Lücken können sonst fehlen. Laufende Aktualisierungen können im Hintergrund fertig werden, soweit das Betriebssystem es erlaubt.',
              'Automatic refresh runs on opening and when returning after at least ten minutes. When disabled, pull down to refresh wallets manually. Disabling does not cancel ongoing refreshes.\n\nChoose the server for balances and transactions. Electrum and Esplora use different interfaces. Public Electrum servers use ssl://host:port; local networks also support tcp://192.168.1.10:50001. Esplora requires its HTTP(S) API endpoint. Bitcoin Core RPC is not supported.\n\nValid onion addresses connect through Tor automatically. Electrum defaults to port 50001. Public fallback is disabled for Tor. Disable fallback for your own non-Tor node if only that node should be contacted. Price providers are separate.\n\nThe server sees requested addresses or script hashes, and your IP for direct connections, but no wallet key.\n\nThe address gap limit is the number of consecutive unused addresses checked on each receiving and change branch. Default: 100. Larger limits take longer; addresses beyond larger gaps may otherwise be missed. Background updates remain subject to operating system limits.',
            ),
          ),
          SwitchListTile.adaptive(
            key: const ValueKey('automatic-wallet-refresh'),
            contentPadding: EdgeInsets.zero,
            title: Text(
              tr(c, 'Beim App-Start aktualisieren', 'Refresh on app startup'),
            ),
            value: autoRefresh,
            onChanged: (value) {
              setState(() => autoRefresh = value);
            },
          ),
          const SizedBox(height: 12),
        ],
        if (!kIsWeb) ...[
          DropdownButtonFormField<BlockchainProtocol>(
            key: const ValueKey('blockchain-protocol'),
            isExpanded: true,
            initialValue: protocol,
            decoration: InputDecoration(
              labelText: tr(c, 'Verbindungsart', 'Connection type'),
            ),
            items: const [
              DropdownMenuItem(
                value: BlockchainProtocol.esplora,
                child: Text('Esplora · HTTPS'),
              ),
              DropdownMenuItem(
                value: BlockchainProtocol.electrum,
                child: Text('Electrum'),
              ),
            ],
            onChanged: (value) => setState(() => protocol = value!),
          ),
          const SizedBox(height: 16),
          if (protocol == BlockchainProtocol.electrum) ...[
            DropdownButtonFormField<String>(
              key: const ValueKey('electrum-source'),
              isExpanded: true,
              initialValue: electrumSource,
              decoration: InputDecoration(
                labelText: tr(c, 'Electrum-Server', 'Electrum server'),
              ),
              items: [
                const DropdownMenuItem(
                  value: ElectrumEndpoint.defaultUrl,
                  child: Text('Blockstream · TLS'),
                ),
                const DropdownMenuItem(
                  value: ElectrumEndpoint.backupUrl,
                  child: Text('BlueWallet · TLS'),
                ),
                DropdownMenuItem(
                  value: 'custom',
                  child: Text(tr(c, 'Eigene Node', 'Own node')),
                ),
              ],
              onChanged: (value) => setState(() {
                if (value == null) return;
                if (electrumSource == 'custom') {
                  customElectrumUrl = electrumUrl.text;
                }
                electrumSource = value;
                electrumUrl.text = value == 'custom'
                    ? customElectrumUrl
                    : value;
              }),
            ),
            if (electrumSource == 'custom') ...[
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('electrum-url'),
                controller: electrumUrl,
                onChanged: (_) => setState(() {}),
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: tr(c, 'Electrum-Adresse', 'Electrum address'),
                  hintText: 'ssl://node.example.org:50002',
                ),
              ),
            ],
          ],
          if (protocol == BlockchainProtocol.esplora) ...[
            DropdownButtonFormField<String>(
              key: const ValueKey('blockchain-source'),
              isExpanded: true,
              initialValue: blockchainSource,
              decoration: InputDecoration(
                labelText: tr(c, 'Datenquelle', 'Data source'),
              ),
              items: [
                for (final entry in blockchainSources.entries)
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)),
                DropdownMenuItem(
                  value: 'custom',
                  child: Text(tr(c, 'Eigene', 'Custom')),
                ),
              ],
              onChanged: (value) => setState(() {
                if (value == null) return;
                if (blockchainSource == 'custom') {
                  customEndpoint = endpoint.text;
                }
                blockchainSource = value;
                endpoint.text = value == 'custom' ? customEndpoint : value;
              }),
            ),
            if (blockchainSource == 'custom') ...[
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('blockchain-url'),
                controller: endpoint,
                onChanged: (_) => setState(() {}),
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: tr(c, 'Datenquelle (URL)', 'Data source (URL)'),
                ),
              ),
            ],
          ],
          SwitchListTile.adaptive(
            key: const ValueKey('blockchain-fallback'),
            contentPadding: EdgeInsets.zero,
            value: onionSelected ? false : fallback,
            onChanged: onionSelected
                ? null
                : (v) => setState(() => fallback = v),
            title: Text(tr(c, 'Ersatzquelle erlauben', 'Allow fallback')),
            subtitle: Text(
              onionSelected
                  ? tr(
                      c,
                      'Bei Tor deaktiviert – nur deine Node.',
                      'Disabled for Tor — your node only.',
                    )
                  : protocol == BlockchainProtocol.electrum
                  ? (electrumUrl.text.trim() == ElectrumEndpoint.defaultUrl
                        ? 'Electrum · BlueWallet'
                        : 'Electrum · Blockstream')
                  : endpoint.text.trim().replaceAll(RegExp(r'/+$'), '') ==
                        BlockchainSettings.defaultUrl
                  ? 'Blockstream'
                  : 'mempool.space',
            ),
          ),
        ] else ...[
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: _menuInset,
                vertical: 4,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  WalletToggleRow(
                    switchKey: const ValueKey('automatic-wallet-refresh'),
                    title: tr(
                      c,
                      'Beim App-Start aktualisieren',
                      'Refresh on app startup',
                    ),
                    value: autoRefresh,
                    onChanged: (value) {
                      setState(() => autoRefresh = value);
                      autoSave('autoRefresh', value);
                    },
                    info: WalletInfoButton(
                      key: const ValueKey('settings-info-blockchain'),
                      title: tr(
                        c,
                        'Beim App-Start aktualisieren',
                        'Refresh on app startup',
                      ),
                      message: tr(
                        c,
                        'Beim Öffnen von TARA startet die Aktualisierung aller entsperrten Wallets automatisch. Gesperrte Wallets mit eingerichtetem Hintergrundabgleich werden anschließend aktualisiert.',
                        'When TARA opens, all unlocked wallets refresh automatically. Locked wallets with background sync set up refresh afterwards.',
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  FutureBuilder<UmbrelSources>(
                    future: activeSources,
                    builder: (context, state) {
                      final sources = state.data;
                      final pending = state.hasError
                          ? tr(
                              c,
                              'Datenquellen nicht erreichbar',
                              'Data sources unavailable',
                            )
                          : tr(
                              c,
                              'Datenquellen werden ermittelt …',
                              'Checking data sources…',
                            );
                      final off = tr(c, 'Aus', 'Off');
                      return Column(
                        children: [
                          for (final group in UmbrelSourceGroup.values) ...[
                            if (group != UmbrelSourceGroup.chain)
                              const Divider(height: 1),
                            _SourceSummaryRow(
                              title: group.title(c),
                              help: group.help(c),
                              icon: switch (group) {
                                UmbrelSourceGroup.chain => Icons.hub_outlined,
                                UmbrelSourceGroup.price =>
                                  Icons.currency_exchange_rounded,
                                UmbrelSourceGroup.history =>
                                  Icons.show_chart_rounded,
                              },
                              provider: sources == null
                                  ? pending
                                  : switch (group) {
                                      UmbrelSourceGroup.chain =>
                                        sources.chain.label,
                                      UmbrelSourceGroup.price =>
                                        sources.price?.label ?? off,
                                      UmbrelSourceGroup.history =>
                                        sources.history?.label ??
                                            (sources.backfill
                                                ? sources
                                                          .backfillSource
                                                          ?.label ??
                                                      'Kraken'
                                                : off),
                                    },
                              onEdit: () => editSources(group),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
        SizedBox(height: kIsWeb ? 16 : 12),
        TextField(
          controller: gap,
          onChanged: kIsWeb ? gapChanged : null,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            errorText: invalidGap
                ? failureText(c, const VaultException('invalid_gap'))
                : null,
            labelText: tr(
              c,
              'Adress-Suchabstand · 1 bis 10.000',
              'Address gap limit · 1 to 10,000',
            ),
            suffixIcon: kIsWeb
                ? Padding(
                    padding: const EdgeInsetsDirectional.only(end: _menuInset),
                    child: SizedBox(
                      width: _helpWidth,
                      child: Center(
                        heightFactor: 1,
                        child: WalletInfoButton(
                          title: tr(
                            c,
                            'Adress-Suchabstand · 1 bis 10.000',
                            'Address gap limit · 1 to 10,000',
                          ),
                          message: tr(
                            c,
                            'Der Suchabstand legt fest, nach wie vielen unbenutzten Adressen in Folge die Suche endet. Fehlen Transaktionen, kann ein größerer Suchabstand helfen.',
                            'The gap limit determines how many consecutive unused addresses end the search. Increasing it can help find missing transactions.',
                          ),
                        ),
                      ),
                    ),
                  )
                : null,
          ),
        ),
        _SettingsSection(
          title: tr(c, 'Schutz & Backup', 'Protection & backup'),
          id: 'security',
          message: kIsWeb
              ? [
                  tr(
                    c,
                    'Alle angemeldeten Geräte greifen auf dieselben verschlüsselten Wallets auf dem Umbrel zu. Ein zusätzliches App-Passwort verlangt auf jedem Gerät eine Bestätigung der Identität.',
                    'All signed-in devices access the same encrypted wallets on the Umbrel. An additional app password requires authentication on each device.',
                  ),
                  tr(
                    c,
                    'Für den Hintergrundabgleich speichert der Umbrel die öffentlichen Schlüssel und den Transaktionsverlauf lokal und separat verschlüsselt. Der Abgleich kann diese Daten auch bei gesperrter Wallet lesen.',
                    'For background sync, the Umbrel stores public keys and transaction history locally in separately encrypted storage. Sync can read these data even when the wallet is locked.',
                  ),
                  tr(
                    c,
                    'Erst nach erfolgreicher Wiederherstellung ersetzt das Backup alle bisherigen Wallets und Einstellungen. Dafür werden die Backup-Datei und ihr Backup-Passwort benötigt.',
                    'A successful restore replaces all current wallets and settings. It requires the backup file and its backup password.',
                  ),
                ].join('\n\n')
              : tr(
                  c,
                  'Das App-Passwort schützt den Zugang zu TARA. Face ID oder der biometrische Schutz deines Geräts entsperrt nur die App; separat geschützte Wallets behalten ihr eigenes Passwort. Passwort- und Biometrieänderungen gelten direkt nach Bestätigung.\n\nEin Backup wird als passwortverschlüsselte Datei exportiert und kann auf iPhone oder Android importiert werden. Bewahre Datei und Backup-Passwort sicher auf. Das App-Passwort wird nicht exportiert; es gibt keine automatische Cloud-Synchronisierung. Ein Import ersetzt den vorhandenen Wallet-Bestand erst nach deiner Bestätigung.',
                  'The app password protects access to TARA. Face ID or device biometrics unlocks only the app; separately protected wallets retain their own passwords. Password and biometric changes apply immediately after confirmation.\n\nBackups are password-encrypted files that work across iPhone and Android. Keep the file and backup password safe. The app password is not exported and there is no automatic cloud synchronization. Import replaces existing wallets only after confirmation.',
                ),
        ),
        _SettingsActionCard(
          children: [
            ListTile(
              key: const ValueKey('app-password-settings'),
              leading: const Icon(Icons.lock_outline),
              title: kIsWeb && widget.controller.hasAppPassword
                  ? Text(tr(c, 'App-Passwort ändern', 'Change app password'))
                  : kIsWeb
                  ? Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: tr(c, 'App-Passwort', 'App password')),
                          const TextSpan(text: '  '),
                          TextSpan(
                            text: tr(c, 'Optional', 'Optional'),
                            style: const TextStyle(
                              fontSize: 12,
                              color: muted,
                              fontWeight: FontWeight.normal,
                            ),
                          ),
                        ],
                      ),
                    )
                  : Text(tr(c, 'App-Passwort', 'App password')),
              subtitle: kIsWeb
                  ? null
                  : Text(
                      widget.controller.hasAppPassword
                          ? tr(
                              c,
                              'Aktiv · zum Entfernen tippen',
                              'Enabled · tap to remove',
                            )
                          : tr(
                              c,
                              'Optional festlegen',
                              'Set an optional password',
                            ),
                    ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => password(),
            ),
            if (kIsWeb && widget.controller.hasAppPassword) ...[
              const Divider(height: 1),
              ListTile(
                key: const ValueKey('remove-app-password'),
                leading: const Icon(Icons.lock_open_rounded),
                title: Text(
                  tr(c, 'App-Passwort entfernen', 'Remove app password'),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => password(remove: true),
              ),
            ],
            if (widget.controller.biometricsAvailable &&
                widget.controller.hasAppPassword)
              SwitchListTile.adaptive(
                key: const ValueKey('app-biometric-settings'),
                secondary: Icon(
                  widget.controller.biometricName == 'Face ID'
                      ? Icons.face_rounded
                      : Icons.fingerprint_rounded,
                ),
                title: Text(widget.controller.biometricName),
                value: widget.controller.biometricIds.contains('app'),
                onChanged: busy
                    ? null
                    : (value) async {
                        setState(() => busy = true);
                        try {
                          await widget.controller.setBiometrics('app', value);
                        } catch (e) {
                          if (mounted) setState(() => error = e);
                        } finally {
                          if (mounted) setState(() => busy = false);
                        }
                      },
              ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.file_upload_outlined),
              title: Text(
                tr(
                  c,
                  'Verschlüsseltes Backup exportieren',
                  'Export encrypted backup',
                ),
              ),
              onTap: export,
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.file_download_outlined),
              title: Text(tr(c, 'Backup importieren', 'Import backup')),
              onTap: chooseImport,
            ),
          ],
        ),

        if (!kIsWeb)
          _SettingsSection(
            title: tr(c, 'TARA Wallet', 'TARA Wallet'),
            id: 'about',
            message: tr(
              c,
              'TARA beobachtet Bitcoin-Bestände und Transaktionen. Die App verwaltet keine privaten Bitcoin-Schlüssel und kann keine Bitcoin aus deinen Wallets ausgeben.\n\n„Quellcode ansehen“ zeigt den TARA-eigenen Code der installierten Version. Die verwendeten Bibliotheken sind unter „Lizenzen“ aufgeführt. Die einsehbaren Quellen sind kein unabhängiger Sicherheitsprüfbericht.',
              'TARA observes Bitcoin balances and transactions. It does not manage private Bitcoin keys and cannot spend bitcoin from your wallets.\n\nView source code shows TARA-owned source for the installed release. See Licenses for third-party libraries. Visible source is not an independent security audit.',
            ),
          ),
        if (kIsWeb) const SizedBox(height: 16),
        _SettingsActionCard(
          children: [
            if (!kIsWeb) ...[
              ListTile(
                key: const ValueKey('view-source'),
                leading: const Icon(Icons.code_rounded),
                title: Text(tr(c, 'Quellcode ansehen', 'View source code')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(c).push(
                  MaterialPageRoute<void>(builder: (_) => const SourcePage()),
                ),
              ),
              const Divider(height: 1),
            ],
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: Text(tr(c, 'Lizenzen', 'Licenses')),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(c).push<void>(
                kIsWeb
                    ? webLicensesRoute(PageStorageBucket())
                    : MaterialPageRoute<void>(
                        builder: (_) => const LicensePage(
                          applicationName: 'TARA Wallet',
                          applicationIcon: PublisherLinks(centered: true),
                          applicationVersion: _displayVersion,
                          applicationLegalese: taraCopyright,
                        ),
                      ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          kIsWeb
              ? tr(
                  c,
                  'Version {version}',
                  'Version {version}',
                ).replaceAll('{version}', _displayVersion)
              : '$_displayVersion · Bitcoin Mainnet',
          style: const TextStyle(color: muted),
        ),
        if (error != null) Notice(failureText(c, error!)),
        if (!kIsWeb) const SizedBox(height: 20),
        if (!kIsWeb)
          FilledButton(
            key: const ValueKey('save-settings'),
            onPressed: busy ? null : save,
            child: Text(
              tr(
                c,
                busy ? 'Speichert …' : 'Einstellungen speichern',
                busy ? 'Saving…' : 'Save settings',
              ),
            ),
          ),
        if (!kIsWeb) ...[
          const SizedBox(height: 20),
          Card(
            key: const ValueKey('donation-menu-entry'),
            child: ListTile(
              leading: const Icon(Icons.favorite_border_rounded),
              title: Text(
                tr(c, 'Spende und sag Danke', 'Donate and say thanks'),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(c).push(
                MaterialPageRoute<void>(builder: (_) => const DonationPage()),
              ),
            ),
          ),
        ],
        if (!kIsWeb) const SizedBox(height: 28),
      ],
    ),
  );
}

const _menuInset = 16.0;
const _helpWidth = 48.0;

class _MenuHeading extends StatelessWidget {
  const _MenuHeading(this.title, {this.first = false, this.info});
  final String title;
  final bool first;
  final Widget? info;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsetsDirectional.fromSTEB(0, first ? 0 : 24, _menuInset, 12),
    child: Row(
      children: [
        Expanded(
          child: Text(title, style: Theme.of(context).textTheme.titleLarge),
        ),
        if (info != null)
          SizedBox(
            width: _helpWidth,
            child: Center(child: info),
          ),
      ],
    ),
  );
}

class _SettingsActionCard extends StatelessWidget {
  const _SettingsActionCard({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final rows = Column(children: children);
    return Card(
      margin: kIsWeb ? EdgeInsets.zero : null,
      // Let the card clip the shared ink surface at its outer corners.
      child: kIsWeb
          ? ListTileTheme.merge(
              shape: const RoundedRectangleBorder(),
              child: rows,
            )
          : rows,
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.message,
    required this.title,
    required this.id,
  });
  final String id;
  final String message;
  final String title;
  @override
  Widget build(BuildContext context) {
    final info = WalletInfoButton(
      key: ValueKey('settings-info-$id'),
      title: title,
      message: message,
    );
    return kIsWeb
        ? _MenuHeading(title, info: info)
        : heading(context, title, action: info);
  }
}

class _SourceSummaryRow extends StatelessWidget {
  const _SourceSummaryRow({
    required this.icon,
    required this.title,
    required this.provider,
    required this.onEdit,
    required this.help,
  });
  final VoidCallback onEdit;
  final IconData icon;
  final String title, provider, help;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final label = Text(title, style: theme.bodyMedium?.copyWith(color: muted));
    final value = Text(
      provider,
      style: theme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 22, color: mint),
          const SizedBox(width: 14),
          Expanded(
            child: LayoutBuilder(
              builder: (_, size) {
                if (size.maxWidth <
                    440 * MediaQuery.textScalerOf(context).scale(1)) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [label, const SizedBox(height: 3), value],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: label),
                    const SizedBox(width: 16),
                    Flexible(
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: value,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: _helpWidth,
            child: Center(
              child: IconButton(
                style: walletActionStyle,
                tooltip:
                    '${tr(context, 'Datenquellen ändern', 'Change data sources')} · $title',
                onPressed: onEdit,
                icon: const Icon(Icons.edit_outlined, size: 19),
              ),
            ),
          ),
          SizedBox(
            width: _helpWidth,
            child: Center(
              child: WalletInfoButton(title: title, message: help),
            ),
          ),
        ],
      ),
    );
  }
}
