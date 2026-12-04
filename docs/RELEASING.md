# Releasing

A release is a signed, notarized `Greenroom-VERSION.dmg` attached to a GitHub release. Pushing a `v*` tag makes a
draft one; publishing the draft is by hand.

```bash
git tag v0.1.0 && git push origin v0.1.0
```

The `release` skill (`.claude/skills/release`) runs the whole thing: merge ready PRs, a new apksim, a candidate,
docs, tag, wait, publish. Its mechanical steps live in `scripts/release.sh`.

`scripts/release.sh tag` tags main's head without waiting for its CI, so the release is built while main's run goes
on: a draft reaches nobody. It then waits for the release run and for CI's `build` to pass on the tagged files, and
`scripts/release.sh publish` refuses files that `build` has not passed. A run on main for the commit, a pull request
whose head had the very same files when `build` passed (a squash merge of an up-to-date branch), or only Markdown and
`docs/` on top of such a commit, all count; `scripts/release.sh ci` says which it is. A commit whose run on main failed
is not tagged. Waiting for main's run before tagging put it (20 to 37 minutes) in front of the release run (about 18)
in five of the nine releases from v0.22.0 to v0.30.0.

A run GitHub cancelled because no Mac took its job in fifteen minutes is run again by itself, up to five attempts in
all (`.github/workflows/rerun-lost.yml`, `scripts/rerun-lost.sh`); a run that failed or was cancelled for anything else
is not.

## Releases from candidates

`scripts/release.sh candidate VERSION [BRANCH]` runs `release.yml` by hand: it builds the release of VERSION from
BRANCH's head (main by default), signs it, has Apple notarize the image, makes the appcast and its delta updates, and
keeps them as the run's artifact `candidate` (for 7 days) instead of a draft. Like every artifact of this public
repository, anyone signed in to GitHub can download it. Its build number is one more than the commits on main up to
where the branch left it (`scripts/promote-release.py build-number`): what its squash will have, or less when docs land
first. Sparkle offers an update only over a smaller one, and the branch's own commits would otherwise count. A newer
candidate of the same version cancels the older. The first, of this change's branch, took 16.5 minutes on GitHub's Mac.

The tag's run starts with `promote`, on Linux (`scripts/promote-release.py promote`). It takes the newest candidate of
the tag's version whose files are the tag's, or differ only in `docs/`, `.claude/` and the Markdown at the top, none of
which a release is built from. It waits for that one while it builds (up to 50 minutes in all; one cancelled for want
of a Mac counts as building for five minutes, in case `rerun-lost.yml` starts it again), and takes an older one of the
same files only when it failed. It checks the files: the image's SHA-256 as its run wrote it, the appcast's item for
the version with the image's length and the candidate's build number, every delta that item names, and a build number
above the last release's and at most the tag's. It makes the draft of them: a minute or two, with no Mac. Without a
candidate, or when anything there fails or times out, `dmg` builds the release from the tag as before. A tag that has
a release already, draft or published, stops there; a tag pushed again cancels its run for the commit it named before.
To make a release again, delete it and push the tag again: that promotes the same candidate, unless a newer one was
started or its run deleted (`gh run delete ID`). `scripts/promote-release.py self-test` (in `scripts/bundle.sh
--check`) runs the choice and the checks on made-up commits, runs and files, and fails if a script the release is
built with names a file the choice ignores.

