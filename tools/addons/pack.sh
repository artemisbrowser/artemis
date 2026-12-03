#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# pack.sh APP PRODUCTS OUT [IDENTITY] [--embed]: zips each add-on plug-in in PRODUCTS into OUT/<id>/<stem>-<sha8>.zip,
# as served, and pins them in APP/Contents/Resources/Addons/addons.json. Signs them first when IDENTITY is set;
# --embed also puts the zips in the app. ADDON_CHANNEL names the channel a hosted catalogue is for: signatures are
# then timestamped and must be team ADDON_TEAM's, the catalogue expires after 90 days, and a plug-in whose cdhash
# is in ADDON_PREVIOUS/catalogue-<channel>.json keeps that catalogue's zip. Run before the app itself is signed.
set -euo pipefail
die() { echo "pack.sh: $*" >&2; exit 1; }
APP=$1 PRODUCTS=$2 OUT=$3 IDENTITY=${4:-} EMBED=${5:-}
KIT=$(sed -n 's/^public let artemisKitAPI = \([0-9][0-9]*\)$/\1/p' "$(dirname "$0")/../../ArtemisKit/ArtemisKit.swift")
[[ -n $KIT ]] || die "no artemisKitAPI in ArtemisKit.swift"
# the kit's public interface is locked to its number, so neither changes without the other
FACE=$(grep -v '^//' "$PRODUCTS/ArtemisKit.framework/Modules/ArtemisKit.swiftmodule/arm64-apple-macos.swiftinterface" | shasum -a 256 | awk '{print $1}')
LOCK=$(dirname "$0")/kit-api.lock
if [[ -n ${ADDON_LOCK:-} && $(cat "$LOCK" 2>/dev/null) != "$KIT "* ]]; then echo "$KIT $FACE" >"$LOCK"; fi
[[ ${#FACE} == 64 && $(cat "$LOCK") == "$KIT $FACE" ]] ||
  die "ArtemisKit's public interface isn't the one locked in kit-api.lock for API $KIT: bump artemisKitAPI, then run once with ADDON_LOCK=1"
ADDONS="$APP/Contents/Resources/Addons" WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
rm -rf "$ADDONS" && mkdir -p "$ADDONS"
ENTRIES=""
for plugin in "$PRODUCTS"/*.bundle; do
  [[ -f $plugin/Contents/Info.plist ]] || continue
  BID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$plugin/Contents/Info.plist")
  [[ $BID == *.addon.* ]] || continue
  ID=${BID##*.addon.}
  STEM=$(basename "$plugin" .bundle)
  if [[ -n $IDENTITY ]]; then
    # nested helpers first: the bundle's seal covers their signatures
    for helper in "$plugin"/Contents/Helpers/*; do
      [[ -f $helper ]] && codesign --force --options runtime ${ADDON_CHANNEL:+--timestamp} --sign "$IDENTITY" "$helper"
    done
    codesign --force --options runtime ${ADDON_CHANNEL:+--timestamp} --sign "$IDENTITY" "$plugin"
  fi
  SIGNED=$(codesign -dvvv "$plugin" 2>&1)
  [[ $SIGNED == *"(runtime)"* && $SIGNED != *"Signature=adhoc"* ]] || die "$STEM isn't signed with the hardened runtime"
  [[ -z ${ADDON_CHANNEL:-} || ($SIGNED == *"TeamIdentifier=${ADDON_TEAM:?}"* && $SIGNED == *"Timestamp="*) ]] ||
    die "$STEM isn't signed by team $ADDON_TEAM with a secure timestamp"
  ZIP=$WORK/$STEM.zip
  CDHASH=$(sed -n 's/^CDHash=//p' <<<"$SIGNED")
  # the same code as the last catalogue's keeps that catalogue's zip, so its pin doesn't move
  LAST=$(grep -o "\"$STEM.zip\":{[^}]*\"cdhash\":\"$CDHASH\"" "${ADDON_PREVIOUS:-/dev/null}/catalogue-${ADDON_CHANNEL:-}.json" 2>/dev/null |
    sed -n 's/.*"sha256":"\([0-9a-f]*\)".*/\1/p' || true)
  KEPT=${ADDON_PREVIOUS:-}/$ID/$STEM-${LAST:0:8}.zip
  if [[ ${#LAST} == 64 && -f $KEPT && $(shasum -a 256 "$KEPT" | awk '{print $1}') == "$LAST" ]]; then
    cp "$KEPT" "$ZIP" && echo "pack.sh: $STEM is unchanged, pin kept"
  else
    ditto -c -k --keepParent "$plugin" "$ZIP"
  fi
  SHA=$(shasum -a 256 "$ZIP" | awk '{print $1}')
  SIZE=$(stat -f %z "$ZIP")
  [[ ${#SHA} == 64 && ${#CDHASH} == 40 && -n $SIZE ]] || die "$STEM has no hash to pin"
  mkdir -p "$OUT/$ID" && cp "$ZIP" "$OUT/$ID/$STEM-${SHA:0:8}.zip"
  if [[ -n $EMBED ]]; then cp "$ZIP" "$ADDONS/$STEM-${SHA:0:8}.zip"; fi
  ENTRIES+="${ENTRIES:+,}\"$ID\":{\"$STEM.zip\":{\"sha256\":\"$SHA\",\"size\":$SIZE,\"cdhash\":\"$CDHASH\",\"kit\":$KIT}}"
done
# files built for data add-ons, named as served and pinned in Addons.manifest
for file in "$(dirname "$0")"/*/out/*; do
  [[ -f $file ]] || continue
  SHA=$(shasum -a 256 "$file" | awk '{print $1}')
  [[ $file == *-"${SHA:0:8}".* ]] && grep -q "\"$SHA\"" "$(dirname "$0")/../../Artemis/models/Addons.swift" ||
    die "$file isn't the one pinned in Addons.manifest"
  ID=$(basename "$(dirname "$(dirname "$file")")")
  mkdir -p "$OUT/$ID" && cp "$file" "$OUT/$ID/"
  if [[ -n $EMBED ]]; then cp "$file" "$ADDONS/"; fi
done
[[ -n $ENTRIES ]] || die "no add-on plug-ins in $PRODUCTS"
# store pictures for add-ons the app has none of: screenshots/<id>.jpg, hosted only
SHOTS=""
for shot in "$(dirname "$0")"/screenshots/*.jpg; do
  [[ -f $shot ]] || continue
  ID=$(basename "$shot" .jpg) SHA=$(shasum -a 256 "$shot" | awk '{print $1}') SIZE=$(stat -f %z "$shot")
  (( SIZE <= 2097152 )) || die "$shot is over 2 MB"
  mkdir -p "$OUT/$ID" && cp "$shot" "$OUT/$ID/screenshot-${SHA:0:8}.jpg"
  SHOTS+="${SHOTS:+,}\"$ID\":{\"sha256\":\"$SHA\",\"size\":$SIZE}"
done
NOW=$(date +%s)
[[ -z $SHOTS ]] || SHOTS="\"screenshots\":{$SHOTS},"
printf '{"serial":%s,%s%s"addons":{%s}}\n' "$NOW" "${ADDON_CHANNEL:+\"channel\":\"$ADDON_CHANNEL\",\"expires\":$((NOW + 90 * 86400)),}" \
  "$SHOTS" "$ENTRIES" >"$ADDONS/addons.json"
cp "$ADDONS/addons.json" "$OUT/addons.json"
