#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# add.sh icon-<name>-<light|dark>.png ...: for each full 1024 px render, writes its 256 px preview into
# Assets.xcassets/AppIconChoices, files it in icons/ under the name artemisbrowser.app/icons/ serves it by,
# and prints its AppIconAddons.manifest line
set -eu
here=${0:A:h} root=${0:A:h:h:h}
mkdir -p $here/icons
for full in "$@"; do
	stem=${${full:t}%.png} key=${${full:t:r}#icon-}
	sha=$(shasum -a 256 $full | cut -d' ' -f1) size=$(stat -f %z $full)
	set=$root/Artemis/Assets.xcassets/AppIconChoices/$stem.imageset
	mkdir -p $set
	printf '{\n  "images" : [\n    {\n      "filename" : "%s.png",\n      "idiom" : "universal"\n    }\n  ],\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n' $stem > $set/Contents.json
	cp $full $here/icons/$key-${sha[1,8]}.png
	sips -Z 256 $full --out $set/$stem.png >/dev/null
	print "        \"$key\": .init(sha256: \"$sha\", size: $size),"
done
