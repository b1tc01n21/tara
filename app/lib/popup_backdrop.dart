import 'dart:ui' show ImageFilter, TileMode;

import 'package:flutter/material.dart';

// Watch the navigator so framework popups (including dropdowns) receive
// the same backdrop as TARA's own dialogs.
class PopupBackdropObserver extends NavigatorObserver {
  final visible = ValueNotifier(false);
  int _revision = 0;

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    final revision = ++_revision;
    if (topRoute is PopupRoute) {
      visible.value = true;
    } else if (previousTopRoute is PopupRoute && !previousTopRoute.isActive) {
      // Keep the backdrop through the reverse animation, including on Escape.
      previousTopRoute.completed.then((_) {
        if (revision == _revision) visible.value = false;
      });
    } else {
      visible.value = false;
    }
  }

  void dispose() {
    _revision++;
    visible.dispose();
  }
}

class PopupBackdrop extends StatelessWidget {
  const PopupBackdrop({required this.child, super.key});
  final Widget child;
  static final _blur = ImageFilter.blur(
    sigmaX: 2,
    sigmaY: 2,
    tileMode: TileMode.clamp,
  );

  @override
  Widget build(BuildContext context) {
    final observer = Navigator.of(context).widget.observers
        .whereType<PopupBackdropObserver>()
        .firstOrNull;
    if (observer == null) return child;
    return ValueListenableBuilder<bool>(
      valueListenable: observer.visible,
      child: child,
      builder: (_, visible, page) => ClipRect(
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: visible
              ? const BoxDecoration(color: Color(0x48000000))
              : const BoxDecoration(),
          child: ImageFiltered(
            imageFilter: _blur,
            enabled: visible,
            child: page,
          ),
        ),
      ),
    );
  }
}
