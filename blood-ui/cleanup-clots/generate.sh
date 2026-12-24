#!/bin/bash
# Makes generated.blood from cleanup.rx and cleanup.json. Needs a clots checkout at 1901e64 where ./setup.sh has run.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
clots=$(cd "${1:?usage: generate.sh PATH_TO_CLOTS}" && pwd)
new=$(mktemp)
(cd "$clots" && node --conditions=browser scripts/build-app.mjs "$here/cleanup.rx" --print) > "$new"
mv "$new" "$here/generated.blood"
