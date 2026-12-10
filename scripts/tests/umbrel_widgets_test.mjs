import assert from 'node:assert/strict';
import {once} from 'node:events';
import {mkdtemp, rm} from 'node:fs/promises';
import {createServer} from 'node:http';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import test from 'node:test';
import {setTimeout as delay} from 'node:timers/promises';
import {createApp} from '../../deploy/umbrel/backend/server.mjs';
import envelope from '../../test/fixtures/apple_vault_v1.json' with {type:'json'};

const figures = {wallets:1, complete:true, balance:100, pending:4, at:1, received:1, sent:0, unconfirmed:1,
  recent:[{delta:4, confirmed:false, internal:false, time:null}]};
const oneReceipt = '↙\u00a01\u2003↗\u00a00';
const hiddenCounts = '↙\u00a0—\u2003↗\u00a0—';
const buttons = (wallets, directions) => [{text:wallets, link:'/'},{text:directions, link:'/'}];
const transactionTile = (text, wallets, counts) => ({type:'text-with-buttons', refresh:'10s', link:'/',
  title:'Letzte Transaktion', text, buttons:buttons(wallets, counts)});
const protectedBalance = text => ({type:'text-with-buttons', refresh:'10s', link:'/',
  title:'Kontostand', text, buttons:buttons('— Wallets', hiddenCounts)});
const locked = {version:1, password:true, data:envelope};
const unprotected = {version:1, password:false, data:{format:'TARA-WALLET', version:1,
  preferences:{unit:'sats', language:'de', gapLimit:20}, accounts:[
    {privacy:'open', account:{keys:['open'], snapshot:null}},
    {privacy:'locked', encrypted:envelope, watchId:'unused'},
  ]}};

async function setup(t, run, {factory = createApp, env = {}, fetchUpstream, directory, start = Date.UTC(2026, 11, 4), configure = true} = {}) {
  const dir = directory ?? await mkdtemp(join(tmpdir(), 'tara-widgets-'));
  let time = start;
  const app = factory({settingsDir:dir, vaultDir:dir, widgetScan:run, widgetClock:() => time, env, fetchUpstream});
  const dashboard = createServer(app.widgetHandler);
  async function listen(server) {
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    return 'http://127.0.0.1:' + server.address().port;
  }
  const main = await listen(app);
  const privateUrl = await listen(dashboard);
  t.after(async () => {
    await Promise.all([app, dashboard].map(server => new Promise(resolve => server.close(resolve))));
    if (!directory) await rm(dir, {recursive:true, force:true});
  });
  const cfg = await (await fetch(main + '/api/settings')).json();
  if (configure) {
    const saved = await fetch(main + '/api/settings', {method:'PUT', headers:{'X-Tara-Settings':'1',
      'Content-Type':'application/json'}, body:JSON.stringify(cfg)});
    assert.equal(saved.status, 200);
  }
  const vaultUrl = main + '/api/vault';
  return {
    main, privateUrl, dir,
    get: () => fetch(vaultUrl, {headers:{'X-Tara-Vault':'1'}}),
    put: (data, tag = '"empty"') => fetch(vaultUrl, {method:'PUT', body:JSON.stringify(data),
      headers:{'Content-Type':'application/octet-stream','X-Tara-Vault':'1','If-Match':tag}}),
    widget: async id => {
      const response = await fetch(privateUrl + '/widgets/' + id);
      assert.equal(response.status, 200);
      const data = await response.json();
      // umbreld parses this on every response, even when the wallet is locked.
      assert.ok(['10s','2s'].includes(data.refresh));
      assert.equal(response.headers.get('cache-control'),'no-store');
      return data;
    },
    publish: (view, tag, seq, busy = false) => fetch(main + '/api/widget-session', {method:'POST',
      headers:{'Content-Type':'application/json','X-Tara-Widget':'1','If-Match':tag},
      body:JSON.stringify({tab:'a'.repeat(32),seq,view,busy})}),
    display: (display, tag) => fetch(main + '/api/widget-session', {method:'POST',
      headers:{'Content-Type':'application/json','X-Tara-Widget':'1','If-Match':tag},
      body:JSON.stringify({display})}),
    advance: ms => { time += ms; },
  };
}

