import net from 'node:net';
import {createHash} from 'node:crypto';
import tls from 'node:tls';
import {onionHost} from './source-urls.mjs';
import {onionSocket} from './tor.mjs';

const genesis = '000000000019d6689c085ae165831e934ff763ae46a2a6c172b3f1b60a8ce26f';
const hash = /^[a-f0-9]{64}$/;
// Electrs 0.11.1 can queue even server.version behind a mempool sync pass.
const localReplyMs = 45000;
// Version, network, subscriptions, then histories for active scripts.
export const localBatchLimitMs = 4 * localReplyMs + 5000;

// Keep only small, verified histories in RAM. The node supplies a fresh
// status on each scan, including unconfirmed and replaced transactions.
const histories = new Map();
let historyRows = 0;
let historyBytes = 0;
function remember(key, status, rows) {
  if (!status || !Array.isArray(rows) || !rows.length || rows.length > 2000) return;
  const digest = createHash('sha256');
  for (const row of rows) {
    if (typeof row?.tx_hash !== 'string' || !hash.test(row.tx_hash) || !Number.isSafeInteger(row.height)) return;
    digest.update(row.tx_hash + ':' + row.height + ':');
  }
  if (digest.digest('hex') !== status) return;
  const size = Buffer.byteLength(JSON.stringify(rows));
  if (size > 256 * 1024) return;
  historyBytes += size - (histories.get(key)?.size ?? 0);
  historyRows -= histories.get(key)?.rows.length ?? 0;
  histories.delete(key);
  histories.set(key, {status, rows, size});
  historyRows += rows.length;
  while (historyRows > 12000 || histories.size > 2000 || historyBytes > 4 * 1024 * 1024) {
    const oldest = histories.keys().next().value;
    historyRows -= histories.get(oldest).rows.length;
    historyBytes -= histories.get(oldest).size;
    histories.delete(oldest);
  }
}

export class ElectrumFailure extends Error {
  constructor(reason, method) {
    super(reason);
    this.reason = reason;
    this.method = method;
  }
}

export function validCalls(calls) {
  return Array.isArray(calls) && calls.length > 0 && calls.length <= 20 && calls.every(call => {
    if (!Array.isArray(call) || call.length !== 2 || !Array.isArray(call[1]))
      return false;
    const [method, args] = call;
    switch (method) {
      case 'blockchain.headers.subscribe':
        return args.length === 0;
      case 'blockchain.block.header':
        return args.length === 1 && Number.isInteger(args[0]) && args[0] >= 0 && args[0] <= 0x7fffffff;
      case 'blockchain.scripthash.get_balance':
      case 'blockchain.scripthash.get_history':
        return args.length === 1 && typeof args[0] === 'string' && hash.test(args[0]);
      case 'blockchain.transaction.get':
        return args.length === 2 && typeof args[0] === 'string' && hash.test(args[0]) && args[1] === false;
      default:
        return false;
    }
  });
}

