import 'donations.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ui.dart';

void showSourceTerms(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr(
                c,
                'Urheber- und Nutzungshinweis',
                'Copyright and permitted use',
              ),
              style: Theme.of(c).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            const Text(taraCopyright),
            const SizedBox(height: 16),
            Text(
              tr(
                c,
                'Alle Rechte am TARA-eigenen Quellcode bleiben vorbehalten. Die Einsicht und Nutzung wird ausschließlich zur Verifikation der Funktionsweise, Sicherheit und Datenschutz-Eigenschaften von TARA gestattet.\n\nDie Bereitstellung ist keine Open-Source-Freigabe. Ohne vorherige ausdrückliche Erlaubnis der Rechteinhaber ist keine Übernahme in andere Projekte, Bearbeitung, Weiterveröffentlichung, Weitergabe oder kommerzielle Verwertung gestattet.\n\nZwingende gesetzliche Rechte bleiben unberührt. Für enthaltene Drittanbieter-Komponenten gelten deren jeweilige Lizenzen; diese findest du unter „Lizenzen“.',
                'All rights in TARA-owned source code are reserved. Viewing and use are permitted solely to verify TARA’s functionality, security and privacy properties.\n\nProviding this source does not constitute an open-source license. Incorporation into other projects, modification, republication, redistribution or commercial exploitation requires prior express permission from the rights holders.\n\nMandatory statutory rights remain unaffected. Third-party components remain subject to their respective licenses, available under Licenses.',
              ),
              style: const TextStyle(height: 1.5),
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: () => Navigator.pop(c),
              child: Text(tr(c, 'Schließen', 'Close')),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Source is shipped with this exact release, never fetched from a website.
class SourcePage extends StatefulWidget {
  const SourcePage({super.key});
  @override
  State<SourcePage> createState() => _SourcePageState();
}

class _SourcePageState extends State<SourcePage> {
  Map<String, dynamic>? data;
  bool failed = false;
  String filter = '';
  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  Future<void> load() async {
    try {
      final source = jsonDecode(
        await rootBundle.loadString('assets/source/source.json'),
      ) as Map<String, dynamic>;
      if (source['schema'] != 1 || source['files'] is! List) {
        throw const FormatException();
      }
      if (mounted) setState(() => data = source);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  @override
  Widget build(BuildContext c) {
    final files = (data?['files'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .where(
          (file) => (file['path'] as String).toLowerCase().contains(
            filter.toLowerCase(),
          ),
        )
        .toList();
    return SelectionContainer.disabled(
      child: WalletScaffold(
        appBar: AppBar(
          title: Text(tr(c, 'Quellcode ansehen', 'View source code')),
        ),
        body: SafeArea(
          child: data == null
              ? Center(
                  child: failed
                      ? Text(
                          tr(
                            c,
                            'Quellcode konnte nicht geladen werden.',
                            'Could not load source code.',
                          ),
                        )
                      : const TaraActivity(),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'TARA · ${data!['version']}',
                            style: const TextStyle(color: mint),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            tr(
                              c,
                              'TARA-eigener Quellcode dieser Version. Nur zur Verifikation. Alle Rechte vorbehalten.',
                              'TARA-owned source for this release. For verification only. All rights reserved.',
                            ),
                            style: const TextStyle(color: muted, height: 1.4),
                          ),
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              key: const ValueKey('source-terms'),
                              onPressed: () => showSourceTerms(c),
                              icon: const Icon(Icons.info_outline, size: 18),
                              label: Text(
                                tr(
                                  c,
                                  'Urheber- und Nutzungshinweis',
                                  'Copyright and permitted use',
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            key: const ValueKey('source-search'),
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search),
                              labelText: tr(c, 'Datei suchen', 'Find file'),
                            ),
                            onChanged: (value) =>
                                setState(() => filter = value),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: files.length,
                        itemBuilder: (c, index) {
                          final file = files[index];
                          return ListTile(
                            leading: const Icon(Icons.code_rounded),
                            title: Text(file['path'] as String),
                            onTap: () => Navigator.of(c).push(
                              MaterialPageRoute<void>(
                                builder: (_) => SourceFilePage(
                                  path: file['path'] as String,
                                  source: file['text'] as String,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class SourceFilePage extends StatefulWidget {
  const SourceFilePage({required this.path, required this.source, super.key});
  final String path;
  final String source;
  @override
  State<SourceFilePage> createState() => _SourceFilePageState();
}

class _SourceFilePageState extends State<SourceFilePage> {
  static const pageSize = 100;
  late final lines = widget.source.split('\n');
  final scroll = ScrollController();
  int page = 0;
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void go(int value) {
    setState(() => page = value);
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext c) {
    final pages = (lines.length / pageSize).ceil();
    final start = page * pageSize;
    final visible = lines.skip(start).take(pageSize).toList();
    return SelectionContainer.disabled(
      child: WalletScaffold(
        appBar: AppBar(
          title: Text(widget.path, style: const TextStyle(fontSize: 14)),
          actions: [
            IconButton(
              onPressed: () => showSourceTerms(c),
              tooltip: tr(
                c,
                'Urheber- und Nutzungshinweis',
                'Copyright and permitted use',
              ),
              icon: const Icon(Icons.info_outline),
            ),
          ],
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            controller: scroll,
            padding: const EdgeInsets.all(16),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Text(
                [
                  for (var i = 0; i < visible.length; i++)
                    '${(start + i + 1).toString().padLeft(5)}  ${visible[i]}',
                ].join('\n'),
                key: const ValueKey('source-code'),
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 14,
                  height: 1.55,
                ),
                softWrap: false,
              ),
            ),
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              IconButton(
                tooltip: tr(c, 'Vorherige Seite', 'Previous page'),
                onPressed: page > 0 ? () => go(page - 1) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Text('${page + 1} / $pages'),
              IconButton(
                tooltip: tr(c, 'Nächste Seite', 'Next page'),
                onPressed: page + 1 < pages ? () => go(page + 1) : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
