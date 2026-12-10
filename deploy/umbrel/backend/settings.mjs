import {randomUUID} from 'node:crypto';
import {closeSync, fsyncSync, openSync, readFileSync, renameSync, writeFileSync} from 'node:fs';
import {join} from 'node:path';

import {configuredUrl, defaultUrls} from './source-urls.mjs';
export function settingsStore(env, directory) {
  const chains =
      ['auto', 'local', 'mempool.space', 'blockstream', 'electrum-blockstream', 'electrum-bluewallet'];
  if (/^https?:\/\//i.test(env.TARA_CHAIN_URL || ''))
    chains.push('custom');
  if (/^(tcp|ssl):\/\//i.test(env.TARA_CHAIN_URL || ''))
    chains.push('electrum');
  const prices = ['auto', 'local', 'mempool.space', 'coinbase', 'blockchain.info', 'coingecko'];
  if (env.TARA_PRICE_URL)
    prices.push('custom');
  const defaults = defaultUrls(env);
  const available = Object.fromEntries(['chain', 'price', 'history'].map(kind => [kind, Object.keys(defaults[kind])]));
  function checkedFirst(list) {
    return [...list.filter(row => row.enabled), ...list.filter(row => !row.enabled)];
  }
  function rows(ids, selected) {
    return [...new Set([...selected, ...ids])].filter(id => ids.includes(id))
        .map(id => ({id, enabled: selected.includes(id)}));
  }
  function legacyPriority(s) {
    const automatic = ['local', 'mempool.space'];
    const chain = s.chain === 'auto' ? [...automatic] : [s.chain];
    if (s.fallback && !(env.TARA_CHAIN_URL?.includes('.onion') && ['custom', 'electrum'].includes(s.chain))) {
      if (s.chain.startsWith('electrum'))
        chain.push(s.chain === 'electrum-blockstream' ? 'electrum-bluewallet' : 'electrum-blockstream');
      else
        chain.push(s.chain === 'mempool.space' || s.chain === 'auto' ? 'blockstream' : 'mempool.space');
    }
    const market = ['local', 'mempool.space', 'custom'].includes(s.price) ? [s.price] :
        ['local', 'mempool.space'].includes(s.chain) ? [s.chain] : automatic;
    const price = s.price === 'auto' ? [...market] : [s.price];
    if (s.backfill)
      price.push(...['coinbase', 'blockchain.info', 'coingecko'].filter(id => !price.includes(id)).slice(0, 2));
    return {chain: rows(available.chain, chain), price: rows(available.price, price),
            history: rows(available.history, market)};
  }
  function validPriority(priority, stored) {
    return priority && Object.entries(available).every(([kind, ids]) => {
      const list = priority[kind];
      if (!Array.isArray(list) || (kind === 'chain' && !list.some(row => row?.enabled === true))) return false;
      return list.every(row => {
        if (!row || !ids.includes(row.id) || typeof row.enabled !== 'boolean') return false;
        if (row.url !== undefined) {
          try { configuredUrl(row.url, row.id.startsWith('electrum')); } catch { return false; }
        }
        return stored || !row.enabled || !!(row.url || defaults[kind][row.id]);
      }) &&
          new Set(list.map(row => row.id)).size === list.length;
    });
  }
  const path = join(directory, 'sources.json');
  let current;
  function validate(s, stored = false) {
    if (!s || !Number.isSafeInteger(s.revision) || s.revision < 0 || typeof s.backfill !== 'boolean')
      return false;
    if (s.backfillUrl !== undefined) {
      try { configuredUrl(s.backfillUrl, false); } catch { return false; }
    }
    if ('priority' in s) return validPriority(s.priority, stored);
    const chainAllowed = chains.includes(s.chain) || (stored && ['custom', 'electrum'].includes(s.chain));
    const priceAllowed = prices.includes(s.price) || (stored && s.price === 'custom');
    return chainAllowed && priceAllowed && typeof s.fallback === 'boolean' &&
        typeof s.backfill === 'boolean' && Number.isSafeInteger(s.revision) && s.revision >= 0;
  }
  function read() {
    if (!current) {
      try {
        const saved = JSON.parse(readFileSync(path, 'utf8'));
        if (!validate(saved, true) || !saved.revision)
          throw Error('Invalid stored settings');
        current = saved;
      } catch (error) {
        if (error.code !== 'ENOENT')
          throw error;
        current = {
          revision: 0,
          chain: chains.includes(env.TARA_CHAIN_SOURCE) ? env.TARA_CHAIN_SOURCE : 'auto',
          price: prices.includes(env.TARA_PRICE_SOURCE) ? env.TARA_PRICE_SOURCE : 'auto',
          fallback: false,
          backfill: false
        };
      }
    }
    if (current.priority) {
      let missing = false;
      const priority = {};
      for (const [kind, ids] of Object.entries(available)) {
        const saved = current.priority[kind];
        missing ||= saved.some(row => row.enabled && !row.url && !defaults[kind][row.id]);
        priority[kind] = checkedFirst([...saved.filter(row => ids.includes(row.id)),
          ...ids.filter(id => !saved.some(row => row.id === id)).map(id => ({id, enabled: false}))]);
      }
      return {...current, priority, defaultUrls: defaults, needsSelection: missing};
    }
    const chainMissing = !chains.includes(current.chain);
    const priceMissing = !prices.includes(current.price);
    return {
      ...current,
      chains,
      prices,
      suggestedPriority: legacyPriority(current),
      defaultUrls: defaults,
      chain: chainMissing ? 'auto' : current.chain,
      price: priceMissing ? 'auto' : current.price,
      needsSelection: !current.revision || chainMissing || priceMissing
    };
  }
  function check(input) {
    if (!input || !validate(input))
      return 400;
    if (input.revision !== read().revision)
      return 409;
    if (current.priority && !input.priority) return 409;
    return 200;
  }
  function normalized(input) {
    const {chain, price, fallback, backfill} = input;
    const revision = input.revision + 1;
    return input.priority ? {revision, priority: Object.fromEntries(Object.keys(available).map(
        kind => [kind, checkedFirst(input.priority[kind].map(({id, enabled, url}) =>
          ({id, enabled, ...(url ? {url: configuredUrl(url, id.startsWith('electrum'))} : {})})))])), backfill,
          ...(input.backfillUrl ? {backfillUrl: configuredUrl(input.backfillUrl, false)} : {})} :
        {revision, chain, price, fallback, backfill};
  }
  // The vault journal already persists these settings in its authenticated record.
  function restore(input) {
    if (!validate(input, true)) throw Error('Invalid stored source choices');
    current = normalized(input);
  }
  function save(input) {
    const status = check(input);
    if (status !== 200) return status;
    const next = normalized(input);
    const temp = path + '.' + randomUUID();
    writeFileSync(temp, JSON.stringify(next), {mode: 0o600, flag: 'wx', flush: true});
    renameSync(temp, path);
    const dir = openSync(directory, 'r');
    try { fsyncSync(dir); } finally { closeSync(dir); }
    current = next;
    return 200;
  }
  return {read, check, save, restore};
}
