#!/bin/bash
# Source from Bash. Keep tool caches local; never change the user's HOME.
TARA_PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -z "${TARA_FLUTTER_DIR:-}" ]]; then
  if [[ -n "${FLUTTER_ROOT:-}" ]]; then
    TARA_FLUTTER_DIR="$FLUTTER_ROOT"
  elif command -v flutter >/dev/null; then
    TARA_FLUTTER_DIR="$(python3 -c 'from pathlib import Path; import sys; print(Path(sys.argv[1]).resolve().parents[1])' "$(command -v flutter)")"
  else
    TARA_FLUTTER_DIR="${TARA_PROJECT_DIR%/*}/flutter"
  fi
fi
export TARA_FLUTTER_DIR
TARA_ANDROID_SDK="${TARA_ANDROID_SDK:-${ANDROID_HOME:-${ANDROID_SDK_ROOT:-${TARA_PROJECT_DIR%/*}/Android/sdk}}}"
TARA_JAVA_DIR="${TARA_JAVA_DIR:-${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}}"

export ANDROID_HOME="$TARA_ANDROID_SDK"
export ANDROID_SDK_ROOT="$TARA_ANDROID_SDK"
export JAVA_HOME="$TARA_JAVA_DIR"
# Homebrew is installed here on Apple Silicon, even before shell setup is added.
if [[ -d /opt/homebrew/bin ]]; then
  export PATH="/opt/homebrew/bin:$PATH"
fi
export PATH="$TARA_FLUTTER_DIR/bin:$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$PATH"
export PUB_CACHE="$TARA_PROJECT_DIR/.tooling/pub-cache"
export XDG_CONFIG_HOME="$TARA_PROJECT_DIR/.tooling/config"
export ANALYZER_STATE_LOCATION_OVERRIDE="$TARA_PROJECT_DIR/.tooling/analyzer"
export DART_DATA_HOME="$TARA_PROJECT_DIR/.tooling/dart-data"
export FLUTTER_SUPPRESS_ANALYTICS=true

TARA_DART="$TARA_FLUTTER_DIR/bin/cache/dart-sdk/bin/dart"
mkdir -p "$PUB_CACHE" "$XDG_CONFIG_HOME" "$ANALYZER_STATE_LOCATION_OVERRIDE" \
  "$DART_DATA_HOME" "$TARA_PROJECT_DIR/.tooling/logs"

export TMPDIR="$TARA_PROJECT_DIR/.tooling/tmp/"
export GRADLE_USER_HOME="$TARA_PROJECT_DIR/.tooling/gradle"
mkdir -p "$TMPDIR" "$GRADLE_USER_HOME"

# Embedded Tor native build dependencies stay on the development volume.
export CARGO_HOME="$TARA_PROJECT_DIR/.tooling/cargo"
export RUSTUP_HOME="$TARA_PROJECT_DIR/.tooling/rustup"
export PATH="$CARGO_HOME/bin:$PATH"
