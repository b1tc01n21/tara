import 'donations.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'ui.dart';
import 'platform_native.dart'
    if (dart.library.js_interop) 'platform_web.dart'
    show supportsClipboardRead;
import 'wallet_controller.dart';

class TrimPublicKeyWhitespace extends TextInputFormatter {
  const TrimPublicKeyWhitespace();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (!newValue.composing.isCollapsed) return newValue;
    final text = newValue.text.trim();
    if (text == newValue.text) return newValue;
    final leading = newValue.text.length - newValue.text.trimLeft().length;
    int offset(int value) => (value - leading).clamp(0, text.length);
    return TextEditingValue(
      text: text,
      selection: TextSelection(
        baseOffset: offset(newValue.selection.baseOffset),
        extentOffset: offset(newValue.selection.extentOffset),
        affinity: newValue.selection.affinity,
        isDirectional: newValue.selection.isDirectional,
      ),
    );
  }
}

class ImportAccountPage extends StatefulWidget {
  const ImportAccountPage(this.controller, {this.accountId, super.key});
  final WalletController controller;
  final String? accountId;
  @override
  State<ImportAccountPage> createState() => _ImportAccountPageState();
}

class _ImportAccountPageState extends State<ImportAccountPage> {
  final name = TextEditingController();
  final keyInput = TextEditingController();
  final password = TextEditingController();
  final repeated = TextEditingController();
  final keys = <WatchKey>[];
  AccountPrivacy privacy = AccountPrivacy.open;
  Object? error;
  bool busy = false;
  bool get addingKey => widget.accountId != null;
  @override
  void dispose() {
    for (final field in [name, keyInput, password, repeated]) {
      field.clear();
      field.dispose();
    }
    super.dispose();
  }

  WatchKey readKey() {
    final text = keyInput.text.trim();
    if (text != keyInput.text) {
      keyInput.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }
    return WatchKey.parse(text);
  }

  Future<void> pasteKey() async {
    try {
      final clipboard = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted || busy || clipboard?.text == null) return;
      final text = clipboard!.text!.trim();
      setState(() {
        keyInput.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = e);
    }
  }

  void collect() {
    try {
      final key = readKey();
      if (keys.any(key.overlapsWith)) {
        throw const VaultException('duplicate_public_key');
      }
      setState(() {
        keys.add(key);
        keyInput.clear();
        error = null;
      });
    } catch (e) {
      setState(() => error = e);
    }
  }

