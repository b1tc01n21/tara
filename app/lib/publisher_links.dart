import 'package:flutter/material.dart';

import 'platform_native.dart'
    if (dart.library.js_interop) 'platform_web.dart'
    as host;
import 'ui.dart';

const _onionHost =
    'gxlnrd3syk7b6pohku6zvq4ipsr44law2xgjqn6cxcou5movtom52bid.onion';
const _nostrProfile =
    'https://primal.net/p/npub1zv4nrgvha2cycmtrw4kavs3adu8lkjtuc8qy5hcjugj503ec6qfsylxjx3';

final _linkColor = WidgetStateProperty<Color>.fromMap({
  WidgetState.hovered | WidgetState.focused: mint,
  WidgetState.any: muted,
});

class PublisherLinks extends StatelessWidget {
  const PublisherLinks({this.centered = false, super.key});

  final bool centered;

  @override
  Widget build(BuildContext context) {
    // This locale is resolved from walletLanguages before Flutter's dialog fallback.
    final language = Localizations.localeOf(context).languageCode;
    final address = Uri.http(
      _onionHost,
      '/$language/tara/',
    ).replace(fragment: 'licenses').toString();
    return Wrap(
      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      children: [
        const _PublisherLink(label: 'Nostr', address: _nostrProfile),
        const _PublisherLink(
          label: 'GitHub',
          address: 'https://github.com/b1tc01n21/tara',
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: _PublisherLink(
                label: tr(context, 'Tor-Website', 'Tor website'),
                address: address,
              ),
            ),
            TooltipVisibility(
              visible: true,
              child: IconButton(
                tooltip: tr(
                  context,
                  '.onion-Adresse kopieren',
                  'Copy .onion address',
                ),
                alignment: AlignmentDirectional.centerStart,
                padding: EdgeInsets.zero,
                style: ButtonStyle(
                  foregroundColor: _linkColor,
                  overlayColor: const WidgetStatePropertyAll(
                    Colors.transparent,
                  ),
                  minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
                ),
                icon: const Icon(Icons.copy_rounded, size: 16),
                onPressed: () => copyText(context, address),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _PublisherLink extends StatelessWidget {
  const _PublisherLink({required this.label, required this.address});

  final String label;
  final String address;

  @override
  Widget build(BuildContext context) {
    final textStyle = Theme.of(context).textTheme.bodySmall!;
    return Semantics(
      link: true,
      child: TextButton(
        isSemanticButton: false,
        style: ButtonStyle(
          foregroundColor: _linkColor,
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          minimumSize: const WidgetStatePropertyAll(Size(0, 40)),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 4),
          ),
          textStyle: WidgetStateProperty.resolveWith(
            (states) => textStyle.copyWith(
              decoration:
                  states.contains(WidgetState.hovered) ||
                      states.contains(WidgetState.focused)
                  ? TextDecoration.underline
                  : TextDecoration.none,
              decorationColor: mint,
            ),
          ),
        ),
        onPressed: () async {
          if (await host.openPublisherLink(address) || !context.mounted) return;
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(label),
              content: SelectableText(
                address,
                textDirection: TextDirection.ltr,
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(tr(context, 'Schließen', 'Close')),
                ),
                TextButton(
                  onPressed: () => copyText(context, address),
                  child: Text(tr(context, 'Adresse kopieren', 'Copy address')),
                ),
              ],
            ),
          );
        },
        child: Text(label),
      ),
    );
  }
}