// Negotiate and verify mainnet on this very socket before sending any wallet queries.
export async function electrumBatch(endpoint, calls, signal, env = process.env, localIndexer = false, onProgress) {
  const url = new URL(endpoint);
  const host = url.hostname.replace(/^\[|\]$/g, '');
  const options = {host, port: Number(url.port)};
  const secure = url.protocol === 'ssl:';
  const viaTor = onionHost(host);
  const tunnel = viaTor ? await onionSocket(host, options.port, env,
      AbortSignal.any([signal, AbortSignal.timeout(30000)])) : null;
  const socket = secure ? tls.connect({...options, socket: tunnel || undefined, servername: net.isIP(host) ? undefined : host}) :
                          tunnel || net.connect(options);
  return new Promise((resolve, reject) => {
    let buffer = '';
    let bytes = 0;
    let stage = 'handshake';
    let versionReceived = false;
    let networkVerified = false;
    let method;
    const historyIndexes = calls.flatMap(([name], i) => name === 'blockchain.scripthash.get_history' ? [i] : []);
    const statuses = new Map();
    const cacheKey = i => endpoint + '/' + calls[i][1][0];
    let warmAddresses = false;
    const replies = new Map();
    const fail = (reason = 'invalid-response') => {
      socket.destroy();
      reject(new ElectrumFailure(reason, method));
    };
    const timer = setTimeout(() => fail('timeout'), localIndexer ? localReplyMs : 13000);
    function nextPhase() {
      if (localIndexer) timer.refresh();
    }
    // Let the same-Umbrel HTTP fallback start promptly if electrs is absent.
    const connectTimer = localIndexer ? setTimeout(() => fail('connect-timeout'), 1500) : undefined;
    const abort = () => fail('interrupted');
    signal.addEventListener('abort', abort, {once: true});
    socket.once('close', () => {
      clearTimeout(timer);
      clearTimeout(connectTimer);
      signal.removeEventListener('abort', abort);
      reject(new ElectrumFailure('connection', method));
    });
    socket.on('error', error => fail(error.code === 'ECONNREFUSED' ? 'connection-refused' : 'connection'));
    socket.setEncoding('utf8');
    const packet = (id, method, params) => ({jsonrpc: '2.0', id, method, params});
    const request = (id, method, params) => JSON.stringify(packet(id, method, params)) + '\n';
    function sendPending() {
      const remaining = calls.flatMap(([name, args], i) =>
        replies.has(i + 2) ? [] : [request(i + 2, name, args)]);
      if (!remaining.length) {
        resolve(calls.map((_, i) => replies.get(i + 2)));
        socket.destroy();
        return;
      }
      stage = 'wallet';
      method = calls.find((_, i) => !replies.has(i + 2))[0];
      nextPhase();
      socket.write(remaining.join(''));
    }
    function readStatuses(rows) {
      if (!Array.isArray(rows) || rows.length !== historyIndexes.length) return fail();
      const seen = new Set();
      for (const row of rows) {
        const index = row?.id - calls.length - 2;
        if (!Number.isInteger(row?.id) || index < 0 || !historyIndexes.includes(index) || seen.has(index)) return fail();
        seen.add(index);
        if (row.error?.code === -32603 && row.error.message === 'unavailable index') return fail('index-unavailable');
        if (row.error) return fail();
        if (row.result === null) replies.set(index + 2, []);
        else if (typeof row.result !== 'string' || !hash.test(row.result)) return fail();
        else {
          statuses.set(index, row.result);
          const saved = histories.get(cacheKey(index));
          if (saved?.status === row.result) replies.set(index + 2, saved.rows);
        }
      }
      sendPending();
    }
    const negotiate = () => {
      clearTimeout(connectTimer);
      onProgress?.('connect');
      method = 'server.version';
      // Put both public checks on the local wire in order so electrs can
      // answer them in one pass. Wait for both before sending wallet data.
      nextPhase();
      socket.write(request(0, 'server.version', ['TARA Wallet', '1.4']) +
          (localIndexer ? request(1, 'server.features', []) : ''));
    };
    if (tunnel && !secure) {
      negotiate();
      socket.resume();
    } else {
      socket.once(secure ? 'secureConnect' : 'connect', negotiate);
    }
    socket.on('data', chunk => {
      bytes += Buffer.byteLength(chunk);
      if (bytes > 12 * 1024 * 1024)
        return fail();
      buffer += chunk;
      let end;
      while ((end = buffer.indexOf('\n')) >= 0) {
        let row;
        try {
          row = JSON.parse(buffer.slice(0, end));
        } catch {
          return fail();
        }
        buffer = buffer.slice(end + 1);
        if (stage === 'statuses' && Array.isArray(row)) {
          readStatuses(row);
          if (socket.destroyed) return;
          continue;
        }
        if (!row || typeof row !== 'object')
          return fail();
        if (row.id == null && typeof row.method === 'string')
          continue;
        if (stage === 'handshake' && row.id === 1) method = 'server.features';
        if (row.error?.code === -32603 && row.error.message === 'unavailable index')
          return fail('index-unavailable');
        if (row.error || !Object.hasOwn(row, 'result'))
          return fail();
        if (stage === 'handshake') {
          if (row.id === 0 && !versionReceived) {
            if (!Array.isArray(row.result) || !/^1\.4(?:\.\d+)*$/.test(row.result[1])) return fail();
            versionReceived = true;
            warmAddresses = localIndexer && String(row.result[0]).startsWith('electrs/') &&
                historyIndexes.length > 0 && (calls.length > 1 || histories.has(cacheKey(historyIndexes[0])));
            onProgress?.('server.version');
            if (!localIndexer) socket.write(request(1, 'server.features', []));
          } else if (row.id === 1 && !networkVerified && (localIndexer || versionReceived)) {
            if (typeof row.result?.genesis_hash !== 'string') return fail();
            if (row.result.genesis_hash !== genesis) return fail('wrong-network');
            networkVerified = true;
            onProgress?.('server.features');
          } else {
            return fail();
          }
          if (!versionReceived || !networkVerified) {
            method = versionReceived ? 'server.features' : 'server.version';
            nextPhase();
            continue;
          }
          if (warmAddresses) {
            // Electrs indexes a batch of subscriptions in parallel. Read histories
            // of active scripts on the same connection to reuse its address cache.
            stage = 'statuses';
            method = 'blockchain.scripthash.subscribe';
            nextPhase();
            socket.write(JSON.stringify(historyIndexes.map(i =>
              packet(2 + calls.length + i, method, calls[i][1]))) + '\n');
          } else {
            sendPending();
          }
        } else if (stage === 'wallet') {
          if (!Number.isInteger(row.id) || row.id < 2 || row.id >= calls.length + 2 || replies.has(row.id))
            return fail();
          if (statuses.has(row.id - 2)) remember(cacheKey(row.id - 2), statuses.get(row.id - 2), row.result);
          replies.set(row.id, row.result);
          onProgress?.(calls[row.id - 2][0]);
          if (replies.size === calls.length) {
            resolve(calls.map((_, i) => replies.get(i + 2)));
            socket.destroy();
            return;
          }
          method = calls.find((_, i) => !replies.has(i + 2))[0];
        } else {
          return fail();
        }
      }
    });
    if (signal.aborted)
      abort();
  });
}
