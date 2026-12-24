#!/bin/bash
# Tests and builds both windows on this Mac, compares their Cleanup rows and takes pictures. Results go to blood-ui/build.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(uname -sm)" = "Darwin arm64" ] || { echo "This needs an Apple silicon Mac."; exit 1; }
xcrun --find clang >/dev/null || { echo "Install Xcode's command line tools first: xcode-select --install"; exit 1; }
. blood-ui/blood.sh
out=blood-ui/build
mkdir -p "$out"
"$blood" --version
"$blood" pkg fetch
"$blood" check --all-errors
failed=0
for part in blood blood-ui/app blood-ui/cleanup-clots; do
    echo "== tests: $part"
    "$blood" test "$part" || failed=1
done

bundle() { # MAIN EXECUTABLE NAME
    local app="$out/$3.app/Contents"
    mkdir -p "$app/MacOS"
    "$blood" build "$1" --release -o "$app/MacOS/$2"
    cat > "$app/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$2</string>
<key>CFBundleIdentifier</key><string>local.nanokeep.$2</string>
<key>CFBundleName</key><string>$3</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
    codesign --force --sign - "$out/$3.app"
}
bundle nanokeep.app.main nanokeep-blood NanokeepBlood
bundle clots_app.main cleanup-clots CleanupClots
ui="$out/NanokeepBlood.app/Contents/MacOS/nanokeep-blood"
clots="$out/CleanupClots.app/Contents/MacOS/cleanup-clots"

echo "== the same scan, three ways"
"$ui" --print-cleanup > "$out/cleanup-ui.txt"
"$clots" --print-cleanup > "$out/cleanup-clots.txt"
cat "$out/cleanup-ui.txt"
if cmp -s "$out/cleanup-ui.txt" "$out/cleanup-clots.txt"; then echo "SAME: ui and clots"
else echo "DIFFERENT: ui and clots (files may have changed between scans)"; diff "$out/cleanup-ui.txt" "$out/cleanup-clots.txt" || true; fi
zig=../nanokeep/zig-out/bin/nanokeep
if [ -x "$zig" ]; then
    "$zig" scan --json > "$out/cleanup-zig.json" && echo "Saved the Zig scan to $out/cleanup-zig.json" || echo "The Zig scan did not run."
fi

echo "== pictures"
"$ui" --headless-render "$out/processes.png" --frames 60 || failed=1
"$ui" --cleanup --headless-render "$out/cleanup.png" --frames 60 || failed=1
"$clots" --headless-render "$out/clots.png" --frames 60 || failed=1
[ "$failed" = 0 ] && echo "All checks passed." || echo "Something failed, see above."
echo "Try it: open $out/NanokeepBlood.app    or: open $out/CleanupClots.app"
exit "$failed"
