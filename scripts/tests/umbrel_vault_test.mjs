import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {once} from 'node:events';
import {get} from 'node:http';
import {mkdir, mkdtemp, readFile, rename, rm, stat, writeFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';
import {createApp} from '../../deploy/umbrel/backend/server.mjs';
import envelope from '../../test/fixtures/apple_vault_v1.json' with {type:'json'};

async function directory(t) {
  const dir = await mkdtemp(join(tmpdir(), 'tara-shared-test-'));
  t.after(() => rm(dir, {recursive: true, force: true}));
  return dir;
}

async function start(t, dir) {
  const app = createApp({vaultDir: dir, settingsDir: dir});
  app.listen(0, '127.0.0.1');
  await once(app, 'listening');
  t.after(() => new Promise(resolve => app.close(resolve)));
  const url = 'http://127.0.0.1:' + app.address().port + '/api/vault';
  return {
    get: (headers = {}, method = 'GET') => fetch(url, {method, headers: {'X-Tara-Vault': '1', ...headers}}),
    put: (etag, body, extra = {}) => fetch(url, {method: 'PUT', headers: {
      'X-Tara-Vault': '1', 'Content-Type': 'application/octet-stream', 'If-Match': etag, ...extra
    }, body}),
    url
  };
}

function fixture(name) {
  return JSON.stringify({version: 1, password: false,
    data: {format: 'TARA-WALLET', version: 1, preferences: {}, accounts: name ? [{label: name}] : []}});
}

test('migration after a fresh phone, two-device contention and restart preserve the same wallet', async t => {
  const dir = await directory(t);
  const api = await start(t, dir);
  const fresh = await api.get();
  assert.equal(fresh.status, 204);
  assert.equal(fresh.headers.get('cache-control'), 'no-store');
  assert.equal((await fetch(api.url)).status, 403);
  assert.equal((await api.get({'Sec-Fetch-Site': 'cross-site'})).status, 403);
  const empty = await api.put(fresh.headers.get('etag'), fixture(''));
  assert.equal(empty.status, 204);
  const before = empty.headers.get('etag');
  const legacy = fixture('legacy fixture');
  const migrated = await api.put(before, legacy, {'X-Tara-Migrate': '1'});
  assert.equal(migrated.status, 204);
  const revision = migrated.headers.get('etag');
  const receipt = createHash('sha256').update(legacy).digest('hex');
  assert.equal(migrated.headers.get('x-tara-migrated'), receipt);
  assert.equal((await api.get({'If-None-Match': revision}, 'HEAD')).status, 304);
  assert.equal(await (await api.get()).text(), legacy);
  assert.equal((await api.put(before, fixture(''))).status, 412);
  assert.equal((await api.put(revision, fixture('another old wallet'), {'X-Tara-Migrate': '1'})).status, 409);
  const changes = ['first', 'second'].map(fixture);
  const results = await Promise.all(changes.map(value => api.put(revision, value)));
  assert.deepEqual(results.map(r => r.status).sort(), [204, 412]);
  const winner = changes[results.findIndex(r => r.status === 204)];
  const restarted = await start(t, dir);
  const current = await restarted.get();
  assert.equal(await current.text(), winner);
  assert.equal(current.headers.get('x-tara-migrated'), receipt);
  const sealed = await readFile(join(dir, 'wallet.bin'));
  assert.ok(!sealed.includes(Buffer.from(winner)) && !sealed.includes(Buffer.from('TARA-WALLET')));
  assert.equal((await stat(join(dir, 'storage.key'))).mode & 0o777, 0o600);
  assert.equal((await stat(join(dir, 'wallet.bin'))).mode & 0o777, 0o600);
  const removed = await restarted.put(current.headers.get('etag'), fixture(''));
  assert.equal(removed.status, 204);
  assert.equal((await restarted.put(removed.headers.get('etag'), fixture('stale profile'), {'X-Tara-Migrate': '1'})).status, 409);
});

test('damaged encrypted storage fails closed and cannot be replaced by an empty client', async t => {
  const dir = await directory(t);
  const api = await start(t, dir);
  const body = JSON.stringify({version: 1, password: true, data: envelope});
  const first = await api.get();
  const stored = await api.put(first.headers.get('etag'), body);
  assert.equal(stored.status, 204);
  for (const change of [{iterations: null}, {salt: 'incomplete'}, {nonce: '!'.repeat(16)}, {ciphertext: 'AA=='}]) {
    const invalid = {...envelope, ...change};
    assert.equal((await api.put(stored.headers.get('etag'),
      JSON.stringify({version: 1, password: true, data: invalid}))).status, 400);
  }
  const remaining = await api.get();
  assert.equal(remaining.headers.get('etag'), stored.headers.get('etag'));
  assert.equal(await remaining.text(), body);
  assert.equal((await api.put(stored.headers.get('etag'), '{}')).status, 400);
  const file = join(dir, 'wallet.bin');
  const damaged = await readFile(file);
  damaged[damaged.length - 1] ^= 1;
  await writeFile(file, damaged);
  const restarted = await start(t, dir);
  assert.ok((await restarted.get()).status >= 500);
  assert.ok((await restarted.put('"empty"', fixture(''))).status >= 500);
  assert.deepEqual(await readFile(file), damaged);
});

test('restore validates both revisions, recovers source settings after a restart, and preserves later edits', async t => {
  const dir = await directory(t);
  const api = await start(t,dir);
  const url = api.url.replace('/vault','/settings');
  const cfg = await (await fetch(url)).json();
  const sources = {priority:cfg.suggestedPriority, backfill:true, revision:0};
  const restore = {...JSON.parse(fixture('restored')), restoreSources:sources};
  const prior = await api.put('"empty"',fixture('before'));
  const tag = prior.headers.get('etag');
  assert.equal((await api.put(tag,JSON.stringify({...restore,restoreSources:{...sources,priority:{}}}))).status,400);
  assert.equal((await api.put(tag,JSON.stringify({...restore,restoreSources:{...sources,revision:1}}))).status,409);
  assert.equal((await api.get()).headers.get('etag'),tag);
  // A filesystem error during installation must leave both snapshots intact.
  await rename(join(dir,'wallet.bin'),join(dir,'original.bin'));
  await mkdir(join(dir,'wallet.bin'));
  assert.equal((await api.put(tag,JSON.stringify(restore))).status,503);
  await rm(join(dir,'wallet.bin'),{recursive:true});
  await rename(join(dir,'original.bin'),join(dir,'wallet.bin'));
  assert.deepEqual(await (await api.get()).json(),JSON.parse(fixture('before')));
  assert.equal((await (await fetch(url)).json()).revision,0);
  assert.equal((await api.put(tag,JSON.stringify(restore))).status,204);
  assert.deepEqual(await (await api.get()).json(),JSON.parse(fixture('restored')));
  assert.equal((await (await fetch(url)).json()).revision,1);
  // Ordinary subsequent saves must keep the committed choices across restart.
  const updated = await api.get();
  assert.equal((await api.put(updated.headers.get('etag'),fixture('after'))).status,204);
  const fresh = await start(t,dir);
  const endpoint = fresh.url.replace('/vault','/settings');
  const recovered = await (await fetch(endpoint)).json();
  assert.equal(recovered.revision,1);
  assert.equal(recovered.backfill,true);
  assert.equal((await fetch(endpoint,{method:'PUT',headers:{'X-Tara-Settings':'1',
    'Content-Type':'application/json'},body:JSON.stringify({...recovered,backfill:false})})).status,200);
  const restarted = await start(t,dir);
  const current = await (await fetch(restarted.url.replace('/vault','/settings'))).json();
  assert.equal(current.revision,2);
  assert.equal(current.backfill,false);
});

const onion = 'a'.repeat(56) + '.onion';

async function gateway(t, mode, localDomain = 'umbrel.local') {
  const dir = await directory(t);
  const app = createApp({
    vaultDir: dir, settingsDir: dir, webRoot: fileURLToPath(new URL('../../app/web/', import.meta.url)),
    env: {TARA_REQUIRE_SECURE_TRANSPORT: mode, TARA_LOCAL_DOMAIN: localDomain, TARA_ONION_HOST: onion},
  });
  app.prependListener('connection', socket => Object.defineProperty(socket, 'remoteAddress', {value: '10.0.0.10'}));
  app.listen(0, '127.0.0.1');
  await once(app, 'listening');
  t.after(() => new Promise(resolve => app.close(resolve)));
  const base = 'http://127.0.0.1:' + app.address().port;
  return (path, host, proto, client) => new Promise((resolve, reject) => {
    const headers = {host, 'x-tara-vault': '1'};
    if (proto) headers['x-forwarded-proto'] = proto;
    if (client) headers['x-forwarded-for'] = client;
    get(base + path, {headers}, response => {
      response.resume();
      resolve({status: response.statusCode, location: response.headers.location});
    }).on('error', reject);
  });
}

test('an Umbrel tile loads the page, bootstrap and vault over local HTTP', async t => {
  const request = await gateway(t, 'external', 'mein-umbrel.local');
  for (const host of ['MEIN-UMBREL.local.:18443', 'mein-umbrel', 'mein-umbrel.home.arpa', '192.168.1.7:18443',
    '172.31.0.8', '10.0.0.9', '[fd00::7]:18443']) {
    assert.equal((await request('/?view=wallet', host, 'http', '192.168.1.10')).status, 200, host);
    assert.equal((await request('/launch.js', host, null)).status, 200, host);
    assert.equal((await request('/api/vault', host, 'http', '::ffff:192.168.1.10')).status, 204, host);
  }
  assert.equal((await request('/api/vault', 'mein-umbrel.local', 'https')).status, 204);
});

test('public access requires HTTPS or the configured onion even with LAN HTTP enabled', async t => {
  const request = await gateway(t, 'external');
  assert.deepEqual(await request('/?view=wallet', 'wallet.example:18443', 'http'),
    {status: 307, location: 'https://wallet.example:18443/?view=wallet'});
  for (const host of ['umbrel.local.example', '10.1.2.example', '172.32.0.1', '[2001:db8::1]',
    'b'.repeat(56) + '.onion']) {
    assert.equal((await request('/api/vault', host, 'http')).status, 426, host);
  }
  assert.equal((await request('/api/vault', 'umbrel.local', 'http', '10.0.0.2, 203.0.113.8')).status, 426);
  assert.equal((await request('/api/vault', 'wallet.example', 'https')).status, 204);
  assert.equal((await request('/api/vault', onion, 'http')).status, 204);
});

test('a deployment explicitly requiring HTTPS on the LAN keeps enforcing it', async t => {
  const request = await gateway(t, '1');
  for (const proto of ['http', undefined]) {
    assert.equal((await request('/api/vault', 'umbrel.local', proto)).status, 426);
  }
  assert.equal((await request('/api/vault', 'umbrel.local', 'https')).status, 204);
  assert.equal((await request('/api/vault', onion, 'http')).status, 204);
});

test('older backup source choices survive retirement, new groups and restart', async t => {
  const dir = await directory(t);
  const api = await start(t, dir);
  const settings = api.url.replace('/vault', '/settings');
  const available = (await (await fetch(settings)).json()).defaultUrls;
  const prior = await api.put('"empty"', fixture('before'));
  const tag = prior.headers.get('etag');
  const old = {
    revision: 0,
    priority: {
      chain: [{id:'retired-index', enabled:true}, {id:'local', enabled:false}],
      price: [{id:'coinbase', enabled:true}, {id:'retired-quote', enabled:true},
        {id:'blockchain.info', enabled:true}],
      retiredGroup: [{id:'ignored'}],
    },
  };
  const upload = restoreSources => api.put(tag, JSON.stringify({...JSON.parse(fixture('after')), restoreSources}));
  for (const bad of [null, 'yes', {id:'local', enabled:false}, {id:'local', enabled:'yes'}, {id:'local', enabled:false, url:'ftp://example.org'}]) {
    const invalid = {...old, priority:{...old.priority, chain:[bad]}};
    assert.equal((await upload(invalid)).status,400);
    assert.deepEqual(await (await api.get()).json(), JSON.parse(fixture('before')));
  }
  assert.equal((await upload(old)).status,204);
  const reopened = await start(t,dir);
  const cfg = await (await fetch(reopened.url.replace('/vault','/settings'))).json();
  assert.deepEqual(cfg.priority.chain.filter(row=>row.enabled),[{id:'local', enabled:true}]);
  assert.deepEqual(cfg.priority.price.filter(row=>row.enabled).map(row=>row.id),['coinbase','blockchain.info']);
  assert.ok(cfg.priority.history.every(row=>!row.enabled));
  assert.equal(cfg.backfill,false);
  for (const group of ['chain','price','history']) {
    assert.deepEqual(cfg.priority[group].map(row=>row.id).sort(),Object.keys(available[group]).sort());
  }
  assert.equal((await (await reopened.get()).json()).data.accounts[0].label,'after');
  const savedTag = (await reopened.get()).headers.get('etag');
  const legacy = {chain:'local', price:'coinbase', fallback:false, revision:cfg.revision};
  const restoreLegacy = {...JSON.parse(fixture('legacy')), restoreSources:legacy};
  assert.equal((await reopened.put(savedTag, JSON.stringify(restoreLegacy))).status,204);
  const migrated = await (await fetch(reopened.url.replace('/vault','/settings'))).json();
  assert.deepEqual(migrated.priority.chain.filter(row=>row.enabled).map(row=>row.id), ['local']);
  assert.deepEqual(migrated.priority.price.filter(row=>row.enabled).map(row=>row.id), ['coinbase']);

});
