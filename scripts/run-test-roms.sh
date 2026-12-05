#!/bin/zsh
# Runs downloaded test ROMs (testroms/downloads, not in git) and writes their final screens.
# usage: scripts/run-test-roms.sh [output-dir]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-.build/test-rom-results}"
mkdir -p "$OUT"
swift build -c release --product advance-cli >/dev/null
for rom in testroms/downloads/**/*.gba(N); do
    name="${${rom:t}:r}"
    .build/release/advance-cli "$rom" --frames 300 --png "$OUT/$name.png" --hash | grep hash | sed "s/^/$name: /"
done
