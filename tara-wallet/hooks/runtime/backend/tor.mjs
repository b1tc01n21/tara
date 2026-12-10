import http from 'node:http';
import https from 'node:https';
import net from 'node:net';
import tls from 'node:tls';
import {Readable} from 'node:stream';

import {onionHost} from './source-urls.mjs';

// Send the onion hostname to Umbrel's SOCKS5 proxy. Never resolve it locally.
export function onionSocket(host, port, env, signal) {
  signal.throwIfAborted();
  if (!onionHost(host) || !/^[a-z2-7]{56}\.onion$/.test(host)) throw Error('Invalid onion host');
  const name = Buffer.from(host, 'ascii');
  const destination = Buffer.alloc(7 + name.length);
  destination.set([5, 1, 0, 3, name.length]);
  name.copy(destination, 5);
  destination.writeUInt16BE(port, destination.length - 2);

  return new Promise((resolve, reject) => {
    const socket = net.connect({host: env.TARA_TOR_HOST || '10.21.21.11',
      port: Number(env.TARA_TOR_PORT || 9050), signal});
    let greeting = true;
    let buffer = Buffer.alloc(0);
    function failed(error) {
      socket.destroy();
      reject(error instanceof Error ? error : Error('Tor connection closed'));
    }
    function receive(chunk) {
      buffer = Buffer.concat([buffer, chunk]);
      if (greeting) {
        if (buffer.length < 2) return;
        if (buffer[0] !== 5 || buffer[1] !== 0) return failed(Error('SOCKS negotiation failed'));
        greeting = false;
        buffer = buffer.subarray(2);
        socket.write(destination);
      }
      if (buffer.length < 5) return;
      if (buffer[0] !== 5 || buffer[1] !== 0 || buffer[2] !== 0)
        return failed(Error('Tor destination unavailable'));
      const addressSize = {1: 4, 3: 1 + buffer[4], 4: 16}[buffer[3]];
      if (!addressSize) return failed(Error('Invalid SOCKS address'));
      const end = 4 + addressSize + 2;
      if (buffer.length < end) return;
      socket.pause();
      socket.off('data', receive);
      socket.off('close', failed);
      socket.off('error', failed);
      if (end < buffer.length) socket.unshift(buffer.subarray(end));
      resolve(socket);
    }
    socket.once('error', failed);
    socket.once('close', failed);
    socket.once('connect', () => socket.write(Buffer.from([5, 1, 0])));
    socket.on('data', receive);
  });
}

export async function fetchOnion(target, env, signal) {
  const url = new URL(target);
  const secure = url.protocol === 'https:';
  const tunnel = await onionSocket(url.hostname, Number(url.port || (secure ? 443 : 80)), env, signal);
  return new Promise((resolve, reject) => {
    const req = (secure ? https : http).get(url, {
      signal,
      createConnection: () => secure ? tls.connect({socket: tunnel, servername: url.hostname, signal}) : tunnel,
    }, response => {
      const headers = new Headers();
      if (response.headers['retry-after']) headers.set('retry-after', response.headers['retry-after']);
      // Only a successful response body is relayed. Redirects stay on the server.
      if (response.statusCode !== 200) {
        response.destroy();
        resolve({status: response.statusCode, headers, body: null});
      } else {
        resolve({status: 200, headers, body: Readable.toWeb(response)});
      }
    });
    req.once('error', error => { tunnel.destroy(); reject(error); });
    if (!secure) tunnel.resume();
  });
}
