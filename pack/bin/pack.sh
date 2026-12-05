#!/usr/bin/env bash
# Build ARDM installers with the project's original electron-builder config
# (pack/electron/package.json -> build.*), via the existing npm pack:* scripts.
#
# Usage: ./pack/bin/pack.sh [target...] [--install]  (from repo root)
#   targets:
#     win    Windows nsis x64/arm64 + zip x64   (must run on Windows)
#     win32  Windows nsis ia32                  (must run on Windows)
#     mac    macOS dmg x64/arm64                (must run on macOS)
#     linux  Linux AppImage x64/arm64           (must run on Linux)
#   default target: the current platform
#   --install: force `npm ci` even when node_modules exists
#
# Cross-OS releases are built by .github/workflows/build_*.yml; this script
# refuses non-native targets instead of producing half-broken artifacts.
# macOS signing/notarization: export CSC_LINK / CSC_KEY_PASSWORD / APPLEID /
# APPLEID_PASSWORD before running (see pack/scripts/notarize.js).
set -euo pipefail
cd "$(dirname "$0")/../.."

usage() {
  sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
}

die() { echo "ERROR: $*" >&2; exit 1; }

case "$(uname -s)" in
  Linux*)               native=linux ;;
  Darwin*)              native=mac ;;
  MINGW*|MSYS*|CYGWIN*) native=win ;;
  *)
    if [ "${OS:-}" = "Windows_NT" ]; then native=win; else die "unsupported platform: $(uname -s)"; fi
    ;;
esac

targets=()
force_install=0
for arg in "$@"; do
  case "$arg" in
    win|win32|mac|linux) targets+=("$arg") ;;
    --install) force_install=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $arg (see --help)" ;;
  esac
done
[ ${#targets[@]} -gt 0 ] || targets=("$native")

# fail fast on non-native targets, before any expensive step
for t in "${targets[@]}"; do
  case "$t" in
    win|win32) [ "$native" = win ]   || die "target '$t' must be built on Windows (host: $native); use CI for cross-OS releases" ;;
    mac)       [ "$native" = mac ]   || die "target 'mac' must be built on macOS (host: $native); use CI for cross-OS releases" ;;
    linux)     [ "$native" = linux ] || die "target 'linux' must be built on Linux (host: $native); use CI for cross-OS releases" ;;
  esac
done

command -v node >/dev/null 2>&1 || die "node not found (need >= 22.12)"
node -e 'const [M, m] = process.versions.node.split(".").map(Number); process.exit(M > 22 || (M === 22 && m >= 12) ? 0 : 1)' \
  || die "node >= 22.12 required (found $(node -v))"
command -v npm >/dev/null 2>&1 || die "npm not found"

if [ "$force_install" = 1 ] || [ ! -d node_modules ]; then
  echo "==> npm ci"
  npm ci
else
  echo "==> node_modules present, skipping install (--install to force npm ci)"
fi

# Equivalent to `npm run pack:prepare`, but split so the copy step does not
# depend on `cp` being available inside npm's script shell (cmd.exe on Windows).
echo "==> webpack production build"
npm run build
mkdir -p dist
cp -r pack/electron/* dist/

for t in "${targets[@]}"; do
  echo "==> packing $t (npm run pack:$t)"
  npm run "pack:$t"
done

echo "==> artifacts in dist/build-apps:"
ls -lh dist/build-apps/ | grep -v '^total' || true
