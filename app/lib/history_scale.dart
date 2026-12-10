import 'dart:math' as math;

/// Five equal, readable intervals shared by the grid and every metric's scale.
class HistoryScale {
  const HistoryScale._(this.step);
  static const intervals = 5;
  final double step;
  double get maximum => step * intervals;
  List<double> get ticks => [for (var i = 0; i <= intervals; i++) step * i];

  factory HistoryScale.forMaximum(double maximum, {bool bitcoin = false}) {
    final minimumStep = bitcoin ? 0.00000001 : 0.01;
    final raw = maximum.isFinite && maximum > 0
        ? math.max(minimumStep, maximum / intervals)
        : minimumStep;
    final magnitude = math
        .pow(10, (math.log(raw) / math.ln10).floor())
        .toDouble();
    for (final multiple in [1.0, 2.0, 2.5, 5.0, 10.0]) {
      // Do not label fractions of a satoshi or cent on the chart grid.
      if (multiple == 2.5 && magnitude < minimumStep * 10) continue;
      final step = math.max(minimumStep, multiple * magnitude);
      if (step >= raw) return HistoryScale._(step);
    }
    return HistoryScale._(10 * magnitude);
  }

  String label(double value) {
    // Strip decimal noise on rounded ticks; real wallet amounts keep their
    // separate full-precision formatting.
    final parts = value.toStringAsFixed(8).split('.');
    final whole = parts.first.replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
      (m) => '${m[1]}.',
    );
    final fraction = parts.last.replaceFirst(RegExp(r'0+$'), '');
    return fraction.isEmpty ? whole : '$whole,$fraction';
  }
}
