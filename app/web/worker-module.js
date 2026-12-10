// Each worker instantiates its own bundled module. Only compiled code may be cached by the browser.
let taraWorkerModule;
function loadTaraWorker() {
  return taraWorkerModule ??= (async () => {
    const response = await fetch('vendor/tara-worker/worker.wasm', {mode: 'same-origin'});
    if (!response.ok) throw Error('Worker module unavailable');
    return (await WebAssembly.instantiate(await response.arrayBuffer())).instance.exports;
  })();
}
