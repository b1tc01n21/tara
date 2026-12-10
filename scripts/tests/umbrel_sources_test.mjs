import assert from 'node:assert/strict';
import {once} from 'node:events';
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import net from 'node:net';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import test from 'node:test';
import {gzipSync} from 'node:zlib';

import {createApp} from '../../deploy/umbrel/backend/server.mjs';
import {sourceRegistry} from '../../deploy/umbrel/backend/sources.mjs';

const genesis = '000000000019d6689c085ae165831e934ff763ae46a2a6c172b3f1b60a8ce26f';
const absent = async () => {
  throw Object.assign(Error('no local container'), {code: 'ENOTFOUND'});
};
async function listen(t, server) {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => new Promise(resolve => server.close(resolve)));
  return server.address().port;
}

function directory(t) {
  const dir = mkdtempSync(join(tmpdir(), 'tara-test-'));
  t.after(() => rmSync(dir, {recursive: true, force: true}));
  return dir;
}
const headers = {
  'Content-Type': 'application/json',
  'X-Tara-Settings': '1'
};
async function select(base, changes = {}) {
  const defaults = await (await fetch(base + '/api/settings')).json();
  return fetch(
      base + '/api/settings', {method: 'PUT', headers, body: JSON.stringify({...defaults, ...changes})});
}

test('startup assets revalidate, negotiate gzip and remain usable without it', async t => {
  const webRoot = directory(t);
  const path = join(webRoot, 'main.dart.js');
  const source = '/* wallet */\n'.repeat(500);
  const gzip = gzipSync(source);
  writeFileSync(path, source);
  writeFileSync(path + '.gz', gzip);
  const app = createApp({webRoot, vaultDir: directory(t), settingsDir: directory(t)});
  const base = 'http://127.0.0.1:' + await listen(t, app);
  const uri = base + '/main.dart.js';
  const first = await fetch(uri, {headers: {'Accept-Encoding': 'gzip'}});
  assert.equal(first.headers.get('vary'), 'Accept-Encoding');
  assert.equal(first.headers.get('content-type'), 'text/javascript');
  assert.equal(first.headers.get('content-encoding'), 'gzip');
  assert.equal(Number(first.headers.get('content-length')), gzip.length);
  assert.equal(await first.text(), source);
  const tag = first.headers.get('etag');
  assert.ok(tag);
  const repeat = await fetch(uri, {headers: {'Accept-Encoding': 'gzip', 'If-None-Match': tag}});
  assert.equal(repeat.status, 304);
  assert.equal(await repeat.text(), '');
  const plain = await fetch(uri, {headers: {'Accept-Encoding': 'gzip;q=0', 'If-None-Match': tag}});
  assert.equal(plain.status, 200);
  assert.equal(plain.headers.get('content-encoding'), null);
  assert.equal(await plain.text(), source);
  rmSync(path + '.gz');
  writeFileSync(path, source + '/* update */');
  const updated = await fetch(uri, {headers: {'Accept-Encoding': 'gzip', 'If-None-Match': plain.headers.get('etag')}});
  assert.equal(updated.status, 200);
  assert.equal(await updated.text(), source + '/* update */');
  const api = await fetch(base + '/api/settings', {headers: {'If-None-Match': '*'}});
  assert.equal(api.status, 200);
  assert.equal(api.headers.get('cache-control'), 'no-store');
});