test('encrypted wallets require a current unlocked session, including after a missed close', async t => {
  const api = await setup(t, () => { throw Error('protected data must not start a scan'); });
  const tag = (await api.put(locked)).headers.get('etag');
  assert.deepEqual(await api.widget('transactions'), transactionTile('TARA gesperrt','— Wallets',hiddenCounts));
  assert.deepEqual(await api.widget('activity'), protectedBalance('TARA gesperrt'));
  const view = {unit:'sats',language:'de',summary:figures, currency:'CHF',
    fiat:true, rate:100000, rateAt:Date.UTC(2026, 11, 4)};
  assert.equal((await api.publish(view, tag, 1)).status, 200);
  const overview = await api.widget('activity');
  assert.equal(overview.type,'text-with-buttons');
  assert.equal(overview.text,'0,00000100 BTC');
  assert.equal(overview.subtext,undefined);
  assert.match(overview.title,/0,10\sCHF/);
  assert.deepEqual(overview.buttons, buttons('1 Wallet',oneReceipt));
  assert.deepEqual(await api.widget('transactions'), transactionTile('—','1 Wallet',oneReceipt));
  const time = Date.UTC(2026, 11, 3, 23, 39);
  const olderTab = {...figures, wallets:30, latest:{time, confirmed:false}};
  await api.publish({...view, summary:olderTab}, tag, 2);
  const multi = await api.widget('activity');
  assert.deepEqual(multi.buttons, buttons('30 Wallets',oneReceipt));
  assert.deepEqual(await api.widget('transactions'), transactionTile('vor 21 Min.','30 Wallets',oneReceipt));
  const varied = {...figures, wallets:9, balance:87654321, received:91, sent:817, unconfirmed:0,
    recent:[{time,confirmed:true,internal:false,delta:-76543,name:'private wallet'}],
    latest:{time,confirmed:true}};
  await api.publish({...view, summary:varied, currency:'GBP'}, tag, 3);
  const variedCounts = '↙\u00a091\u2003↗\u00a0817';
  assert.deepEqual((await api.widget('activity')).buttons, buttons('9 Wallets',variedCounts));
  assert.deepEqual(await api.widget('transactions'), transactionTile('vor 21 Min.','9 Wallets',variedCounts));
  await api.publish(null, tag, 4);
  assert.equal((await api.publish(view, tag, 2)).status, 204);
  assert.deepEqual(await api.widget('transactions'), transactionTile('TARA gesperrt','— Wallets',hiddenCounts));
  const updatedTab = {...figures, latestAt:time, latestConfirmations:1};
  await api.publish({...view, summary:updatedTab}, tag, 5);
  assert.deepEqual(await api.widget('transactions'), transactionTile('vor 21 Min.','1 Wallet',oneReceipt));
  api.advance(12001);
  assert.deepEqual(await api.widget('transactions'), transactionTile('TARA gesperrt','— Wallets',hiddenCounts));
  assert.deepEqual(await api.widget('activity'), protectedBalance('TARA gesperrt'));
  const hidden = await api.put({...unprotected,amountsHidden:true}, tag);
  assert.equal(hidden.status, 204);
  assert.equal((await api.publish(view, tag, 6)).status, 409);
  assert.deepEqual(await api.widget('activity'), protectedBalance('Beträge verborgen'));
  assert.deepEqual(await api.widget('transactions'), transactionTile('Beträge verborgen','— Wallets',hiddenCounts));
  assert.equal((await fetch(api.privateUrl + '/api/vault')).status, 404);
  assert.equal((await fetch(api.privateUrl + '/widgets/balance')).status, 404);
  assert.equal((await fetch(api.privateUrl + '/widgets/activity', {method:'POST'})).status, 404);
});