Start a candidate as soon as the files to release are known: main after the merges, or the head of the last pull
request while its checks run (it must have main's last commit, and only docs may land after it). Merge a docs pull
request after that one: merged before, it leaves the squash without the files `build` passed on, and `publish` waits
for main's own CI.

## With a new apksim

Both release at once, each with its own `release` skill in its own repository and session. All Greenroom needs of
apksim is its published release: `engine.lock` holds the version and the hashes of its `SHA256SUMS`, and the builds
fetch the two files from its public address, which a draft does not have. `scripts/release.sh engine X.Y.Z [BRANCH]`
waits for that and pushes the commit that moves `engine.lock` at once: on a pull request that needs the new engine,
or on a branch `engine-X.Y.Z` of its own. A candidate built from it and that pull request's CI run side by side, and
the tag after its merge promotes the candidate. Everything else (merges, version, notes, docs) goes on while apksim
releases.

| apksim's tag to Greenroom's draft | 0.30.0 with apksim 0.82.0, one after the other | side by side (expected) |
| --- | --- | --- |
| apksim: tag to published | 22.6 min, built from its tag | 1.5 to 3: its tag promotes main's candidate, 1.3 to 2.8 min to the draft as measured (aglose/apksim#749) |
| published to Greenroom's engine pull request | 12.4 min | under a minute: `engine` waits for it |
| the engine pull request's CI | 32.7 min, on GitHub's Mac (18.5 to 20.7 on the owner's) | the same, with the candidate built beside it |
| merged to tagged | 0.4 min | the same |
| Greenroom: tag to draft | 30.0 min, 10.1 of them waiting for a Mac | 1 to 2: promoted |
| in all | 98 min | about 20 to 40 |

The expected column is the measured steps that remain, one after the other. It holds when the candidate (16.5 minutes,
and any wait for a Mac) ends before the pull request's CI does; with CI on the owner's Mac the two are about even, and
the tag waits for the rest of the candidate.

## One-time setup

Apple will only notarize an app signed with a **Developer ID Application** certificate (an "Apple Development" one,
which Xcode makes by itself, is not enough). The account holder of the Apple Developer team creates it.

1. **Certificate.** Xcode > Settings > Accounts > the team > Manage Certificates > + > Developer ID Application.
   Then in Keychain Access, under My Certificates, export it with its private key as a `.p12` with a password.
2. **Notary key.** App Store Connect > Users and Access > Integrations > App Store Connect API > Team Keys > +
   (access: Developer). Download the `.p8` once; note the Key ID and the Issuer ID on that page.
3. **Repository secrets** (Settings > Secrets and variables > Actions, or `gh secret set`):

   | Secret | Value |
   | --- | --- |
   | `DEVELOPER_ID_P12` | the `.p12`, base64: `base64 -i DeveloperID.p12 \| gh secret set DEVELOPER_ID_P12` |
   | `DEVELOPER_ID_P12_PASSWORD` | the password it was exported with |
   | `NOTARY_KEY_P8` | the `.p8`, base64: `base64 -i AuthKey_XXXX.p8 \| gh secret set NOTARY_KEY_P8` |
   | `NOTARY_KEY_ID` | the key's ID |
   | `NOTARY_ISSUER_ID` | the issuer ID |
   | `SPARKLE_ED_PRIVATE_KEY` | the update-signing key: `generate_keys --account greenroom -x key.txt`, then `gh secret set SPARKLE_ED_PRIVATE_KEY < key.txt` |
   | `TAP_DEPLOY_KEY` | private half of a deploy key with write access to `aglose/homebrew-apksim` only (optional: without it the Homebrew cask is not updated) |

4. **Update-signing key.** Sparkle's `generate_keys` (in `.build/artifacts/sparkle/Sparkle/bin` after a build) made
   it once and keeps it in the login keychain under the account `greenroom`; its public half is `SUPublicEDKey` in
   `Resources/Info.plist`. Every update must be signed with it: lose it and installed copies can no longer update
   (a new key needs a release signed with both). Export it for the secret above and keep a copy somewhere safe.

Keep the `.p12`, `.p8` and the exported key out of the repository; delete the exported copies once the secrets are set.

## Releasing from a Mac instead

With the certificate in the login keychain and notary credentials stored once
(`xcrun notarytool store-credentials greenroom --key AuthKey_XXXX.p8 --key-id ID --issuer ISSUER`):

```bash
scripts/bundle.sh --identity "Developer ID Application" --version 0.1.0 --check
NOTARY_PROFILE=greenroom scripts/dmg.sh --identity "Developer ID Application" --notarize
```

## What the pipeline does

1. `scripts/bundle.sh`: builds the app with DWARF line tables (functions, files and lines: what crash symbolication
   needs), extracts `build/Greenroom-VERSION.dSYM.zip` for `scripts/symbolicate.sh` and strips debug symbols from the
   shipped binary, puts the apksim release named in `engine.lock` inside it (hash-checked, fetched and signed while
   the app compiles), signs every binary, the libraries inside jars included, with the hardened runtime and a secure
   timestamp, then the app. `scripts/smoke.sh` then verifies the signatures and runs the bundled test app headless
   through the app (the rest of `bundle.sh --check` is CI's, which ran it on the same files).
2. `scripts/dmg.sh`: builds the disk image with the app and a link to /Applications and signs it. With
   `--notarize` (or `--only-notarize` for an image already built) it sends the image to Apple's notary service,
   staples the ticket to the image (so it opens on a Mac that is offline), checks that Gatekeeper takes the app
   inside as notarized, and writes the image's SHA-256 beside it. There is one submission: Apple's ticket for the
   image covers the app in it. The app itself carries no stapled ticket (stapling it needed a second submission,
   and a second wait for Apple).
3. `scripts/appcast.sh`: downloads the last 5 published releases' DMGs and runs Sparkle's `generate_appcast` to
   produce `appcast.xml` and binary `.delta` updates (typically ~1–2 MB instead of the full ~346 MB DMG), then
   checks the appcast's length and signature for the image against the file. The release job attaches the disk
   image, its SHA-256, the `.dSYM.zip`, `appcast.xml`, and the `.delta` files to the draft release.

The release job runs 1's smoke, 2 and 3 at once: it builds and signs the image, starts the notarization, and runs
`scripts/smoke.sh` on the app as signed and makes the deltas from a copy of the image while Apple answers (they depend
on the app alone, which notarizing does not change). It then restamps the appcast for the stapled image
(`appcast.sh --restamp` with the `--feed` the first run kept), since stapling changes the image's length and signature
and nothing else.

## Homebrew

Publishing a release runs the `tap` job of `release.yml`: it fills `packaging/homebrew/greenroom.rb` with the
version and the DMG's SHA-256 and pushes it to the `aglose/homebrew-apksim` tap as `Casks/greenroom.rb`, beside
apksim's cask. A draft never reaches the tap. The cask says `auto_updates true`, so Homebrew leaves updates to Sparkle.
To make the deploy key once:

```bash
ssh-keygen -t ed25519 -N '' -C greenroom-tap -f tap_key
gh repo deploy-key add tap_key.pub -R aglose/homebrew-apksim --allow-write -t "greenroom release workflow"
gh secret set TAP_DEPLOY_KEY -R aglose/greenroom < tap_key && rm tap_key tap_key.pub
```

## Updates

Installed copies read `https://github.com/aglose/greenroom/releases/latest/download/appcast.xml`: the appcast of the
newest *published* release, which the release job builds with `scripts/appcast.sh` (Sparkle's `generate_appcast`) and
attaches alongside binary `.delta` files for the previous 5 published releases. Clients on one of those releases
download the ~1–2 MB `.delta` instead of the full disk image; older or modified copies fall back to the full `.dmg`.
A draft is invisible to them until it is published. `scripts/update-check.sh IDENTITY` runs a delta update end to end
on this Mac (an old build installed, a new one offered by a local appcast with a binary delta, downloaded, verified
and installed on quit).

## Updating the engine

`engine.lock` names the apksim version and the two SHA-256 values from that release's `SHA256SUMS`:
`scripts/release.sh engine X.Y.Z [BRANCH]` writes them, in a commit of their own, once the release is published (With a
new apksim, above). CI runs the new engine through `scripts/bundle.sh --check`; the checks that drive simulators on it
are run by hand on the branch, as #228 did.

## Not yet

A background image for the disk image's window, the engine's startup cache trained with
progress shown in the app at first run.