test('settings preserve a UTF-8 URL split across request chunks and reject invalid text', async t => {
  const server = createApp({settingsDir: directory(t), dnsLookup: absent});
  const url = 'http://127.0.0.1:' + await listen(t, server) + '/api/settings';
  const defaults = await (await fetch(url)).json();
  const backfillUrl = 'https://example.test/kurse/東京';
  const input = {revision: 0, priority: defaults.suggestedPriority, backfill: true, backfillUrl};
  const bytes = Buffer.from(JSON.stringify(input));
  const split = bytes.indexOf(Buffer.from('東')) + 1;
  const put = body => fetch(url, {method:'PUT', headers, body, duplex:'half'});
  const invalid = Buffer.from(bytes);
  invalid[split] = 0xff;
  assert.equal((await put(invalid)).status, 400);
  async function* chunks() {
    yield bytes.subarray(0, split);
    await new Promise(resolve => setTimeout(resolve, 20));
    yield bytes.subarray(split);
  }
  const saved = await put(chunks());
  assert.equal(saved.status, 200);
  assert.equal(decodeURI((await saved.json()).backfillUrl), backfillUrl);
});

test('automatic selection reflects installation, running container, and genuine absence', async () => {
  for (const [env, dns, label] of [
           [{}, async () => ({address: '10.21.21.26'}), 'mempool · Umbrel'],
           [{TARA_MEMPOOL_INSTALLED: 'true'}, absent, 'mempool · Umbrel'],
           [{}, absent, 'mempool.space'],
           [{TARA_CHAIN_SOURCE: 'local'}, absent, 'mempool · Umbrel'],
           [{TARA_CHAIN_SOURCE: 'mempool.space', TARA_MEMPOOL_INSTALLED: 'true'}, absent, 'mempool.space'],
  ]) {
    const {chain, price, history, localMempool} = await sourceRegistry(env, dns).select();
    assert.equal(localMempool, label === 'mempool · Umbrel');
    assert.equal(chain.label, label);
    assert.deepEqual(chain, price);
    assert.deepEqual(chain, history);
  }
  await assert.rejects(
      sourceRegistry({}, async () => {throw Object.assign(Error('dns unavailable'), {code: 'EAI_AGAIN'})})
          .select());
});

test('server uses only configured sources and separates wallet and price requests', async t => {
  const seen = [];
  const app = createApp({
    settingsDir: directory(t),
    env: {
      TARA_CHAIN_SOURCE: 'custom',
      TARA_CHAIN_URL: 'http://192.168.1.3:8765/esplora/api',
      TARA_PRICE_SOURCE: 'coingecko'
    },
    dnsLookup: absent,
    fetchUpstream: async (url, options) => {
      seen.push({url, options});
      return new Response('123', {headers: {'Set-Cookie': 'upstream=none'}});
    }
  });
  const base = 'http://127.0.0.1:' + await listen(t, app);
  assert.equal((await select(base)).status, 200);
  const {chain, price, history, localMempool} = await (await fetch(base + '/api/sources')).json();
  assert.equal(localMempool, false);
  assert.equal(chain.label, '192.168.1.3:8765');
  assert.equal(price.label, 'coingecko');
  assert.equal(history.label, 'mempool.space');
  const get = async (id, path, method = 'GET') => fetch(
      base + '/api/' + id + '/' + path,
      {method, headers: {'Cookie': 'session=local', 'Authorization': 'Bearer local'}});
  for (
      const [id, path, url] of [
          [chain.id, 'block-height/0', 'http://192.168.1.3:8765/esplora/api/block-height/0'],
          [
            price.id, 'v1/prices?currency=EUR',
            'https://api.coingecko.com/api/v3/simple/price?ids=bitcoin&vs_currencies=eur&include_last_updated_at=true'
          ],
          [
            history.id, 'v1/historical-price?currency=EUR',
            'https://mempool.space/api/v1/historical-price?currency=EUR'
          ]]) {
    const r = await get(id, path);
    assert.equal(r.status, 200);
    assert.equal(await r.text(), '123');
    assert.equal(r.headers.get('set-cookie'), null);
    assert.equal(seen.at(-1).url, url);
    assert.equal(seen.at(-1).options.headers, undefined);
    assert.equal(seen.at(-1).options.redirect, 'error');
  }
  assert.equal((await get(chain.id, 'tx', 'POST')).status, 405);
  assert.equal((await get(chain.id, 'tx')).status, 404);
  assert.equal((await get(price.id, 'v1/prices?currency=https://elsewhere.test/')).status, 404);
  assert.equal(seen.length, 3);
  assert.notEqual(
      chain.id, (await sourceRegistry({TARA_CHAIN_SOURCE: 'blockstream'}, absent).select()).chain.id);
});