  Future<void> save() async {
    if (busy) return;
    final formRoute = ModalRoute.of(context)!;
    final navigator = Navigator.of(context);
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (addingKey) {
        await widget.controller.addKey(widget.accountId!, readKey());
      } else {
        final all = [...keys, if (keyInput.text.trim().isNotEmpty) readKey()];
        if (privacy != AccountPrivacy.open && password.text != repeated.text) {
          throw const VaultException('password_mismatch');
        }
        await widget.controller.addAccount(
          WalletAccount(name: name.text.trim(), keys: all),
          privacy,
          password.text,
        );
      }
      // Leaving the form while the Umbrel write is in flight must never pop
      // whichever page replaced it. A route can still be mounted mid-pop.
      if (formRoute.isCurrent && !formRoute.isFirst) {
        navigator.pop();
      } else if (formRoute.isActive && !formRoute.isFirst) {
        navigator.removeRoute(formRoute);
      } else if (mounted && formRoute.isFirst) {
        setState(() => busy = false);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e;
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext c) => WalletScaffold(
    appBar: AppBar(
      title: Text(
        tr(
          c,
          addingKey
              ? 'Schlüssel ergänzen'
              : kIsWeb
              ? 'Wallet hinzufügen'
              : 'Wallet importieren',
          addingKey
              ? 'Add public key'
              : kIsWeb
              ? 'Add wallet'
              : 'Import wallet',
        ),
      ),
    ),
    body: PageBody(
      children: [
        if (!kIsWeb) ...[
          Text(
            tr(
              c,
              'Deine Bitcoin.\nNur im Blick.',
              'Your bitcoin.\nJust in view.',
            ),
            style: Theme.of(c).textTheme.headlineLarge,
          ),
          const SizedBox(height: 16),
        ],
        Notice(
          tr(
            c,
            'TARA beobachtet deine Wallet. Du kannst hier keine Bitcoin ausgeben. Gib niemals Seed-Wörter oder private Schlüssel ein.',
            'TARA watches your wallet. You cannot spend bitcoin here. Never enter seed words or private keys.',
          ),
          warning: false,
        ),
        const SizedBox(height: 18),
        if (!addingKey) ...[
          TextField(
            controller: name,
            maxLength: 80,
            enabled: !busy,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: tr(c, 'Wallet-Name', 'Wallet name'),
              prefixIcon: kIsWeb
                  ? const Icon(Icons.account_balance_wallet_outlined)
                  : null,
            ),
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          key: const ValueKey('public-key-input'),
          controller: keyInput,
          enabled: !busy,
          textDirection: TextDirection.ltr,
          minLines: 3,
          maxLines: 5,
          inputFormatters: const [TrimPublicKeyWhitespace()],
          autocorrect: false,
          keyboardType: TextInputType.visiblePassword,
          textCapitalization: TextCapitalization.none,
          smartDashesType: SmartDashesType.disabled,
          smartQuotesType: SmartQuotesType.disabled,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          decoration: InputDecoration(
            labelText: tr(
              c,
              'Öffentlicher Wallet-Schlüssel',
              'Wallet public key',
            ),
            alignLabelWithHint: kIsWeb,
            hintText: 'xpub… / ypub… / zpub…',
            suffixIcon: supportsClipboardRead
                ? IconButton(
                    tooltip: MaterialLocalizations.of(c).pasteButtonLabel,
                    onPressed: busy ? null : pasteKey,
                    icon: const Icon(Icons.content_paste_rounded, size: 20),
                  )
                : null,
          ),
        ),
        const SizedBox(height: 12),
        ExpansionTile(
          backgroundColor: kIsWeb ? panel : null,
          collapsedBackgroundColor: kIsWeb ? panel : null,
          leading: kIsWeb
              ? const Icon(Icons.help_outline_rounded, size: 20)
              : null,
          tilePadding: kIsWeb
              ? const EdgeInsets.symmetric(horizontal: 16)
              : EdgeInsets.zero,
          title: Text(
            tr(
              c,
              'Wo finde ich diesen Schlüssel?',
              'Where do I find this key?',
            ),
          ),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                kIsWeb ? 16 : 0,
                kIsWeb ? 8 : 0,
                kIsWeb ? 16 : 0,
                20,
              ),
              child: Text(
                tr(
                  c,
                  'Der erweiterte öffentliche Schlüssel steht in der ursprünglichen Wallet meist unter „Konto“, „Export“ oder „Watch-only“. Er beginnt mit xpub, ypub oder zpub und umfasst die Empfangs- und Wechselgeldadressen eines Kontos. Bei xpub prüft TARA mehrere Adresstypen. Der Schlüssel macht den Zahlungsverlauf einsehbar.',
                  'The original wallet usually lists the extended public key under Account, Export or Watch-only. It starts with xpub, ypub or zpub and covers an account’s receiving and change addresses. TARA checks several address types for xpub. The key reveals the payment history.',
                ),
                style: const TextStyle(color: muted, height: 1.5),
              ),
            ),
          ],
        ),
        if (!addingKey) ...[
          if (kIsWeb) const SizedBox(height: 12),
          for (final key in keys)
            ListTile(
              tileColor: kIsWeb ? panel : null,
              contentPadding: kIsWeb
                  ? const EdgeInsets.symmetric(horizontal: 16)
                  : EdgeInsets.zero,
              leading: const Icon(Icons.key),
              title: Text(kindLabel(key.kind)),
              subtitle: Text(shortId(key.canonicalXpub)),
              trailing: IconButton(
                tooltip: tr(c, 'Entfernen', 'Remove'),
                onPressed: busy ? null : () => setState(() => keys.remove(key)),
                icon: const Icon(Icons.close),
              ),
            ),
          if (kIsWeb && keys.isNotEmpty) const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: busy ? null : collect,
            icon: const Icon(Icons.add),
            label: Text(
              tr(c, 'Weiteren Schlüssel vorbereiten', 'Prepare another key'),
            ),
          ),
          heading(c, tr(c, 'Privatsphäre', 'Privacy')),
          DropdownButtonFormField<AccountPrivacy>(
            decoration: kIsWeb
                ? const InputDecoration(
                    prefixIcon: Icon(Icons.lock_outline_rounded),
                  )
                : null,
            initialValue: privacy,
            isExpanded: true,
            items: [
              DropdownMenuItem(
                value: AccountPrivacy.open,
                child: Text(tr(c, 'Sichtbar', 'Visible')),
              ),
              DropdownMenuItem(
                value: AccountPrivacy.locked,
                child: Text(
                  tr(
                    c,
                    'Sichtbar, mit Passwort',
                    'Visible, password protected',
                  ),
                ),
              ),
              DropdownMenuItem(
                value: AccountPrivacy.hidden,
                child: Text(
                  tr(
                    c,
                    'Verborgen, mit Passwort',
                    'Hidden, password protected',
                  ),
                ),
              ),
            ],
            onChanged: busy
                ? null
                : (value) => setState(() => privacy = value!),
          ),
          if (privacy != AccountPrivacy.open) ...[
            const SizedBox(height: 20),
            PasswordField(
              controller: password,
              label: tr(c, 'Wallet-Passwort', 'Wallet password'),
            ),
            const SizedBox(height: 16),
            PasswordField(
              controller: repeated,
              label: tr(c, 'Passwort wiederholen', 'Repeat password'),
            ),
            if (kIsWeb) const SizedBox(height: 12),
            Notice(
              tr(
                c,
                'Beim Verlassen der App wird diese Wallet gesperrt. Eine verborgene Wallet erscheint erst nach „Entsperren“. Ohne Passwort gibt es keine Wiederherstellung.',
                'This wallet locks when you leave the app. A hidden wallet only appears after Unlock. There is no recovery without its password.',
              ),
            ),
            if (kIsWeb)
              Text(
                tr(
                  c,
                  'Für den Hintergrundabgleich speichert dein Umbrel die öffentlichen Schlüssel und den zuletzt ermittelten Verlauf separat verschlüsselt. Der Dienst kann beides ohne Wallet-Passwort lesen. Die Wallet-Ansicht bleibt gesperrt.',
                  'For background updates, your Umbrel stores public keys and the latest history separately encrypted. Its sync service can read both without the wallet password. The wallet screen stays locked.',
                ),
              ),
          ],
        ],
        if (error != null) ...[
          const SizedBox(height: 12),
          Notice(failureText(c, error!)),
        ],
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: busy ? null : save,
          icon: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: TaraActivity(size: 18),
                )
              : const Icon(Icons.arrow_forward_rounded),
          label: Text(
            tr(
              c,
              addingKey ? 'Schlüssel hinzufügen' : 'Wallet hinzufügen',
              addingKey ? 'Add key' : 'Add wallet',
            ),
          ),
        ),
        const SizedBox(height: 24),
      ],
    ),
  );
}
