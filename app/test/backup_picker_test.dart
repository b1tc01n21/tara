import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/settings_page.dart';
import 'package:tara_wallet/tara_wallet.dart';

import 'controller_test.dart' show MemoryVault, start;

class DelayedFilePicker extends MemoryVault {
  final picks = <Completer<Uint8List?>>[];

  @override
  Future<Uint8List?> pickBackup() {
    final pick = Completer<Uint8List?>();
    picks.add(pick);
    return pick.future;
  }
}

void main() {
  testWidgets('a cancelled read cannot open a stale password dialog', (
    tester,
  ) async {
    final vault = DelayedFilePicker();
    final controller = await start(vault);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => pickAndRestoreBackup(context, controller),
              child: const Text('Pick a file'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
    }

    await tap('Pick a file');
    expect(find.text('Reading backup…'), findsOneWidget);
    await tap('Cancel');
    await tap('Pick a file');
    vault.picks.first.complete(Uint8List(1));
    await tester.pump();
    expect(find.text('Unlock backup'), findsNothing);
    expect(find.text('Reading backup…'), findsOneWidget);
    vault.picks.last.complete(Uint8List(1));
    await tester.pumpAndSettle();
    expect(find.text('Unlock backup'), findsOneWidget);
    await tap('Cancel');
    await tap('Pick a file');
    vault.picks.last.complete(null);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tap('Pick a file');
    vault.picks.last.completeError(const VaultException('file_too_large'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('The file is too large.'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });
}
