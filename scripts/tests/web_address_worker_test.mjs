import assert from 'node:assert/strict';
import {once} from 'node:events';
import {existsSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import test from 'node:test';
import {Worker} from 'node:worker_threads';

const built = new URL('../../dist/tara-wallet/hooks/runtime/web/', import.meta.url);
// Public BIP86 test vector.
const xpub = 'xpub6BgBgsespWvERF3LHQu6CnqdvfEvtMcQjYrcRzx53QJjSxarj2afYWcLteoGVky7D3UKDP9QyrLprQ3VCECoY49yfdDEHGCtMMj92pReUsQ';

function spawn(t, script, allowWasm = true) {
  const worker = new Worker(`
    const {parentPort, workerData} = require('node:worker_threads');
    const fs = require('node:fs');
    const path = require('node:path');
    const vm = require('node:vm');
    global.self = global;
    global.postMessage = value => parentPort.postMessage(value);
    global.importScripts = (...files) => {for (const file of files) {
      if (workerData.script === 'address-worker-fast.js' && workerData.allowWasm && file === 'address-worker.js') throw Error('Unexpected fallback');
      vm.runInThisContext(fs.readFileSync(path.join(workerData.root, file), 'utf8'));
    }};
    global.fetch = async file => new Response(workerData.allowWasm ? fs.readFileSync(path.join(workerData.root, file)) : null, {status: workerData.allowWasm ? 200 : 404});
    importScripts(workerData.script);
    parentPort.on('message', data => self.onmessage({data}));
  `, {eval: true, workerData: {root: fileURLToPath(built), script, allowWasm}});
  t.after(() => worker.terminate());
  return async (...args) => {
    const reply = once(worker, 'message');
    worker.postMessage(args);
    return (await reply)[0];
  };
}

test('packaged address workers agree on receiving and change addresses', {
  skip: !existsSync(new URL('address-worker.js', built)) && 'Build the Umbrel package to test its workers',
  timeout: 60000,
}, async t => {
  const fast = spawn(t, 'address-worker-fast.js');
  const dart = spawn(t, 'address-worker.js');
  const fallback = spawn(t, 'address-worker-fast.js', false);
  const known = [
    'bc1p5cyxnuxmeuwuvkwfem96lqzszd02n6xdcjrs20cac6yqjjwudpxqkedrcr',
    'bc1p4qhjn9zdvkux4e44uhx8tc55attvtyu358kutcqkudyccelu0was9fqzwh',
  ];
  for (const derive of [fast, fallback]) assert.deepEqual(await derive(xpub, 'taproot', 0, 0, 2), known);
  for (const kind of ['legacy','nestedSegwit','nativeSegwit','taproot']) {
    for (const branch of [0,1]) {
      const args = [xpub, kind, branch, 17, 20];
      assert.deepEqual(await fast(...args), await dart(...args));
    }
  }
  for (const args of [[xpub,'taproot',0,0x7fffffff,2], [xpub,'other',0,0,1], ['invalid','taproot',0,0,1]]) {
    assert.equal(await fast(...args), null);
  }
});
