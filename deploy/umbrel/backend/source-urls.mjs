import {createHash} from 'node:crypto';
import {isIP} from 'node:net';

export const publicApi = 'https://mempool.space/api';
export const krakenUrl = 'https://api.kraken.com/0/public/OHLC';
export const electrumNodes = {
  'electrum-blockstream': 'ssl://bitcoin-mainnet.blockstream.info:50002',
  'electrum-bluewallet': 'ssl://electrum1.bluewallet.io:443',
};
export const quoteFeeds = {
  coinbase: 'https://api.coinbase.com/v2/exchange-rates',
  'blockchain.info': 'https://blockchain.info/ticker',
  coingecko: 'https://api.coingecko.com/api/v3/simple/price',
};

export function defaultUrls(env) {
  const local = 'http://' + (env.TARA_MEMPOOL_HOST || 'mempool_web_1') + ':' + (env.TARA_MEMPOOL_PORT || '3006') + '/api';
  const common = {local, 'mempool.space': publicApi};
  const url = env.TARA_CHAIN_URL || '';
  const market = {...common, custom: env.TARA_PRICE_URL || ''};
  return {
    chain: {...common, blockstream: 'https://blockstream.info/api', ...electrumNodes,
      custom: /^https?:\/\//i.test(url) ? url : '', electrum: /^(ssl|tcp):\/\//i.test(url) ? url : ''},
    price: {...market, ...quoteFeeds}, history: market, backfill: krakenUrl,
  };
}

export const onionHost = host => /\.onion\.*$/i.test(host);

function validOnion(host) {
  if (!/^[a-z2-7]{56}\.onion$/.test(host)) return false;
  const bytes = [];
  let bits = 0, acc = 0;
  for (const c of host.slice(0, 56)) {
    acc = (acc << 5) | 'abcdefghijklmnopqrstuvwxyz234567'.indexOf(c);
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      bytes.push((acc >> bits) & 255);
    }
  }
  const key = Buffer.from(bytes);
  const sum = createHash('sha3-256').update('.onion checksum').update(key.subarray(0, 32)).update(key.subarray(34)).digest();
  return key[34] === 3 && sum[0] === key[32] && sum[1] === key[33];
}

export function configuredUrl(text, electrum) {
  if (typeof text !== 'string' || !text || text.length > 2048 || /[\s\\?#]/.test(text))
    throw Error('Invalid source URL');
  let input = text;
  if (!input.includes('://') && onionHost(input.split(/[/:]/)[0]))
    input = (electrum ? 'tcp://' : 'http://') + input;
  const url = new URL(input);
  const host = url.hostname.toLowerCase();
  const onion = onionHost(host);
  if (!host || url.username || url.password || (onion && !validOnion(host)))
    throw Error('Invalid source host');
  const local = host === 'localhost' || host === '[::1]' || host.endsWith('.local') ||
    isIP(host) === 4 && /^(127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(host);
  if (electrum) {
    if (onion && !url.port && url.protocol === 'tcp:') url.port = '50001';
    if (!url.port || Number(url.port) < 1 || (url.pathname && url.pathname !== '/') ||
        !(url.protocol === 'ssl:' || (url.protocol === 'tcp:' && (local || onion))))
      throw Error('Invalid Electrum URL');
  } else if (!(url.protocol === 'https:' || (url.protocol === 'http:' && (local || onion)))) {
    throw Error('Invalid HTTP API URL');
  }
  return url.href.replace(/\/+$/, '');
}
