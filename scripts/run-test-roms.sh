#!/bin/zsh
# Runs downloaded test ROMs (testroms/downloads, not in git) and writes their final screens.
# ROMs that end on jsmolka gba-tests' "All tests passed" screen are reported as PASS;
# others (visual tests, armwrestler) print their frame hash and need a look at the PNG.
# usage: scripts/run-test-roms.sh [output-dir]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-.build/test-rom-results}"
PASS_HASH=bcc9594a2929d1e5
mkdir -p "$OUT"
swift build -c release --product gloomyboy-cli >/dev/null
for rom in testroms/downloads/**/*.gba(N); do
    name="${${rom:t}:r}"
    hash=$(.build/release/gloomyboy-cli "$rom" --frames 300 --png "$OUT/$name.png" --hash | sed -n 's/^frame hash: //p')
    if [[ $hash == $PASS_HASH ]]; then print "PASS   $name"; else print "check  $name ($hash, see $OUT/$name.png)"; fi
done
