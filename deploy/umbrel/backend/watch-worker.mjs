import {parentPort, workerData} from 'node:worker_threads';
import {createRequire} from 'node:module';

// Keep derivation and transaction parsing off the vault HTTP event loop.
globalThis.self = globalThis;
globalThis.watchRead = async path => {
  if (!/^\/api\/(sources$|[a-f0-9]{24}\/)/.test(path)) throw Error('invalid path');
  try {
    const response = await fetch('http://127.0.0.1:' + workerData.port + path,
    {redirect:'error', signal:AbortSignal.timeout(190000)});
    return JSON.stringify([response.status, await response.text()]);
  } catch { return JSON.stringify([502,'']); }
};
createRequire(import.meta.url)('./watch-scan.cjs');
try {
  const snapshot = await globalThis.watchScan(JSON.stringify(workerData.input));
  parentPort.postMessage(JSON.parse(snapshot));
} catch {
  parentPort.postMessage(null);
}
