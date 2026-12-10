import {createReadStream} from 'node:fs';
import {stat} from 'node:fs/promises';
import http from 'node:http';
import {BlockList, isIP} from 'node:net';
import {extname, resolve, sep} from 'node:path';
import {Readable, Transform} from 'node:stream';
import {pipeline} from 'node:stream/promises';
import {fileURLToPath, pathToFileURL} from 'node:url';

import {electrumBatch, ElectrumFailure, validCalls} from './electrum.mjs';
import {settingsStore} from './settings.mjs';
import {sourceRegistry} from './sources.mjs';
import {onionHost, krakenUrl} from './source-urls.mjs';
import {fetchOnion} from './tor.mjs';
import {watchService} from './watch.mjs';
import {widgetService} from './widgets.mjs';
import {sharedVault} from './vault.mjs';

const chainPath =
    /^(?:block-height\/0|blocks\/tip\/hash|block\/[a-f0-9]{64}(?:\/status)?|address\/[A-Za-z0-9]{14,90}(?:\/txs\/(?:mempool|chain(?:\/[a-f0-9]{64})?))?)$/;
const types = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript',
  '.mjs': 'text/javascript',
  '.json': 'application/json',
  '.wasm': 'application/wasm',
  '.woff2': 'font/woff2',
  '.otf': 'font/otf',
  '.ttf': 'font/ttf',
  '.png': 'image/png',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.txt': 'text/plain; charset=utf-8'
};
const limit = 8 * 1024 * 1024;

function send(res, status, value) {
  res.writeHead(status, {'Content-Type': 'application/json'});
  res.end(JSON.stringify(value));
}

function upstreamUrl(source, path, currency) {
  if (['mempool', 'esplora'].includes(source.format) && chainPath.test(path))
    return source.url + '/' + path;
  if (source.format === 'mempool' && path === 'v1/prices')
    return source.url + '/' + path;
  if (!currency || !/^[A-Z]{3}$/.test(currency))
    return;
  if (source.format === 'mempool' && path === 'v1/historical-price')
    return source.url + '/' + path + '?currency=' + currency;
  if (path !== 'v1/prices')
    return;
  if (source.format === 'coinbase')
    return source.url + '?currency=BTC';
  if (source.format === 'blockchain.info')
    return source.url;
  if (source.format === 'coingecko')
    return source.url + '?ids=bitcoin&vs_currencies=' + currency.toLowerCase() +
        '&include_last_updated_at=true';
}

const lanAddresses = new BlockList();
for (const [network, bits] of [
  ['10.0.0.0', 8], ['172.16.0.0', 12], ['192.168.0.0', 16],
  ['169.254.0.0', 16], ['127.0.0.0', 8],
]) lanAddresses.addSubnet(network, bits, 'ipv4');
lanAddresses.addSubnet('fc00::', 7, 'ipv6');
lanAddresses.addSubnet('fe80::', 10, 'ipv6');
lanAddresses.addAddress('::1', 'ipv6');

function isLanAddress(address) {
  const family = isIP(address);
  return family !== 0 && lanAddresses.check(address, family === 6 ? 'ipv6' : 'ipv4');
}

