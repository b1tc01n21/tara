import 'dart:convert';
import 'dart:js_interop';

import 'package:tara_wallet/tara_wallet.dart';
import 'package:tara_mobile/umbrel_sources.dart';
import 'package:tara_mobile/dashboard_summary.dart';

@JS('watchRead')
external JSPromise<JSString> _read(JSString path);
@JS('watchScan')
external set _scan(JSFunction fn);

class _Relay implements ReadTransport {
  _Relay({this.spaced = false});
  final bool spaced;
  DateTime? last;

  @override
  Future<String> get(Uri uri, {Cancellation? cancellation}) async {
    final path = uri.path + (uri.hasQuery ? '?${uri.query}' : '');
    if (spaced && last != null) {
      final wait =
          HttpReadTransport.defaultMinimumInterval -
          DateTime.now().difference(last!);
      if (!wait.isNegative) await Future<void>.delayed(wait);
    }
    last = DateTime.now();
    final response = jsonDecode((await _read(path.toJS).toDart).toDart) as List;
    if (response.first != 200) {
      throw SourceFailure(FailureKind.http, statusCode: response.first as int);
    }
    return response.last as String;
  }
}

Future<JSString> scan(JSString input) async {
  final params = jsonDecode(input.toDart) as Map<String, dynamic>;
  if (params['accounts'] case final List<dynamic> accounts) {
    return jsonEncode(
      dashboardSummary([
        for (final item in accounts) WalletAccount.fromJson(object(item)),
      ]),
    ).toJS;
  }
  final cancel = Cancellation();
  final relay = _Relay();
  final sources = await UmbrelSources.load(
    Uri.parse('http://127.0.0.1'),
    relay,
    cancel,
  );
  if (params['quote'] case final String currency) {
    if (sources.price == null && sources.priceBackups.isEmpty) {
      return jsonEncode({'enabled': false}).toJS;
    }
    final quote = (await sources.quote(
      relay,
      currency,
      cancel,
      DateTime.now().toUtc(),
    )).value;
    return jsonEncode({'enabled': true, 'rate': quote.perBitcoin}).toJS;
  }
  final wallet = WalletAccount.fromJson({
    'name': 'watch',
    'keys': params['keys'],
  });
  final previous = params['snapshot'] == null
      ? null
      : snapshotFromJson(object(params['snapshot']));
  final result = await sources.refresh(
    keys: wallet.keys,
    cancellation: cancel,
    gapLimit: params['gap'] as int,
    transport: _Relay(spaced: true),
    localTransport: relay,
    previous: previous,
    serverWorker: true,
    onProgress: (_) {},
  );
  return jsonEncode(snapshotToJson(result.value)).toJS;
}

void main() {
  _scan = ((JSString input) => scan(input).toJS).toJS;
}
