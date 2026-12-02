#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# build.sh: bundles editor.js into out/editor-<first 8 of sha256>.js, the name artemisbrowser.app/addons/boosts/
# serves it by, and prints its Addons.manifest line. npm ci first: package-lock.json pins every version
set -eu
cd ${0:A:h}
rm -rf out && mkdir out
npx esbuild editor.js --bundle --minify --format=iife --legal-comments=none --outfile=out/editor.js >/dev/null 2>&1
sha=$(shasum -a 256 out/editor.js | cut -d' ' -f1) size=$(stat -f %z out/editor.js)
mv out/editor.js out/editor-${sha[1,8]}.js
print "            \"editor.js\": .init(sha256: \"$sha\", size: $size),"