test('Electrum checks mainnet before any wallet request and returns ordered responses', async t => {
  let reportedGenesis = genesis;
  let indexUnavailable = false;
  let responseMode;
  const methods = [];
  const fixture = net.createServer(socket => {
    socket.setEncoding('utf8');
    let pending = '';
    let versionWaiting = false;
    socket.on('data', data => {
      pending += data;
      let end;
      while ((end = pending.indexOf('\n')) !== -1) {
        const request = JSON.parse(pending.slice(0, end));
        pending = pending.slice(end + 1);
        if (Array.isArray(request)) {
          assert.ok(request.every(row => row.method === 'blockchain.scripthash.subscribe'));
          methods.push('subscribe batch');
          const rows = request.map(({id}, i) => ({id, result: i === 1 ? 'a'.repeat(64) : null}));
          if (responseMode === 'duplicate') rows[0] = rows[1];
          socket.write(JSON.stringify(rows.reverse()) + '\n');
          continue;
        }
        const {id, method} = request;
        methods.push(method);
        if (responseMode === 'queued-version' && method === 'server.version') {
          versionWaiting = true;
          setTimeout(() => {
            versionWaiting = false;
            socket.write(JSON.stringify({id, result: ['electrs/test', '1.4']}) + '\n');
          }, 6500);
          continue;
        }
        if (versionWaiting) assert.equal(method, 'server.features');
        if (indexUnavailable && method === 'server.features') {
          socket.write(JSON.stringify({id, error: {code: -32603, message: 'unavailable index'}}) + '\n');
          continue;
        }
        const result = method === 'server.version' ? ['electrs/test', '1.4'] :
            method === 'server.features'           ? {genesis_hash: reportedGenesis} :
            method === 'blockchain.scripthash.get_history' ? [{tx_hash:'b'.repeat(64),height:1}] :
                                                     {confirmed: 0, unconfirmed: 0};
        socket.write(JSON.stringify({id, result}) + '\n');
      }
    });
  });
  const port = await listen(t, fixture);
  const base = 'http://127.0.0.1:' +
      await listen(t, createApp({
                     settingsDir: directory(t),
                     env: {TARA_CHAIN_SOURCE: 'electrum', TARA_CHAIN_URL: 'tcp://127.0.0.1:' + port,
                       TARA_ELECTRS_HOST: '127.0.0.1', TARA_ELECTRS_PORT: String(port)},
                     dnsLookup: absent
                   }));
  assert.equal((await select(base)).status, 200);
  const {chain} = await (await fetch(base + '/api/sources')).json();
  const rpc = (method) => fetch(
      base + '/api/' + chain.id + '/rpc?' +
      new URLSearchParams({calls: JSON.stringify([[method, ['a'.repeat(64)]]])}));
  assert.deepEqual(
      await (await rpc('blockchain.scripthash.get_balance')).json(), [{confirmed: 0, unconfirmed: 0}]);
  assert.deepEqual(methods, ['server.version', 'server.features', 'blockchain.scripthash.get_balance']);
  methods.length = 0;
  reportedGenesis = '0'.repeat(64);
  assert.equal((await rpc('blockchain.scripthash.get_balance')).status, 502);
  assert.deepEqual(methods, ['server.version', 'server.features']);
  assert.equal((await rpc('unknown')).status, 400);
  // The same server as the built-in mempool companion uses only local RPC.
  assert.equal((await select(base, {chain: 'local', fallback: false})).status, 200);
  const {localIndexer} = await (await fetch(base + '/api/sources')).json();
  const calls = Array.from({length: 20}, (_, i) =>
    ['blockchain.scripthash.get_balance', [i.toString(16).padStart(64, '0')]]);
  const path = base + '/api/' + localIndexer.id + '/rpc?' + new URLSearchParams({calls: JSON.stringify(calls)});
  methods.length = 0;
  const wrongChain = await fetch(path);
  assert.equal(wrongChain.status, 424);
  assert.equal(wrongChain.headers.get('x-tara-electrs'), 'wrong-network');
  assert.deepEqual(methods, ['server.version', 'server.features']);
  reportedGenesis = genesis;
  responseMode = 'queued-version';
  const delayedHandshake = await fetch(path);
  assert.equal(delayedHandshake.status, 200);
  assert.equal((await delayedHandshake.json()).length, calls.length);
  responseMode = undefined;
  indexUnavailable = true;
  const unready = await fetch(path);
  assert.equal(unready.status, 424);
  assert.equal(unready.headers.get('x-tara-electrs'), 'index-unavailable');
  indexUnavailable = false;
  assert.deepEqual(await (await fetch(path)).json(), calls.map(() => ({confirmed: 0, unconfirmed: 0})));
  methods.length = 0;
  const histories = calls.map(([, args]) => ['blockchain.scripthash.get_history', args]);
  const historyPath = base + '/api/' + localIndexer.id + '/rpc?' + new URLSearchParams({calls: JSON.stringify(histories)});
  const scanned = await fetch(historyPath);
  assert.deepEqual(await scanned.json(), histories.map((_, i) => i === 1 ? [{tx_hash:'b'.repeat(64),height:1}] : []));
  assert.deepEqual(methods, ['server.version', 'server.features', 'subscribe batch', 'blockchain.scripthash.get_history']);
  responseMode = 'duplicate';
  const corrupt = await fetch(historyPath);
  assert.equal(corrupt.status, 424);
  assert.equal(corrupt.headers.get('x-tara-electrs'), 'invalid-response');
  assert.equal(corrupt.headers.get('x-tara-electrs-method'), 'blockchain.scripthash.subscribe');
  assert.equal((await select(base, {chain: 'mempool.space'})).status, 200);
  assert.equal((await fetch(path)).status, 404);
});

