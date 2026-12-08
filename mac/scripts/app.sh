#!/bin/sh
set -eu
swift build --product Nanokeep >&2
bin=$(swift build --show-bin-path)
app="$PWD/.build/apps/nanokeep.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -f "$bin/Nanokeep" "$app/Contents/MacOS/Nanokeep"
cp -f dist/nanokeep.js "$app/Contents/Resources/nanokeep.js"
cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Nanokeep</string>
<key>CFBundleIdentifier</key><string>dev.fpcmotif.nanokeep.effectui</string>
<key>CFBundleName</key><string>nanokeep</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
EOF
/usr/bin/codesign --force --sign - "$app" 2>/dev/null
echo "$app"
if [ "${1:-}" = "--open" ]; then
    exec /usr/bin/open -n --env "EFFECT_SWIFTUI_DEVTOOLS=${EFFECT_SWIFTUI_DEVTOOLS:-}" \
        --env "EFFECT_SWIFTUI_DEVTOOLS_PORT=${EFFECT_SWIFTUI_DEVTOOLS_PORT:-4774}" "$app"
fi
