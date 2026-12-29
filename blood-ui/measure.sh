#!/bin/bash
# Takes the five numbers of porting-plans/README.md, in several minutes. Run check.sh first and leave the Mac idle.
# Extra arguments go to app-bench.ts, for example: --idle-runs 1
set -euo pipefail
cd "$(dirname "$0")/.."
out=blood-ui/build
harness=../porting-plans/harness
command -v bun >/dev/null || { echo "bun is not on your PATH."; exit 1; }
[ -d "$out/NanokeepBlood.app" ] || { echo "Run blood-ui/check.sh first."; exit 1; }
mkdir -p "$out/harness/.build"
cp "$harness/app-bench.ts" "$harness/first-window.swift" "$out/harness/"
bun "$out/harness/app-bench.ts" "$out/NanokeepBlood.app" --port blood-ui --framework blood-ui@0.0.25 --build-mode release --out "$out/numbers.jsonl" "$@"
