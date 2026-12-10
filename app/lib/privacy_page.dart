import 'donations.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ui.dart';

enum AppIconChoice { original, weather, calculator, game, radio, utility, law }

String appIconLabel(BuildContext c, AppIconChoice icon) => switch (icon) {
  AppIconChoice.original => 'TARA',
  AppIconChoice.weather => tr(c, 'Wetter', 'Weather'),
  AppIconChoice.calculator => tr(c, 'Rechner', 'Calculator'),
  AppIconChoice.game => tr(c, 'Spiel', 'Game'),
  AppIconChoice.law => tr(c, 'Gesetze', 'Laws'),
  AppIconChoice.radio => 'Radio',
  AppIconChoice.utility => tr(c, 'System', 'System'),
};

class AppIcons {
  static const channel = MethodChannel('local.tara.wallet/icons');
  Future<AppIconChoice> current() async {
    final name = await channel.invokeMethod<String>('getIcon');
    return AppIconChoice.values.firstWhere((icon) => icon.name == name);
  }

  Future<void> change(AppIconChoice icon) =>
      channel.invokeMethod<void>('setIcon', icon.name);
}

class PrivacyPage extends StatefulWidget {
  const PrivacyPage({super.key});
  @override
  State<PrivacyPage> createState() => _PrivacyPageState();
}

class _PrivacyPageState extends State<PrivacyPage> {
  final icons = AppIcons();
  AppIconChoice? selected;
  bool busy = false;
  bool failed = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final current = await icons.current();
      if (mounted) setState(() => selected = current);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  Future<void> change(AppIconChoice icon) async {
    if (busy || selected == icon) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      await icons.change(icon);
      final current = await icons.current();
      if (mounted) setState(() => selected = current);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) => WalletScaffold(
    appBar: AppBar(title: Text(tr(c, 'Privatsphäre', 'Privacy'))),
    body: PageBody(
      children: [
        heading(c, tr(c, 'App-Icon', 'App icon')),
        Text(
          tr(
            c,
            'Ändert das Symbol. Der App-Name bleibt TARA.',
            'Changes the icon. The app name stays TARA.',
          ),
          style: const TextStyle(color: muted),
        ),
        const SizedBox(height: 16),
        for (final icon in AppIconChoice.values)
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(
                color: selected == icon ? mint : Colors.transparent,
              ),
            ),
            child: ListTile(
              key: ValueKey('app-icon-${icon.name}'),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 10,
              ),
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.asset(
                  'assets/icons/${icon.name}.png',
                  width: 48,
                  height: 48,
                ),
              ),
              title: Text(appIconLabel(c, icon)),
              trailing: selected == icon
                  ? const Icon(Icons.check_rounded, color: mint)
                  : null,
              enabled: !busy,
              onTap: () => change(icon),
            ),
          ),
      ],
    ),
    bottomNavigationBar: busy || failed
        ? SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (busy) const LinearProgressIndicator(),
                  if (failed)
                    Notice(
                      tr(
                        c,
                        'Das App-Icon konnte nicht geändert werden.',
                        'Could not change the app icon.',
                      ),
                    ),
                ],
              ),
            ),
          )
        : null,
  );
}