test('widgets preserve full years and regional date and amount formats across tabs and restarts', async t => {
  const at = Date.UTC(2026, 11, 4);
  const summary = {...figures, at, latestAt:Date.UTC(2013, 0, 3), latestConfirmations:21,
    balance:123456780000, wallets:2};
  const run = async (_, input) => input.quote ? {rate:1, enabled:true} : summary;
  const api = await setup(t, run);
  const doc = structuredClone(unprotected);
  doc.data.preferences.language = 'system';
  const tag = (await api.put(doc)).headers.get('etag');
  await api.widget('activity');
  let seq = 0;
  for (const [locale, date, btc] of [
    ['de-DE', '03.01.2013', '1.234,56780000'],
    ['fr-FR', '03/01/2013', '1\u202f234,56780000'],
    ['ja-JP', '2013/01/03', '1,234.56780000'],
    ['en-US', '01/03/2013', '1,234.56780000'],
    ['en-GB', '03/01/2013', '1,234.56780000'],
  ]) {
    const view = {summary, unit:'BTC', language:locale.split('-')[0], locale,
      currency:'EUR', fiat:true, rate:1, rateAt:at};
    assert.equal((await api.publish(view, tag, ++seq)).status,200);
    assert.equal((await api.widget('transactions')).text, date);
    const overview = await api.widget('activity');
    assert.deepEqual(overview.buttons, (await api.widget('transactions')).buttons);
    assert.equal(overview.text, 'BTC');
    assert.equal(overview.subtext, btc);
    assert.equal(overview.title, '≈ ' + new Intl.NumberFormat(locale,
      {style:'currency',currency:'EUR',currencyDisplay:'code'}).format(1234.5678));
  }
  const arabicView = {summary, unit:'BTC', language:'ar', locale:'ar-EG',currency:'EUR',fiat:false};
  await api.publish(arabicView, tag, ++seq);
  const rtl = await api.widget('transactions');
  assert.equal(rtl.title,'\u2067آخر معاملة\u2069');
  const rtlOverview = await api.widget('activity');
  assert.equal(rtlOverview.text,'BTC');
  assert.match(rtlOverview.subtext,/^\u2067.+\u2069$/u);
  assert.match(rtlOverview.buttons[1].text,/^\u2067\u2066↙\u00a0.+\u2069\u2003\u2066↗\u00a0.+\u2069\u2069$/u);
  assert.deepEqual(rtlOverview.buttons,rtl.buttons);
  await api.publish({...arabicView, language:'en', locale:'en-GB'}, tag, ++seq);
  await api.publish(null, tag, ++seq);
  assert.equal((await api.widget('transactions')).text,'03/01/2013');
  const restarted = await setup(t, run, {directory:api.dir});
  assert.equal((await restarted.widget('transactions')).text,'03/01/2013');
});

test('two widgets share one background scan, save to the vault, and preserve a concurrent edit', async t => {
  let scans = 0, release;
  const api = await setup(t, async (_, input) => {
    if (input.quote) return {rate:50000, enabled:true};
    if (input.accounts) {
      assert.equal(input.accounts.length, 1);
      const synced = input.accounts[0].snapshot;
      return {...figures, synced:synced ? 1 : 0, at:synced ? Date.parse(synced.time) : null, complete:!!synced, balance:synced ? 200 : 0};
    }
    assert.deepEqual(input.keys, ['open']);
    assert.equal(input.gap,20);
    scans++;
    await new Promise(resolve => { release = resolve; });
    return {time:new Date(Date.UTC(2026, 11, 4)).toISOString()};
  });
  const first = await api.put(unprotected);
  assert.equal(first.status, 204);
  const [activity] = await Promise.all(['activity','transactions'].map(api.widget));
  assert.equal(activity.text,'Noch kein Abgleich');
  for (let i=0; i<100 && !release; i++) await delay(10);
  assert.equal(scans, 1);
  release();
  let current;
  for (let i=0; i<100; i++) {
    await delay(10);
    current = await api.get();
    if (current.headers.get('etag') !== first.headers.get('etag')) break;
    await current.body.cancel();
  }
  assert.ok((await current.json()).data.accounts[0].account.snapshot);
  assert.equal((await api.widget('activity')).text, '0,00000200 BTC');
  assert.equal(scans, 1);
  release = null;
  api.advance(61000);
  await api.widget('activity');
  for (let i=0; i<100 && !release; i++) await delay(10);
  assert.equal(scans,2);
  assert.equal((await api.put(locked, current.headers.get('etag'))).status,204);
  release();
  await delay(40);
  assert.deepEqual(await (await api.get()).json(), locked);
  assert.deepEqual(await api.widget('activity'), protectedBalance('TARA gesperrt'));
});

