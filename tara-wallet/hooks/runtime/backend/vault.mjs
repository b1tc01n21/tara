import {createCipheriv, createDecipheriv, createHash, randomBytes, randomUUID} from 'node:crypto';
import {link, open, readFile, rename, unlink, writeFile} from 'node:fs/promises';
import {join} from 'node:path';
import {existsSync} from 'node:fs';

const maxBytes = 32 * 1024 * 1024;
const magic = Buffer.from('TARA1');
const prefixLength = magic.length + 12 + 32;
const emptyRevision = '"empty"';
const zeroReceipt = Buffer.alloc(32);

// Node's base64 decoder silently skips invalid characters. Check the encoding
// and decoded size before accepting a password-protected record for storage.
function envelopeField(value, minBytes, maxBytes = minBytes) {
  if (typeof value !== 'string' || value.length > Math.ceil(maxBytes / 3) * 4) return false;
  const padding = value.endsWith('==') ? 2 : Number(value.endsWith('='));
  const length = value.length - padding;
  if (length % 4 === 1 || (padding && value.length % 4 !== 0)) return false;
  const size = Math.floor(length * 3 / 4);
  return size >= minBytes && size <= maxBytes && !/[^A-Za-z0-9+/_-]/.test(value.slice(0, length));
}

function validEnvelope(data) {
  return data?.format === 'TARA' && data.version === 1 && data.cipher === 'AES-256-GCM' &&
    data.kdf === 'PBKDF2-HMAC-SHA256' && data.iterations === 600000 &&
    envelopeField(data.salt, 32) && envelopeField(data.nonce, 12) &&
    envelopeField(data.ciphertext, 16, 16 * 1024 * 1024 + 16);
}

function documentInfo(bytes, {existing = false} = {}) {
  const value = JSON.parse(new TextDecoder('utf-8', {fatal: true}).decode(bytes));
  if (value?.version !== 1 || typeof value.password !== 'boolean') throw Error('Invalid wallet');
  const data = value.data;
  if (value.password) {
    if (!existing && !validEnvelope(data)) throw Error('Invalid encrypted wallet');
    return {empty: false, restore:value.restoreSources};
  }
  if (data?.format !== 'TARA-WALLET' || data.version !== 1 || !Array.isArray(data.accounts) ||
      !data.preferences || typeof data.preferences !== 'object') throw Error('Invalid wallet');
  if (!existing) {
    if (Array.isArray(data.preferences) || data.accounts.length > 100) throw Error('Invalid wallet');
    for (const record of data.accounts) {
      if (!record || typeof record !== 'object' || Array.isArray(record)) throw Error('Invalid wallet record');
      if ((record.privacy === 'hidden' || record.privacy === 'locked') && !validEnvelope(record.encrypted))
        throw Error('Invalid encrypted wallet');
    }
  }
  return {empty: data.accounts.length === 0, restore:value.restoreSources};
}

async function flushDirectory(path) {
  const handle = await open(path, 'r');
  try { await handle.sync(); } finally { await handle.close(); }
}

