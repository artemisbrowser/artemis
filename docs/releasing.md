# Releasing Artemis

`tools/release.sh` does the whole release. It mirrors the source into this repo as one commit, builds that public tree for Release, and makes the DMG and its Sparkle signature. It then publishes the GitHub release, the appcast entry and the site.

## Before you start

- Run the full self-test ([testing.md](testing.md)) and check the log ends with `done`.
- `~/Library/Application Support/ArtemisRelease/` must hold:
  - `sparkle_ed25519`, the private key every update is signed with. Never commit it, and keep a backup: without it, installed copies can't update.
  - `sparkle/bin`, Sparkle's command-line tools.
  - `venv`, a Python environment with `dmgbuild`.
  - `strip_ios.py`, `add_headers.py`, `leak-words` and `private-gate`, which `tools/public-sync.sh` uses to make the public commit.
  - `published.log`, one line per publish: date, tag, build, source commit, public commit, Discord post link (`-` for none) and name. Nightly notes start after its last line, so seed it with the last release's line before the first nightly. A pulled nightly's line moves to `pulled.log`.
- Xcode signed into the builds Apple account (the team in the script), `gh` with access to this repo, and `wrangler` logged in for the site.

## Release

```sh
tools/release.sh 0.9.7 1 release notes.md --dry-run   # everything local; prints each outward step
tools/release.sh 0.9.7 1 release notes.md
tools/release.sh nightly notes.md                     # a nightly of this commit
```

- **Build.** The second argument is the build of that version, 1–99. A second build of 0.9.7 is `0.9.7 2`, tagged `v0.9.7-2`.
- **Channel.** `release` reaches everyone and moves the site's download button. `beta` reaches people who chose Beta or Nightly in Settings › General › Updates. A nightly reaches only Nightly.
- **Nightly.** Its build is the highest build in the appcast plus `.YYMMDDHH`, so the next beta or release always outranks it. The appcast keeps the newest three nightlies that outrank every beta and release.
- **Notes.** Markdown with `##` headings, paragraphs, `**bold**`, `[links](https://…)` and `-` bullets. They show in the update window, on the GitHub release and as the public commit's message.
- **Fixed posts.** A bullet under Fixed that links a #feedback post (`https://discord.com/channels/<guild>/<thread>`) marks that post Fixed once the update is announced. In a nightly, a fix commit gets that link from a `Fixes-post: <link>` line in its message, one line per post. A fix reverted before the nightly is left out.
- **In two steps.** `tools/release.sh prepare …` stops before anything leaves the Mac and prints the candidate's folder. `tools/release.sh publish FOLDER` publishes it, after checking the DMG is still the one prepared. Running it again picks up where a failed publish stopped, and only one publish of a folder runs at a time. A publish whose Discord post failed still ends `done`; running it again sends the post, or finishes one that was sent but not passed on to the servers following #updates.
- **Notes go public.** The same checks as the source run over them, so a private name, a word from `leak-words` or the legal name stops the release.

## Nightlies

A nightly is made by hand, on Fin's word, in two steps like any other publish: `COLLAGE=spec.json tools/release.sh prepare nightly notes.md`, then `tools/release.sh publish FOLDER`. `tools/release.sh nightly notes.md` runs both in one go. Nothing builds or publishes on a schedule.

`tools/release.sh pull FOLDER` takes a published nightly back off the appcast. It redeploys the site and adds "(pulled)" to the GitHub release's title, and the next nightly's notes start from the publish before it. Macs that already updated keep the pulled nightly until a newer build ships.

`tools/nightly.sh` and `tools/app.artemisbrowser.nightly.plist` are a scheduled runner that is not installed. It would test and publish a nightly each night without asking, and put a card on #staff whose Pull button takes it back. Its build step is refused as it stands, because it names no approved collage for the update post.

## Things that must hold

- The DMG stays unsigned. macOS blocks a signed DMG that isn't notarised.
- Builds aren't notarised, so the first open goes through Open Anyway. The site's download page walks through it.
- `CFBundleVersion` must go up with every release, or Sparkle won't offer it. A release or beta is `x×1,000,000 + y×10,000 + z×100 + build`. Never put a `-` or letters in it.
- Sparkle checks every update against `SUPublicEDKey` in `Info.plist`. Changing the key strands everyone on the old one.
- The appcast is signed with that key, and a build that requires a signed feed refuses any other. Deploy the site only from a tree at the public repo's `origin/main`, never an older worktree or a Cloudflare rollback. `release.sh` reads the live feed back after each deploy.