test('first choice, durable update, stale writers and optional market backfill', async t => {
  const settingsDir = directory(t);
  const seen = [];
  const start = async () => 'http://127.0.0.1:' + await listen(t, createApp({
                                                                 settingsDir,
                                                                 env: {},
                                                                 dnsLookup: absent,
                                                                 fetchUpstream: async url => {
                                                                   seen.push(url);
                                                                   return new Response('fixture');
                                                                 }
                                                               }));
  const base = await start();
  assert.equal((await fetch(base + '/api/sources')).status, 409);
  assert.deepEqual(seen, []);
  assert.equal((await fetch(base + '/api/settings', {method: 'PUT', body: '{}'})).status, 403);
  assert.equal((await select(base, {chain: 'arbitrary-host'})).status, 400);
  assert.equal((await select(base, {chain: 'local', fallback: true, backfill: true})).status, 200);
  assert.equal((await select(base, {revision: 0})).status, 409);
  const restarted = await start();
  const sources = await (await fetch(restarted + '/api/sources')).json();
  assert.equal(sources.chain.label, 'mempool · Umbrel');
  assert.equal(sources.backup.label, 'mempool.space');
  assert.ok(sources.priceBackups.length);
  const path = '/api/' + sources.history.id + '/v1/ohlc?currency=EUR&interval=1440';
  assert.equal((await fetch(restarted + path)).status, 200);
  assert.deepEqual(seen, ['https://api.kraken.com/0/public/OHLC?pair=XBTEUR&interval=1440']);
  assert.equal(
      (await select(restarted, {chain: 'blockstream', backfill: false, fallback: false})).status, 200);
  assert.equal((await fetch(restarted + path)).status, 404);
  const next = await (await fetch(restarted + '/api/sources')).json();
  assert.equal(next.chain.label, 'Blockstream');
  assert.equal(next.localMempool, false);
  assert.equal(next.backup, null);
  assert.deepEqual(next.priceBackups, []);
});

