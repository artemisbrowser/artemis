#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# split-relaunch-lab.sh [LAB_ID]: a lab build (PERF_CONFIG, default Release), then self-test group splitrelaunch over two
# launches with no wipe between, its pages served on 127.0.0.1:47851 throughout. Launch 1 quits itself keeping its window
# (NSQuitAlwaysKeepsWindows written before it) and must leave a fresh windows.plist. Exits 1 on FAIL.
set -u
id=${1:-SRL1} tree=${0:A:h:h}
cd $tree || exit 2
die() { echo "split-relaunch-lab: $*" >&2; exit 1; }
[[ -z ${HEAVY_JOB_HELD:-} ]] || die "run directly, never inside heavy-job"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
bid=dev.findles.Artemis.$id log=~/Library/Logs/Artemis/artemis-selftest-$id.log fg=tools/.perflab-fg-$id.sh
exe="$tree/.build/$id/Artemis $id.app/Contents/MacOS/Artemis $id"
work=$(mktemp -d) server=
# AppKit keeps saved state in a daemon container, mapped by bundle id
state() {
  python3 -I -c 'import plistlib, sys, glob
for m in glob.glob(sys.argv[2] + "/Library/Daemon Containers/*/Data/Library/Saved Application State/ApplicationMapping.plist"):
    items = plistlib.load(open(m, "rb"))
    for info, uuid in zip(items[::2], items[1::2]):
        if info.get("protected", {}).get("signingIdentifier") == sys.argv[1]: print(m.rsplit("/", 1)[0] + "/" + uuid + ".savedState")' \
    $bid $HOME
}
wipe() {
  defaults delete $bid 2>/dev/null
  state | while read -r d; do rm -rf "$d"; done
  rm -rf $log ~/Library/{WebKit,Caches,HTTPStorages,"Application Support"}/$bid ~/Library/Preferences/$bid.plist \
    ~/Library/"Saved Application State"/$bid.savedState
}
cleanup() {
  [[ -n $server ]] && kill $server 2>/dev/null
  rm -rf $work $fg
  [[ -n ${KEEP_LOG-} ]] || { wipe; rm -rf .build/$id; }
}
trap cleanup EXIT

heavy-job "lab $id: build" env PERF_ID=$id PERF_CONFIG=${PERF_CONFIG:-Release} tools/perflab.sh >/dev/null || die "BUILD FAILED"
sed 's/open -g -n/open -n/' tools/perflab.sh >$fg
python3 -I -c 'import sys
words = "Words that wrap differently at every width of the pane. " * 12
body = "".join(f"<p id=\"p{i}\">{i} {words}</p>" for i in range(160))
for n in "ab":
    open(f"{sys.argv[1]}/{n}.html", "w").write(f"<html><title>{n.upper()}</title><body style=\"font:15px/1.4 sans-serif\">{body}</body></html>")' $work
python3 -I -m http.server 47851 --bind 127.0.0.1 --directory $work >/dev/null 2>&1 &
server=$!
run='id=$1 fg=$2 log=$3 exe=$4
  fin-away || exit 75
  rm -f $log; touch $log.mark
  PERF_ID=$id zsh $fg --run ARTEMIS_SELFTEST=splitrelaunch
  SECONDS=0
  until grep -qE "^done|left open for the relaunch$" $log 2>/dev/null; do
    (( SECONDS < ${LAB_TIMEOUT:-900} )) || { echo "LAB TIMEOUT"; break; }
    pgrep -qf "^$exe" || (( SECONDS < 40 )) || { echo "LAB EXITED"; break; }
    sleep 2
  done
  if grep -q "left open for the relaunch$" $log; then
    SECONDS=0; while pgrep -qf "^$exe" && (( SECONDS < 30 )); do sleep 1; done
  else sleep 5; fi
  for p in $(pgrep -f "^$exe"); do kill $p; done
  rm -f $log.mark; true'
wipe
defaults write $bid NSQuitAlwaysKeepsWindows -bool true
failed=0
for n in 1 2; do
  until fin-away --wait; heavy-job "lab $id: self-test $n splitrelaunch" lockf -t 0 ~/.cache/artemis/foreground.lock \
    lockf -k -t 0 ~/.cache/artemis-ce-selftest.lock zsh -c $run _ $id $fg $log "$exe"; (( $? != 75 )); do sleep 10; done
  echo "--- launch $n"
  grep -E '^(FAIL|PASS split)|left open|passed, |^done' $log | cut -c1-300
  if (( n == 1 )); then
    st=$(state)
    [[ -n $st && "$st/windows.plist" -nt $log ]] || { echo "NO SAVED STATE"; failed=1; break; }
  else
    grep -q '^done' $log && ! grep -q '^FAIL' $log || failed=1
  fi
done
exit $failed
