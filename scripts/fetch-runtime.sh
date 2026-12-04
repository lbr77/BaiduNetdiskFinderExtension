#!/bin/bash
# fetch-runtime.sh — extract the proprietary Baidu Netdisk engine binaries
# from an installed official macOS client into BaiduPanSDK/Resources/.
#
# These files are NOT part of this repository (copyright Baidu); you must
# obtain them yourself from the official client, which requires agreeing to
# Baidu's own license terms. arm64 build of the official client required.
#
# Usage:
#   scripts/fetch-runtime.sh /Applications/BaiduNetdisk.app
#   BAIDU_APP=/path/to/BaiduNetdisk.app scripts/fetch-runtime.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

APP="${1:-${BAIDU_APP:-/Applications/BaiduNetdisk.app}}"
if [ ! -d "$APP" ]; then
    echo "error: official client not found at: $APP" >&2
    echo "install the official BaiduNetdisk macOS (Apple Silicon) client first," >&2
    echo "or pass its path: scripts/fetch-runtime.sh /path/to/BaiduNetdisk.app" >&2
    exit 1
fi

# Required flat binary set inside Resources/Runtime/ (see BDPClient.h:
# libbrowserengine resolves its sibling dylibs dladdr-relative, flat layout
# is mandatory).
RUNTIME_FILES=(
    libbrowserengine.dylib
    libdls.dylib
    libkernel.dylib
    libbnusdk.dylib
    libbtsdk.dylib
    libnetbase.dylib
    libminosagent.dylib
    libsyncengine.dylib
    libentsyncengine.dylib
    libsecsdk.dylib
    netdisk_service
    baidunetdiskhost
)

# Resource files inside Resources/BundleResources/ — libbrowserengine opens
# these as ../Resources/<name> relative to realpath(dladdr(libbrowserengine)),
# so they must sit in Contents/Resources/ of the runtime bundle.
RESOURCE_FILES=(
    cacert.pem
    default.db
    BaiduNetdiskModuleList.db
)

RUNTIME_DST="$ROOT/BaiduPanSDK/Resources/Runtime"
RESOURCE_DST="$ROOT/BaiduPanSDK/Resources/BundleResources"
mkdir -p "$RUNTIME_DST" "$RESOURCE_DST"

copy_one() {
    local name="$1" dst="$2" src=""
    # The official client keeps these in its Frameworks/Resources trees;
    # search the whole bundle rather than hard-coding paths (they moved
    # between releases).
    src="$(find "$APP/Contents" -type f -name "$name" -print -quit 2>/dev/null || true)"
    if [ -z "$src" ]; then
        echo "  MISSING: $name (not found inside $APP)" >&2
        return 1
    fi
    cp -f "$src" "$dst/$name"
    echo "  ok: $name  <-  ${src#$APP/}"
}

fail=0
echo "== engine binaries -> BaiduPanSDK/Resources/Runtime/"
for f in "${RUNTIME_FILES[@]}"; do
    copy_one "$f" "$RUNTIME_DST" || fail=1
done
echo "== resources -> BaiduPanSDK/Resources/BundleResources/"
for f in "${RESOURCE_FILES[@]}"; do
    copy_one "$f" "$RESOURCE_DST" || fail=1
done

# CA bundle also lives in Runtime/ (engine opens it there too); harmless copy.
if [ ! -f "$RUNTIME_DST/cacert.pem" ] && [ -f "$RESOURCE_DST/cacert.pem" ]; then
    cp -f "$RESOURCE_DST/cacert.pem" "$RUNTIME_DST/cacert.pem"
fi

if [ "$fail" -ne 0 ]; then
    echo "error: some files were not found. Check that $APP is the complete" >&2
    echo "official Apple Silicon client; file locations differ across versions." >&2
    exit 1
fi

# verify arm64 slices — the engine only ships for Apple Silicon
arch_bad=0
for f in libbrowserengine.dylib libkernel.dylib netdisk_service; do
    if ! lipo -info "$RUNTIME_DST/$f" 2>/dev/null | grep -q arm64; then
        echo "warning: $f has no arm64 slice" >&2
        arch_bad=1
    fi
done

# verify against the pinned hashes of the tested upstream version
# (engine 1.3.7.35 / client 8.10.x — see BaiduPanSDK/Resources/runtime.sha256).
# Mismatch is a WARNING not an error: newer clients often still work, they are
# just untested against this wrapper.
SUMS="$ROOT/BaiduPanSDK/Resources/runtime.sha256"
if [ -f "$SUMS" ]; then
    echo "== verifying hashes against pinned version (runtime.sha256)"
    ( cd "$ROOT/BaiduPanSDK/Resources" && shasum -a 256 -c "$SUMS" --ignore-missing 2>/dev/null ) \
        | grep -v ": OK$" || true
    mismatches=$( ( cd "$ROOT/BaiduPanSDK/Resources" && shasum -a 256 -c "$SUMS" --ignore-missing 2>/dev/null ) \
        | grep -c "FAILED" || true )
    if [ "$mismatches" -gt 0 ]; then
        echo "warning: $mismatches file(s) differ from the pinned tested version." >&2
        echo "The ABI is usually stable across client releases, but this set is" >&2
        echo "untested — if the engine misbehaves, pin to client 8.10.x." >&2
    else
        echo "== hashes match the pinned tested version"
    fi
fi

[ "$arch_bad" -eq 0 ] && echo "== all runtime files extracted (arm64 verified)"

echo "next: bash build.sh"
