import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'publisher_links.dart';
import 'ui.dart';
import 'web_fonts.dart';

class LicensesRoute extends PageRouteBuilder<void> {
  LicensesRoute(this.version, this.position)
    : super(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => PageStorage(
          bucket: position,
          child: CompactLicenses(version: version),
        ),
      );

  final String version;
  final PageStorageBucket position;
}

class CompactLicenses extends StatefulWidget {
  const CompactLicenses({required this.version, super.key});

  final String version;

  @override
  State<CompactLicenses> createState() => _CompactLicensesState();
}

const _ownPackage = 'TARA Wallet';
const _ownLicense = 'assets/legal/TARA.txt';
const _indexed = kIsWeb && bool.fromEnvironment('TARA_LICENSE_INDEX');

class _Package {
  final entries = <LicenseEntry>[];
  final assets = <String>[];
  String? indexFile;
  int indexCount = 0;
  int get count => entries.length + assets.length + indexCount;
  _Paragraphs? ready;
  Future<_Paragraphs>? _pending;

  Future<_Paragraphs> load() => _pending ??= _read();
  Future<_Paragraphs> _read() async {
    try {
      final result = <LicenseEntry>[
        for (final asset in assets)
          LicenseEntryWithLineBreaks(
            const [],
            await rootBundle.loadString(asset, cache: false),
          ),
        ...entries,
      ];
      if (indexFile case final file?) {
        final raw = await rootBundle.loadString(
          'license-catalog/$file',
          cache: false,
        );
        for (final text in (jsonDecode(raw) as List).cast<String>()) {
          result.add(LicenseEntryWithLineBreaks(const [], text));
        }
      }
      return ready = _Paragraphs(result);
    } finally {
      // A failed asset request must be retryable.
      _pending = null;
    }
  }
}

// Flutter parses all paragraphs of an entry on first access. Only visit
// entries needed by the viewport, retaining the result when scrolling back.
class _Paragraphs {
  _Paragraphs(List<LicenseEntry> entries)
    : _remaining = entries.expand((e) => e.paragraphs).iterator;
  Iterator<LicenseParagraph>? _remaining;
  final _seen = <LicenseParagraph>[];
  int? get length => _remaining == null ? _seen.length : null;
  LicenseParagraph? at(int index) {
    while (index >= _seen.length) {
      final rest = _remaining;
      if (rest == null || !rest.moveNext()) {
        _remaining = null;
        return null;
      }
      _seen.add(rest.current);
    }
    return _seen[index];
  }
}

typedef _Catalog = Map<String, _Package>;
final _own = _Package()..assets.add(_ownLicense);
_Catalog? _cached;
Future<_Catalog>? _loading;
Future<_Catalog> _catalog() => _loading ??= _readCatalog();
Future<_Catalog> _readCatalog() async {
  try {
    final packages = SplayTreeMap<String, _Package>((a, b) {
      final order = a.toLowerCase().compareTo(b.toLowerCase());
      return order == 0 ? a.compareTo(b) : order;
    });
    if (_indexed) {
      final raw = await rootBundle.loadString(
        'license-catalog/index.json',
        cache: false,
      );
      for (final entry in (jsonDecode(raw) as Map<String, dynamic>).entries) {
        final data = entry.value as List;
        packages[entry.key] = _Package()
          ..indexFile = data[0] as String
          ..indexCount = data[1] as int;
      }
      for (final asset in webLicenseAssets.entries) {
        for (final name in asset.value) {
          (packages[name] ??= _Package()).assets.add(asset.key);
        }
      }
    } else {
      await for (final entry in LicenseRegistry.licenses) {
        for (final name in entry.packages) {
          (packages[name] ??= _Package()).entries.add(entry);
        }
      }
    }
    final own = packages.remove(_ownPackage);
    own?.assets.insert(0, _ownLicense);
    return _cached = {_ownPackage: own ?? _own, ...packages};
  } finally {
    _loading = null;
  }
}

// Entering settings gives the two small local assets a head start. The
// licenses screen handles errors and can retry the same request.
void prepareWebLicenses() {
  if (!_indexed) return;
  if (_cached == null) _catalog().ignore();
  if (_own.ready == null) _own.load().ignore();
}

class _CompactLicensesState extends State<CompactLicenses> {
  late String selected;
  @override
  void initState() {
    super.initState();
    selected =
        PageStorage.maybeOf(context)?.readState(context, identifier: 'package')
            as String? ??
        _ownPackage;
  }

  void select(String name) {
    PageStorage.maybeOf(context)
        ?.writeState(context, name, identifier: 'package');
    setState(() => selected = name);
  }

