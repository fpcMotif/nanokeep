#!/bin/bash
# Tests and builds the window on this Mac, compares its scans with other programs and takes pictures. Results go to blood-ui/build.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(uname -sm)" = "Darwin arm64" ] || { echo "This needs an Apple silicon Mac."; exit 1; }
xcrun --find clang >/dev/null || { echo "Install Xcode's command line tools first: xcode-select --install"; exit 1; }
. blood-ui/blood.sh
out=blood-ui/build
app="$out/NanokeepBlood.app"
ui="$app/Contents/MacOS/nanokeep-blood"
cli="$out/nanokeep-cli"
notices="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$notices/licenses" "$notices/disk"
"$blood" --version
"$blood" pkg fetch
"$blood" check --all-errors
failed=0
"$blood" lint || failed=1
for part in blood blood-ui/disk blood-ui/app; do
    echo "== tests: $part"
    "$blood" test "$part" || failed=1
done

"$blood" build nanokeep.app.main --release -o "$ui"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>nanokeep-blood</string>
<key>CFBundleIdentifier</key><string>local.nanokeep.nanokeep-blood</string>
<key>CFBundleName</key><string>NanokeepBlood</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
# The links in THIRD_PARTY.md also work inside the app.
cp blood-ui/THIRD_PARTY.md "$notices/"
cp blood-ui/licenses/*.txt "$notices/licenses/"
cp blood-ui/disk/LICENSE "$notices/disk/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

"$blood" build nanokeep.main --release -o "$cli"
if command -v bun >/dev/null; then
    echo "== tests: the scanner on made-up folders"
    NANOKEEP_BIN="$PWD/$cli" bun test ./blood/tests || failed=1
fi

echo "== the same scan, in the window and in the command"
"$ui" --print-cleanup > "$out/cleanup-ui.txt"
"$cli" scan --json > "$out/cleanup-cli.json"
cat "$out/cleanup-ui.txt"
python3 -I - "$out/cleanup-cli.json" "$out/cleanup-ui.txt" <<'P' || true
import json, sys
command = {c["name"]: c["files"] or 0 for c in json.load(open(sys.argv[1]))["categories"]}
window = {}
for line in open(sys.argv[2]):
    part = line.rstrip("\n").split("\t")
    if len(part) == 5:
        count = part[3].split(" ")[0].replace(",", "")
        window[part[0]] = int(count) if count.isdigit() else 0
off = [f"{n}: window {window.get(n)}, command {command[n]}" for n in command if window.get(n) != command[n]]
print("SAME file counts: window and nanokeep scan" if not off else "DIFFERENT file counts (files may have changed between scans): " + "; ".join(off))
P

echo "== the disk reader against du, on the scanner's folder"
mine=$("$ui" --print-disk "$PWD/blood" | head -1 | cut -f1)
du=$(find "$PWD/blood" -type f -exec du -k {} + | awk '{ s += $1 } END { print s }')
if [ "$mine" = "$du" ]; then echo "SAME: $mine KB"; else echo "DIFFERENT: nanokeep $mine KB, du $du KB"; failed=1; fi

echo "== pictures"
"$ui" --headless-render "$out/processes.png" --frames 60 || failed=1
"$ui" --cleanup --headless-render "$out/cleanup.png" --frames 60 || failed=1
HOME="$PWD" "$ui" --disk --headless-render "$out/disk.png" --frames 60 || failed=1
[ "$failed" = 0 ] && echo "All checks passed." || echo "Something failed, see above."
echo "Try it: open $app"
exit "$failed"
