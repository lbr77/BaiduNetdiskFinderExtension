#!/bin/bash
# Build BaiduPan.xcframework (macOS arm64 — the only arch the upstream
# libbrowserengine.dylib ships in) plus its companion resource bundle.
set -euo pipefail
cd "$(dirname "$0")"

OUT=build
FWNAME=BaiduPan
rm -rf "$OUT"
FW="$OUT/$FWNAME.framework"
VER="$FW/Versions/A"
mkdir -p "$OUT/obj" "$VER/Headers" "$VER/Modules" "$VER/Resources" "$OUT/hdr/BaiduPan"
cp Sources/BaiduPan/include/*.h "$OUT/hdr/BaiduPan/"

CFLAGS="-arch arm64 -mmacosx-version-min=12.0 -fobjc-arc -fmodules -O2 -I$OUT/hdr -ISources/BaiduPan/include"

for src in Sources/BaiduPan/objc/*.m; do
    obj="$OUT/obj/$(basename "${src%.m}").o"
    clang $CFLAGS -c "$src" -o "$obj"
done

# dynamic framework — proper macOS versioned bundle layout (Versions/A)
clang -arch arm64 -mmacosx-version-min=12.0 -dynamiclib \
    -o "$VER/$FWNAME" \
    "$OUT"/obj/*.o \
    -framework Foundation \
    -install_name "@rpath/$FWNAME.framework/Versions/A/$FWNAME" \
    -compatibility_version 1 -current_version 1

cp Sources/BaiduPan/include/*.h "$VER/Headers/"
cp Sources/BaiduPan/include/module.modulemap "$VER/Modules/"

cat > "$VER/Resources/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>BaiduPan</string>
<key>CFBundleIdentifier</key><string>com.baidupan.BaiduPan</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>BaiduPan</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
EOF

ln -s A "$FW/Versions/Current"
ln -s Versions/Current/$FWNAME "$FW/$FWNAME"
ln -s Versions/Current/Headers "$FW/Headers"
ln -s Versions/Current/Modules "$FW/Modules"
ln -s Versions/Current/Resources "$FW/Resources"

xcodebuild -create-xcframework \
    -framework "$FW" \
    -output "$OUT/$FWNAME.xcframework" 2>&1 | tail -2

# resource bundle: the upstream binaries + JS bindings. Ships SEPARATELY from
# the xcframework (xcframeworks can't carry resources); copy the .bundle into
# the host app and pass [bundle.bundlePath stringByAppendingPathComponent:@"Contents/Frameworks"]
# (or use initializeEngineWithRuntimeBundle:).
# IMPORTANT: libbrowserengine resolves ../Resources/{cacert.pem,default.db,BaiduNetdiskModuleList.db}
# relative to realpath(dladdr(libbrowserengine.dylib)), so the binaries MUST live in
# Contents/Frameworks/ and those resource files MUST live in Contents/Resources/.
BUNDLE="$OUT/BaiduPanRuntime.bundle"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/Frameworks" "$BUNDLE/Contents/Resources/js"
cp -R Resources/Runtime/ "$BUNDLE/Contents/Frameworks/"
cp Resources/BundleResources/* "$BUNDLE/Contents/Resources/" 2>/dev/null || true
cp Resources/js/* "$BUNDLE/Contents/Resources/js/" 2>/dev/null || true
cat > "$BUNDLE/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.baidupan.BaiduPanRuntime</string>
<key>CFBundlePackageType</key><string>BNDL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
</dict></plist>
EOF

echo "--- built:"
ls -la "$OUT"
echo "--- framework binary:"
file "$OUT/$FWNAME.framework/$FWNAME"
echo "--- xcframework:"
ls "$OUT/$FWNAME.xcframework"