  late var catalog = _cached == null ? _catalog() : null;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr(context, 'Lizenzen', 'Licenses'))),
    body: SafeArea(
      child: FutureBuilder<_Catalog>(
        future: catalog,
        initialData: _cached ?? {_ownPackage: _own},
        builder: (context, snapshot) {
          final packages = snapshot.data;
          if (snapshot.hasError || packages == null || packages.isEmpty) {
            return ListView(
              padding: const EdgeInsets.all(20),
              children: [
                _Publisher(version: widget.version),
                const SizedBox(height: 12),
                if (snapshot.hasError || packages?.isEmpty == true) ...[
                  Text(
                    tr(
                      context,
                      'Die Lizenztexte konnten nicht geladen werden.',
                      'The license texts could not be loaded.',
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.refresh),
                    onPressed: () => setState(() => catalog = _catalog()),
                    label: Text(tr(context, 'Erneut versuchen', 'Try again')),
                  ),
                ] else
                  const LinearProgressIndicator(),
              ],
            );
          }
          final names = packages.keys.toList(growable: false);
          final active = packages.containsKey(selected)
              ? selected
              : names.first;
          final selectedFill = Theme.of(context).colorScheme.onSurface
              .withValues(alpha: .07);
          final text = Directionality(
            textDirection: active == _ownPackage
                ? TextDirection.ltr
                : Directionality.of(context),
            child: _LicenseText(
              key: PageStorageKey('text-$active'),
              package: packages[active]!,
            ),
          );
          return LayoutBuilder(
            builder: (context, box) {
              if (box.maxWidth >= MediaQuery.textScalerOf(context).scale(840)) {
                final theme = Theme.of(context);
                final labels = MaterialLocalizations.of(context);
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 320,
                      child: Material(
                        type: MaterialType.transparency,
                        child: ListView.builder(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          key: const PageStorageKey('packages'),
                          primary: false,
                          itemCount: names.length + 1,
                          itemBuilder: (context, index) {
                            if (index == 0) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 24,
                                ),
                                child: _Publisher(
                                  version: widget.version,
                                  centered: true,
                                ),
                              );
                            }
                            final name = names[index - 1];
                            final selected = name == active;
                            final foreground = theme.colorScheme.onSurface;
                            return ListTile(
                              shape: actionButtonShape,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              title: Text(
                                name,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w400,
                                ),
                              ),
                              subtitle: Text(
                                labels.licensesPackageDetailText(
                                  packages[name]!.count,
                                ),
                              ),
                              selected: selected,
                              selectedColor: foreground,
                              selectedTileColor: selectedFill,
                              hoverColor: foreground.withValues(alpha: .05),
                              focusColor: foreground.withValues(alpha: .10),
                              onTap: () => select(name),
                            );
                          },
                        ),
                      ),
                    ),
                    VerticalDivider(
                      width: 1,
                      thickness: 1,
                      color: theme.colorScheme.onSurface.withValues(alpha: .10),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          24,
                          16,
                          24,
                          0,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(active, style: theme.textTheme.titleLarge),
                            Text(
                              labels.licensesPackageDetailText(
                                packages[active]!.count,
                              ),
                              style: theme.textTheme.bodySmall,
                            ),
                            const SizedBox(height: 16),
                            Expanded(child: text),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              }
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Publisher(version: widget.version),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      key: ValueKey(packages.length),
                      initialValue: active,
                      isExpanded: true,
                      selectedItemBuilder: (_) => [
                        for (final name in names)
                          if (name == active)
                            Text(name)
                          else
                            const SizedBox.shrink(),
                      ],
                      items: [
                        for (final name in names)
                          DropdownMenuItem(
                            value: name,
                            child: Container(
                              alignment: AlignmentDirectional.centerStart,
                              margin: const EdgeInsets.symmetric(vertical: 4),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              decoration: ShapeDecoration(
                                color: name == active
                                    ? selectedFill
                                    : Colors.transparent,
                                shape: actionButtonShape,
                              ),
                              child: Text(name),
                            ),
                          ),
                      ],
                      onChanged: packages.length <= 1
                          ? null
                          : (name) {
                              if (name != null) select(name);
                            },
                    ),
                    const SizedBox(height: 12),
                    Expanded(child: text),
                  ],
                ),
              );
            },
          );
        },
      ),
    ),
  );
}

class _Publisher extends StatelessWidget {
  const _Publisher({required this.version, this.centered = false});

  final String version;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (centered) ...[
          Text('TARA Wallet', style: theme.headlineSmall),
          Text(version, style: theme.bodyMedium),
          const SizedBox(height: 12),
        ] else
          Text('TARA Wallet · $version', style: theme.bodySmall),
        Text(taraCopyright, style: theme.bodySmall),
        const SizedBox(height: 4),
        PublisherLinks(centered: centered),
      ],
    );
  }
}

class _LicenseText extends StatefulWidget {
  const _LicenseText({required this.package, super.key});
  final _Package package;
  @override
  State<_LicenseText> createState() => _LicenseTextState();
}

class _LicenseTextState extends State<_LicenseText> {
  late Future<_Paragraphs>? loading = widget.package.ready == null
      ? widget.package.load()
      : null;

  @override
  void didUpdateWidget(_LicenseText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.package != widget.package) {
      loading = widget.package.ready == null ? widget.package.load() : null;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Paragraphs>(
    initialData: widget.package.ready,
    future: loading,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return ListView(
          children: [
            Text(
              tr(
                context,
                'Die Lizenztexte konnten nicht geladen werden.',
                'The license texts could not be loaded.',
              ),
            ),
            OutlinedButton.icon(
              onPressed: () => setState(() => loading = widget.package.load()),
              icon: const Icon(Icons.refresh),
              label: Text(tr(context, 'Erneut versuchen', 'Try again')),
            ),
          ],
        );
      }
      final paragraphs = snapshot.data;
      if (paragraphs == null) {
        return const Align(
          alignment: Alignment.topCenter,
          child: LinearProgressIndicator(),
        );
      }
      return SelectionArea(
        child: ListView.builder(
          itemCount: paragraphs.length,
          itemBuilder: (context, index) {
            final paragraph = paragraphs.at(index);
            if (paragraph == null) return null;
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                paragraph.text,
                textAlign: paragraph.indent == LicenseParagraph.centeredIndent
                    ? TextAlign.center
                    : TextAlign.start,
                style: const TextStyle(height: 1.45),
              ),
            );
          },
        ),
      );
    },
  );
}
