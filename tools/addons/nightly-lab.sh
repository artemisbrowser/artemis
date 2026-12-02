#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# nightly-lab.sh [LAB_ID]: a Debug lab packed as release.sh packs a nightly (zips hosted, none in the app, catalogue
# signed with sign_update) against a throwaway key, served from loopback, then self-test group nightlycatalogue over
# two launches. Variants beside the good site: nocatalogue, badsignature, tampered, empty. Exits 1 on FAIL.
set -u
id=${1:-NC1} tree=${0:A:h:h:h}
cd $tree || exit 2
die() { echo "nightly-lab: $*" >&2; exit 1; }
[[ -z ${HEAVY_JOB_HELD:-} ]] || die "run directly, never inside heavy-job"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
app=".build/$id/Artemis $id.app" bid=dev.findles.Artemis.$id log=~/Library/Logs/Artemis/artemis-selftest-$id.log
work=$(mktemp -d) site=$work/site server=
cleanup() {
  [[ -n $server ]] && kill $server 2>/dev/null
  rm -rf $work .build/$id tools/.perflab-fg-$id.sh
  [[ -n ${KEEP_LOG-} ]] && return
  defaults delete $bid 2>/dev/null
  rm -rf $log ~/Library/{WebKit,Caches,HTTPStorages,"Application Support"}/$bid ~/Library/Preferences/$bid.plist \
    ~/Library/"Saved Application State"/$bid.savedState
}
trap cleanup EXIT

heavy-job "lab $id: build" env PERF_ID=$id PERF_CONFIG=Debug tools/perflab.sh >/dev/null || die "BUILD FAILED"
identity=$(cat "$(git rev-parse --path-format=absolute --git-common-dir)/../.signing-identity" 2>/dev/null || echo "Apple Development")
team=$(codesign -dvv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
ADDON_CHANNEL=nightly ADDON_TEAM=$team tools/addons/pack.sh "$app" .build/Build/Products/Debug $site/good "$identity" >/dev/null ||
  die "pack failed"
codesign --force --deep --options runtime --sign "$identity" --entitlements .build/$id/perf.entitlements --generate-entitlement-der "$app" ||
  die "re-sign failed"

# a throwaway Ed25519 key, as base64 of its seed (sign_update's key file) and of its public half
keys=($(xcrun swift -e 'import CryptoKit; let k = Curve25519.Signing.PrivateKey(); print(k.rawRepresentation.base64EncodedString(), k.publicKey.rawRepresentation.base64EncodedString())'))
(( ${#keys} == 2 )) || die "no key"
print -n ${keys[1]} >$work/key
cat=$site/good/catalogue-nightly.json
mv $site/good/addons.json $cat
.build/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update --ed-key-file $work/key $cat |
  sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' >$cat.sig
[[ -s $cat.sig ]] || die "catalogue not signed"

zip=$(ls $site/good/devtools/*.zip)
for v in nocatalogue badsignature tampered; do cp -R $site/good $site/$v; done
rm $site/nocatalogue/catalogue-nightly.json*
# a newer serial re-pinning Developer tools elsewhere, under the good catalogue's signature
python3 -I -c 'import json,sys; c=json.load(open(sys.argv[1])); c["serial"]+=1; c["addons"]["devtools"]["ArtemisDevTools.zip"]["sha256"]="0"*64; open(sys.argv[1],"w").write(json.dumps(c,separators=(",",":")))' \
  $site/badsignature/catalogue-nightly.json
python3 -I -c 'import sys; b=bytearray(open(sys.argv[1],"rb").read()); b[len(b)//2]^=1; open(sys.argv[1],"wb").write(b)' \
  $site/tampered/devtools/${zip:t}
port=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
python3 -I -m http.server $port --bind 127.0.0.1 --directory $site >/dev/null 2>&1 &
server=$!

fg=tools/.perflab-fg-$id.sh
sed 's/open -g -n/open -n/' tools/perflab.sh >$fg
exe="${PWD:A}/$app/Contents/MacOS/Artemis $id"
run='id=$1 fg=$2 log=$3 exe=$4 env=(${=5})
  fin-away || exit 75
  rm -f $log
  PERF_ID=$id bash $fg --run ARTEMIS_SELFTEST=nightlycatalogue $env
  SECONDS=0
  until grep -q "^done" $log 2>/dev/null; do (( SECONDS < 600 )) || { echo "LAB TIMEOUT"; break; }; sleep 2; done
  sleep 3; pkill -f "^$exe"; true'
env="ARTEMIS_ADDON_SITE=http://127.0.0.1:$port/good/ ARTEMIS_ADDON_CHANNEL=nightly ARTEMIS_ADDON_KEY=${keys[2]}"
for half in 1 2; do
  until fin-away --wait; heavy-job "lab $id: nightly catalogue $half" lockf -t 0 ~/.cache/artemis/foreground.lock \
    lockf -k -t 0 ~/.cache/artemis-ce-selftest.lock zsh -c $run _ $id $fg $log "$exe" "$env"; (( $? != 75 )); do sleep 10; done
  grep -E '^(FAIL|pass|PASS|nightly)|passed, ' $log
  grep -q '^done' $log || die "half $half did not finish"
  grep -q '^FAIL' $log && die "half $half failed"
done
true
