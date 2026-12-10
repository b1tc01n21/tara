import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:web/web.dart' as web;

/// Use a compositor transform so a busy Dart frame never advances the ring in jumps.
class TaraActivity extends StatelessWidget {
  const TaraActivity({this.size = 32, this.arrow = false, super.key});
  final double size;
  final bool arrow;
  @override
  Widget build(BuildContext context) {
    final animate =
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    return SizedBox.square(
      dimension: size,
      child: IgnorePointer(
        child: HtmlElementView.fromTagName(
          key: ValueKey((animate, arrow)),
          tagName: 'span',
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          onElementCreated: (element) {
            final host = element as web.HTMLElement;
            host.style
              ..display = 'block'
              ..width = '100%'
              ..height = '100%'
              ..pointerEvents = 'none';
            final ring = web.HTMLSpanElement()
              ..className = 'tara-ring${arrow ? ' tara-arrow' : ''}';
            if (!animate) ring.style.animationPlayState = 'paused';
            host.append(ring);
          },
        ),
      ),
    );
  }
}
