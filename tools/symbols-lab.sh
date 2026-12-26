#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# symbols-lab.sh PRODUCTS: on a Release build's products and in a scratch HOME, keep-symbols.sh must file a dSYM for
# every binary, symbolicate.sh must then name a frame in the app and one in Easels, and a dSYM that is missing or made
# from the stripped binary must stop it. Reads PRODUCTS only. Exits 1 on FAIL.
set -uo pipefail
cd "$(dirname "$0")"
P=$1 FAILED=0 H=$(mktemp -d)
trap 'rm -rf "$H"' EXIT
say() { if [[ $1 == 0 ]]; then echo "PASS $2"; else echo "FAIL $2"; FAILED=1; fi; }
uuid() { xcrun dwarfdump --uuid "$1" | awk '/arm64/ {print $2}'; }
# address of the first function in a dSYM whose name holds the word given
pick() { nm -U "$P/$1.dSYM/Contents/Resources/DWARF/$2" | awk -v word="$3" '$2 ~ /^[Tt]$/ && $3 ~ word {print $1; exit}'; }
keep() { HOME=$1 ./keep-symbols.sh "$2" "$P/Artemis.app" "$P"/*.bundle; }

SYMBOLS=$(keep "$H" "$P" | sort -u)
say $? "every binary of the build has its dSYM filed ($(wc -l <<<"$SYMBOLS" | tr -d ' ') dSYMs, $(du -sh "$H/Library" | cut -f1))"

EASELS="ArtemisEasels.bundle"
cat >"$H/report.json" <<JSON
{"callStackTree":{"callStacks":[{"threadAttributed":true,"callStackRootFrames":[
 {"binaryUUID":"$(uuid "$P/Artemis.app/Contents/MacOS/Artemis")","binaryName":"Artemis",
  "offsetIntoBinaryTextSegment":$((0x$(pick Artemis.app Artemis TabManager) - 0x100000000 + 4)),
  "subFrames":[{"binaryUUID":"$(uuid "$P/$EASELS/Contents/MacOS/ArtemisEasels")","binaryName":"ArtemisEasels",
   "offsetIntoBinaryTextSegment":$((0x$(pick $EASELS ArtemisEasels Easel) + 4))}]}]}]}}
JSON
NAMED=$(HOME=$H ./symbolicate.sh "$H/report.json")
echo "$NAMED"
[[ $(grep '^  Artemis ' <<<"$NAMED") == *"(in Artemis)"* ]]
say $? "the app's frame is named"
[[ $(grep '^  ArtemisEasels ' <<<"$NAMED") == *"(in ArtemisEasels)"* ]]
say $? "the frame in Easels is named"

mkdir "$H/products"
for dsym in "$P"/*.dSYM; do [[ $dsym == */$EASELS.dSYM ]] || ln -s "$dsym" "$H/products/"; done
REFUSED=$(keep "$H/none" "$H/products" 2>&1 >/dev/null)
[[ $? == 1 && $REFUSED == "no debug symbols kept for $P/$EASELS/"* ]]
say $? "a missing dSYM stops it and names the binary"
xcrun dsymutil "$P/$EASELS/Contents/MacOS/ArtemisEasels" -o "$H/products/$EASELS.dSYM" 2>/dev/null
REFUSED=$(keep "$H/none" "$H/products" 2>&1 >/dev/null)
[[ $? == 1 && $REFUSED == "no debug symbols kept for $P/$EASELS/"* ]]
say $? "a dSYM made from the stripped binary counts as missing"
exit $FAILED