test('removing a provisioned custom source asks again before contacting a provider', async t => {
  const settingsDir = directory(t);
  const old =
      'http://127.0.0.1:' +
      await listen(
          t,
          createApp({settingsDir, env: {TARA_CHAIN_URL: 'https://example.invalid/api'}, dnsLookup: absent}));
  assert.equal((await select(old, {chain: 'custom'})).status, 200);
  const updated = 'http://127.0.0.1:' + await listen(t, createApp({settingsDir, env: {}, dnsLookup: absent}));
  const current = await (await fetch(updated + '/api/settings')).json();
  assert.ok(current.needsSelection);
  assert.equal(current.revision, 1);
  assert.equal((await fetch(updated + '/api/sources')).status, 409);
  assert.equal((await select(updated, {chain: 'local'})).status, 200);
});

test('checked targets keep their order and roles after restart; unchecked rows stay disabled', async t => {
  const settingsDir = directory(t);
  const seen = [];
  const start = async () => 'http://127.0.0.1:' + await listen(t, createApp({
    settingsDir, env: {TARA_MEMPOOL_INSTALLED: 'true'}, dnsLookup: absent,
    fetchUpstream: async url => { seen.push(url); return new Response('ok'); }
  }));
  const base = await start();
  const defaults = await (await fetch(base + '/api/settings')).json();
  const rows = (...ids) => ids.map(id => ({id, enabled: true}));
  const priority = {
    chain: [ ...rows('electrum-bluewallet'), {id: 'mempool.space', enabled: false}, ...rows('local', 'blockstream')],
    price: rows('coinbase', 'mempool.space', 'local'), history: rows('local')
  };
  const save = s => fetch(base + '/api/settings', {method: 'PUT', headers, body: JSON.stringify(s)});
  const input = {revision: 0, priority, backfill: false};
  assert.deepEqual(defaults.suggestedPriority.chain.filter(r => r.enabled).map(r => r.id), ['local', 'mempool.space']);
  for (const chain of [[], rows('local', 'local'), rows('unknown'), [{id: 'local', enabled: 'yes'}]])
    assert.equal((await save({...input, priority: {...priority, chain}})).status, 400);
  assert.equal((await save(input)).status, 200);
  assert.equal((await save(input)).status, 409);
  const restarted = await start();
  const stored = await (await fetch(restarted + '/api/settings')).json();
  assert.deepEqual(stored.priority.chain.slice(0, 4), [...priority.chain.filter(r => r.enabled), ...priority.chain.filter(r => !r.enabled)]);
  const route = await (await fetch(restarted + '/api/sources')).json();
  assert.equal(route.chain.format, 'electrum');
  assert.deepEqual(route.chainBackups.map(s => s.label), ['mempool · Umbrel', 'Blockstream']);
  assert.equal(route.chainBackups[0].id, route.localChainId);
  assert.deepEqual(route.priceBackups.map(s => s.label), ['mempool.space', 'mempool · Umbrel']);
  assert.equal((await fetch(restarted + '/api/' + route.priceBackups[0].id + '/block-height/0')).status, 404);
  assert.equal((await fetch(restarted + '/api/' + route.history.id + '/v1/ohlc?currency=EUR&interval=1440')).status, 404);
  assert.deepEqual(seen, []);
  assert.equal((await save({revision: 1, priority: {...priority, price: [], history: []}, backfill: true})).status, 200);
  const kraken = await (await fetch(base + '/api/sources')).json();
  assert.equal(kraken.price, null);
  assert.equal(kraken.history, null);
  assert.equal((await fetch(base + '/api/' + kraken.backfillSource.id + '/v1/ohlc?currency=EUR&interval=1440')).status, 200);
  assert.deepEqual(seen, ['https://api.kraken.com/0/public/OHLC?pair=XBTEUR&interval=1440']);
});

