import assert from 'node:assert/strict';
import {pbkdf2Sync, webcrypto} from 'node:crypto';
import {readFileSync} from 'node:fs';
import test from 'node:test';
import {createContext, runInContext} from 'node:vm';

const web = new URL('../../app/web/', import.meta.url);
const script = name => readFileSync(new URL(name, web), 'utf8');

test('LAN worker and Web Crypto derive identical keys for existing encrypted wallets', async () => {
  const password = new TextEncoder().encode('Prüfung 🔐');
  const salt = Uint8Array.from({length: 32}, (_, i) => i);
  const iterations = 600000;
  const expected = pbkdf2Sync(password, salt, iterations, 32, 'sha256');

  const page = createContext({window: {}, navigator: {}, crypto: webcrypto});
  runInContext(script('vault.js'), page);
  const native = await page.window.taraVault.derivePasswordKey(password, salt, iterations);
  assert.deepEqual(Buffer.from(native), expected);

  for (const allowWasm of [true, false]) {
    let result;
    const worker = createContext({Uint8Array, self: {postMessage: key => {result = key;}},
      fetch: async path => new Response(allowWasm ? readFileSync(new URL(path, web)) : null, {status: allowWasm ? 200 : 404}),
    });
    worker.importScripts = (...paths) => paths.forEach(path => {
      if (allowWasm) assert.ok(!path.startsWith('vendor/hash-wasm'));
      runInContext(script(path), worker);
    });
    runInContext(script('password-worker.js'), worker);
    const copy = password.slice();
    await worker.self.onmessage({data: {password: copy, salt, iterations}});
    assert.deepEqual(Buffer.from(result), expected);
    assert.ok(copy.every(byte => byte === 0));
  }

});

test('native web decryption authenticates the wallet context and ciphertext', async () => {
  const page = createContext({window: {}, navigator: {}, crypto: webcrypto});
  runInContext(script('vault.js'), page);
  const vault = page.window.taraVault;
  assert.equal(vault.nativeCipher, true);
  const bytes = webcrypto.getRandomValues(new Uint8Array(32));
  const iv = webcrypto.getRandomValues(new Uint8Array(12));
  const additionalData = new TextEncoder().encode('TARA|1|AES-256-GCM|PBKDF2-HMAC-SHA256|600000|app');
  const key = await webcrypto.subtle.importKey('raw', bytes, 'AES-GCM', false, ['encrypt']);
  const plain = new TextEncoder().encode('wallet fixture');
  const sealed = new Uint8Array(await webcrypto.subtle.encrypt({name: 'AES-GCM', iv, additionalData}, key, plain));
  assert.deepEqual(Buffer.from(await vault.encryptEnvelope(bytes, iv, additionalData, plain)),Buffer.from(sealed));
  assert.deepEqual(Buffer.from(await vault.decryptEnvelope(bytes, iv, additionalData, sealed)), Buffer.from(plain));
  await assert.rejects(vault.decryptEnvelope(bytes, iv, Uint8Array.of(1), sealed));
  sealed[0] ^= 1;
  await assert.rejects(vault.decryptEnvelope(bytes, iv, additionalData, sealed));
});

test('the native file picker stays mounted through selection and is released on cancel or retry', async () => {
  const inputs = new Set();
  let active;
  const document = {
    addEventListener() {},
    body: {append: input => inputs.add(input)},
    createElement(tag) {
      assert.equal(tag, 'input');
      return {
        click() { assert.ok(inputs.has(this)); active = this; },
        remove() { inputs.delete(this); }
      };
    }
  };
  const page = createContext({window: {}, navigator: {}, document});
  runInContext(script('vault.js'), page);
  const pick = page.window.taraVault.pickBackupFile;
  const abandoned = pick();
  const next = pick();
  assert.equal(await abandoned, null);
  const fixture = {name: 'fixture.tara'};
  active.files = [fixture];
  active.onchange();
  assert.equal(await next, fixture);
  assert.equal(inputs.size, 0);
  const cancelled = pick();
  active.oncancel();
  assert.equal(await cancelled, null);
  assert.equal(inputs.size, 0);
});
