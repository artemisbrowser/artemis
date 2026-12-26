#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

"""Fails unless every git author and Co-authored-by name outside TEAM and .credits-withheld matches a
contributors.json `match` (sha256 of the name, first 16 hex; never an email) with `commits` equal to history's.
"""
import hashlib, json, os, subprocess, sys
from collections import Counter

ROOT = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=True).stdout.strip()
TEAM = {"Fin"}
REV = sys.argv[1] if len(sys.argv) > 1 else "HEAD"

def tag(name: str) -> str:
    return hashlib.sha256(name.encode()).hexdigest()[:16]

def history() -> Counter:
    fmt = "%an%x00%(trailers:key=Co-authored-by,valueonly,separator=%x01)%x1e"
    out = subprocess.run(["git", "-C", ROOT, "log", REV, f"--format={fmt}"], capture_output=True, text=True, check=True).stdout
    counts = Counter()
    for record in out.split("\x1e"):
        if "\x00" not in record:
            continue
        author, co = record.strip("\n").split("\x00", 1)
        names = {author.strip()} | {c.split("<")[0].strip() for c in co.split("\x01") if c.strip()}
        for name in names - TEAM - {""}:
            counts[name] += 1
    return counts

def main() -> int:
    withheld_path = os.path.join(ROOT, ".credits-withheld")
    withheld = set()
    if os.path.exists(withheld_path):
        withheld = {l.strip() for l in open(withheld_path, encoding="utf-8") if l.strip()}
    people = json.load(open(os.path.join(ROOT, "Artemis/views/settings/contributors.json"), encoding="utf-8"))
    owner = {h: p["login"] for p in people for h in p["match"]}
    counts, skipped = Counter(), 0
    problems = []
    for name, n in history().items():
        if name in withheld:
            skipped += 1
        elif tag(name) in owner:
            counts[owner[tag(name)]] += n
        else:
            problems.append(f"uncredited: {name} ({n} commits), match hash {tag(name)}")
    for p in people:
        if counts[p["login"]] != p["commits"]:
            problems.append(f"{p['login']}: file says {p['commits']} commits, history has {counts[p['login']]}")
        if not p["work"]:
            problems.append(f"{p['login']}: no work lines")
    for line in problems:
        print(line)
    print(f"{len(people)} credited, {skipped} withheld, {len(problems)} problems")
    return 1 if problems else 0

if __name__ == "__main__":
    sys.exit(main())
