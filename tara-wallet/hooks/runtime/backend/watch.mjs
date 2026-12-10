import {createCipheriv, createDecipheriv, createHash, createHmac, randomBytes, randomUUID} from 'node:crypto';
import {readFile, readdir, rename, rm, stat, writeFile} from 'node:fs/promises';
import {join} from 'node:path';
import {Worker} from 'node:worker_threads';

const hex = /^[a-f0-9]{64}$/;
const kinds = new Set(['automatic', 'legacy', 'nestedSegwit', 'nativeSegwit', 'taproot']);
const maxSnapshot = 16 * 1024 * 1024;

export function scan(port, input, signal) {
  return new Promise((resolve, reject) => {
    const worker = new Worker(new URL('./watch-worker.mjs', import.meta.url), {
      workerData: {port, input}, execArgv: []
    });
    const abort = () => { void worker.terminate(); };
    signal.addEventListener('abort', abort, {once:true});
    worker.once('message', data => data ? resolve(data) : reject(Error('scan failed')));
    worker.once('error', reject);
    worker.once('exit', () => {
      signal.removeEventListener('abort', abort);
      reject(Error('scan stopped'));
    });
    if (signal.aborted) abort();
  });
}

export function watchService(directory, runScan = scan) {
  let key;
  let sequence = Promise.resolve();
  const jobs = new Map();
  let active = 0;
  const file = id => join(directory, 'watch-' + id + '.bin');

  function exclusive(action) {
    const result = sequence.then(action);
    sequence = result.catch(() => {});
    return result;
  }
  async function storageKey() {
    // Separate this use from the key for the main vault.
    return key ??= createHmac('sha256', await readFile(join(directory, 'storage.key')))
      .update('TARA Umbrel watch storage v1').digest();
  }
  async function read(id) {
    let sealed;
    try { sealed = await readFile(file(id)); }
    catch (e) { if (e.code === 'ENOENT') return null; throw e; }
    const decipher = createDecipheriv('aes-256-gcm', await storageKey(), sealed.subarray(0,12));
    decipher.setAAD(Buffer.from(id));
    decipher.setAuthTag(sealed.subarray(12,28));
    const data = Buffer.concat([decipher.update(sealed.subarray(28)), decipher.final()]);
    try { return JSON.parse(data); } finally { data.fill(0); }
  }
  async function save(id, value) {
    const plain = Buffer.from(JSON.stringify(value));
    const path = file(id) + '.' + randomUUID();
    try {
      if (plain.length > maxSnapshot) throw Error('wallet too large');
      const nonce = randomBytes(12);
      const cipher = createCipheriv('aes-256-gcm', await storageKey(), nonce);
      cipher.setAAD(Buffer.from(id));
      const data = Buffer.concat([cipher.update(plain), cipher.final()]);
      await writeFile(path, Buffer.concat([nonce,cipher.getAuthTag(),data]), {mode:0o600,flag:'wx',flush:true});
      await rename(path,file(id));
    } finally { plain.fill(0); await rm(path,{force:true}); }
  }
  function stop(id) {
    jobs.get(id)?.controller.abort();
    jobs.delete(id);
  }
  function next() {
    for (const [id, job] of jobs) {
      if (active >= 2) break;
      if (job.state !== 'queued') continue;
      job.state = 'running';
      active++;
      (async () => {
        const input = await read(id);
        if (!input || job.controller.signal.aborted) return;
        const snapshot = await runScan(job.port,{...input,gap:job.gap},job.controller.signal);
        await exclusive(async () => {
          if (jobs.get(id) !== job || job.controller.signal.aborted) return;
          await save(id, {...input,snapshot});
          job.updated = snapshot.time;
          job.state = 'done';
        });
      })().catch(() => { job.state = 'failed'; }).finally(() => { active--; next(); });
    }
  }
  return {
    reset() { for (const id of jobs.keys()) stop(id); },
    async handle(req, res, operation) {
      const send = (status, obj = {}) => {
        res.writeHead(status, {'Content-Type':'application/json'}); res.end(JSON.stringify(obj));
      };
      if (req.method !== 'POST' || req.headers['x-tara-watch'] !== '1' ||
          req.headers['content-type'] !== 'application/json' || req.headers['sec-fetch-site'] === 'cross-site')
        return send(403);
      let length = 0;
      const chunks = [];
      for await (const chunk of req) {
        length += chunk.length; if (length > 128*1024) return send(413);
        chunks.push(chunk);
      }
      let data;
      try { data = JSON.parse(Buffer.concat(chunks)); } catch { return send(400); }
      if (!data || typeof data !== 'object') return send(400);
      // The public handle may request a scan. Only knowledge of the independent
      // read token inside the password boundary can reveal a snapshot.
      if (operation === 'updates') {
        if (!Array.isArray(data.ids) || data.ids.length > 100 || !data.ids.every(id => typeof id === 'string' && hex.test(id))) return send(400);
        return send(200,Object.fromEntries(data.ids.filter(id=>jobs.get(id)?.updated).map(id=>[id,jobs.get(id).updated])));
      }
      const owner = operation === 'register' || operation === 'read';
      const supplied = owner ? data.token : data.id;
      if (typeof supplied !== 'string' || !hex.test(supplied)) return send(400);
      const id = owner ? createHash('sha256').update(supplied).digest('hex') : supplied;
      if (operation === 'status') return send(200,{state:jobs.get(id)?.state ?? 'missing'});
      if (operation === 'register') {
        if (!Array.isArray(data.keys) || !data.keys.length || data.keys.length > 100 ||
            !data.keys.every(k => typeof k?.key === 'string' && /^xpub[1-9A-HJ-NP-Za-km-z]{100,110}$/.test(k.key) && kinds.has(k.kind)))
          return send(400);
        const keys = data.keys.map(({key,kind}) => ({key,kind}));
        await exclusive(async () => {
          const saved = await read(id);
          if (!saved && (await readdir(directory)).filter(f => /^watch-.*\.bin$/.test(f)).length >= 300)
            return send(409);
          if (JSON.stringify(saved?.keys) !== JSON.stringify(keys)) {
            stop(id);
            await save(id,{keys,snapshot:null});
          }
          return send(200,{id});
        });
        return;
      }
      if (operation === 'forget') {
        await exclusive(async () => { stop(id); await rm(file(id),{force:true}); });
        return send(200);
      }
      if (operation === 'read') {
        const saved = await read(id);
        return saved ? send(200,{snapshot:saved.snapshot}) : send(404);
      }
      if (operation !== 'refresh') return send(404);
      if (!Number.isInteger(data.gap) || data.gap < 1 || data.gap > 10000) return send(400);
      await exclusive(async () => {
        try { await stat(file(id)); } catch (e) { if (e.code === 'ENOENT') return send(404); throw e; }
        const existing = jobs.get(id);
        if (!existing || !['queued','running'].includes(existing.state) || existing.gap !== data.gap) {
          stop(id);
          jobs.set(id,{state:'queued',controller:new AbortController(),gap:data.gap,port:req.socket.localPort});
          next();
        }
        send(200,{state:jobs.get(id).state});
      });
    }
  };
}
