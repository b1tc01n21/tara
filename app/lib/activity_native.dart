import 'package:flutter/material.dart';

class TaraActivity extends StatelessWidget {
  const TaraActivity({this.size = 32, this.arrow = false, super.key});
  final double size;
  final bool arrow;
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CircularProgressIndicator(strokeWidth: size <= 20 ? 2 : 4),
  );
}
