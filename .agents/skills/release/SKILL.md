---
name: release
description: >
  Prepare and publish a TaskMenu macOS release. Bumps the XcodeGen project version,
  updates CHANGELOG.md, regenerates TaskMenu.xcodeproj, runs macOS build/test
  verification, checks the README, website and screenshots against the changes,
  commits, tags, and pushes to trigger the GitHub Actions release
  workflow that signs, notarizes, packages, and publishes the DMG, then updates
  the Homebrew cask in crazytan/homebrew-tap, publishes the in-app update feed and
  brings the Mac App Store up to
  the same version (preview images, What's New text, upload, review submission).
  Use whenever the user wants to cut a release, create a release candidate, bump
  the version, ship a new version, prepare a build, push a new TaskMenu release,
  or update TaskMenu on the App Store.
---

# TaskMenu Release Workflow

This is a sequential, high-stakes workflow. Do not skip steps or continue past a
failed validation. TaskMenu releases are published by GitHub Actions when a
`vX.Y.Z` tag is pushed. The Mac App Store gets a separate build, uploaded from
the user's Mac after the tag is out.

Every release covers the App Store unless the user says to skip it. To put an
already released version on the App Store, do only the App Store parts of Steps
1, 2 and 5, then Step 8. A preview copy fix made then is its own commit on
`main`, after the tag.

## Usage

The user normally invokes this skill with a version:

```bash
/release 1.0.1
```

If no version is provided, read `MARKETING_VERSION` from `project.yml`, suggest
the next patch bump, and ask the user to confirm before editing files.

## Step 1: Validate Release State

1. Read `project.yml` and extract the current global `MARKETING_VERSION`.
2. Run `git status --short`; if unrelated changes are present, stop and ask how
   to proceed. Do not stage or commit unrelated work.
3. Run `git tag --list 'v*'` and verify `v{version}` does not already exist.
4. Verify the requested version:
   - Uses strict semver: `MAJOR.MINOR.PATCH`.
   - Is greater than the current `MARKETING_VERSION`.
   - Will use the corresponding release tag `v{version}`.
5. Find the version live on the App Store:

```bash
curl -fsS "https://itunes.apple.com/lookup?id=6763780237&country=us" |
  python3 -c 'import json,sys; r=json.load(sys.stdin)["results"][0]; print(r["version"], r["currentVersionReleaseDate"])'
```

   This can lag a new release. If it fails, ask the user for the
   version shown in App Store Connect. Never guess it: Step 2 depends on it. Also
   ask whether a version is already waiting for review there.

If validation fails, explain the specific problem and ask for a corrected
version. Do not proceed until validation passes.

## Step 2: Draft and Confirm Release Notes

1. Read `CHANGELOG.md`.
2. Leave `## TODO` untouched.
3. Find `## Unreleased` and collect entries until the next `## v...` heading.
4. If `Unreleased` is empty, warn the user and ask before creating an empty
   release section. The GitHub release workflow rejects empty notes.
   Then look for changes the changelog missed, where `v{previous}` is the last
   release tag. Add an entry for each user-visible change that has none:

```bash
git log --no-merges --format='%h %s' "v{previous}..HEAD" -- TaskMenu TaskMenuWidget
```

5. Organize the collected entries into a small set of high-level, public
   release-note categories. Prefer familiar headings such as `Added`, `Changed`,
   `Fixed`, `Removed`, `Security`, or `Known Issues`; merge sparse categories
   instead of creating many one-off headings, and omit empty categories.
6. Strip away internal-only notes before showing or writing release notes:
   remove implementation details, PR bookkeeping, local testing notes, debug
   notes, file paths, refactor-only commentary, TODOs, and maintainer rationale
   unless they directly describe user-visible behavior. Do not invent features;
   rewrite only enough to make the notes public-facing.
7. Draft the App Store "What's New" text in `scratch/app-store/whats-new.txt`:
   - Cover every `CHANGELOG.md` section after the live App Store version, plus
     this release. The App Store may be several versions behind.
   - Merge those versions into one list, most useful changes first. Leave out
     fixes to features App Store users never had, and anything a later version
     replaced. Use the current names for things.
   - Leave out what the App Store build doesn't have: update checks and alerts,
     "Skip This Version", Buy Me a Coffee, the DMG and Homebrew.
   - Write plain text, since App Store Connect shows Markdown literally. The
     limit is 4,000 characters (`wc -m`); aim for well under half of that.
   - Don't name other companies' products, such as the apps that app links open.
     App Review rejected the May 2026 submission for that in the preview copy
     (guideline 4.1(c)). Name Google Tasks only where a line makes no sense
     without it, and point it out to the user.
8. Present the release notes and the What's New text together and ask whether they
   look good. Stop until the user approves or requests edits. Do not update
   `CHANGELOG.md`, `project.yml`, or generated files until the release notes are
   confirmed.

## Step 3: Update CHANGELOG.md

Move the confirmed notes into a new section directly below `## Unreleased`:

```markdown
## Unreleased

## v{version} ({YYYY-MM-DD})

### Added
- ...
```

Preserve the confirmed public-facing wording exactly except for mechanical
Markdown formatting needed to fit the changelog.

## Step 4: Update project.yml

TaskMenu keeps version settings in the global `settings.base` block.

1. Set `MARKETING_VERSION` to the requested version string.
2. Set `CURRENT_PROJECT_VERSION` to one more than the highest build number any
   release has used. Never reset it to `"1"`: a Mac app's build number must keep
   increasing across versions, or App Store Connect rejects the upload. Find the
   highest one with:

```bash
{ git tag --list 'v*' | while read -r tag; do git show "$tag:project.yml"; done
  cat project.yml; } | sed -n 's/.*CURRENT_PROJECT_VERSION: "\([0-9]*\)".*/\1/p' | sort -n | tail -1
```

Use a precise edit. Do not edit `TaskMenu.xcodeproj` directly.

## Step 5: Regenerate and Verify

Regenerate the project after changing `project.yml`:

```bash
xcodegen generate
```

Run local release verification:

```bash
xcodebuild build \
  -project TaskMenu.xcodeproj \
  -scheme TaskMenu \
  -configuration Debug \
  -destination "platform=macOS" \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM=""

xcodebuild test \
  -project TaskMenu.xcodeproj \
  -scheme TaskMenu \
  -configuration Debug \
  -destination "platform=macOS" \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM=""

xcodebuild build \
  -project TaskMenu.xcodeproj \
  -scheme "TaskMenu (App Store)" \
  -configuration AppStore \
  -destination "platform=macOS"

# The DMG is built from this project, which adds Sparkle.
xcodegen generate --spec project-direct.yml
xcodebuild build \
  -project TaskMenuDirect.xcodeproj \
  -scheme TaskMenu \
  -configuration Release \
  -destination "platform=macOS" \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM=""
```

`SPARKLE_PUBLIC_ED_KEY` in `project-direct.yml` must not be empty, or the release
workflow stops before publishing. Never replace it or create another key; see
"Signing key" in `docs/RELEASING.md`.

The App Store build is signed, because the preview captures below launch it. If
only its signing fails, repeat it with the four signing overrides used above to
check that it compiles, and sort out signing before Step 8.

### Upgrade from earlier releases

`UpgradeTests`, part of the test run above, opens the data saved by past releases
with this version. If it fails, an update could lose or misread a user's data:
stop and fix the app, never the recorded file.

Then record what this version saves, for later releases to test against. The
version comes from the build, so do this after the version bump:

```bash
rm -rf build/upgrade-fixture build/upgrade-fixture.xcresult
TEST_RUNNER_RECORD_UPGRADE_FIXTURE=1 xcodebuild test \
  -project TaskMenu.xcodeproj \
  -scheme TaskMenu \
  -destination "platform=macOS" \
  -only-testing:TaskMenuTests/UpgradeFixtureRecorder \
  -resultBundlePath build/upgrade-fixture.xcresult \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM=""
xcrun xcresulttool export attachments \
  --path build/upgrade-fixture.xcresult --output-path build/upgrade-fixture
rm build/upgrade-fixture/manifest.json
cp build/upgrade-fixture/*.json "TaskMenuTests/Fixtures/UpgradeFixture-{version}.json"
xcodegen generate
```

Run `UpgradeTests` once more with the new file in place.

These tests use an in-memory Keychain and a stand-in for Google. They don't cover
the real Keychain, replacing the installed app, or reminders macOS has already
scheduled. If `project.yml`, an entitlements file, `SharedConstants.swift` or
`KeychainService.swift` changed since the last release, tell the user which of
those needs a manual check.

### Release notes and local config

Confirm the release notes section is extractable:

```bash
./scripts/extract_changelog.sh "{version}"
```

If `Config.xcconfig` is missing locally, create a temporary untracked
`Config.xcconfig` with dummy OAuth values before running verification. Do not
overwrite an existing config file and do not commit this file. If verification
fails, stop, report the failure, and help fix it if asked. A build made with dummy
values must never be uploaded to the App Store.

### README, website and screenshots

Do this on every release, even when the docs look current. Cloudflare Pages
publishes `docs/` as soon as `main` is pushed, so text and images about
unreleased features wait on a branch. If there is such a branch, merge it now.
For the first release after 1.9.0, that is `support-window-site`; see "The first
release with tips" in `docs/RELEASING.md`.

1. List what changed since the last release: the new `CHANGELOG.md` section, plus
   what already changed in the docs.

```bash
git diff "v{previous}" -- README.md docs/index.html docs/support.html docs/privacy.html docs/terms.html
```

2. Go through that section entry by entry. For each one, find what `README.md`,
   the website pages and `AppStorePreviews/generate_previews.py` say about it, and
   fix text that is now wrong, uses an old name, or misses a major feature. Not
   every entry needs a mention.
3. Go through the docs the other way. Check each feature, shortcut, requirement,
   install command, FAQ answer and image `alt` text in the README and website
   against the code, not only against this release's changes. For privacy claims,
   check what the app stores, where, and which servers it contacts, for both the
   DMG and the App Store build. If `privacy.html` changes, update its "Last
   updated" date.
4. Look for labels that this release makes untrue:

```bash
grep -niE "unreleased|source builds?|coming soon|not yet|upcoming" README.md docs/*.html
```

5. Take the screenshot tour of the App Store build made above. It opens every
   main screen on made-up tasks and takes a little over a minute. The Mac must be
   unlocked, and the windows can come to the front:

```bash
python3 AppStorePreviews/screenshot_tour.py
```

   Look at each picture in `build/screenshot-tour/` for layout faults, cut-off text
   and old wording, in light and dark. Then compare every image in `docs/assets/`
   and `screenshots/` with it. List the UI changes since each image was made:

```bash
for image in docs/assets/task-*.png screenshots/*.png; do
  commit="$(git log -1 --format=%h -- "$image")"
  echo "== $image ($commit)"
  git log --no-merges --format='%h %s' "$commit..HEAD" -- TaskMenu/Views
done
```

   Retake an image if anything visible in it changed, as `docs/README.md`
   describes and never with a real account's tasks. Retake the whole set if they
   would no longer match each other.
6. Check that the links still work. Every line must start with 200:

```bash
grep -ohE 'https?://[^]"<>) ]+' README.md docs/*.html | sort -u | grep -v 'img.shields.io' |
  xargs -P 8 -I{} curl -sL -o /dev/null -m 20 -w '%{http_code} {}\n' '{}'
```

   Some sites refuse scripts; open those in a browser before calling them broken.
7. Show the user a short table: each changelog entry, where the docs mention it,
   and what you changed or why nothing was needed. Add the tour's
   `contact-sheet.png` and any new screenshots. Wait for approval.

### App Store preview images

Compare the UI with the version live on the App Store:

```bash
git diff --stat "v{live-version}" -- TaskMenu/Views TaskMenu/TaskMenuApp.swift AppStorePreviews
```

If the task list, task editor or Settings look different, or the headline copy
uses an old name for something, redo the images:

1. Update `SPECS` in `AppStorePreviews/generate_previews.py` so the copy matches
   the app, following the copy rules in `AppStorePreviews/README.md`.
2. Run both scripts. Capturing needs a Retina display and Screen Recording
   permission for the app that runs the commands, and it quits a running TaskMenu.

```bash
python3 AppStorePreviews/capture_sources.py
python3 AppStorePreviews/generate_previews.py
```

3. Look at every image, then show them to the user and wait for approval.

The images are gitignored. Only a copy change is committed, with the release.

## Step 6: Commit, Tag, and Push

Only reach this step after build and tests pass. Item 3 tests again, on the
commit itself.

1. Stage only release files:

```bash
git add project.yml CHANGELOG.md TaskMenu.xcodeproj AppStorePreviews/generate_previews.py \
  README.md docs screenshots TaskMenuTests/Fixtures
```

2. Commit:

```bash
git commit -m "Release v{version}"
```

3. Test that exact commit. Pushes to `main` don't run the checks on GitHub, so this
   run is what clears the release. `git status --short` must print nothing first:

```bash
git status --short
git rev-parse HEAD

python3 scripts/test_app_store_connect.py
python3 scripts/test_generate_appcast.py
./scripts/verify_update_signature.swift --self-test

xcodegen generate
xcodegen generate --spec project-direct.yml
for project in TaskMenu TaskMenuDirect; do
  xcodebuild test \
    -project "$project.xcodeproj" \
    -scheme TaskMenu \
    -configuration Debug \
    -destination "platform=macOS" \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_STYLE=Manual \
    DEVELOPMENT_TEAM="" || { echo "$project FAILED"; break; }
done
```

   Both projects must end in `** TEST SUCCEEDED **`, and `git status --short` must
   still print nothing. If anything fails, stop. A fix is a new commit, which needs
   this whole step again. Tell the user the commit and the test counts.

   To check on GitHub as well, push `main` without the tag, which also publishes
   the website, then run the same checks there. They can wait a long time for a
   Mac, and "The job was not acquired by Runner" means GitHub had none free:

```bash
gh workflow run ci.yml --ref main
gh run list --workflow ci.yml --commit "$(git rev-parse HEAD)"
```

4. Create an annotated tag:

```bash
git tag -a "v{version}" -m "TaskMenu v{version}"
```

5. Push main and the tag:

```bash
git push origin main "v{version}"
```

Never move, delete or reuse a tag that has been pushed. If a published release is
bad, fix it in a new patch version. If the workflow failed before publishing
anything, rerun it, or ask the user before touching the tag.

After pushing, tell the user that GitHub Actions will build the signed archive,
notarize the DMG, upload the checksum, and publish or update the GitHub release.
The workflow validates that the tag version matches `MARKETING_VERSION` and that
`CHANGELOG.md` contains a non-empty matching section. Do not call the release
complete until the website is live, Step 7 updates the Homebrew cask and publishes the in-app update, and Step 8
submits the App Store version, or until you have clearly told the user which of them is still pending.

### Check the published release and website

Once the release workflow finishes, check what users get. `cmp` must print
nothing. Cloudflare adds a script before `</body>`, which `sed` removes:

```bash
tmp="$(mktemp -d)"
gh release download "v{version}" --repo crazytan/TaskMenu --dir "$tmp"
(cd "$tmp" && shasum -a 256 -c ./*.sha256)
gh api repos/crazytan/TaskMenu/releases/latest --jq .tag_name   # v{version}

for page in index privacy support terms; do
  path="${page/index/}"
  curl -fsS "https://taskmenu.crazytan.dev/$path" | sed 's|<script>(function(){function c().*</script></body>|</body>|' > "$tmp/$page.html"
  git show "v{version}:docs/$page.html" | cmp - "$tmp/$page.html"
done
```

If a page differs, look at the Cloudflare Pages check on the release commit. Look
at the live homepage once as well, including its images.

## Step 7: Update Homebrew Cask

Only reach this step after the GitHub release has published the DMG and
`TaskMenu-{version}.dmg.sha256` assets. If the release workflow is still
running, check its status with `gh run list` or `gh run watch` and wait when the
user asked you to complete the release end to end.

1. Verify the GitHub release and checksum asset exist:

```bash
gh release view "v{version}" --repo crazytan/TaskMenu
curl -LfsS \
  "https://github.com/crazytan/TaskMenu/releases/download/v{version}/TaskMenu-{version}.dmg.sha256"
```

2. Update the cask in the Homebrew tap:

```bash
brew tap crazytan/tap
cd "$(brew --repository crazytan/tap)"

sha256="$(curl -LfsS "https://github.com/crazytan/TaskMenu/releases/download/v{version}/TaskMenu-{version}.dmg.sha256" | awk '{print $1}')"

perl -0pi -e 's/version "[^"]+"/version "{version}"/' Casks/taskmenu.rb
perl -0pi -e "s/sha256 \"[0-9a-f]+\"/sha256 \"${sha256}\"/" Casks/taskmenu.rb
```

3. Validate the updated cask:

```bash
brew audit --cask --strict crazytan/tap/taskmenu
brew livecheck --cask crazytan/tap/taskmenu
```

4. Commit and push only the cask change:

```bash
git add Casks/taskmenu.rb
git commit -m "Update TaskMenu to {version}"
git push
```

Report the Homebrew install command in the final release summary:

```bash
brew install --cask crazytan/tap/taskmenu
```

If this is the first release with Sparkle or the one after it, follow "The first
release with Sparkle" in `docs/RELEASING.md` for the cask changes.

### Publish the in-app update

Installed direct-download copies only see the release once it is in the update
feed. Run this on the user's Mac, which holds the update signing key, from
`main` with the release commit. macOS asks the user to allow `sign_update` to use
the key, so they have to be at the Mac; Allow, not Always Allow, keeps it asking.

```bash
scripts/stage_appcast.sh "{version}"
git diff docs/appcast.xml
```

The script signs the published DMG and changes only `docs/appcast.xml`. If it
fails, don't edit the feed by hand. Show the user the new item and ask for a yes:
pushing it offers the update to everyone at once. An earlier yes to the release
covers this only if it mentioned the in-app update.

```bash
git add docs/appcast.xml
git commit -m "Offer {version} as an in-app update"
git push origin main
```

Once Cloudflare Pages has deployed, this must report a match:

```bash
scripts/stage_appcast.sh --check-live
```

## Step 8: Update the Mac App Store

This runs on the user's Mac, which has the signing certificates and profiles, the
App Store Connect API key and the real `Config.xcconfig`. A problem here doesn't undo the DMG release:
report it and keep Step 7 going.

| Part | Who |
| --- | --- |
| Archive, check, preview images, What's New, description, review notes | Claude |
| Upload the build | Claude, after the user's yes, with the API key |
| Keychain prompts, certificates, profiles, agreements, sign-in | User |
| Fill in the version draft in App Store Connect, attach the build | Claude, with the API key |
| App Privacy answers, release timing | User |
| Submit for Review | User |

Never ask for an Apple password, sign-in code or API key. `scripts/app_store_connect.py`
reads the key from a config file on the release Mac that `--config` or
`APP_STORE_CONNECT_CONFIG` names; its location is private, so it isn't in this
repository. Never open, print or copy the key. The upload below uses the same config. If no config is set up, give the
user the text and images to fill in by hand. Never submit a version for review or
release one, through the API or a browser: that is always the user's step.

### Archive and check

1. Archive the tagged commit, so the App Store gets the same source as the DMG.
   `git status --short` must be empty and `git describe --exact-match` must print
   `v{version}`. If `main` has moved on, use a separate worktree of the tag with
   the user's `Config.xcconfig` copied in, and run `xcodegen generate` there.

```bash
xcodebuild archive \
  -project TaskMenu.xcodeproj \
  -scheme "TaskMenu (App Store)" \
  -configuration AppStore \
  -destination "generic/platform=macOS" \
  -archivePath build/TaskMenu-AppStore.xcarchive
```

2. Check the archive. Stop if any check fails:

```bash
APP=build/TaskMenu-AppStore.xcarchive/Products/Applications/TaskMenu.app

# Version, build number and commit are the release's, and the Google client ID is
# the real one from Config.xcconfig, not a placeholder.
for key in CFBundleShortVersionString CFBundleVersion GITCommitHash GOOGLE_CLIENT_ID; do
  plutil -extract "$key" raw "$APP/Contents/Info.plist"
done

# Must report pass: no Sparkle, no update settings, no Buy Me a Coffee link, StoreKit linked, and a widget
# with a CFBundleDisplayName, without which Apple refuses the upload.
scripts/verify_app.sh --channel appstore --app "$APP"
```

   Then run "Verifying the embedded widget extension in a signed build" from
   `docs/RELEASING.md` against this `APP`.

### Upload

3. Tell the user the version and build number and ask for a yes to upload. An
   uploaded build can't be deleted and its build number can't be used again. An
   earlier yes to the release covers this only if it mentioned the App Store.

   macOS can ask for the login password when `productbuild` signs the installer, so
   the user has to be at the Mac. If the in-app update isn't signed yet, sign it in
   the same sitting. An unanswered prompt times out; ask the user and try again.

```bash
(
  set -a; . "$APP_STORE_CONNECT_CONFIG"; set +a
  xcodebuild -exportArchive \
    -archivePath build/TaskMenu-AppStore.xcarchive \
    -exportOptionsPlist scripts/AppStoreExportOptions.plist \
    -exportPath build/app-store-export \
    -allowProvisioningUpdates \
    -authenticationKeyPath "$APP_STORE_CONNECT_KEY_PATH" \
    -authenticationKeyID "$APP_STORE_CONNECT_KEY_ID" \
    -authenticationKeyIssuerID "$APP_STORE_CONNECT_ISSUER_ID"
)
```

   The options file signs manually, with the certificates and the two App Store
   profiles it names. Don't switch it to automatic: the API key isn't allowed to use
   cloud signing, and it fails with "Cloud signing permission error". If a
   certificate or profile is missing or expired, stop and follow "Mac App Store
   signing" in `docs/RELEASING.md`. If it fails on the build number, see "Uploading
   another build" below.

### Fill in and submit

If `docs/RELEASING.md` still has a section "The first release with tips", follow it
too. It has a sandbox purchase to do before the upload, which needs the user, and the
three tips must go into the same submission as the version.

The draft can be filled in before the build is uploaded.

4. Put the approved files in one folder, such as `scratch/app-store/{version}/`:
   `whats-new.txt`, `description.txt`, `review-notes.txt` and the three `2880x1800`
   PNGs from `AppStorePreviews/`. Start the description and review notes from the
   live ones, which `backup` saves:

```bash
python3 scripts/app_store_connect.py status
python3 scripts/app_store_connect.py backup --out scratch/app-store/backups
```

   - Update the description if it uses old names or misses a major feature.
   - Keep the parts of the review notes that are still true, and correct the rest:
     how to use "Explore the Demo" without a Google account, why there is no demo
     account, the guideline 4.8 argument, and how to quit.
   - Show the user any wording they haven't approved yet.
5. See what would change, then apply it. `--apply` saves a backup, creates the
   version if needed, replaces the text and screenshots, and reads them back. It
   stops if another version is in progress; ask the user then.

```bash
python3 scripts/app_store_connect.py fill --version {version} --from scratch/app-store/{version}
python3 scripts/app_store_connect.py fill --version {version} --from scratch/app-store/{version} --apply
```

6. Apple takes a few minutes or more to process an uploaded build. Then attach it:

```bash
python3 scripts/app_store_connect.py attach-build --version {version} --build {build} --apply
```

7. Ask the user to open TaskMenu in
   [App Store Connect](https://appstoreconnect.apple.com/apps/6763780237), look
   through the draft, check how it is released after approval, then click Add for
   Review and Submit for Review. Tell them if the release changed what data the app
   handles, since the App Privacy answers then need updating too.
8. Report the App Store version as submitted, not released. It is live when the
   Step 1 lookup shows `{version}`.

### If App Review rejects it

Read the rejection with the user first. A problem with text or images needs no new
build: fix it and resubmit. A problem in the app normally needs a new patch
release, so the App Store and DMG versions stay in step.

### Uploading another build

To upload the same version again, or a tag whose build number isn't higher than
the last App Store upload (v1.6.0 to v1.8.0 are all build 1), archive with
`CURRENT_PROJECT_VERSION={next number}` added to the command. Afterwards commit
that number to `project.yml` on `main`, so the next release counts on from it.

## Manual Dispatch Alternative

If the user explicitly wants a manual workflow dispatch instead of pushing a tag,
ensure `project.yml` and `CHANGELOG.md` already match the version, then use the
GitHub Actions `Release` workflow with the version input without the leading `v`.
After the workflow publishes the release assets, still complete Steps 7 and 8.
