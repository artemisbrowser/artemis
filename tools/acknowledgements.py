#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

"""Fails unless every third-party item in the tree has an entry in acknowledgements.json whose `covers` names it,
and every `covers` pattern there still matches an item. Items: Swift package pins, Vendor/ dirs, bundled data and
scripts, generated data, Swift adapted from others' code, downloaded block lists, the preinstalled blocker, add-on npm bundles.
Plane photos are credited one by one in planes.json instead; `crop` there is left, top and width as fractions of the original.
"""
import fnmatch, json, os, re, subprocess, sys

ROOT = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=True).stdout.strip()
DATA = "Artemis/views/settings/acknowledgements.json"
OWN = {
    "Artemis/views/settings/acknowledgements.json", "Artemis/views/settings/contributors.json",
    "Artemis/views/web/pinch-demo.json", "Artemis/views/onboarding/intro-score.m4a",
    "Artemis/models/extensions/compat.js", "Artemis/models/extensions/darkjudge.js", "Artemis/models/extensions/recolour.js",
}
BUNDLED = re.compile(r"\.(js|json|css|html|txt|m4a|mp3|caf|wav|ttf|otf|woff2?|bin|heic)$")
PLANES = "Artemis/models/answers/planes/"
PHOTO_LICENCE = re.compile(r"^(Public domain|CC0|CC BY(-SA)? \d\.\d( [a-z]{2})?)$")
BUILD_ONLY = re.compile(r"^(esbuild|@esbuild/.*)$")

def tracked(*patterns: str) -> list[str]:
    return subprocess.run(["git", "-C", ROOT, "ls-files", "--", *patterns], capture_output=True, text=True, check=True).stdout.split()

def read(path: str) -> str:
    return open(os.path.join(ROOT, path), encoding="utf-8").read()

def items() -> set[str]:
    found = set()
    for path in tracked("*Package.resolved"):
        found |= {"package:" + pin["identity"] for pin in json.loads(read(path))["pins"]}
    found |= {"vendor:" + path.split("/")[1] for path in tracked("Vendor/")}
    for path in tracked("Artemis/"):
        if path.startswith(PLANES):
            continue
        if BUNDLED.search(path) and path not in OWN and not re.search(r"-LICENSE\.txt$|\.(xcassets|icon)/", path):
            found.add("bundled:" + path)
        elif path.endswith(".swift") and re.search(r"generated (by|from)", "".join(read(path).splitlines(True)[:8]), re.I):
            found.add("generated:" + path)
        elif path.endswith(".swift") and re.search(r"adapted from", "".join(read(path).splitlines(True)[:8]), re.I):
            found.add("adapted:" + path)
    found |= {"list:" + i for i in re.findall(r'\bid: "([^"]+)"', read("Artemis/models/extensions/ContentBlocker.swift"))}
    found |= {"extension:" + i for i in re.findall(r'blockerID = "([a-p]{32})"', read("Artemis/models/extensions/ExtensionManager.swift"))}
    for path in tracked("tools/addons/*/package-lock.json"):
        for key, pkg in json.loads(read(path))["packages"].items():
            name = key.rpartition("node_modules/")[2]
            if key and not pkg.get("dev") and not BUILD_ONLY.match(name):
                found.add("npm:" + name)
    return found

def photo_problems() -> list[str]:
    photos = json.loads(read(PLANES + "planes.json"))
    named, files = {f"{PLANES}plane-{p['id']}.heic" for p in photos}, set(tracked(PLANES + "*.heic"))
    types = [t for p in photos for t in p["types"]]
    return [f"{path}: in planes.json or in the tree, not both" for path in sorted(named ^ files)] \
        + [f"plane photo {p['id']}: needs an author, a crop, a free licence and its Commons page" for p in photos
           if not p["author"] or not p["crop"] or not PHOTO_LICENCE.match(p["licence"]) or not p["link"].startswith("https://commons.wikimedia.org/wiki/File:")] \
        + [f"plane type {t} has two photos" for t in sorted({t for t in types if types.count(t) > 1})]

def main() -> int:
    entries, found, problems = json.loads(read(DATA)), items(), photo_problems()
    for e in entries:
        if not all(isinstance(e.get(k), str) and e[k] for k in ("name", "licence", "use")) or not str(e.get("link")).startswith("https://"):
            problems.append(f"{e.get('name')}: needs name, licence, use and an https link")
        if not isinstance(e.get("downloaded"), bool) or not e.get("covers"):
            problems.append(f"{e.get('name')}: needs downloaded (true or false) and covers")
        problems += [f"{e.get('name')}: covers {p}, which matches nothing" for p in e.get("covers", []) if not fnmatch.filter(found, p)]
    covered = {item for e in entries for p in e.get("covers", []) for item in fnmatch.filter(found, p)}
    problems += [f"no entry covers {item}" for item in sorted(found - covered)]
    for line in problems:
        print(line)
    print(f"{len(entries)} entries cover {len(covered)} items, {len(problems)} problems")
    return 1 if problems else 0

if __name__ == "__main__":
    sys.exit(main())
