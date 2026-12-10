// Umbrel owns the wallet. Only the current revision is held in page memory.
(() => {
  let revision;
  let migrationDone = false;
  let conflictDigest;
  let issue = '';
  const limit = 32 * 1024 * 1024;

  function fail(code) {
    issue = code;
    throw new Error(code);
  }

  async function request(method, headers = {}, body) {
    return fetch('/api/vault', {
      method, mode: 'same-origin', credentials: 'same-origin', cache: 'no-store', redirect: 'error',
      headers: {'X-Tara-Vault': '1', ...headers}, body, signal: AbortSignal.timeout(60000)
    });
  }

  async function readServer() {
    const response = await request('GET');
    if (response.status !== 200 && response.status !== 204) fail('storage_unavailable');
    const tag = response.headers.get('etag');
    if (!tag) fail('storage_unavailable');
    return {tag, receipt: response.headers.get('x-tara-migrated'),
      bytes: response.status === 204 ? null : new Uint8Array(await response.arrayBuffer())};
  }

  async function write(bytes, tag, migrating = false) {
    if (!tag || bytes.length > limit) fail('invalid_file');
    const response = await request('PUT', {'Content-Type': 'application/octet-stream',
      'If-Match': tag, ...(migrating ? {'X-Tara-Migrate': '1'} : {})}, bytes);
    if (response.status === 412 || response.status === 409) fail('shared_changed');
    if (response.status !== 204 || !response.headers.get('etag')) fail('storage_unavailable');
    return response.headers.get('etag');
  }

  // Open the legacy database without creating one on a fresh device.
  async function oldDatabase() {
    if (!window.indexedDB) return null;
    if (indexedDB.databases && !(await indexedDB.databases()).some(db => db.name === 'tara-wallet')) return null;
    return new Promise((resolve, reject) => {
      const open = indexedDB.open('tara-wallet');
      let absent = false;
      open.onupgradeneeded = event => {
        if (event.oldVersion === 0) { absent = true; open.transaction.abort(); }
      };
      open.onerror = () => absent ? resolve(null) : reject(open.error);
      open.onsuccess = () => resolve(open.result);
    });
  }

  async function withLegacy(action) {
    const db = await oldDatabase();
    if (!db) return action(null, null);
    try {
      return await navigator.locks.request('tara-wallet-writer', {ifAvailable: true}, async lock => {
        if (!lock) fail('legacy_busy');
        const record = await new Promise((resolve, reject) => {
          const tx = db.transaction('vault', 'readonly');
          const get = tx.objectStore('vault').get('current');
          tx.oncomplete = () => resolve(get.result);
          tx.onabort = () => reject(tx.error);
        });
        if (!record) return action(null, null);
        const plain = new Uint8Array(await crypto.subtle.decrypt(
          {name: 'AES-GCM', iv: record.iv}, record.key, record.ciphertext));
        const remove = () => new Promise((resolve, reject) => {
          const tx = db.transaction('vault', 'readwrite');
          tx.objectStore('vault').delete('current');
          tx.oncomplete = resolve;
          tx.onabort = () => reject(tx.error);
        });
        try { return await action(plain, remove); } finally { plain.fill(0); }
      });
    } finally { db.close(); }
  }

  async function digest(bytes) {
    const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes));
    return Array.from(hash, b => b.toString(16).padStart(2, '0')).join('');
  }

  function empty(bytes) {
    if (!bytes) return true;
    const doc = JSON.parse(new TextDecoder().decode(bytes));
    return doc.version === 1 && doc.password === false && doc.data?.format === 'TARA-WALLET' &&
      Array.isArray(doc.data.accounts) && doc.data.accounts.length === 0;
  }

  async function migrate(local, remove) {
    let remote = await readServer();
    if (!local) return remote;
    const fingerprint = await digest(local);
    if (remote.bytes && (remote.receipt === fingerprint || empty(local) ||
        await digest(remote.bytes) === fingerprint)) {
      await remove();
      return remote;
    }
    if (!empty(remote.bytes) || remote.receipt) {
      conflictDigest = fingerprint;
      fail('legacy_conflict');
    }
    await write(local, remote.tag, true);
    remote = await readServer();
    if (!remote.bytes || (remote.receipt !== fingerprint && await digest(remote.bytes) !== fingerprint)) fail('storage_unavailable');
    await remove();
    return remote;
  }

  async function load() {
    issue = '';
    const remote = migrationDone ? await readServer() : await withLegacy(migrate);
    migrationDone = true;
    revision = remote.tag;
    globalThis.taraPasskey?.check(remote.bytes);
    return remote.bytes;
  }

  async function save(bytes) {
    issue = '';
    revision = await write(bytes, revision);
  }

  async function saveGuard(json) {
    issue = '';
    const response = await request('PATCH',{'If-Match':revision,'Content-Type':'application/json'},json);
    if (response.status === 412) fail('shared_changed');
    if (response.status !== 204 || !response.headers.get('etag')) fail('storage_unavailable');
    revision=response.headers.get('etag');
  }

  // Widget grants contain display figures only and expire if the page disappears.
  let widgetTab;
  let widgetDemand = false;
  let widgetSeq = 0;
  let widgetGranted = false;
  // Locale and public market prices can be shared before a widget is requested.
  // Wallet information still requires a live, visible session.
  let sentDisplay, sendingDisplay;
  async function widgetDisplay(json) {
    if (!revision || sentDisplay === json || sendingDisplay || document.hidden) return;
    sendingDisplay = true;
    try {
      const response = await fetch('/api/widget-session', {
        method:'POST', mode:'same-origin', credentials:'same-origin', redirect:'error', keepalive:true,
        headers:{'Content-Type':'application/json','X-Tara-Widget':'1','If-Match':revision},
        body:JSON.stringify({display:JSON.parse(json)}),
      });
      if (response.ok) sentDisplay = json;
    } catch { /* Retry on the next heartbeat. */ }
    finally { sendingDisplay = false; }
  }
  async function widgetUpdate(viewJson, busy) {
    if (!viewJson && !widgetGranted) return false;
    if (viewJson && (!revision || !widgetDemand || document.hidden)) return false;
    const seq = ++widgetSeq;
    widgetGranted = !!viewJson;
    try {
      widgetTab ??= Array.from(crypto.getRandomValues(new Uint8Array(16)),
        byte => byte.toString(16).padStart(2, '0')).join('');
      const response = await fetch('/api/widget-session', {
        method: 'POST', credentials: 'same-origin', mode: 'same-origin', redirect: 'error',
        keepalive: !viewJson, headers: {'Content-Type':'application/json','X-Tara-Widget':'1','If-Match':revision},
        body: JSON.stringify({tab:widgetTab, seq, view:viewJson ? JSON.parse(viewJson) : null, busy}),
      });
      return response.status === 200 && (await response.json()).refresh === true && seq === widgetSeq;
    } catch { return false; }
  }
  window.addEventListener?.('pagehide', () => { void widgetUpdate('',true); });
  globalThis.document?.addEventListener('visibilitychange', () => { if(document.hidden) void widgetUpdate('',true); });

  async function changed() {
    if (!revision) return false;
    const expected = revision;
    const response = await request('HEAD', {'If-None-Match': expected});
    widgetDemand = response.headers.get('x-tara-widgets') === '1';
    if (response.status === 304) return false;
    if (!response.ok || !response.headers.get('etag')) fail('storage_unavailable');
    return expected === revision && response.headers.get('etag') !== expected;
  }

  async function legacyBytes() {
    return withLegacy(async bytes => {
      if (!bytes || await digest(bytes) !== conflictDigest) fail('legacy_changed');
      return bytes.slice();
    });
  }

  async function discardExportedLegacy() {
    return withLegacy(async (bytes, remove) => {
      if (!bytes || await digest(bytes) !== conflictDigest) fail('legacy_changed');
      if (!(await readServer()).bytes) fail('storage_unavailable');
      await remove();
    });
  }

  let dismissFilePicker;
  function pickBackupFile() {
    dismissFilePicker?.();
    return new Promise((resolve, reject) => {
      const input = document.createElement('input');
      input.type = 'file';
      input.accept = '.tara,application/octet-stream';
      input.hidden = true;
      function cleanup() {
        input.oncancel = input.onchange = null;
        input.remove();
        dismissFilePicker = undefined;
      }
      function finish(file) {
        cleanup();
        resolve(file);
      }
      dismissFilePicker = input.oncancel = () => finish(null);
      input.onchange = () => finish(input.files?.[0] ?? null);
      // Keep the picker in the document until the native dialog returns.
      try {
        document.body.append(input);
        input.click();
      } catch (error) {
        cleanup();
        reject(error);
      }
    });
  }

  function download(bytes, name) {
    const url = URL.createObjectURL(new Blob([bytes], {type: 'application/octet-stream'}));
    const link = document.createElement('a');
    link.href = url;
    link.download = name;
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 60000);
  }

  async function copyText(value) {
    if (navigator.clipboard?.writeText) return navigator.clipboard.writeText(value);
    const active = document.activeElement;
    const field = document.createElement('textarea');
    field.value = value;
    field.readOnly = true;
    field.style.cssText = 'position:fixed;top:0;left:-10000px;opacity:0';
    document.body.appendChild(field);
    try {
      field.select();
      field.setSelectionRange(0, value.length);
      if (!document.execCommand('copy')) throw new Error('Clipboard unavailable');
    } finally {
      field.remove();
      active?.focus?.({preventScroll: true});
    }
  }

  async function derivePasswordKey(password, salt, iterations) {
    if (!crypto.subtle) {
      const worker = new Worker(new URL('password-worker.js', document.baseURI));
      let timer;
      try {
        return await new Promise((resolve, reject) => {
          const failed = () => reject(new Error('Password key derivation failed'));
          timer = setTimeout(failed, 120000);
          worker.onmessage = ({data}) => {
            if (data instanceof Uint8Array && data.length === 32) resolve(data);
            else failed();
          };
          worker.onerror = worker.onmessageerror = failed;
          worker.postMessage({password, salt, iterations});
        });
      } finally {
        clearTimeout(timer);
        worker.terminate();
      }
    }
    const key = await crypto.subtle.importKey('raw', password, 'PBKDF2', false, ['deriveBits']);
    const bits = await crypto.subtle.deriveBits(
      {name: 'PBKDF2', hash: 'SHA-256', salt, iterations}, key, 256);
    return new Uint8Array(bits);
  }

  async function encryptEnvelope(keyBytes, iv, additionalData, plaintext) {
    const key = await crypto.subtle.importKey('raw', keyBytes, 'AES-GCM', false, ['encrypt']);
    return new Uint8Array(await crypto.subtle.encrypt({name: 'AES-GCM', iv, additionalData, tagLength: 128}, key, plaintext));
  }

  async function decryptEnvelope(keyBytes, iv, additionalData, ciphertext) {
    const key = await crypto.subtle.importKey('raw', keyBytes, 'AES-GCM', false, ['decrypt']);
    const data = await crypto.subtle.decrypt({name: 'AES-GCM', iv, additionalData, tagLength: 128}, key, ciphertext);
    return new Uint8Array(data);
  }

  window.taraVault = Object.freeze({widgetDisplay,widgetUpdate, widgetsWanted: () => widgetDemand, nativeCipher: !!globalThis.crypto?.subtle, encryptEnvelope, decryptEnvelope, load, save, saveGuard, changed, legacyBytes, discardExportedLegacy, lastIssue: () => issue || 'storage_unavailable', pickBackupFile, download, copyText, supportsClipboardRead: !!navigator.clipboard?.readText, derivePasswordKey});
})();