test('installed worker discovers an unconfirmed receipt before the next block and moves it to confirmed', async t => {
  const {createApp:installed} = await import('../../dist/tara-wallet/hooks/runtime/backend/server.mjs');
  const key = 'xpub6BgBgsespWvERF3LHQu6CnqdvfEvtMcQjYrcRzx53QJjSxarj2afYWcLteoGVky7D3UKDP9QyrLprQ3VCECoY49yfdDEHGCtMMj92pReUsQ'; // BIP86 public test vector
  let phase = 'empty', receivingAddress;
  const stats = hasReceipt => ({funded_txo_sum:hasReceipt ? 1000 : 0, spent_txo_sum:0, tx_count:hasReceipt ? 1 : 0});
  const requests = [];
  async function fetchUpstream(url) {
    const path = new URL(url).pathname.replace('/api/', '');
    requests.push(path);
    if (path === 'v1/prices') return Response.json({time:Math.floor(Date.now()/1000), GBP:50000});
    if (path === 'block/' + 'b'.repeat(64)) return Response.json({id:'b'.repeat(64),height:105});
    if (path === 'block-height/0') return new Response('000000000019d6689c085ae165831e934ff763ae46a2a6c172b3f1b60a8ce26f');
    if (path === 'blocks/tip/hash') return new Response((phase === 'confirmed' ? 'b' : 'a').repeat(64));
    if (path.startsWith('block/') && path.endsWith('/status')) return Response.json({in_best_chain:true});
    const [operation, address, history] = path.split('/');
    assert.equal(operation, 'address');
    receivingAddress ??= address;
    if (!history) return Response.json({address,
      chain_stats:stats(address === receivingAddress && phase === 'confirmed'),
      mempool_stats:stats(address === receivingAddress && phase === 'pending')});
    return Response.json([{txid:'1'.repeat(64), fee:1, status:{confirmed:phase === 'confirmed',block_height:100,block_time:1700000000},
      vin:[{prevout:{scriptpubkey_address:'external',scriptpubkey:'51',value:1001}}],
      vout:[{scriptpubkey_address:receivingAddress,scriptpubkey:'51',value:1000}]}]);
  }
  const api = await setup(t, undefined, {factory:installed, env:{TARA_CHAIN_SOURCE:'mempool.space',
    TARA_PRICE_SOURCE:'mempool.space'}, fetchUpstream, start:Date.now()});
  const data = structuredClone(unprotected);
  data.data.preferences.gapLimit = 1;
  data.data.preferences.currency = 'GBP';
  data.data.accounts[0].account = {name:'fixture', keys:[{key, kind:'taproot'}]};
  const saved = await api.put(data);
  assert.equal(saved.status,204);
  let tag = saved.headers.get('etag');
  async function sync() {
    await api.widget('transactions');
    for (let i=0; i<200; i++) {
      const current = await api.get();
      const next = current.headers.get('etag');
      await current.body.cancel();
      if (next !== tag) { tag = next; return; }
      await delay(100);
    }
    assert.fail('Widget sync did not finish. Last routes: ' + requests.slice(-5).map(p=>p.split('/')[0]));
  }
  await sync();
  assert.equal((await api.widget('activity')).text, '0,00000000 BTC');
  phase = 'pending';
  api.advance(90000);
  await sync();
  const pending = await api.widget('transactions');
  assert.match(pending.text, /Min/);
  assert.deepEqual(pending, transactionTile(pending.text,'1 Wallet',oneReceipt));
  assert.equal((await api.widget('activity')).text, '0,00000000 BTC');
  phase = 'confirmed';
  api.advance(90000);
  await sync();
  const confirmed = await api.widget('transactions');
  assert.deepEqual(confirmed, transactionTile('14.11.2023','1 Wallet',oneReceipt));
  let overview;
  for (let i=0; i<30; i++) {
    overview = await api.widget('activity');
    if (overview.title.startsWith('≈')) break;
    await delay(50);
  }
  assert.equal(overview.text, '0,00001000 BTC');
  assert.match(overview.title, /0,50\sGBP/);
  assert.deepEqual(overview.buttons, confirmed.buttons);

});

test('BTC remains visible with no enabled price providers or a failed price lookup', async t => {
  let quoteCalls = 0;
  const api = await setup(t, async (_, input) => {
    if (input.quote) { quoteCalls++; throw Error('test price offline'); }
    return {...figures, at:Date.UTC(2026, 11, 4)};
  });
  const doc = structuredClone(unprotected);
  doc.data.preferences.currency = 'USD';
  await api.put(doc);
  await api.widget('transactions');
  assert.equal(quoteCalls, 0);
  const item = await api.widget('activity');
  assert.equal(quoteCalls, 1);
  assert.equal(item.text,'0,00000100 BTC');
  assert.match(item.title,/USD.*Abruf fehlgeschlagen/);
  const config = await (await fetch(api.main + '/api/settings')).json();
  const priority = config.suggestedPriority;
  for (const row of priority.price) row.enabled = false;
  const response = await fetch(api.main + '/api/settings', {method:'PUT', headers:{
    'X-Tara-Settings':'1', 'Content-Type':'application/json'}, body:JSON.stringify({...config,priority})});
  assert.equal(response.status,200);
  assert.equal((await api.widget('activity')).title,'Kontostand');
  assert.equal(quoteCalls, 1);
});

