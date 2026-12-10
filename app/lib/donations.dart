import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

import 'ui.dart';
import 'popup_backdrop.dart';
import 'platform_native.dart'
    if (dart.library.js_interop) 'platform_web.dart'
    as host;

const donationLightningAddress = 'b1tc01n21@walletofsatoshi.com';
const donationLnurl =
    'lnurl1dp68gurn8ghj7ampd3kx2ar0veekzar0wd5xjtnrdakj7tnhv4kxctttdehhwm30d3h82unvwqhkyvt5vvcrzm3jxy6vv30k';
const donationOnchain =
    'bc1putw8969t5hvuq770e3vfwuf3u9zfrn47ux2crx78ae80jw08hqlq5exxgv';

class WalletScaffold extends StatelessWidget {
  const WalletScaffold({
    this.appBar,
    required this.body,
    this.bottomNavigationBar,
    this.showDonationFooter = true,
    super.key,
  });
  final PreferredSizeWidget? appBar;
  final Widget body;
  final Widget? bottomNavigationBar;
  final bool showDonationFooter;

  @override
  Widget build(BuildContext context) {
    final footer = kIsWeb && showDonationFooter;
    final scaffold = Scaffold(
      appBar: appBar,
      body: footer
          ? Stack(
              fit: StackFit.expand,
              children: [
                body,
                const Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 28,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0x000b1417), ink],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            )
          : body,
      bottomNavigationBar: footer
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (bottomNavigationBar != null) bottomNavigationBar!,
                SafeArea(
                  top: false,
                  minimum: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                  child: FilledButton.tonalIcon(
                    key: const ValueKey('donation-footer'),
                    style: FilledButton.styleFrom(
                      foregroundColor: mint,
                      backgroundColor: const Color(0xff203a34),
                      side: BorderSide(color: mint.withValues(alpha: .44)),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                    ),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const DonationPage(),
                      ),
                    ),
                    icon: const Icon(Icons.favorite_border_rounded, size: 18),
                    label: Text(
                      tr(
                        context,
                        'Spende und sag Danke',
                        'Donate and say thanks',
                      ),
                    ),
                  ),
                ),
              ],
            )
          : bottomNavigationBar,
    );
    return kIsWeb ? PopupBackdrop(child: scaffold) : scaffold;
  }
}