test('editable URLs persist by source and role, including Kraken and optional own servers', async t => {
  const dir = directory(t);
  const seen = [];
  const env = {TARA_MEMPOOL_INSTALLED: 'false', TARA_ELECTRS_HOST: '10.21.21.10'};
  const start = async () => 'http://127.0.0.1:' + await listen(t, createApp({
    settingsDir: dir, env, dnsLookup: absent,
    fetchUpstream: async url => { seen.push(url); return new Response('ok'); },
  }));
  const base = await start();
  const priority = {
    chain: [{id: 'local', enabled: true, url: 'https://owner.example/api/'}],
    price: [{id: 'coinbase', enabled: true, url: 'https://quote.example/v2/rates'}],
    history: [{id: 'custom', enabled: true, url: 'https://history.example/api'}],
  };
  const entry = {revision: 0, priority, backfill: true, backfillUrl: 'https://backfill.example/ohlc'};
  const put = s => fetch(base + '/api/settings', {method: 'PUT', headers, body: JSON.stringify(s)});
  for (const url of ['file:///tmp/x', 'https://u:p@invalid.example/api', 'http://abc.onion/api']) {
    assert.equal((await put({...entry, priority: {...priority, chain: [{id: 'custom', enabled: true, url}]}})).status, 400);
  }
  assert.equal((await put(entry)).status, 200);
  const restarted = await start();
  const config = await (await fetch(restarted + '/api/settings')).json();
  assert.equal(config.priority.chain[0].url, 'https://owner.example/api');
  const r = await (await fetch(restarted + '/api/sources')).json();
  assert.equal(r.localMempool, false);
  assert.equal(r.localIndexer, null);
  for (const [source, path] of [[r.chain, 'block-height/0'], [r.price, 'v1/prices?currency=EUR'],
    [r.history, 'v1/historical-price?currency=EUR'], [r.backfillSource, 'v1/ohlc?currency=EUR&interval=1440']]) {
    assert.equal((await fetch(restarted + '/api/' + source.id + '/' + path)).status, 200);
  }
  assert.deepEqual(seen, ['https://owner.example/api/block-height/0', 'https://quote.example/v2/rates?currency=BTC',
    'https://history.example/api/v1/historical-price?currency=EUR', 'https://backfill.example/ohlc?pair=XBTEUR&interval=1440']);
});

