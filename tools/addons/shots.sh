#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# shots.sh: the add-on store's screenshots. Builds a Debug lab, runs its `addonshots` self-test in the foreground
# with Fin away, captures each scene it stages, and writes Artemis/Assets.xcassets/Addons/addon-<id>.imageset.
# The full-size captures stay in /private/tmp/artemis-perf/addonshots for checking.
set -u
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
id=${PERF_ID:-ASH}
heavy-job "addonshots: build" env PERF_ID=$id PERF_CONFIG=Debug tools/perflab.sh >/dev/null || { echo "BUILD FAILED"; exit 1; }
exe="${PWD:A}/.build/$id/Artemis $id.app/Contents/MacOS/Artemis $id"
log=~/Library/Logs/Artemis/artemis-selftest-$id.log
work=/private/tmp/artemis-perf/addonshots
fg=tools/.perflab-fg-$id.sh
sed 's/open -g -n/open -n/' tools/perflab.sh >$fg
# 75 hands the slot back and requeues: Fin came back before or during the captures
run='id=$1 fg=$2 log=$3 work=$4 exe=$5
	fin-away || exit 75
	rm -rf $work $log
	PERF_ID=$id zsh $fg --run ARTEMIS_SELFTEST=addonshots
	rc=1 SECONDS=0
	while (( SECONDS < 900 )); do
		fin-away || { rc=75; break; }
		grep -q "^done" $log 2>/dev/null && { rc=0; break; }
		for line in ${(f)"$(grep "^shot " $log 2>/dev/null)"}; do
			read -r _ name x y w h <<<$line
			[[ -e $work/$name && ! -e $work/$name.png ]] && screencapture -x -R$x,$y,$w,$h $work/$name.png && rm $work/$name
		done
		sleep 0.5
	done
	for pid in $(pgrep -f "^$exe"); do kill $pid; done
	exit $rc'
until fin-away --wait; heavy-job "addonshots: capture" lockf -t 0 ~/.cache/artemis/foreground.lock \
	lockf -k -t 0 ~/.cache/artemis-ce-selftest.lock zsh -c $run _ $id $fg $log $work "$exe"; (( $? != 75 )); do sleep 10; done
rm -f $fg
grep -E '^(FAIL|ok|PASS).*addon shots' $log
catalog=Artemis/Assets.xcassets/Addons
mkdir -p $catalog
print '{"info":{"author":"xcode","version":1}}' >$catalog/Contents.json
for png in $work/*.png(N); do
	[[ ${png:t} == pane-* ]] && continue
	name=addon-${png:t:r} set=$catalog/addon-${png:t:r}.imageset
	mkdir -p $set
	sips -m "/System/Library/ColorSync/Profiles/sRGB Profile.icc" -z 750 1200 $png --out $work/small.png >/dev/null
	# the best quality that stays within 120 KB
	for q in 90 85 80 75 70 65 60 55 50; do
		sips -s format jpeg -s formatOptions $q $work/small.png --out $set/$name.jpg >/dev/null
		(( $(stat -f %z $set/$name.jpg) <= 122880 )) && break
	done
	print "{\"images\":[{\"filename\":\"$name.jpg\",\"idiom\":\"universal\",\"scale\":\"2x\"}],\"info\":{\"author\":\"xcode\",\"version\":1}}" >$set/Contents.json
	echo "$name: $(( $(stat -f %z $set/$name.jpg) / 1024 )) KB at quality $q"
done
rm -f $work/small.png