export function createApp({
  env = process.env,
  webRoot = fileURLToPath(new URL('../web/', import.meta.url)),
  settingsDir = '/app/settings',
  vaultDir = '/app/vault',
  widgetScan,
  widgetClock,
  dnsLookup,
  fetchUpstream = fetch
} = {}) {
  const root = resolve(webRoot);
  const localDomain = (env.TARA_LOCAL_DOMAIN || 'umbrel.local').toLowerCase().replace(/\.$/, '');
  const localName = localDomain.split('.')[0];
  const localHosts = new Set([localDomain, localName, localName + '.home.arpa', 'localhost']);
  const watch = watchService(vaultDir);
  const settings = settingsStore(env, settingsDir);
  let registry = sourceRegistry(env, dnsLookup);
  const widgets = widgetService({port: () => server.address().port, settings, settingsDir, run: widgetScan, now: widgetClock});
  function settingsChanged() {
    watch.reset();
    widgets.reset();
    registry = sourceRegistry(env, dnsLookup);
  }
  const vault = sharedVault(vaultDir, settings, settingsChanged);
  const server = http.createServer({requestTimeout: 30000, headersTimeout: 15000}, async (req, res) => {
    res.setHeader('Referrer-Policy', 'no-referrer');
    res.setHeader(
        'Content-Security-Policy',
        'connect-src \'self\' blob: data:; base-uri \'self\'; form-action \'self\'');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Cache-Control', 'no-cache');
    const cancelled = new AbortController();
    res.once('close', () => cancelled.abort());
    try {
      const url = new URL(req.url, 'http://localhost');
      // Umbrel's gateway terminates TLS and overwrites X-Forwarded-Proto.
      // Internal widget and watch requests originate on the container loopback.
      if (env.TARA_REQUIRE_SECURE_TRANSPORT && url.pathname !== '/tara-wallet-icon.png') {
        const peer = req.socket.remoteAddress;
        const internal = peer === '127.0.0.1' || peer === '::1' || peer === '::ffff:127.0.0.1';
        const authority = req.headers.host ?? '';
        if (!/^(?:[a-z0-9.-]+|\[[a-f0-9:]+\])(?::\d{1,5})?$/i.test(authority))
          return send(res,400,'invalid host');
        let host;
        try {
          host = new URL('http://' + authority).hostname.replace(/^\[|\]$|\.$/g, '');
        } catch { return send(res,400,'invalid host'); }
        const onion = /^[a-z2-7]{56}\.onion$/.test(host) && host === env.TARA_ONION_HOST;
        // Use the nearest address reported by the gateway. Older gateways
        // supply no client address, so only a LAN peer and LAN host qualify.
        const client = req.headers['x-forwarded-for']?.split(',').at(-1).trim() || peer;
        const lan = env.TARA_REQUIRE_SECURE_TRANSPORT === 'external' && isLanAddress(peer) &&
          isLanAddress(client) && (localHosts.has(host) || isLanAddress(host));
        if (!internal && !onion && !lan && req.headers['x-forwarded-proto'] !== 'https') {
          if (url.pathname.startsWith('/api/') || !['GET','HEAD'].includes(req.method) ||
              req.headers['x-forwarded-proto'] !== 'http')
            return send(res,426,'HTTPS or Tor required');
          res.writeHead(307,{Location:'https://' + authority + url.pathname + url.search});
          return res.end();
        }
      }
      if (url.pathname.startsWith('/api/')) {
        res.setHeader('Cache-Control', 'no-store');
        await vault.recover();
        if (url.pathname.startsWith('/api/watch/')) {
          await watch.handle(req, res, url.pathname.slice('/api/watch/'.length));
          return;
        }
        if (url.pathname === '/api/widget-session') return await widgets.session(req,res);
        if (url.pathname === '/api/vault') {
          if (req.method === 'HEAD' && widgets.wanted()) res.setHeader('X-Tara-Widgets','1');
          try { await vault(req, res); } catch {
            if (!res.headersSent) return send(res,503,'wallet storage unavailable');
            res.destroy();
          }
          return;
        }
        if (url.pathname === '/api/settings' && req.method === 'PUT') {
          // A cross-origin browser cannot send this header and JSON without an allowed preflight.
          if (req.headers['x-tara-settings'] !== '1' || req.headers['content-type'] !== 'application/json' ||
              req.headers['sec-fetch-site'] === 'cross-site')
            return send(res, 403, 'same-origin request required');
          const chunks = [];
          let bytes = 0;
          for await (const chunk of req) {
            bytes += chunk.length;
            if (bytes > 64 * 1024) return send(res, 413, 'settings too large');
            chunks.push(chunk);
          }
          let input;
          try {
            input = JSON.parse(new TextDecoder('utf-8', {fatal: true}).decode(Buffer.concat(chunks, bytes)));
          } catch {
            return send(res, 400, 'invalid settings');
          }
          const status = await vault.exclusive(() => settings.save(input));
          if (status !== 200)
            return send(res, status, 'invalid or outdated settings');
          settingsChanged();
          return send(res, 200, settings.read());
        }
        if (req.method !== 'GET')
          return send(res, 405, 'method not allowed');
        const config = settings.read();
        if (url.pathname === '/api/settings')
          return send(res, 200, config);
        if (config.needsSelection)
          return send(res, 409, 'choose data sources first');
        const active = registry;
        if (url.pathname === '/api/sources')
          return send(res, 200, await active.select(config));
        const match = /^\/api\/([a-f0-9]{24})\/(.+)$/.exec(url.pathname);
        if (!match)
          return send(res, 404, 'unknown resource');
        // A restart may occur between source selection and the wallet scan.
        if (!active.targets.has(match[1]))
          await active.select(config);
        if (active !== registry)
          return send(res, 409, 'settings changed');
        const source = active.targets.get(match[1]);
        if (!source)
          return send(res, 404, 'unknown source');
        const path = match[2];
        const role = path === 'v1/prices' ? 'price' :
            ['v1/historical-price', 'v1/ohlc'].includes(path) ? 'history' : 'chain';
        if (source.roles && !source.roles.has(role)) return send(res, 404, 'unknown resource');
        if (source.format === 'electrum' && path === 'rpc') {
          let calls;
          try {
            calls = JSON.parse(url.searchParams.get('calls'));
          } catch {
            return send(res, 400, 'invalid calls');
          }
          if (!validCalls(calls))
            return send(res, 400, 'invalid calls');
          // Blank lines keep the browser's HTTP connection active while
          // electrs is busy. Older clients still get their original HTTP status.
          const streamLocal = source.localIndexer && req.headers.accept?.includes('application/x-ndjson');
          const heartbeat = streamLocal ? setInterval(() => {
            if (res.destroyed) return;
            if (!res.headersSent) res.writeHead(200, {
              'Content-Type': 'application/x-ndjson', 'X-Accel-Buffering': 'no'
            });
            res.write('\n');
          }, 10000) : undefined;
          try {
            const result = await electrumBatch(source.url, calls, cancelled.signal, env, source.localIndexer);
            if (res.headersSent) return res.end(JSON.stringify(result) + '\n');
            return send(res, 200, result);
          } catch (error) {
            if (!source.localIndexer) throw error;
            if (!res.destroyed) {
              if (res.headersSent) return res.end(JSON.stringify({
                electrsError: error instanceof ElectrumFailure ? error.reason : 'connection',
                method: error.method ?? null
              }) + '\n');
              if (error instanceof ElectrumFailure) {
                res.setHeader('X-Tara-Electrs', error.reason);
                if (error.method) res.setHeader('X-Tara-Electrs-Method', error.method);
              }
              send(res, 424, 'local index unavailable');
            }
            return;
          } finally {
            clearInterval(heartbeat);
          }
        }
        let target;
        if (path === 'v1/ohlc' && config.backfill && (config.priority ? source.format === 'kraken' : source.format === 'mempool')) {
          const currency = url.searchParams.get('currency') || '';
          const interval = url.searchParams.get('interval');
          if (/^[A-Z]{3}$/.test(currency) && ['1440', '10080'].includes(interval)) {
            target = (source.format === 'kraken' ? source.url : krakenUrl) + '?pair=XBT' + currency + '&interval=' + interval;
          }
        } else {
          target = upstreamUrl(source, path, url.searchParams.get('currency'));
        }
        if (!target)
          return send(res, 404, 'unknown resource');
        const viaTor = onionHost(new URL(target).hostname);
        const localAddressRead = source.localMempool && path.startsWith('address/');
        const localPrice = source.localMempool && path === 'v1/prices';
        const deadline = AbortSignal.timeout(viaTor ? 30000 : localPrice ? 3000 : localAddressRead ? 40000 : 14000);
        const signal = AbortSignal.any([cancelled.signal, deadline]);
        let upstream;
        try {
          upstream = viaTor ? await fetchOnion(target, env, signal) :
              await fetchUpstream(target, {redirect: 'error', signal});
        } catch (error) {
          if (deadline.aborted && !res.destroyed) return send(res, 504, 'upstream timed out');
          throw error;
        }
        if (upstream.status !== 200 || !upstream.body) {
          await upstream.body?.cancel();
          const retry = upstream.headers.get('retry-after');
          if (retry && /^\d{1,5}$/.test(retry))
            res.setHeader('Retry-After', retry);
          return send(res, upstream.status >= 400 ? upstream.status : 502, 'source unavailable');
        }
        res.setHeader('Content-Type', 'text/plain; charset=utf-8');
        let total = 0;
        const bounded = new Transform({
          transform(chunk, _, next) {
            total += chunk.length;
            next(total > limit ? Error('response too large') : null, chunk);
          }
        });
        await pipeline(Readable.fromWeb(upstream.body), bounded, res);
        return;
      }
      if (req.method !== 'GET' && req.method !== 'HEAD')
        return send(res, 405, 'method not allowed');
      const path =
          resolve(root, '.' + decodeURIComponent(url.pathname === '/' ? '/index.html' : url.pathname));
      if (!path.startsWith(root + sep))
        return send(res, 404, 'not found');
      let servedPath = path;
      let file;
      try {
        file = await stat(path, {bigint: true});
      } catch {
        return send(res, 404, 'not found');
      }
      if (!file.isFile())
        return send(res, 404, 'not found');
      if (file.size > 4096n && (/\.(js|wasm)$/.test(path) ||
          /^\/assets\/license-catalog\/(?:index|[0-9a-f]{64})\.json$/.test(url.pathname))) {
        res.setHeader('Vary', 'Accept-Encoding');
        const encodings = (req.headers['accept-encoding'] ?? '').split(',');
        const gzip = encodings.some(entry => {
          const [name, weight = '1'] = entry.trim().split(/\s*;\s*q\s*=\s*/i);
          return name.toLowerCase() === 'gzip' && Number(weight) > 0;
        });
        if (gzip) {
          try {
            const compressed = await stat(path + '.gz', {bigint: true});
            if (compressed.isFile()) {
              servedPath += '.gz';
              file = compressed;
              res.setHeader('Content-Encoding', 'gzip');
            }
          } catch (error) {
            if (error.code !== 'ENOENT') throw error;
          }
        }
      }
      const tag = `"${file.size}-${file.mtimeNs}-${file.ctimeNs}"`;
      res.setHeader('ETag', 'W/' + tag);
      const validators = (req.headers['if-none-match'] ?? '').split(',');
      if (validators.some(value => value.trim() === '*' || value.trim().replace(/^W\//, '') === tag)) {
        res.writeHead(304);
        return res.end();
      }
      res.writeHead(
          200,
          {'Content-Type': types[extname(path)] || 'application/octet-stream', 'Content-Length': String(file.size)});
      if (req.method === 'HEAD')
        return res.end();
      await pipeline(createReadStream(servedPath), res);
    } catch {
      if (!res.headersSent && !res.destroyed)
        send(res, 502, 'configured source unavailable');
      else
        res.destroy();
    }
  });
  server.on('close', widgets.reset);
  server.widgetHandler = async (req,res) => {
    res.setHeader('Cache-Control','no-store');
    const id = /^\/widgets\/(activity|transactions)$/.exec(req.url)?.[1];
    if (!id || req.method !== 'GET') return send(res,404,'unknown widget');
    try { send(res,200,await widgets.read(id)); }
    catch { send(res,200,widgets.errorWidget(id)); }
  };
  return server;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const app = createApp();
  app.listen(8080, '0.0.0.0');
  http.createServer(app.widgetHandler).listen(8081, '0.0.0.0');
}
