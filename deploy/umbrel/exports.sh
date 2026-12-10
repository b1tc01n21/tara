# Optional dependency. An installed mempool that is still starting stays local.
export APP_TARA_WALLET_MEMPOOL_INSTALLED=false
if "${UMBREL_ROOT}/scripts/app" ls-installed | tr '[:space:]' '\n' | grep -Fxq mempool; then
  export APP_TARA_WALLET_MEMPOOL_INSTALLED=true
fi
