import 'package:tara_wallet/tara_wallet.dart';

Future<T> withScanDerivation<T>(
  Cancellation cancellation,
  Future<T> Function(AddressBatch?) scan,
) => scan(null);
