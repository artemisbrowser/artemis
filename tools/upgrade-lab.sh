#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# upgrade-lab.sh [LAB_ID]: a lab build (PERF_CONFIG, default Debug) started on tools/upgrade-1.1, made-up data in the
# format 1.1 wrote ("@-N" is N seconds ago). Each upgrade launch is killed once it has migrated; self-test group upgrade
# then runs twice on what it left, with the Boosts download removed first. Exits 1 on FAIL.
set -u
id=${1:-UPG1} tree=${0:A:h:h}
[[ $id =~ '^[A-Za-z0-9]+$' ]] || { echo "LAB_ID must be alphanumeric"; exit 2; }
cd $tree || exit 2
die() { echo "upgrade-lab: $*" >&2; exit 1; }
[[ -z ${HEAVY_JOB_HELD:-} ]] || die "run directly, never inside heavy-job"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
bid=dev.findles.Artemis.$id log=~/Library/Logs/Artemis/artemis-selftest-$id.log fg=tools/.perflab-fg-$id.sh
data=~/Library/"Application Support"/$bid exe="$tree/.build/$id/Artemis $id.app/Contents/MacOS/Artemis $id"
wipe() {
  defaults delete $bid 2>/dev/null
  rm -rf $log ~/Library/{WebKit,Caches,HTTPStorages,"Application Support"}/$bid ~/Library/Preferences/$bid.plist \
    ~/Library/"Saved Application State"/$bid.savedState
}
cleanup() {
  rm -f $fg
  [[ -n ${KEEP_LOG-} ]] || { wipe; rm -rf .build/$id; }
}
trap cleanup EXIT

seed() {
  wipe
  mkdir -p $data
  python3 -I - tools/upgrade-1.1 $data <<'P' || die "no fixture"
import pathlib, re, sys, time
source, data = map(pathlib.Path, sys.argv[1:])
for file in source.rglob("*.json"):
    out = data / file.relative_to(source)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(re.sub(r'"@-(\d+)"', lambda m: str(time.time() - 978307200 - int(m[1])), file.read_text()))
P
  defaults import $bid tools/upgrade-1.1/defaults.plist
  PERF_ID=$id tools/perflab.sh --lists
}
# upgradestart is killed once every migration has left its mark; upgrade runs until the suite is done
run='id=$1 fg=$2 log=$3 exe=$4 bid=$5 group=$6
  fin-away || exit 75
  rm -f $log
  PERF_ID=$id zsh $fg --run ARTEMIS_SELFTEST=$group
  SECONDS=0
  if [[ $group == upgradestart ]]; then
    until [[ $(defaults read $bid addonsMigratedBuiltIn 2>/dev/null)$(defaults read $bid sitePermissions.blocksSeeded 2>/dev/null) == 11 ]]; do
      (( SECONDS < 60 )) || { echo "NEVER MIGRATED"; break; }
      sleep 0.1
    done
    pkill -9 -f "^$exe"
  else
    until grep -q "^done" $log 2>/dev/null; do
      (( SECONDS < ${LAB_TIMEOUT:-600} )) || { echo "LAB TIMEOUT"; break; }
      pgrep -qf "^$exe" || (( SECONDS < 40 )) || { echo "LAB EXITED"; break; }
      sleep 1
    done
    sleep 5; pkill -f "^$exe"
  fi
  true'
launch() {
  until fin-away --wait; heavy-job "lab $id: self-test upgrade" lockf -t 0 ~/.cache/artemis/foreground.lock \
    lockf -k -t 0 ~/.cache/artemis-ce-selftest.lock zsh -c $run _ $id $fg $log "$exe" $bid "$1"; (( $? != 75 )); do sleep 10; done
}
failed=0
check() { if [[ "$2" == "$3" ]]; then echo "PASS $1"; else echo "FAIL $1 — $2"; failed=1; fi; }
stored() { defaults read $bid $1 2>/dev/null | tr -d ' \n'; }

heavy-job "lab $id: build" env PERF_ID=$id PERF_CONFIG=${PERF_CONFIG:-Debug} tools/perflab.sh >/dev/null || die "BUILD FAILED"
sed 's/open -g -n/open -n/' tools/perflab.sh >$fg

seed
defaults write $bid blocklist.easyprivacy.enabled -bool false
launch upgradestart
check "upgrade: both lists off in 1.1 turns blocking off" "$(stored contentBlockingEnabledV1)" 0

seed
launch upgradestart
check "upgrade: the add-ons a 1.1 user gets, once" "$(stored addonsAdded)" "(boosts,capture,devtools,intelligence)"
rm -rf $data/Addons/boosts
for n in 1 2; do
  launch upgrade
  echo "--- suite launch $n"
  grep -E '^(FAIL|PASS upgrade)|passed, |^done' $log
  grep -q '^done' $log && ! grep -q '^FAIL' $log || failed=1
done
exit $failed