test('desktop retains the public quote across tab closure and a failed refresh, until it expires', async t => {
  const at = Date.UTC(2026, 11, 4);
  let calls = 0;
  const api = await setup(t, async (_, input) => {
    if (input.quote) { calls++; throw Error('offline'); }
    return {...figures, at};
  });
  const doc = structuredClone(unprotected);
  const tag = (await api.put(doc)).headers.get('etag');
  await api.widget('transactions');
  await api.publish({summary:figures,unit:'BTC',language:'de',currency:'EUR',fiat:true,rate:50000,rateAt:at}, tag, 1, true);
  await api.publish(null, tag, 2);
  assert.match((await api.widget('activity')).title,/0,05\sEUR/);
  assert.equal(calls,0);
  api.advance(305000);
  assert.match((await api.widget('activity')).title,/0,05\sEUR/);
  assert.equal(calls,1);
  assert.match((await api.widget('activity')).title,/0,05\sEUR/);
  api.advance(3600000);
  assert.match((await api.widget('activity')).title,/Abruf fehlgeschlagen/);
});

test('empty balance is an invitation only for a genuinely empty vault', async t => {
  const api = await setup(t, async () => ({...figures, wallets:0, complete:false, at:null}));
  assert.equal((await api.widget('activity')).title,'Keine Wallet vorhanden');
  assert.equal((await api.widget('activity')).text,'Hinzufügen');
  const doc = structuredClone(unprotected);
  doc.data.accounts = [];
  doc.data.preferences.language = 'fr';
  const emptyTag = (await api.put(doc)).headers.get('etag');
  assert.equal((await api.widget('activity')).title,'Aucun portefeuille');
  const summary = {...figures, wallets:0, complete:false, at:null};
  await api.publish({unit:'BTC',language:'fr',summary,empty:true},emptyTag,1);
  assert.equal((await api.widget('activity')).text,'Ajouter');
  doc.data.accounts.push(unprotected.data.accounts[1]);
  await api.put(doc,emptyTag);
  assert.equal((await api.widget('activity')).text,'Aucun portefeuille déverrouillé');
});

test('app locale and public price arrive before widget demand and survive a restart', async t => {
  const at = Date.UTC(2026,11,4);
  let lookups = 0;
  const run = async (_, input) => {
    if (input.quote) { lookups++; return {rate:60000}; }
    return {...figures, at};
  };
  const api = await setup(t, run);
  const doc = structuredClone(unprotected);
  doc.data.preferences.language = 'system';
  const tag = (await api.put(doc)).headers.get('etag');
  const display = {language:'fr',locale:'fr-CH',currency:'EUR',fiat:true,rate:50000,rateAt:at};
  assert.equal((await api.display(display, '"expired"')).status,409);
  assert.equal((await api.display(display, tag)).status,204);
  const expected = '≈ ' + new Intl.NumberFormat('fr-CH',{style:'currency',currency:'EUR',currencyDisplay:'code'}).format(0.05);
  assert.equal((await api.widget('activity')).title, expected);
  const restarted = await setup(t, run, {directory:api.dir, configure:false});
  assert.equal((await restarted.widget('activity')).title, expected);
  assert.equal(lookups,0);
  assert.equal((await restarted.widget('transactions')).title,'Dernière transaction');
  const lockedTag = (await restarted.put(locked,tag)).headers.get('etag');
  assert.ok(lockedTag);
  assert.equal((await restarted.widget('activity')).text,'TARA verrouillée');
});

test('a fast price is included in the first widget response without a TARA tab', async t => {
  const at = Date.UTC(2026,11,4);
  const api = await setup(t, async (_, input) => {
    if (input.quote) { await delay(15); return {enabled:true,rate:50000}; }
    return {...figures, at};
  });
  await api.put(unprotected);
  assert.match((await api.widget('activity')).title,/0,05\sEUR/);
});

test('a slow first quote leaves BTC available and requests a short retry until ready', async t => {
  const at = Date.UTC(2026,11,4);
  let release, calls = 0;
  const api = await setup(t, async (_, input) => {
    if (!input.quote) return {...figures, at};
    calls++;
    return new Promise(resolve => { release = resolve; });
  });
  await api.put(unprotected);
  const pending = await api.widget('activity');
  assert.equal(pending.text,'0,00000100 BTC');
  assert.equal(pending.refresh,'2s');
  release({enabled:true,rate:50000});
  const ready = await api.widget('activity');
  assert.equal(ready.refresh,'10s');
  assert.match(ready.title,/0,05\sEUR/);
  assert.equal(calls,1);
});
