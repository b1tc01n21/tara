#!/usr/bin/env bash
# Update an installed TARA while preserving its app-data directory.
set -euo pipefail

fail() { echo "$*" >&2; exit 1; }
version_of() {
  awk '$1 == "version:" {gsub(/"/, "", $2); print $2; exit}' "$1"
}

if [[ ${1:-} != --on-umbrel ]]; then
  project=$(cd "$(dirname "$0")/.." && pwd)
  target=$(version_of "$project/deploy/umbrel/umbrel-app.yml")
  [[ $target =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Invalid release version."
  host=${1:-umbrel@umbrel.local}
  [[ $host != -* && $host != *[[:space:]]* ]] || fail "Invalid SSH destination."
  remote=$(ssh "$host" 'mktemp /tmp/tara-update.XXXXXXXXXX')
  [[ $remote =~ ^/tmp/tara-update\.[[:alnum:]]{10}$ ]] || fail "Could not create temporary update script."
  trap 'ssh "$host" "rm -f -- $remote" || true' EXIT
  scp "$0" "$host:$remote"
  ssh -t "$host" "sudo bash '$remote' --on-umbrel '$target'"
  exit
fi

target=${2:?Missing target release}
[[ $target =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Invalid target version."
root=${UMBREL_ROOT:-/home/umbrel/umbrel}
installed="$root/app-data/tara-wallet/umbrel-app.yml"
[[ -f $installed ]] || fail "TARA is not installed. Use Install in the TARA community store."
before=$(version_of "$installed")
[[ $before =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Unrecognized installed version."
registry() { umbreld client appStore.registry.query; }
listing() {
  jq -r --arg store "$1" '[.[] | select($store == "" or .meta.id == $store) |
    .meta.id as $id | .apps[] | select(.id == "tara-wallet") | [$id, .version]] | first // [] | @tsv'
}
current_enough() {
  [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && dpkg --compare-versions "$1" ge "$target" && dpkg --compare-versions "$1" ge "$before"
}
registry_json=$(registry)
read -r winner version <<< "$(listing '' <<< "$registry_json")"
echo "Installed: $before. First matching store: ${winner:-none} ${version:-}."
repo_url=https://github.com/b1tc01n21/tara
if [[ $winner != umbrel-app-store ]] || ! current_enough "$version"; then
  if ! jq -e 'any(.[]; .meta.id == "tara")' <<< "$registry_json" >/dev/null; then
    umbreld client appStore.addRepository.mutate --url "$repo_url"
  fi
  # Accept the publisher's repository only. Older versions expose the URLs
  # directly in the registry; newer versions have a separate management query.
  repositories=$(umbreld client appStore.repositories.query 2>/dev/null) || repositories=$(registry)
  jq -e --arg url "$repo_url" '[.[] | select(.meta.id == "tara") | .url | rtrimstr("/") | rtrimstr(".git")] == [$url]' <<< "$repositories" >/dev/null || fail "Could not verify the registered TARA store."
  # Umbrel refreshes its managed checkouts periodically. Never modify their Git histories.
  for ((attempt=0; attempt<38; attempt++)); do
    registry_json=$(registry)
    read -r community community_version <<< "$(listing tara <<< "$registry_json")"
    if [[ $community == tara ]] && current_enough "$community_version"; then break; fi
    if (( attempt == 0 )); then echo "Waiting for Umbrel to refresh the TARA catalog (up to six minutes)…"; fi
    if (( attempt == 37 )); then fail "TARA $target is not yet available in the local catalog. No installation changes made."; fi
    sleep 10
  done
  read -r winner version <<< "$(listing '' <<< "$registry_json")"
  if [[ $winner == umbrel-app-store && $version == 0.1.* ]]; then
    default_store="$root/app-stores/getumbrel-umbrel-apps-github-53f74447"
    old="$default_store/tara-wallet"
    [[ -d "$default_store/.git" && ! -L "$default_store" && -d $old && ! -L $old && -f "$old/umbrel-app.yml" ]] || fail "Could not identify the old test listing."
    [[ $(version_of "$old/umbrel-app.yml") == "$version" ]] && awk '$1=="id:" && $2=="tara-wallet" {found=1} END {exit !found}' "$old/umbrel-app.yml" || fail "Local test manifest mismatch."
    if command -v git >/dev/null; then
      tracked=$(git -c safe.directory="$default_store" -C "$default_store" ls-tree HEAD -- tara-wallet)
      staged=$(git -c safe.directory="$default_store" -C "$default_store" ls-files -- tara-wallet)
      [[ -z $tracked && -z $staged ]] || fail "TARA is tracked by this store. Its listing was left in place."
    else
      # Stock umbrelOS can use its bundled Git library without the git CLI.
      node - "$default_store" <<'GITCHECK'
const fs = require('node:fs');
const git = require('/opt/umbreld/node_modules/isomorphic-git');
const dir = process.argv[2];
(async () => {
  for (const opts of [{ref:'HEAD'}, {}]) {
    const files = await git.listFiles({fs, dir, ...opts});
    if (files.some(file => file === 'tara-wallet' || file.startsWith('tara-wallet/'))) {
      throw Error('TARA is tracked by this store. Its listing was left in place.');
    }
  }
})().catch(error => { console.error(error.message); process.exitCode = 1; });
GITCHECK
    fi
    archive=$(mktemp -d "$root/tara-test-listing.XXXXXXXX")
    mv -- "$old" "$archive/tara-wallet"
    echo "Old test listing preserved at $archive/tara-wallet"
    registry_json=$(registry)
    read -r winner version <<< "$(listing '' <<< "$registry_json")"
  fi
fi
[[ $winner == tara || $winner == umbrel-app-store ]] && current_enough "$version" || fail "Store conflict or stale catalog. Installed TARA has not been changed."
if [[ $before != "$version" ]]; then
  umbreld client apps.update.mutate --appId tara-wallet
fi
after=$(version_of "$installed")
[[ $after == "$version" ]] || fail "Expected $version, but the installed manifest still reports $after."
echo "Installed TARA $after. Store: $winner."
