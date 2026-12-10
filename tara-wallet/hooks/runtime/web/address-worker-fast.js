importScripts('worker-module.js');

const kinds = ['legacy', 'nestedSegwit', 'nativeSegwit', 'taproot'];
self.onmessage = async event => {
  let wasm;
  try {
    wasm = await loadTaraWorker();
  } catch {
    // Older browsers can still run the original Dart worker.
    importScripts('address-worker.js');
    return self.onmessage(event);
  }
  try {
    const [xpub, kind, branch, start, count] = event.data;
    const input = new TextEncoder().encode(xpub);
    if (input.length > 128 || !kinds.includes(kind) || ![0, 1].includes(branch) ||
        !Number.isInteger(start) || start < 0 || !Number.isInteger(count) ||
        count < 1 || count > 20 || start + count > 0x80000000) throw Error();
    const ptr = wasm.buffer();
    new Uint8Array(wasm.memory.buffer, ptr, input.length).set(input);
    const length = wasm.addresses(input.length, kinds.indexOf(kind), branch, start, count);
    if (!length || length > 2048) throw Error();
    const result = new TextDecoder().decode(new Uint8Array(wasm.memory.buffer, ptr, length));
    self.postMessage(result.trimEnd().split('\n'));
  } catch {
    self.postMessage(null);
  }
};