test('HTTP and Electrum onions send hostnames through SOCKS and fail closed when it stops', async t => {
  const onion = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaam2dqd.onion';
  const destinations = [];
  const socks = net.createServer(conn => {
    conn.once('data', greeting => {
      assert.deepEqual([...greeting], [5, 1, 0]);
      conn.write(Buffer.from([5, 0]));
      conn.once('data', request => {
        assert.deepEqual([...request.subarray(0, 4)], [5, 1, 0, 3]);
        assert.equal(request.subarray(5, -2).toString(), onion);
        const port = request.readUInt16BE(request.length - 2);
        destinations.push(port);
        conn.write(Buffer.from([5, 0, 0, 1]));
        setImmediate(() => conn.write(Buffer.alloc(6)));
        conn.setEncoding('utf8');
        if (port === 80) {
          conn.once('data', msg => {
            assert.match(msg, /^GET \/api\/v1\/historical-price\?currency=EUR HTTP/);
            conn.end('HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok');
          });
        } else {
          let pending = '';
          conn.on('data', chunk => {
            pending += chunk;
            let eol;
            while ((eol = pending.indexOf('\n')) >= 0) {
              const {method, id} = JSON.parse(pending.slice(0, eol));
              pending = pending.slice(eol + 1);
              const result = method === 'server.version' ? ['mock', '1.4'] :
                method === 'server.features' ? {genesis_hash: genesis} : {height: 1};
              conn.write(JSON.stringify({id, result}) + '\n');
            }
          });
        }
      });
    });
  });
  const proxyPort = await listen(t, socks);
  const env = {TARA_TOR_HOST: '127.0.0.1', TARA_TOR_PORT: String(proxyPort)};
  let direct = 0;
  const app = createApp({env, settingsDir: directory(t), fetchUpstream: async () => {direct++; throw Error('unexpected direct fetch');}});
  const base = 'http://127.0.0.1:' + await listen(t, app);
  assert.equal((await select(base, {priority: {chain: [{id: 'electrum', enabled: true, url: onion}],
    price: [], history: [{id: 'custom', enabled: true, url: onion + '/api'}]}})).status, 200);
  const r = await (await fetch(base + '/api/sources')).json();
  assert.equal(r.chain.endpoint, 'tcp://' + onion + ':50001');
  const historyUrl = base + '/api/' + r.history.id + '/v1/historical-price?currency=EUR';
  const history = await fetch(historyUrl);
  assert.equal(history.status, 200);
  assert.equal(await history.text(), 'ok');
  const rpc = await fetch(base + '/api/' + r.chain.id + '/rpc?calls=' +
      encodeURIComponent(JSON.stringify([['blockchain.headers.subscribe', []]])));
  assert.equal(rpc.status, 200);
  assert.deepEqual(await rpc.json(), [{height: 1}]);
  await new Promise(resolve => socks.close(resolve));
  assert.equal((await fetch(historyUrl)).status, 502);
  assert.deepEqual(destinations, [80, 50001]);
  assert.equal(direct, 0);
});

test('local Electrs still checks each status and only reloads a changed history', async t => {
  const {createHash} = await import('node:crypto');
  const {electrumBatch} = await import('../../deploy/umbrel/backend/electrum.mjs');
  const a = '1'.repeat(64), b = '2'.repeat(64);
  let rows = [{tx_hash:'3'.repeat(64),height:100}];
  let reads = 0, subscriptions = 0;
  const server = net.createServer(socket => {
    let buffer = '';
    socket.on('data', chunk => {
      buffer+=chunk;
      let end;
      while ((end=buffer.indexOf('\n'))!==-1) {
        const input=JSON.parse(buffer.slice(0,end));buffer=buffer.slice(end+1);
        const respond = call => {
          let result;
          if (call.method === 'server.version') result=['electrs/test','1.4'];
          else if (call.method === 'server.features') result={genesis_hash:genesis};
          else if (call.method === 'blockchain.scripthash.subscribe') {
            subscriptions++;
            result=call.params[0]===a ? createHash('sha256').update(rows.map(r=>r.tx_hash+':'+r.height+':').join('')).digest('hex') : null;
          } else {
            assert.equal(call.method,'blockchain.scripthash.get_history'); reads++;result=rows;
          }
          return {id:call.id,result};
        };
        socket.write(JSON.stringify(Array.isArray(input)?input.map(respond):respond(input))+'\n');
      }
    });
  });
  const port=await listen(t,server);
  const check=()=>electrumBatch('tcp://127.0.0.1:'+port, [a,b].map(s=>['blockchain.scripthash.get_history',[s]]), new AbortController().signal,{},true);
  assert.deepEqual(await check(),[rows,[]]);
  assert.deepEqual(await check(),[rows,[]]);assert.equal(reads,1);
  rows=[...rows,{tx_hash:'4'.repeat(64),height:0}];
  assert.deepEqual(await check(),[rows,[]]);assert.equal(reads,2);
  rows=[rows[0],{...rows[1],height:101}];
  assert.deepEqual(await check(),[rows,[]]);assert.equal(reads,3);
  assert.equal(subscriptions,8);
});
