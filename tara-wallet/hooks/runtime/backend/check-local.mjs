import {defaultUrls} from './source-urls.mjs';
import {sourceRegistry} from './sources.mjs';
import {electrumBatch, ElectrumFailure, localBatchLimitMs} from './electrum.mjs';

// Read-only check from inside TARA's container. Uses only public chain data
// and a fixed test script, never the wallet vault or the configured fallbacks.
const env = process.env;
const base = defaultUrls(env).chain.local;
const {localIndexer} = await sourceRegistry(env).select({chain: 'local', price: 'local'});
async function check(label, probe) {
  const started = Date.now();
  try {
    const result = await probe();
    console.log(`${label}: ${result} (${Date.now() - started} ms)`);
  } catch (error) {
    const reason = error instanceof ElectrumFailure ? ({
      'connection-refused': 'TCP-Verbindung abgelehnt',
      'connection': 'Verbindung fehlgeschlagen oder geschlossen',
      'connect-timeout': 'Zeitüberschreitung beim Verbindungsaufbau',
      'timeout': 'Zeitüberschreitung bei der Electrum-Abfrage',
      'interrupted': 'Abfrage abgebrochen oder Zeitlimit erreicht',
      'invalid-response': 'ungültige Electrum-Antwort',
      'index-unavailable': 'electrs antwortet, sein Adressindex ist noch nicht verfügbar',
      'wrong-network': 'electrs meldet ein anderes Bitcoin-Netzwerk',
    })[error.reason] : error.name === 'TimeoutError' ? 'Zeitlimit bei der HTTP-Abfrage erreicht' :
        error.cause?.code || error.message;
    console.log(`${label}: ${reason || 'ungültige Antwort'}${error.method ? ' · ' + error.method : ''} (${Date.now() - started} ms)`);
    process.exitCode = 1;
  }
}
async function read(path, validate) {
  const response = await fetch(base + '/' + path, {signal: AbortSignal.timeout(40000), redirect: 'error'});
  if (!response.ok) {
    await response.body?.cancel();
    process.exitCode = 1;
    return 'HTTP ' + response.status;
  }
  return validate(await response.text());
}
await check('mempool · Blockhöhe', () => read('blocks/tip/height', body => {
  if (!/^\d+$/.test(body.trim())) throw Error('ungültige Blockhöhe');
  return body.trim();
}));
// Both probes use the same synthetic P2WSH output. Its witness script is
// OP_RETURN followed by a push of "TARA Wallet: local address index check".
const address = 'bc1q9zx3edmp8a4nrn40wvk0ps3zqqaq2sffkvy47tpta4ppku0p43as3tfcv5';
const scriptHash = '0635df045d087b84c999f4413b3018db3f958cfa7753dec055ee4c1344ff67ad';
await check('mempool · Adressabfrage', () => read('address/' + address, body => {
  let info;
  try { info = JSON.parse(body); } catch { throw Error('HTTP 200 ohne gültige JSON-Antwort'); }
  if (info?.address !== address || !Number.isSafeInteger(info.chain_stats?.tx_count))
    throw Error('HTTP 200 ohne gültige Adressdaten');
  return 'OK';
}));
await check('electrs · Blockhöhe und Adressindex', async () => {
  if (!localIndexer) throw Error('kein lokaler Electrs-Endpunkt konfiguriert');
  const steps = {connect: 'TCP verbunden', 'server.version': 'Protokoll bestätigt',
    'server.features': 'Bitcoin Mainnet bestätigt', 'blockchain.headers.subscribe': 'Blockhöhe erhalten',
    'blockchain.scripthash.get_history': 'Adresshistorie erhalten'};
  const start = Date.now();
  const [tip, history] = await electrumBatch(localIndexer.endpoint, [
    ['blockchain.headers.subscribe', []],
    ['blockchain.scripthash.get_history', [scriptHash]],
  ], AbortSignal.timeout(localBatchLimitMs), env, true, step =>
    console.log(`  Electrs · ${steps[step]} (${Date.now() - start} ms)`));
  if (!Number.isSafeInteger(tip?.height) || !Array.isArray(history)) throw Error('ungültige Blockhöhe oder Historie');
  return String(tip.height);
});
