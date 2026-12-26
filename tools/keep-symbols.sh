#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# tools/keep-symbols.sh PRODUCTS CODE...: files the dSYM of every binary under CODE by UUID in
# ~/Library/Developer/Artemis/dSYMs, where tools/symbolicate.sh looks, and prints each dSYM filed.
# Exits 1 naming every binary whose dSYM in PRODUCTS is missing, holds no debug info or could not be copied.
set -euo pipefail
PRODUCTS=$1 STORE="$HOME/Library/Developer/Artemis/dSYMs" MISSING=0
shift
# dwarfdump's "UUID: X (arch) path", one line for each architecture, as "X path"
pairs() { sed -E 's/^UUID: ([0-9A-F-]+) \([^)]*\) /\1 /'; }
KNOWN=$(xcrun dwarfdump --uuid "$PRODUCTS"/*.dSYM 2>/dev/null | pairs || true)
while read -r uuid binary; do
  dwarf=$(awk -v uuid="$uuid" '$1 == uuid { sub(/^[^ ]+ /, ""); print; exit }' <<<"$KNOWN")
  dsym=${dwarf%/Contents/Resources/DWARF/*}
  if [[ -n $dwarf && "$(otool -l "$dwarf")" == *__debug_info* ]] &&
    mkdir -p "$STORE/$uuid" && cp -R "$dsym" "$STORE/$uuid/"; then
    echo "$dsym"
  else
    echo "no debug symbols kept for $binary ($uuid)" >&2
    MISSING=1
  fi
done < <(find "$@" -type f -perm +111 -exec xcrun dwarfdump --uuid {} + 2>/dev/null | pairs)
exit $MISSING
