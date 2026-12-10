import 'package:intl/intl.dart';

/// Formats the cash-flow-adjusted return, never the change in wallet balance.
String walletValueChange(double? change, String locale) {
  if (change == null || !change.isFinite) return '—';
  // Round before selecting the sign so a tiny decline is not displayed as -0.00.
  final rounded = double.parse(change.toStringAsFixed(2));
  final format = NumberFormat.decimalPatternDigits(
    locale: locale,
    decimalDigits: 2,
  );
  return '${rounded < 0 ? '-' : '+'}${format.format(rounded.abs())}%';
}
