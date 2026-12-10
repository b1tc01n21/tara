import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/popup_backdrop.dart';

void main() {
  testWidgets('a closing popup cannot clear a newer popup backdrop', (
    tester,
  ) async {
    final observer = PopupBackdropObserver();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        navigatorObservers: [observer],
        home: const PopupBackdrop(child: Scaffold(body: Text('Wallet'))),
      ),
    );
    bool blurred() =>
        tester.widget<ImageFiltered>(find.byType(ImageFiltered)).enabled;
    expect(blurred(), isFalse);

    void open(Duration duration) {
      final context = tester.element(find.text('Wallet'));
      showDialog<void>(
        context: context,
        animationStyle: AnimationStyle(
          duration: duration,
          reverseDuration: duration,
        ),
        builder: (_) => const AlertDialog(content: Text('Menu')),
      );
    }

    open(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(blurred(), isTrue);
    navigator.currentState!.pop();
    open(const Duration(milliseconds: 1200));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 360));
    navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 195));
    await tester.pump();
    // The first popup has finished closing. The second is still animating.
    expect(blurred(), isTrue);
    await tester.pumpAndSettle();
    expect(blurred(), isFalse);
    expect(find.text('Wallet'), findsOneWidget);
    expect(find.text('Menu'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    observer.dispose();
  });
}
