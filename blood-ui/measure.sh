#!/bin/bash
# Takes the five numbers of porting-plans/README.md for both windows, about 13 minutes. Run check.sh first and leave the Mac idle.
# Extra arguments go to app-bench.ts, for example: --idle-runs 1
set -euo pipefail
cd "$(dirname "$0")/.."
out=blood-ui/build
harness=../porting-plans/harness
command -v bun >/dev/null || { echo "bun is not on your PATH."; exit 1; }
[ -d "$out/NanokeepBlood.app" ] && [ -d "$out/CleanupClots.app" ] || { echo "Run blood-ui/check.sh first."; exit 1; }
mkdir -p "$out/harness/.build"
cp "$harness/app-bench.ts" "$harness/first-window.swift" "$out/harness/"
bun "$out/harness/app-bench.ts" "$out/NanokeepBlood.app" --port blood-ui --framework blood-ui@0.0.22 --build-mode release --out "$out/numbers.jsonl" "$@"
bun "$out/harness/app-bench.ts" "$out/CleanupClots.app" --port clots --framework clots@1901e64 --build-mode release --out "$out/numbers.jsonl" "$@"
"$out/CleanupClots.app/Contents/MacOS/cleanup-clots" --bench-select 100 | sed 's/select_ms=//' | sort -n |
    awk '{ v[NR] = $1 } END { print "clots Select click: p50 " v[int((NR + 1) / 2)] " ms, p95 " v[int(NR * 0.95)] " ms, without a window" }' | tee "$out/clots-select.txt"