export function sharedVault(directory, settings, settingsChanged) {
  const path = join(directory, 'wallet.bin');
  const keyPath = join(directory, 'storage.key');
  let opening;
  let queue = Promise.resolve();
  // An imported wallet and its source choices commit together in wallet.bin.
  // Replay the choices if a restart interrupted the separate sources.json update.
  let journalSources;
  let needsRecovery = existsSync(path);
  async function recover() {
    if (needsRecovery) {
      await statePromise();
      needsRecovery = false;
    }
  }
  function statePromise() {
    return opening ??= loadState().catch(e => { opening = undefined; throw e; });
  }
  function exclusive(action) {
    const result = queue.then(action);
    queue = result.catch(() => {});
    return result;
  }
  async function loadState() {
    let sealed = null;
    try { sealed = await readFile(path); } catch (e) { if (e.code !== 'ENOENT') throw e; }
    let key;
    try { key = await readFile(keyPath); } catch (e) {
      if (e.code !== 'ENOENT' || sealed !== null) throw e;
      const temp = keyPath + '.' + randomUUID();
      await writeFile(temp, randomBytes(32), {flag: 'wx', mode: 0o600, flush: true});
      try {
        try { await link(temp, keyPath); } catch (e) { if (e.code !== 'EEXIST') throw e; }
        await flushDirectory(directory);
      } finally { await unlink(temp); }
      key = await readFile(keyPath);
    }
    if (key.length !== 32) throw Error('Invalid storage key');
    const state = {key, sealed, hasRestore:false, revision: emptyRevision, receipt: zeroReceipt, empty: true};
    if (sealed) {
      if (sealed.length < prefixLength + 16 || !sealed.subarray(0, magic.length).equals(magic)) throw Error('Invalid storage');
      const plain = decrypt(state);
      try {
        // The on-disk tag has already been verified. Keep previously saved
        // wallets readable even if an old individual password record is incomplete.
        const info = documentInfo(plain, {existing: true});
        state.empty = info.empty;
        journalSources = info.restore;
        state.hasRestore = !!journalSources;
        if (journalSources && settings.read().revision <= journalSources.revision) {
          settings.restore(journalSources);
          settingsChanged();
        }
      } finally { plain.fill(0); }
      state.revision = '"' + sealed.subarray(magic.length, magic.length + 12).toString('hex') + '"';
      state.receipt = sealed.subarray(magic.length + 12, prefixLength);
    }
    return state;
  }
  function decrypt({key, sealed}) {
    const cipher = createDecipheriv('aes-256-gcm', key, sealed.subarray(magic.length, magic.length + 12));
    cipher.setAAD(sealed.subarray(0, prefixLength));
    cipher.setAuthTag(sealed.subarray(prefixLength, prefixLength + 16));
    return Buffer.concat([cipher.update(sealed.subarray(prefixLength + 16)), cipher.final()]);
  }
  function headers(res, state) {
    res.setHeader('ETag', state.revision);
    if (!state.receipt.equals(zeroReceipt)) res.setHeader('X-Tara-Migrated', state.receipt.toString('hex'));
    res.setHeader('Content-Type', 'application/octet-stream');
  }
  async function handle(req, res) {
    const finish = code => { res.statusCode = code; res.end(); };
    if (req.headers['x-tara-vault'] !== '1' || req.headers['sec-fetch-site'] === 'cross-site')
      return finish(403);
    const state = await statePromise();
    await recover();
    if (req.method === 'GET' || req.method === 'HEAD') {
      headers(res, state);
      if (req.headers['if-none-match'] === state.revision) return finish(304);
      if (!state.sealed) return finish(204);
      if (req.method === 'HEAD') return finish(200);
      let plain = decrypt(state);
      if (state.hasRestore) {
        const wrapper = JSON.parse(plain);
        delete wrapper.restoreSources;
        plain.fill(0);
        plain = Buffer.from(JSON.stringify(wrapper));
      }
      res.setHeader('Content-Length', plain.length);
      res.end(plain);
      return;
    }
    const patch = req.method === 'PATCH';
    if (!patch && req.method !== 'PUT') return finish(405);
    if (req.headers['content-type'] !== (patch ? 'application/json' : 'application/octet-stream')) return finish(415);
    if (!req.headers['if-match']) return finish(428);
    let length = 0;
    const chunks = [];
    for await (const chunk of req) {
      length += chunk.length;
      if (length > (patch ? 128 : maxBytes)) return finish(413);
      chunks.push(chunk);
    }
    let body = Buffer.concat(chunks);
    let info;
    try { if (!patch) info = documentInfo(body); } catch { body.fill(0); return finish(400); }
    const write = exclusive(async () => {
      if (req.headers['if-match'] !== state.revision) return finish(412);
      if (patch) {
        if (!state.sealed) return finish(409);
        let guard;
        try { guard = JSON.parse(body); } catch { return finish(400); }
        if (!guard || !Number.isInteger(guard.attempts) || guard.attempts < 0 || guard.attempts > 10 ||
            (guard.attempts === 10 ? !Number.isSafeInteger(guard.until) : guard.until != null)) return finish(400);
        const plain = decrypt(state);
        try {
          const doc = JSON.parse(plain);
          delete doc.restoreSources;
          doc.walletUnlockGuard = guard.attempts === 10 ? {attempts:10,until:guard.until} : {attempts:guard.attempts};
          body = Buffer.from(JSON.stringify(doc));
          info = {empty:state.empty};
        } finally { plain.fill(0); }
      }
      let restore = !patch && info.restore;
      if (restore) {
        if (Buffer.byteLength(JSON.stringify(restore)) > 65536) return finish(413);
        try { restore = settings.compatibleSettings(restore); } catch { return finish(400); }
        const status = settings.check(restore);
        if (status !== 200) return finish(status);
      }
      const migrating = !patch && req.headers['x-tara-migrate'] === '1';
      if (migrating && (!state.empty || !state.receipt.equals(zeroReceipt))) return finish(409);
      const firstWallet = !info.empty && state.receipt.equals(zeroReceipt);
      const receipt = firstWallet ? createHash('sha256').update(body).digest() : state.receipt;
      // Keep the choices in the same atomic record until a later settings edit
      // has persisted a newer revision in sources.json.
      const retained = restore || (journalSources && settings.read().revision === journalSources.revision + 1
        ? journalSources : undefined);
      if (retained) {
        const original = body;
        body = Buffer.from(JSON.stringify({...JSON.parse(original), restoreSources:retained}));
        original.fill(0);
      }
      const iv = randomBytes(12);
      const prefix = Buffer.concat([magic, iv, receipt]);
      const cipher = createCipheriv('aes-256-gcm', state.key, iv);
      cipher.setAAD(prefix);
      const data = Buffer.concat([cipher.update(body), cipher.final()]);
      const sealed = Buffer.concat([prefix, cipher.getAuthTag(), data]);
      const temp = path + '.' + randomUUID();
      const rollback = restore && state.sealed ? temp + '.previous' : null;
      let renamed = false;
      try {
        await writeFile(temp, sealed, {flag: 'wx', mode: 0o600, flush: true});
        if (rollback) await link(path, rollback);
        await rename(temp, path);
        renamed = true;
        await flushDirectory(directory);
      } catch (error) {
        if (renamed && restore) {
          if (rollback) await rename(rollback, path);
          else await unlink(path);
          await flushDirectory(directory);
        }
        throw error;
      } finally {
        await unlink(temp).catch(() => {});
        if (rollback) await unlink(rollback).catch(() => {});
      }
      Object.assign(state, {sealed, revision: '"' + iv.toString('hex') + '"', receipt, empty: info.empty, hasRestore:!!retained});
      journalSources = retained;
      if (restore) {
        settings.restore(restore);
        settingsChanged();
      }
      headers(res, state);
      finish(204);
    }).finally(() => body.fill(0));
    await write;
  }
  return Object.assign(handle, {recover, exclusive});
}
