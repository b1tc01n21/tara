#!/bin/bash
# Rebuild the bundled offline worker after changing the Rust dependencies or code.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export CARGO_TARGET_DIR="$root/.tooling/web-worker-target"
# Rust embeds source locations in panic messages, including dependency paths.
# Cargo's unit separator keeps each mapping intact in paths containing spaces.
separator=$'\x1f'
extra_flags=${CARGO_ENCODED_RUSTFLAGS:-${RUSTFLAGS:-}}
if [[ -z "${CARGO_ENCODED_RUSTFLAGS:-}" ]]; then extra_flags=${extra_flags// /$separator}; fi
export CARGO_ENCODED_RUSTFLAGS="${extra_flags:+$extra_flags$separator}--remap-path-prefix=$root=/src${separator}--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo"
cd "$root/app/tool/web-worker"
# Apple's system ar accepts Wasm objects but produces an empty archive.
# Use an LLVM archiver (e.g. from LLVM or the Android NDK) for this target.
export AR_wasm32_unknown_unknown="${AR_wasm32_unknown_unknown:-llvm-ar}"
command -v "$AR_wasm32_unknown_unknown" >/dev/null || { echo "Set AR_wasm32_unknown_unknown to llvm-ar" >&2; exit 1; }
cargo build --locked --target wasm32-unknown-unknown --release
wasm="$CARGO_TARGET_DIR/wasm32-unknown-unknown/release/tara_web_worker.wasm"
node -e 'const fs = require("node:fs"); new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(process.argv[1])));' "$wasm"
install -m 0644 "$wasm" "$root/app/web/vendor/tara-worker/worker.wasm"