class DonationFooter extends StatelessWidget {
  const DonationFooter({required this.open, super.key});
  final VoidCallback open;
  @override
  Widget build(BuildContext c) => Stack(
    clipBehavior: Clip.none,
    children: [
      const Positioned(
        top: -24,
        left: 0,
        right: 0,
        height: 24,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x000b1417), ink],
              ),
            ),
          ),
        ),
      ),
      Material(
        color: ink,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: mint.withValues(alpha: .12))),
          ),
          child: SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('donation-footer'),
                style: FilledButton.styleFrom(
                  backgroundColor: mint,
                  foregroundColor: ink,
                  minimumSize: const Size(48, 52),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                ),
                onPressed: open,
                icon: const Icon(Icons.favorite_border_rounded, size: 20),
                label: Text(
                  tr(c, 'Spende und sag Danke', 'Donate and say thanks'),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

class DonationPage extends StatefulWidget {
  const DonationPage({super.key});
  @override
  State<DonationPage> createState() => _DonationPageState();
}

class _DonationPageState extends State<DonationPage> {
  bool onchain = false;
  bool opening = false;

  Future<void> copyDonation(String value, String message) async {
    await copyText(context, value, successMessage: message);
  }

  Future<void> recommend() async {
    final message = tr(
      context,
      'Ich möchte dir TARA Wallet empfehlen: eine kostenlose, trackingfreie Bitcoin-Watch-only-App. Damit behältst du deine Wallets im Blick, ohne private Schlüssel zu hinterlegen.',
      'I recommend TARA Wallet: a free, tracking-free Bitcoin watch-only app. Keep track of your wallets without entering private keys.',
    );
    try {
      final opened = await const MethodChannel('local.tara.wallet/support')
          .invokeMethod<bool>('recommendApp', message);
      if (opened == true) return;
    } on PlatformException catch (_) {
      // Offer a clear fallback without copying or sending anything automatically.
    } on MissingPluginException catch (_) {
      // Test or unsupported host.
    }
    if (mounted) {
      toast(
        context,
        tr(
          context,
          'Teilen ist gerade nicht verfügbar. Du kannst TARA auch persönlich weiterempfehlen.',
          'Sharing is currently unavailable. You can also recommend TARA in person.',
        ),
      );
    }
  }

  bool get macBrowser =>
      kIsWeb &&
      !host.isMobileBrowser &&
      defaultTargetPlatform == TargetPlatform.macOS;

  String copyLabel(BuildContext c) => onchain
      ? tr(c, 'Bitcoin-Adresse kopieren', 'Copy Bitcoin address')
      : tr(c, 'Lightning-Adresse kopieren', 'Copy Lightning address');

  Future<void> copyRecipient() => onchain
      ? copyDonation(
          donationOnchain,
          tr(
            context,
            'Bitcoin-Adresse kopiert. Füge sie als Empfänger in deiner Bitcoin-Wallet ein.',
            'Bitcoin address copied. Paste it as the recipient in your Bitcoin wallet.',
          ),
        )
      : copyDonation(
          donationLightningAddress,
          tr(
            context,
            'Lightning-Adresse kopiert. Füge sie als Empfänger in deiner Lightning-Wallet ein.',
            'Lightning address copied. Paste it as the recipient in your Lightning wallet.',
          ),
        );

  Future<void> pay() async {
    setState(() => opening = true);
    var opened = false;
    try {
      opened = await host.openDonationWallet(
        onchain: onchain,
        address: onchain ? donationOnchain : donationLnurl,
      );
    } on PlatformException catch (_) {
      /* Copy remains available. */
    } on MissingPluginException catch (_) {
      /* Unsupported host. */
    }
    if (!mounted) return;
    setState(() => opening = false);
    if (!opened) {
      toast(
        context,
        tr(
          context,
          'Keine passende Zahlungswallet gefunden. Du kannst die Adresse kopieren.',
          'No compatible payment wallet found. You can copy the address.',
        ),
      );
    }
  }

  @override
  Widget build(BuildContext c) {
    final storyTitle = tr(
      c,
      'Von einem Bitcoiner. Für Bitcoiner.',
      'From a Bitcoiner. For Bitcoiners.',
    );
    final privacy = tr(
      c,
      'Deine Privatsphäre hat für mich oberste Priorität. TARA ist komplett kostenlos und kommt ohne Tracking aus.',
      'Your privacy comes first for me. TARA is completely free and uses no tracking.',
    );
    final story = tr(
      c,
      'Mit TARA möchte ich der Bitcoin-Community etwas zurückgeben. Wenn dir die App hilft, freue ich mich über eine Spende. Ob und wie viel du gibst, entscheidest du.',
      'I built TARA to give something back to the Bitcoin community. If the app helps you, a donation would mean a lot to me. Whether you give and how much is up to you.',
    );
    final scanHelp = tr(
      c,
      'Mit deiner Zahlungswallet scannen. Den Betrag wählst du dort selbst.',
      'Scan with your payment wallet, then choose your own amount.',
    );
    final paymentHelp = tr(
      c,
      'Prüfe in deiner Zahlungswallet den Betrag, die Bitcoin-Adresse und die Netzwerkgebühr, bevor du die Zahlung bestätigst.',
      'Review and confirm the amount, recipient and any network fees there.',
    );
    final selector = SegmentedButton<bool>(
      style: kIsWeb
          ? SegmentedButton.styleFrom(
              selectedBackgroundColor: mint,
              selectedForegroundColor: ink,
            )
          : null,
      segments: const [
        ButtonSegment(
          value: false,
          label: Text('Lightning'),
          icon: Icon(Icons.bolt),
        ),
        ButtonSegment(
          value: true,
          label: Text('Onchain'),
          icon: Icon(Icons.link),
        ),
      ],
      selected: {onchain},
      onSelectionChanged: (value) => setState(() => onchain = value.single),
    );
    const qrDirectory = kIsWeb ? 'assets/umbrel_donations' : 'assets/donations';
    final qrImage = Image.asset(
      '$qrDirectory/${onchain ? 'onchain' : 'lightning'}.png',
      key: ValueKey(onchain ? 'onchain-qr' : 'lightning-qr'),
      filterQuality: kIsWeb ? FilterQuality.medium : FilterQuality.none,
      semanticLabel: onchain
          ? tr(
              c,
              'QR-Code für die Bitcoin-Spendenadresse',
              'QR code for the Bitcoin donation address',
            )
          : tr(
              c,
              'QR-Code für die Lightning-Spende (LNURL)',
              'QR code for the Lightning donation (LNURL)',
            ),
    );
    final qr = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 240),
        child: InkWell(
          onTap: kIsWeb && (host.isMobileBrowser || macBrowser) && !opening
              ? pay
              : null,
          customBorder: actionButtonShape,
          child: kIsWeb
              ? Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: qrImage,
                )
              : qrImage,
        ),
      ),
    );
    final openWallet = FilledButton.icon(
      key: ValueKey(
        macBrowser ? 'copy-donation-recipient' : 'open-donation-wallet',
      ),
      style: kIsWeb
          ? FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            )
          : null,
      onPressed: macBrowser
          ? copyRecipient
          : opening
          ? null
          : pay,
      icon: Icon(
        macBrowser ? Icons.copy_rounded : Icons.account_balance_wallet_outlined,
        size: 18,
      ),
      label: Text(
        macBrowser
            ? copyLabel(c)
            : tr(c, 'Zahlungswallet öffnen', 'Open payment wallet'),
        textAlign: TextAlign.center,
      ),
    );
    final recipient = _DonationAddress(
      label: onchain
          ? tr(c, 'Bitcoin-Adresse · Onchain', 'Bitcoin address · Onchain')
          : tr(c, 'Lightning-Adresse', 'Lightning address'),
      value: onchain ? donationOnchain : donationLightningAddress,
      help: onchain
          ? (kIsWeb
                ? tr(
                    c,
                    'Der QR-Code enthält die Bitcoin-Adresse für die Spende im Bitcoin-Hauptnetz. Die Adresse lässt sich auch ins Empfängerfeld einer Bitcoin-Wallet kopieren. Vor dem Senden zeigt die Wallet den Betrag und die Netzwerkgebühr an.',
                    'The QR code contains the donation address on the main Bitcoin network. The address can also be copied into a bitcoin wallet’s recipient field. The payment wallet shows the amount and network fee before sending.',
                  )
                : null)
          : tr(
              c,
              'Die Lightning-Adresse gehört ins Empfängerfeld einer Lightning-Wallet. Sie ähnelt einer E-Mail-Adresse, empfängt aber ausschließlich Zahlungen. Der Betrag wird in der Zahlungswallet gewählt.',
              'The Lightning address belongs in the recipient field of a Lightning wallet. It looks like an email address but only receives payments. The donation amount is chosen in the payment wallet.',
            ),
      copyLabel: copyLabel(c),
      onCopy: macBrowser ? null : copyRecipient,
      primaryAction: kIsWeb ? openWallet : null,
    );
    Widget lnurl({bool inlineCopy = false}) => _DonationAddress(
      inlineCopy: inlineCopy,
      label: tr(
        c,
        'LNURL · alternative Zahlungskennung',
        'LNURL · alternative payment code',
      ),
      value: donationLnurl,
      help: tr(
        c,
        'Die LNURL ist die Zahlungskennung im Lightning-QR-Code. Wallets mit einem LNURL-Feld können sie direkt verwenden. Die Zahlung geht an denselben Empfänger wie bei der Lightning-Adresse.',
        'The LNURL is the payment code in the Lightning QR code. Wallets with an LNURL field can use it directly. It pays the same recipient as the Lightning address.',
      ),
      copyLabel: tr(
        c,
        'LNURL-Zahlungskennung kopieren',
        'Copy LNURL payment code',
      ),
      onCopy: () => copyDonation(
        donationLnurl,
        tr(
          c,
          'LNURL-Zahlungskennung kopiert. Füge sie in deiner Lightning-Wallet ein.',
          'LNURL payment code copied. Paste it in your Lightning wallet.',
        ),
      ),
    );
    const sectionDivider = Padding(
      padding: EdgeInsets.symmetric(vertical: 14),
      child: Divider(height: 1),
    );
    final network = onchain ? 'Bitcoin · Mainnet' : 'Bitcoin · Lightning';
    return WalletScaffold(
      showDonationFooter: false,
      appBar: AppBar(
        title: Text(tr(c, 'Ein kleines Dankeschön', 'A little thank you')),
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: kIsWeb
              ? const EdgeInsets.fromLTRB(24, 8, 24, 32)
              : const EdgeInsets.all(24),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: kIsWeb ? 704 : double.infinity,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (kIsWeb) ...[
                    Row(
                      children: [
                        const Icon(
                          Icons.favorite_rounded,
                          color: amber,
                          size: 24,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            storyTitle,
                            style: Theme.of(c).textTheme.titleLarge,
                          ),
                        ),
                        WalletInfoButton(
                          title: storyTitle,
                          message: story,
                          dismissLabel: tr(
                            c,
                            'Danke für TARA!',
                            'Thanks for TARA!',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      privacy,
                      style: const TextStyle(color: muted, height: 1.5),
                    ),
                  ] else ...[
                    const SizedBox(height: 4),
                    const Icon(Icons.favorite_rounded, size: 44, color: amber),
                    const SizedBox(height: 16),
                    Text(
                      storyTitle,
                      style: Theme.of(c).textTheme.titleLarge,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '$privacy\n\n$story',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: muted, height: 1.5),
                    ),
                  ],
                  const SizedBox(height: 20),
                  selector,
                  const SizedBox(height: 16),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (kIsWeb) ...[
                            LayoutBuilder(
                              builder: (c, box) {
                                if (box.maxWidth >=
                                    MediaQuery.textScalerOf(c).scale(520)) {
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        children: [
                                          SizedBox(width: 200, child: qr),
                                          const SizedBox(width: 24),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                Text(
                                                  network,
                                                  style: Theme.of(c)
                                                      .textTheme
                                                      .bodySmall
                                                      ?.copyWith(color: muted),
                                                ),
                                                const SizedBox(height: 4),
                                                recipient,
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (!onchain) ...[
                                        sectionDivider,
                                        lnurl(inlineCopy: true),
                                      ],
                                    ],
                                  );
                                }
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Text(
                                      network,
                                      style: Theme.of(c).textTheme.titleMedium,
                                    ),
                                    const SizedBox(height: 12),
                                    recipient,
                                    const SizedBox(height: 20),
                                    qr,
                                    if (!onchain) ...[sectionDivider, lnurl()],
                                  ],
                                );
                              },
                            ),
                          ] else ...[
                            Text(
                              network,
                              style: const TextStyle(color: mint),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 20),
                            qr,
                            const SizedBox(height: 12),
                            Text(
                              scanHelp,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: muted, height: 1.5),
                            ),
                            const SizedBox(height: 24),
                            recipient,
                            if (!onchain) ...[sectionDivider, lnurl()],
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (!kIsWeb) ...[
                    const SizedBox(height: 16),
                    openWallet,
                    const SizedBox(height: 12),
                    Text(
                      paymentHelp,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: muted,
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  Text(
                    tr(
                      c,
                      'Schön, dass du TARA nutzt. Danke für deine Unterstützung!',
                      'I’m glad you use TARA. Thank you for your support!',
                    ),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: mint, height: 1.6),
                  ),
                  if (!kIsWeb) ...[
                    const SizedBox(height: 24),
                    Text(
                      tr(
                        c,
                        'Auch Weitersagen hilft: Wenn dir TARA gefällt, empfehle die App gerne einem Freund. Danke für deine Unterstützung!',
                        'Spreading the word helps too: if you like TARA, recommend it to a friend. Thank you for your support!',
                      ),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: muted, height: 1.5),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      key: const ValueKey('recommend-app'),
                      onPressed: recommend,
                      icon: const Icon(Icons.ios_share_rounded, size: 20),
                      label: Text(
                        tr(
                          c,
                          'Die App einem Freund empfehlen',
                          'Recommend the app to a friend',
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DonationAddress extends StatelessWidget {
  const _DonationAddress({
    required this.label,
    required this.value,
    required this.copyLabel,
    required this.onCopy,
    this.help,
    this.primaryAction,
    this.inlineCopy = false,
  });
  final bool inlineCopy;
  final String? help;
  final Widget? primaryAction;
  final String label;
  final String value;
  final String copyLabel;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext c) {
    final address = Container(
      padding: kIsWeb
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 10)
          : null,
      decoration: kIsWeb
          ? BoxDecoration(color: ink, borderRadius: BorderRadius.circular(12))
          : null,
      child: SelectableText(
        value,
        semanticsLabel: kIsWeb ? value : null,
        textDirection: TextDirection.ltr,
        style: const TextStyle(
          fontFamily: 'monospace',
          fontSize: 13,
          height: 1.6,
        ),
      ),
    );
    const icon = Icon(Icons.copy_rounded, size: 18);
    final copyButton = kIsWeb
        ? FilledButton.icon(
            key: value != donationLnurl
                ? const ValueKey('copy-donation-recipient')
                : null,
            onPressed: onCopy,
            icon: icon,
            label: Text(
              inlineCopy
                  ? MaterialLocalizations.of(c).copyButtonLabel
                  : copyLabel,
              semanticsLabel: copyLabel,
              textAlign: TextAlign.center,
            ),
          )
        : OutlinedButton.icon(
            onPressed: onCopy,
            icon: icon,
            label: Text(copyLabel, textAlign: TextAlign.center),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (kIsWeb)
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (help != null)
                WalletInfoButton(
                  title: label,
                  message: help!,
                  dismissLabel: tr(
                    c,
                    'Zurück zur Spendenseite',
                    'Back to the donation page',
                  ),
                ),
            ],
          )
        else
          Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        if (inlineCopy)
          Row(
            children: [
              Expanded(child: address),
              const SizedBox(width: 12),
              copyButton,
            ],
          )
        else
          address,
        if (primaryAction != null) ...[
          const SizedBox(height: 12),
          primaryAction!,
        ],
        if (!inlineCopy && onCopy != null) ...[
          const SizedBox(height: 8),
          copyButton,
        ],
        if (!kIsWeb && help != null) ...[
          const SizedBox(height: 8),
          Text(help!, style: const TextStyle(color: muted, height: 1.5)),
        ],
      ],
    );
  }
}
