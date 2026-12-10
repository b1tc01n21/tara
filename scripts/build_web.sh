#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -z "${TARA_FLUTTER_DIR:-}" && -x "$root/.tooling/flutter-sdk/bin/flutter" ]]; then
  TARA_FLUTTER_DIR="$root/.tooling/flutter-sdk"
fi
source "$root/scripts/env.sh"
case "${1:-}" in
  ''|--offline) ;;
  *) echo "Usage: bash scripts/build_web.sh [--offline]" >&2; exit 2 ;;
esac

cd "$root/app"
flutter --suppress-analytics pub get "$@"
mkdir -p "$root/dist"
stage="$(mktemp -d "$TMPDIR/tara-web.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
package="$stage/tara-wallet"
runtime="$package/hooks/runtime"
mkdir -p "$runtime"
version="$(awk '$1 == "version:" {gsub(/"/, "", $2); print $2; exit}' "$root/deploy/umbrel/umbrel-app.yml")"
: "${version:?Umbrel app version missing}"
flutter --suppress-analytics build web --release --no-pub --no-web-resources-cdn \
  --no-wasm-dry-run --dart-define=TARA_WEB_FONT_MANIFEST=true --dart-define=TARA_LICENSE_INDEX=true --dart-define="TARA_RELEASE_VERSION=$version" --build-name "$version" --output "$runtime/web"
python3 - "$version" "$runtime/web/version.json" <<'PYVERSION'
import json, sys
from pathlib import Path

if json.loads(Path(sys.argv[2]).read_text())['version'] != sys.argv[1]:
    raise SystemExit('Flutter package version differs from the Umbrel manifest')
PYVERSION
# Register web-only fonts in the engine's initial batch. The mobile app uses
# system fonts, so these families belong in the web manifest only.
python3 - "$runtime/web/assets" <<'PY'
import json
import sys
from pathlib import Path

assets = Path(sys.argv[1])
manifest = assets / 'FontManifest.json'
families = json.loads(manifest.read_text())
font_dir = assets / 'assets/web_fonts'
faces = [(path.stem, path) for path in sorted(font_dir.glob('NotoSans*.woff2'))]
faces.append(('Roboto Bold', font_dir / 'Roboto-Bold.ttf'))
for name, path in faces:
    if not path.is_file():
        raise SystemExit(f'Missing web font: {name}')
    families.append({'family': name, 'fonts': [{'asset': path.relative_to(assets).as_posix()}]})
manifest.write_text(json.dumps(families, separators=(',', ':')))
PY
python3 "$root/scripts/build_license_catalog.py" "$runtime/web/assets"
cmp "$root/LICENSE" "$runtime/web/assets/assets/legal/TARA.txt"
cmp web/vendor/tara-worker/worker.wasm "$runtime/web/vendor/tara-worker/worker.wasm"
cmp web/vendor/tara-worker/hex_lit-MITNFA.txt "$runtime/web/assets/web/vendor/tara-worker/hex_lit-MITNFA.txt"
cmp web/vendor/tara-worker/hex_lit-MITNFA.txt "$runtime/web/vendor/tara-worker/hex_lit-MITNFA.txt"
for image in {bitcoin-logo,lightning-logo,onchain,lightning}.{svg,png}; do
  cmp "assets/umbrel_donations/$image" "$runtime/web/assets/assets/umbrel_donations/$image"
done
"$TARA_DART" compile js -O2 --no-source-maps tool/address_worker.dart -o "$stage/address-worker.js"
cp "$stage/address-worker.js" "$runtime/web/"
# Prepare large static responses once so the Umbrel can stream them directly.
while IFS= read -r -d '' asset; do
  gzip -n -9 -c "$asset" > "$asset.gz"
done < <(find "$runtime/web" -type f \( -name '*.js' -o -name '*.wasm' -o -path '*/assets/license-catalog/*.json' \) \
  ! -name 'skwasm*' ! -name 'wimp.*' -size +4096c -print0)
cp "$root/deploy/umbrel/"{umbrel-app.yml,docker-compose.yml,exports.sh,README.md} "$package/"
cp "$root/LICENSE" "$root/deploy/umbrel/"{icon.svg,icon.png} "$package/"
cp "$root/deploy/umbrel/hooks/pre-start" "$package/hooks/"
cp -R "$root/deploy/umbrel/backend" "$runtime/backend"
"$TARA_DART" compile js -O2 --no-source-maps tool/watch_scan.dart -o "$stage/watch-scan.cjs"
cp "$stage/watch-scan.cjs" "$runtime/backend/"
if [[ "$(tar --version)" == *bsdtar* ]]; then
  archive_owner=(--uid 0 --gid 0 --uname root --gname root)
else
  archive_owner=(--owner=0 --group=0 --numeric-owner)
fi
COPYFILE_DISABLE=1 tar "${archive_owner[@]}" -czf "$stage/package.tar.gz" --exclude='.last_build_id' \
  --exclude='.DS_Store' --exclude='*.js.symbols' --exclude='skwasm*' --exclude='wimp.*' \
  -C "$stage" tara-wallet
release_archive="$root/dist/tara-wallet-umbrel-$version.tar.gz"
mv "$stage/package.tar.gz" "$release_archive"
cp "$release_archive" "$stage/latest.tar.gz"
mv "$stage/latest.tar.gz" "$root/dist/tara-wallet-umbrel.tar.gz"
mkdir "$stage/publish"
tar -xzf "$release_archive" -C "$stage/publish"
if [[ -d "$root/dist/tara-wallet" ]]; then mv "$root/dist/tara-wallet" "$stage/previous"; fi
if ! mv "$stage/publish/tara-wallet" "$root/dist/tara-wallet"; then
  if [[ -d "$stage/previous" ]]; then mv "$stage/previous" "$root/dist/tara-wallet"; fi
  exit 1
fi
echo "$release_archive"
