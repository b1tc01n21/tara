// Used on LAN HTTP. Passwords and derived keys only enter this dedicated worker.
importScripts('worker-module.js');

self.onmessage = async ({data: {password, salt, iterations}}) => {
  let wasm;
  try {
    if (password.length < 1 || password.length > 1024 || salt.length !== 32 ||
        iterations !== 600000) throw Error('Invalid envelope parameters');
    try { wasm = await loadTaraWorker(); } catch { /* Older build or browser. */ }
    let key;
    if (wasm) {
      const ptr = wasm.buffer();
      const bytes = new Uint8Array(wasm.memory.buffer, ptr, 1088);
      bytes.set(password);
      bytes.set(salt, 1024);
      if (!wasm.password_key(password.length)) throw Error('Invalid password');
      key = new Uint8Array(wasm.memory.buffer, ptr + 1056, 32).slice();
    } else {
      importScripts('vendor/hash-wasm-4.12.0/sha256.umd.min.js', 'vendor/hash-wasm-4.12.0/pbkdf2.umd.min.js');
      key = await hashwasm.pbkdf2({
        password, salt, iterations, hashLength: 32, hashFunction: hashwasm.createSHA256(), outputType: 'binary',
      });
    }
    self.postMessage(key, [key.buffer]);
  } catch {
    self.postMessage(null);
  } finally {
    if (wasm) new Uint8Array(wasm.memory.buffer, wasm.buffer(), 1088).fill(0);
    password.fill(0);
  }
};
