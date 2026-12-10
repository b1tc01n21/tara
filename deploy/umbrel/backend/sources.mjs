import {createHash} from 'node:crypto';
import {lookup} from 'node:dns/promises';
import {isIP} from 'node:net';

import {defaultUrls, electrumNodes, quoteFeeds, publicApi, onionHost, krakenUrl} from './source-urls.mjs';

function endpoint(value, schemes) {
  const url = new URL(value);
  if (!schemes.includes(url.protocol) || url.username || url.password || url.search || url.hash) {
    throw Error('Invalid configured data source URL');
  }
  return url.href.replace(/\/+$/, '');
}

export function sourceRegistry(env, resolve = lookup) {
  const targets = new Map();
  const defaults = defaultUrls(env);
  function source(value, label, format = 'mempool') {
    const id = createHash('sha256').update(format + ' ' + value).digest('hex').slice(0, 24);
    const item = {id, label, format, url: value};
    return item;
  }
  const localHost = env.TARA_MEMPOOL_HOST || 'mempool_web_1';
  const local = {...source(endpoint(defaults.chain.local, ['http:']), 'mempool · Umbrel'), localMempool: true};
  const publicMempool = source(publicApi, 'mempool.space');
  // Only the built-in Umbrel source may use its companion index. A URL entered
  // by the user, including an override on the local row, is authoritative.
  function localIndexer(chain) {
    if (!chain.includes(local) || !isIP(env.TARA_ELECTRS_HOST || '') ||
        !/^(?:10\.|192\.168\.|172\.(?:1[6-9]|2\d|3[01])\.|127\.)/.test(env.TARA_ELECTRS_HOST))
      return null;
    const port = Number(env.TARA_ELECTRS_PORT || 50001);
    if (!Number.isInteger(port) || port < 1 || port > 65535) return null;
    return {...source('tcp://' + env.TARA_ELECTRS_HOST + ':' + port, local.label, 'electrum'), localIndexer: true};
  }
  let detection;
  let expires = 0;
  async function localPresent() {
    if (env.TARA_MEMPOOL_INSTALLED === 'true')
      return true;
    if (Date.now() >= expires || !detection) {
      // The Umbrel Docker DNS name exists only while the container is present.
      // An inconclusive DNS error must not send wallet addresses off the device.
      detection = resolve(isIP(localHost) ? 'mempool_web_1' : localHost).then(() => true, error => {
        if (error.code === 'ENOTFOUND' || error.code === 'ENODATA')
          return false;
        throw error;
      });
      expires = Date.now() + 15000;
    }
    return detection;
  }
  function manualChain(mode, urlOverride) {
    if (urlOverride) {
      const format = mode.startsWith('electrum') ? 'electrum' :
          ['local', 'mempool.space'].includes(mode) ? 'mempool' : 'esplora';
      return source(urlOverride, new URL(urlOverride).host, format);
    }
    switch (mode) {
      case 'local':
        return local;
      case 'mempool.space':
        return publicMempool;
      case 'blockstream':
        return source(defaults.chain.blockstream, 'Blockstream', 'esplora');
      case 'custom': {
        const url = endpoint(env.TARA_CHAIN_URL, ['http:', 'https:']);
        return source(url, new URL(url).host, 'esplora');
      }
      case 'electrum-blockstream':
      case 'electrum-bluewallet':
      case 'electrum': {
        const url = new URL(endpoint(electrumNodes[mode] || env.TARA_CHAIN_URL, ['ssl:', 'tcp:']));
        if (!url.port || url.pathname && url.pathname !== '/')
          throw Error('Invalid Electrum address');
        if (url.protocol === 'tcp:') {
          const host = url.hostname;
          if (!(onionHost(host) || host === 'localhost' ||
                isIP(host) === 4 && /^(127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(host))) {
            throw Error('Use TLS or a private IPv4 address for Electrum');
          }
        }
        return source(url.href.replace(/\/$/, ''), 'Electrum · ' + url.host, 'electrum');
      }
      default:
        throw Error('Unknown blockchain source');
    }
  }
  const describe = ({id, label, format, url}) =>
      ({id, label, format, ...(format === 'electrum' ? {endpoint: url} : {})});
  function marketSource(id, urlOverride) {
    if (urlOverride)
      return source(urlOverride, new URL(urlOverride).host, Object.hasOwn(quoteFeeds, id) ? id : 'mempool');
    if (id === 'local') return local;
    if (id === 'mempool.space') return publicMempool;
    if (id === 'custom') {
      const url = endpoint(env.TARA_PRICE_URL, ['http:', 'https:']);
      return source(url, new URL(url).host);
    }
    if (Object.hasOwn(quoteFeeds, id)) return source(quoteFeeds[id], id, id);
    throw Error('Unknown market source');
  }
  async function ordered(settings) {
    const {priority} = settings;
    // An absent Umbrel app need not time out before a checked alternative can run.
    const lists = Object.values(priority).map(list => list.filter(row => row.enabled));
    const detect = lists.some(rows => rows.length > 1 && rows.some(row => row.id === 'local' && !row.url));
    const absent = detect && !(await localPresent().catch(() => true));
    function enabled(rows, resolveSource) {
      const selected = rows.filter(row => row.enabled);
      const unique = new Map();
      for (const {id, url} of selected) {
        if (id === 'local' && !url && absent && selected.length > 1) continue;
        const item = resolveSource(id, url);
        unique.set(item.id, item);
      }
      return [...unique.values()];
    }
    const chain = enabled(priority.chain, manualChain);
    const indexer = localIndexer(chain);
    const price = enabled(priority.price, marketSource);
    const history = enabled(priority.history, marketSource);
    const kraken = settings.backfill ? source(settings.backfillUrl || krakenUrl, 'Kraken', 'kraken') : null;
    const allowed = new Map();
    for (const [role, list] of Object.entries({chain: indexer ? [...chain, indexer] : chain, price, history: kraken ? [...history, kraken] : history})) {
      for (const item of list) {
        if (!allowed.has(item.id)) allowed.set(item.id, {...item, roles: new Set()});
        allowed.get(item.id).roles.add(role);
      }
    }
    targets.clear();
    for (const [id, item] of allowed) targets.set(id, item);
    return {
      chain: describe(chain[0]), chainBackups: chain.slice(1).map(describe),
      localIndexer: indexer ? describe(indexer) : null,
      localMempool: chain[0] === local, localChainId: chain.includes(local) ? local.id : null,
      price: price.length ? describe(price[0]) : null, priceBackups: price.slice(1).map(describe),
      history: history.length ? describe(history[0]) : null, historyBackups: history.slice(1).map(describe),
      backfillSource: kraken ? describe(kraken) : null, backfill: settings.backfill
    };
  }
  async function select(settings = {}) {
    if (settings.priority) return ordered(settings);
    const chainMode = settings.chain || env.TARA_CHAIN_SOURCE || 'auto';
    const priceMode = settings.price || env.TARA_PRICE_SOURCE || 'auto';
    const automatic = async () => await localPresent() ? local : publicMempool;
    const chain = chainMode === 'auto' ? await automatic() : manualChain(chainMode);
    const indexer = localIndexer([chain]);
    let market;
    if (priceMode === 'local')
      market = local;
    else if (priceMode === 'mempool.space')
      market = publicMempool;
    else if (priceMode === 'custom') {
      const url = endpoint(env.TARA_PRICE_URL, ['http:', 'https:']);
      market = source(url, new URL(url).host);
    } else if (priceMode === 'auto' || Object.hasOwn(quoteFeeds, priceMode)) {
      market = chain.format === 'mempool' ? chain : await automatic();
    } else
      throw Error('Unknown price source');
    const price =
        Object.hasOwn(quoteFeeds, priceMode) ? source(quoteFeeds[priceMode], priceMode, priceMode) : market;
    let backup;
    if (settings.fallback && !new URL(chain.url).hostname.endsWith('.onion')) {
      if (chain.format === 'electrum') {
        backup = manualChain(
            chain.url === electrumNodes['electrum-blockstream'] ? 'electrum-bluewallet' :
                                                                  'electrum-blockstream');
      } else {
        backup = chain.id === publicMempool.id ? manualChain('blockstream') : publicMempool;
      }
    }
    const priceBackups = settings.backfill ? Object.entries(quoteFeeds)
                                                 .map(([name, url]) => source(url, name, name))
                                                 .filter(item => item.id !== price.id)
                                                 .slice(0, 2) :
                                             [];
    for (const chosen of [chain, price, market, ...priceBackups, ...(backup ? [backup] : [])]) {
      targets.set(chosen.id, chosen);
    }
    if (indexer) targets.set(indexer.id, {...indexer, roles: new Set(['chain'])});
    return {
      chain: describe(chain),
      localIndexer: indexer ? describe(indexer) : null,
      localMempool: chain === local,
      price: describe(price),
      history: describe(market),
      backup: backup ? describe(backup) : null,
      priceBackups: priceBackups.map(describe),
      backfill: !!settings.backfill
    };
  }
  return {select, targets};
}
