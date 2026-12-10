import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/history_scale.dart';

void main() {
  test('rounds outward to readable equally spaced grid values', () {
    final scale = HistoryScale.forMaximum(12345.67);
    expect(scale.maximum, 12500);
    expect(scale.ticks, [0, 2500, 5000, 7500, 10000, 12500]);
    expect(scale.label(scale.maximum), '12.500');
  });
  test('small bitcoin balances keep distinct tick labels', () {
    final scale = HistoryScale.forMaximum(0.00012345, bitcoin: true);
    expect(scale.maximum, closeTo(0.000125, 1e-12));
    expect(scale.label(scale.maximum), '0,000125');
    expect(scale.ticks.map(scale.label).toSet().length, 6);
  });
  test(
    'zero, single satoshi and boundary values have nonzero covering ranges',
    () {
      for (final bitcoin in [false, true]) {
        for (final value in [
          0.0,
          0.00000001,
          0.00000012,
          0.12,
          1.0,
          10.0,
          100.0,
          100.01,
          21000000.0,
        ]) {
          final scale = HistoryScale.forMaximum(value, bitcoin: bitcoin);
          expect(scale.maximum, greaterThanOrEqualTo(value));
          expect(scale.step, greaterThan(0));
          expect(scale.ticks.map(scale.label).toSet().length, 6);
          expect(scale.ticks.last, scale.maximum);
          final unit = bitcoin ? 1e-8 : .01;
          for (final tick in scale.ticks) {
            expect(tick / unit, closeTo((tick / unit).roundToDouble(), .001));
          }
        }
      }
    },
  );
}
