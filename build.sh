#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"

echo "=== 1. Building BaiduPan.xcframework + BaiduPanRuntime.bundle ==="
bash "$ROOT/BaiduPanSDK/build.sh"

echo "=== 2. Generating Xcode project & building Release BaiduDrive.app ==="
cd "$ROOT/BaiduDrive"
xcodegen generate
xcodebuild -project BaiduDrive.xcodeproj -scheme BaiduDrive -configuration Release -derivedDataPath build/DerivedData build

echo "=== 3. Exporting dist/BaiduDrive.app ==="
mkdir -p "$ROOT/dist"
rm -rf "$ROOT/dist/BaiduDrive.app"
cp -R "$ROOT/BaiduDrive/build/DerivedData/Build/Products/Release/BaiduDrive.app" "$ROOT/dist/BaiduDrive.app"
OLD_APPEX="$ROOT/BaiduDrive/build/DerivedData/Build/Products/Release/BaiduDrive.app/Contents/PlugIns/BaiduDriveFileProvider.appex"
OLD_QL="$ROOT/BaiduDrive/build/DerivedData/Build/Products/Release/BaiduDrive.app/Contents/PlugIns/BaiduDriveQuickLook.appex"
pluginkit -r "$OLD_APPEX" 2>/dev/null || true
pluginkit -r "$OLD_QL" 2>/dev/null || true
rm -rf "$ROOT/BaiduDrive/build/DerivedData/Build/Products/Release/BaiduDrive.app"

echo "=== 4. Registering LaunchServices, FileProvider & QuickLook extensions ==="
/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister -f -R -trusted "$ROOT/dist/BaiduDrive.app"
pluginkit -a "$ROOT/dist/BaiduDrive.app/Contents/PlugIns/BaiduDriveFileProvider.appex"
pluginkit -e use -i dev.nvme0n1p.BaiduDrive.FileProvider
pluginkit -a "$ROOT/dist/BaiduDrive.app/Contents/PlugIns/BaiduDriveQuickLook.appex"
pluginkit -e use -i dev.nvme0n1p.BaiduDrive.QuickLook

echo "=== Done: $ROOT/dist/BaiduDrive.app ==="
