# Releasing TaskMenu

TaskMenu releases are published from GitHub Actions when a `vX.Y.Z` tag is pushed. The release workflow builds a signed archive, packages it into a DMG, notarizes the DMG with Apple, and uploads the DMG plus a SHA-256 checksum to the GitHub release.

Copies installed from the DMG or Homebrew update themselves with Sparkle; see "In-app updates".

Homebrew cask distribution is maintained in the public [`crazytan/homebrew-tap`](https://github.com/crazytan/homebrew-tap) repository.

TaskMenu ships an embedded macOS WidgetKit app extension, `TaskMenuWidget.appex`, nested inside `TaskMenu.app/Contents/PlugIns/`. The app and the extension are separately signed, sandboxed, and hardened-runtime, and are embedded by a build-time dependency in `project.yml` (`TaskMenu` target: `dependencies: [target: TaskMenuWidget, embed: true, codeSign: true]`). **Read "One-time Apple Developer portal setup" below before attempting any signed build** — it is a hard prerequisite that did not exist before this feature.

## One-time Apple Developer portal setup (required before any signed build)

The widget's App Group and shared Keychain access group entitlements make a provisioning profile mandatory. **Until the identifiers below are registered in the Apple Developer account, every signed build fails** — a local signed Debug build, the Developer ID `Release` archive, and the `AppStore` archive alike — with:

```text
No profiles for 'dev.crazytan.TaskMenu' were found
```

This is a one-time portal action **only the Apple Developer account owner can perform** (Certificates, Identifiers & Profiles at [developer.apple.com/account/resources](https://developer.apple.com/account/resources/identifiers/list)). No agent, script, or CI job in this repository registers portal identifiers, and only the App Store upload runs `xcodebuild -allowProvisioningUpdates`, with manual signing; see `scratch/issue-11-desktop-widget/OWNER-ACTIONS.md` for the full handoff. Register, in this order:

1. **App Group**: `group.dev.crazytan.TaskMenu.shared` (Identifiers → App Groups).
2. **App ID** `dev.crazytan.TaskMenu` (the main app): enable **App Groups** (assign the group above) and **Keychain Sharing**.
3. **App ID** `dev.crazytan.TaskMenu.Widget` (the widget extension): enable the same two capabilities, assigned to the same App Group.
4. Regenerate/download provisioning profiles for **both** distribution paths once the App IDs carry the new capabilities — the Developer ID profile (the `Release` configuration / DMG path below) and the Mac App Store profile (the `AppStore` configuration / Xcode Organizer path). Xcode regenerates automatic-signing profiles once the portal side is done; a manually managed profile needs a fresh download.

The entitlement/runtime string is **not** the same as the portal registration string, by design — macOS requires the team prefix on App Group identifiers, so `project.yml` builds the runtime value as `$(DEVELOPMENT_TEAM).group.dev.crazytan.TaskMenu.shared` (the portal registration itself stays unprefixed: `group.dev.crazytan.TaskMenu.shared`). The shared Keychain access group is `$(DEVELOPMENT_TEAM).dev.crazytan.TaskMenu.shared`. Both expand through `$(DEVELOPMENT_TEAM)` (the team ID, e.g. `V82M9YX8BR` — see `APPLE_TEAM_ID` below), never `$(AppIdentifierPrefix)`/`$(TeamIdentifierPrefix)`, which only expand once a provisioning profile is already present — using them here would leak a literal unexpanded `$(...)` into the entitlement on exactly the builds that need it to resolve.

An **unsigned** build — `CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=""`, the invocation CI uses — is unaffected by any of this: it still compiles, links, and embeds `TaskMenuWidget.appex` without a provisioning profile. Runtime code (`SharedConstants.appGroupIdentifier` / `.keychainAccessGroup`) treats an empty/unexpanded value as absent and degrades gracefully (no shared container, no shared Keychain group) rather than crashing, which is what makes CI's unsigned build meaningful despite never resolving real identifiers.

### Verifying the embedded widget extension in a signed build

Confirm these on every release archive, not only when widget code itself changes — a signing or `project.yml` regression can silently drop the embed step without failing an unsigned CI build:

```bash
# The exported app for the DMG, or the app inside an App Store archive.
APP="build/export/TaskMenu.app"

# 1. The extension exists inside the archived app.
test -d "$APP/Contents/PlugIns/TaskMenuWidget.appex" && echo "widget appex present"

# 2. Both binaries carry the App Group and Keychain Sharing entitlements.
codesign -d --entitlements :- "$APP"
codesign -d --entitlements :- "$APP/Contents/PlugIns/TaskMenuWidget.appex"

# 3. Deep, strict signature verification across the whole nested bundle,
#    including the embedded extension.
codesign --verify --deep --strict --verbose=2 "$APP"
```

`scripts/make_dmg.sh` already runs step 3 before packaging the DMG, so a broken or unsigned nested extension fails the release job outright. The release workflow also runs `scripts/verify_app.sh`, which covers all three steps and the update settings, because `codesign --verify` alone only validates whatever it finds inside the bundle — it does not assert that `TaskMenuWidget.appex` exists at all, so a silently-broken embed step would otherwise pass unnoticed.

## One-time GitHub setup

Add these repository secrets in GitHub under **Settings -> Secrets and variables -> Actions -> Secrets**:

| Secret | Value |
| --- | --- |
| `BUILD_CERTIFICATE_BASE64` | Base64-encoded `.p12` export of your Developer ID Application certificate |
| `BUILD_CERTIFICATE_PASSWORD` | Password used when exporting the `.p12` file |
| `DEVELOPER_ID_APP_PROFILE_BASE64` | Base64-encoded Developer ID profile for `dev.crazytan.TaskMenu` |
| `DEVELOPER_ID_WIDGET_PROFILE_BASE64` | Base64-encoded Developer ID profile for `dev.crazytan.TaskMenu.Widget` |
| `APP_STORE_CONNECT_API_KEY_BASE64` | Base64-encoded App Store Connect API private key (`.p8`) |
| `GOOGLE_CLIENT_ID` | Google OAuth client ID used by release builds |
| `APP_STORE_CONNECT_KEY_ID` | App Store Connect API key ID |
| `APP_STORE_CONNECT_ISSUER_ID` | App Store Connect issuer ID |

Add these repository variables under **Settings -> Secrets and variables -> Actions -> Variables**:

| Variable | Value |
| --- | --- |
| `GOOGLE_REDIRECT_SCHEME` | Google OAuth redirect scheme, for example `com.googleusercontent.apps.<client-id-prefix>` |
| `APPLE_TEAM_ID` | Apple Developer Team ID, for example `V82M9YX8BR` |

The release workflow also accepts `GOOGLE_REDIRECT_SCHEME` and `APPLE_TEAM_ID` as secrets for compatibility, but variables are preferred when the values are not sensitive.

TaskMenu uses a native OAuth client with PKCE, so release builds do not embed a Google client secret.

## Export the signing certificate

1. Open **Keychain Access** on the Mac that has your Developer ID certificate.
2. Find **Developer ID Application: Your Name (TEAMID)**.
3. Expand the certificate row and make sure the private key is included.
4. Select the certificate and private key together, then choose **File -> Export Items...**.
5. Save as `DeveloperIDApplication.p12` and set a strong export password.
6. Copy the base64 form into the GitHub secret:

```bash
base64 -i DeveloperIDApplication.p12 | tr -d '\n' | pbcopy
```

Paste the clipboard into `BUILD_CERTIFICATE_BASE64`. Put the export password in `BUILD_CERTIFICATE_PASSWORD`.

### Replacing a Developer ID certificate

Use a **G2 Sub-CA** Developer ID Application certificate. Certificates from the previous Sub-CA stop working on February 1, 2027. Replace both `BUILD_CERTIFICATE_BASE64` and `BUILD_CERTIFICATE_PASSWORD` together, using a `.p12` that contains the new certificate and its matching private key.

After replacing the certificate, create Developer ID profiles for both the app and widget that authorize the new certificate and retain their App Group and Keychain Sharing capabilities. Update `DEVELOPER_ID_APP_PROFILE_BASE64` and `DEVELOPER_ID_WIDGET_PROFILE_BASE64` with their base64-encoded `.provisionprofile` files. The release workflow validates and installs these profiles, then selects each target's profile separately during manual signing.

Run the **Check signing certificate** workflow with the new certificate's 40-character SHA-1 fingerprint. It checks the actual GitHub secrets, G2 issuer, at least 30 days of validity, private-key access, profile authorization, and timestamped signing. It also archives the real app and widget and verifies both signatures without publishing a release. Existing notarized, securely timestamped DMGs do not need to be replaced for this authority transition.

## Create the App Store Connect API key

Create an App Store Connect API key in **App Store Connect -> Users and Access -> Integrations -> App Store Connect API**. A key with Developer access is enough for notarization.

Download the `.p8` key once, then copy the base64 form into `APP_STORE_CONNECT_API_KEY_BASE64`:

```bash
base64 -i AuthKey_XXXXXXXXXX.p8 | tr -d '\n' | pbcopy
```

Store the key ID in `APP_STORE_CONNECT_KEY_ID` and the issuer ID in `APP_STORE_CONNECT_ISSUER_ID`.

## Notarization troubleshooting

If Apple rejects the submission (status `Invalid`), the release job prints the full notarization log from `notarytool log` before failing. The per-file issues in that log are the place to start.

If the release job fails with:

```text
HTTP status code: 401. Unauthenticated.
```

then Apple rejected the App Store Connect API credentials. Check these values first:

- `APP_STORE_CONNECT_API_KEY_BASE64` must be the base64 text of the downloaded `.p8` private key file, not the JSON key metadata.
- `APP_STORE_CONNECT_KEY_ID` must match the key ID shown for that same `.p8` file.
- `APP_STORE_CONNECT_ISSUER_ID` must be the issuer ID from App Store Connect API access.
- The API key must be active, team-scoped, and have at least Developer access.

You can validate the same credentials locally before pushing a tag:

```bash
xcrun notarytool history \
  --key "$HOME/private_keys/AuthKey_XXXXXXXXXX.p8" \
  --key-id "XXXXXXXXXX" \
  --issuer "00000000-0000-0000-0000-000000000000"
```

## Release checklist

1. Move changelog entries from `Unreleased` to a version heading:

```markdown
## vX.Y.Z (YYYY-MM-DD)
```

2. Update `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`. Raise the build number on every release and never reset it: App Store Connect requires a Mac app's build number to [keep increasing across versions](https://developer.apple.com/documentation/xcode/setting-the-next-build-number-for-xcode-cloud-builds). Version 1.5.0 went up to build 3, so the first release after 1.8.0 must use 4 or higher.
3. Regenerate the project if you want the checked-in `.xcodeproj` to reflect the new version:

```bash
xcodegen generate
```

4. Run tests:

```bash
xcodebuild test -project TaskMenu.xcodeproj -scheme TaskMenu \
  -configuration Debug \
  -destination "platform=macOS"
```

5. Check `README.md`, the website and the screenshots against everything that changed since the last release, and against the app itself. The `release` skill has the steps, starting with `python3 AppStorePreviews/screenshot_tour.py`, which photographs every main screen on made-up tasks. The website publishes as soon as `docs/` reaches `main`, so keep text and images about unreleased features on a branch until now.
6. Commit, then run the full tests of both projects on that exact commit, with nothing uncommitted. Pushes to `main` don't run the checks on GitHub, so this run is what clears the release:

```bash
xcodegen generate
xcodegen generate --spec project-direct.yml
xcodebuild test -project TaskMenu.xcodeproj -scheme TaskMenu \
  -configuration Debug -destination "platform=macOS"
xcodebuild test -project TaskMenuDirect.xcodeproj -scheme TaskMenu \
  -configuration Debug -destination "platform=macOS"
```

To run the checks on GitHub too, push `main` and then use `gh workflow run ci.yml --ref main`. Pushing `main` publishes the website.

7. Push `main`, then create and push the release tag. Never move or reuse a pushed tag; fix a bad release with a new patch version:

```bash
git tag -a vX.Y.Z -m "TaskMenu vX.Y.Z"
git push origin main vX.Y.Z
```

The release workflow validates that the tag version matches `MARKETING_VERSION` and that `CHANGELOG.md` has a matching section before it publishes anything.

8. After the GitHub release publishes, check its checksum and that the live website matches the tag, then update the Homebrew cask in `crazytan/homebrew-tap`:

```bash
brew tap crazytan/tap
cd "$(brew --repository crazytan/tap)"

version="${VERSION:-$(gh release view --repo crazytan/TaskMenu --json tagName --jq '.tagName | sub("^v"; "")')}"
sha256="$(curl -LfsS "https://github.com/crazytan/TaskMenu/releases/download/v${version}/TaskMenu-${version}.dmg.sha256" | awk '{print $1}')"

perl -0pi -e "s/version \"[^\"]+\"/version \"${version}\"/" Casks/taskmenu.rb
perl -0pi -e "s/sha256 \"[0-9a-f]+\"/sha256 \"${sha256}\"/" Casks/taskmenu.rb

brew audit --cask --strict crazytan/tap/taskmenu
brew livecheck --cask crazytan/tap/taskmenu

git add Casks/taskmenu.rb
git commit -m "Update TaskMenu to ${version}"
git push
```

9. Publish the in-app update; see "Publishing an update" below.
10. Bring the Mac App Store up to the same version. See "Mac App Store builds" below; the `release` skill has the full steps, including the preview images and What's New text.

## In-app updates

The direct download updates itself with [Sparkle](https://sparkle-project.org), set up the way KeeForge does it. `project-direct.yml` adds Sparkle, its settings and `TaskMenuDirect.entitlements` to `project.yml` and generates `TaskMenuDirect.xcodeproj`, which the release workflow builds.

- **Feed:** <https://taskmenu.crazytan.dev/appcast.xml>, which is `docs/appcast.xml`. Cloudflare Pages publishes it when it reaches `main`. Each item points at the DMG on the GitHub release and carries that version's `CHANGELOG.md` section.
- **Signing:** each DMG gets an EdDSA signature that installed copies check against the public key built into them, on top of Apple's Developer ID signature. The private key lives in the release Mac's login keychain. It is never in the repository or in GitHub Actions.
- **Order:** the app compares build numbers (`CFBundleVersion`), so a release whose number did not go up is never offered.
- **Sandbox:** Sparkle installs through the Installer service inside its framework, which needs `SUEnableInstallerLauncherService` and the `-spks` and `-spki` mach-lookup names. If either is missing, an update downloads and verifies, then hangs. `scripts/verify_app.sh` checks both.

### Signing key

The key was created on 2026-12-28 with Sparkle's `generate_keys --account TaskMenu`. Its public half is `SPARKLE_PUBLIC_ED_KEY` in `project-direct.yml`. The private half is in the release Mac's login keychain as "Private key for signing Sparkle updates", account `TaskMenu`. Don't generate another one or change the public key: installed copies accept only updates signed with this one.

Keep a copy of the private key in a password manager. If it is lost, installed copies can only be moved to a new key by a release signed with the same Developer ID certificate. To get the tools, then export the key:

```bash
xcodegen generate --spec project-direct.yml
xcodebuild -resolvePackageDependencies -project TaskMenuDirect.xcodeproj -scheme TaskMenu \
  -clonedSourcePackagesDirPath build/sparkle-tools
build/sparkle-tools/artifacts/sparkle/Sparkle/bin/generate_keys --account TaskMenu -x ~/taskmenu-sparkle-key.txt
```

Save the contents of that file in the password manager, then delete it. The Desktop and Documents folders may sync to iCloud, so export elsewhere. To restore the key on another Mac, run `generate_keys --account TaskMenu -f <file>`.

### Publishing an update

Do this on the release Mac once the GitHub release is public, from an up-to-date `main`:

```bash
scripts/stage_appcast.sh X.Y.Z
git diff docs/appcast.xml
git add docs/appcast.xml
git commit -m "Offer X.Y.Z as an in-app update"
git push origin main
```

The script downloads the published DMG, checks its checksum, contents and notarization, signs it, checks the signature against the key in the app, and adds it to the feed. The push is what offers the update to users. After Pages has deployed, check that the live feed is the one you pushed:

```bash
scripts/stage_appcast.sh --check-live
```

To withdraw a bad update, remove its item from `docs/appcast.xml` and push. Copies that already updated need a higher version.

### The first release with Sparkle

Version 1.8.0 and earlier can't install updates. They check GitHub for the latest release and offer a Download button that opens the release page, so people on them install this one release by hand, and Sparkle takes over from there. Publish it as a normal, non-prerelease GitHub release with an `x.y.z` tag, or those copies won't notice it. Say in its notes that later updates install themselves.

The privacy policy and the README describe the released app, so they still say that only GitHub is asked about updates. With this release, change them to say that the direct download checks <https://taskmenu.crazytan.dev> once a day, downloads updates from GitHub, and sends no account or task data with either.

Homebrew skips casks marked `auto_updates` in a plain `brew upgrade`, so change the cask in two steps:

1. For the first release with Sparkle, change only `version` and `sha256`, so that `brew upgrade` still brings everyone to it.
2. With the release after that, add `auto_updates true` and read versions from the feed:

```ruby
  livecheck do
    url "https://taskmenu.crazytan.dev/appcast.xml"
    strategy :sparkle, &:short_version
  end

  auto_updates true
```

### Rehearsing an update

Do this after changing the feed, key, entitlements or Sparkle version. On a Mac that doesn't use TaskMenu, build two signed versions with different `CURRENT_PROJECT_VERSION` values, serve a feed for the newer one on `localhost`, and start the older one with it:

```bash
open -n TaskMenu.app --args -SUFeedURL http://localhost:8123/appcast.xml -SUAutomaticallyUpdate YES
```

Quitting the app installs the update. Repeat with a DMG that doesn't match its signature; the old version must stay.

## Manual workflow dispatch

You can also run **Release** manually from GitHub Actions. Enter the version without the leading `v` and choose whether the GitHub release should be marked as a prerelease. The workflow still expects `project.yml` and `CHANGELOG.md` to match that version.

Two guards apply to manual runs:

- If the tag `vX.Y.Z` already exists, the workflow must be dispatched from that tag (or a ref pointing at the same commit); it fails if the checked-out commit differs from the tagged commit. If the tag does not exist yet, publishing creates it at the dispatched commit.
- Release assets are immutable: if the release already has a DMG or checksum with the same name, the upload fails instead of replacing it. Delete the bad asset (or the release) manually first if you really need to republish.

## Local DMG packaging

Archive `TaskMenuDirect.xcodeproj`, export the app with `scripts/export_direct_app.sh`, then package it:

```bash
VERSION="X.Y.Z"
SIGNING_IDENTITY="Developer ID Application" \
APP_STORE_CONNECT_KEY_ID="XXXXXXXXXX" \
APP_STORE_CONNECT_ISSUER_ID="00000000-0000-0000-0000-000000000000" \
APP_STORE_CONNECT_KEY_PATH="$HOME/private_keys/AuthKey_XXXXXXXXXX.p8" \
./scripts/make_dmg.sh \
  --app build/export/TaskMenu.app \
  --version "$VERSION" \
  --output-dir build/artifacts
```

When the `APP_STORE_CONNECT_*` variables are set, the script notarizes the DMG, staples it, and runs a Gatekeeper assessment (`spctl --assess`) that must pass. Without them it skips notarization and prints `skipping Gatekeeper assessment (no notarization credentials)`; such a DMG is fine for local testing but is not distributable.

## Mac App Store builds

The Mac App Store gets a different binary from the DMG. Two App Review guidelines require it:

- **2.4.5(vii)** - the Mac App Store delivers its own updates, so the app must not ship a second update path. `TaskMenu.xcodeproj` does not link Sparkle, and all update code is behind `DIRECT_DOWNLOAD_BUILD`, which only `project-direct.yml` defines.
- **3.1.1** - tips must go through In-App Purchase, so the Support window sells three consumable tips instead of linking to Buy Me a Coffee. See "Tips" below.

The Buy Me a Coffee link is behind `DIRECT_DOWNLOAD_BUILD` too, and the StoreKit code is compiled out of the direct download. XcodeGen links a package for every configuration of a target, so updates need a second project instead: always archive for the App Store from `TaskMenu.xcodeproj`. Building the `AppStore` configuration from `TaskMenuDirect.xcodeproj` is a compile error. `TaskMenuWidget` compiles unconditionally in all three configurations (`Debug`, `Release`, `AppStore`) and is unaffected by `APP_STORE_BUILD` — the widget ships to Mac App Store users exactly as it does in the DMG.

Archive with the dedicated scheme:

```bash
xcodebuild archive -project TaskMenu.xcodeproj -scheme "TaskMenu (App Store)" -configuration AppStore -destination "platform=macOS" -archivePath build/TaskMenu-AppStore.xcarchive
```

Then upload the archive. `APP_STORE_CONNECT_CONFIG` names the API key config described under "Filling in the App Store version" below:

```bash
(
  set -a; . "$APP_STORE_CONNECT_CONFIG"; set +a
  xcodebuild -exportArchive -archivePath build/TaskMenu-AppStore.xcarchive \
    -exportOptionsPlist scripts/AppStoreExportOptions.plist -exportPath build/app-store-export \
    -allowProvisioningUpdates -authenticationKeyPath "$APP_STORE_CONNECT_KEY_PATH" \
    -authenticationKeyID "$APP_STORE_CONNECT_KEY_ID" -authenticationKeyIssuerID "$APP_STORE_CONNECT_ISSUER_ID"
)
```

This command uploads the build straight away, and an uploaded build number can't be used again. Before uploading, run the "Verifying the embedded widget extension" checks above against this archive's `.app` too.

### Mac App Store signing

`scripts/AppStoreExportOptions.plist` signs manually with what is installed on the release Mac:

- the **Apple Distribution** certificate, for the app and widget
- the **3rd Party Mac Developer Installer** certificate, for the package
- the Mac App Store profiles **TaskMenu Mac App Store 2026-09-27** and **TaskMenu Widget Mac App Store 2026-09-27**, which carry the App Group and Keychain Sharing capabilities and expire on 2027-04-16

Automatic signing doesn't work here: the API key isn't allowed to use cloud signing, and the export fails with "Cloud signing permission error". After renewing a profile, install it and update its name in the options file.

Someone has to be at the Mac during a release, because macOS can ask for the login password when `productbuild` signs the App Store package, and asks again when `sign_update` signs the in-app update.

Apple refuses an upload whose widget has no `CFBundleDisplayName`, so `scripts/verify_app.sh` checks for it.

To confirm the gating held before uploading, check the archived app. It must report `pass`:

```bash
scripts/verify_app.sh --channel appstore --app build/TaskMenu-AppStore.xcarchive/Products/Applications/TaskMenu.app
```

### Tips

No released version sells tips yet. From the first release after 1.9.0, the Mac App Store version sells three consumable tips. They unlock nothing.

| Name | Product id | US price |
| --- | --- | --- |
| Small Tip | `dev.crazytan.TaskMenu.tip.small` | $2.99 |
| Nice Tip | `dev.crazytan.TaskMenu.tip.nice` | $4.99 |
| Big Tip | `dev.crazytan.TaskMenu.tip.big` | $9.99 |

They were created in App Store Connect on 2026-12-28, with review notes and a review image, and are waiting to be submitted. A product id can never be used again, even after its tip is deleted. The ids also appear in `StoreKitTipSeller.swift` and `TaskMenuTests/Fixtures/Tips.storekit`.

The App Privacy answers don't change: Apple handles the purchase, and TaskMenu sends nothing about it to the developer.

#### The first release with tips

Do these once, for the first release after 1.9.0. Remove this section afterwards, and the line above that says no released version sells tips.

1. **Website and README:** rebase the `support-window-site` branch onto `main` and merge it as part of the release, not before, because `docs/` publishes as soon as it reaches `main`. It holds the text about tips for the privacy page, support page and README. Update both pages' "Last updated" dates, then delete the branch.
2. **Agreement:** the account holder checks that Paid Apps is active under [Business](https://appstoreconnect.apple.com/business). Without it, no tips load, in the sandbox either.
3. **Sandbox purchase:** before uploading, buy one tip from Apple's test servers. No money is charged.
   - The account holder creates a Sandbox Apple Account once, in App Store Connect under Users and Access > Sandbox, with an email address that isn't an Apple Account yet. They type its password themselves; never ask for it.
   - Quit the installed TaskMenu. Build the `TaskMenu (App Store)` scheme with development signing and open that app normally. `--testing-window` uses made-up tips, and a StoreKit configuration in the scheme would replace Apple's servers.
   - Choose Support TaskMenu… in the "…" menu. The three tips must load with prices. The account holder buys one and signs in with the sandbox account when macOS asks. The window must say thank you.
   - Cancel another purchase and check that the window goes back to the three tips. Then sign the sandbox account out in App Store > Settings.
4. **Submission:** Apple reviews an app's first consumable only [together with a new app version](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-in-app-purchase/). Add all three tips and the version to the same draft submission before clicking Submit for Review. Otherwise the new version ships with a Support window that can't load any tips.
5. **Review notes:** say where the tips are: the "…" menu > Support TaskMenu…, also in the demo.

### Filling in the App Store version

`scripts/app_store_connect.py` fills in the version draft with the App Store Connect API: What's New, description, review notes, screenshots and the build. It shows what it would change until you add `--apply`, saves what was there first, and never submits for review; do that yourself in App Store Connect.

It needs `PyJWT` (`python3 -m pip install 'pyjwt[crypto]'`) and an API key with App Manager access. Point `--config` or `APP_STORE_CONNECT_CONFIG` at a file outside the repository that sets `APP_STORE_CONNECT_KEY_ID`, `APP_STORE_CONNECT_ISSUER_ID` and `APP_STORE_CONNECT_KEY_PATH`.

```bash
python3 scripts/app_store_connect.py status
python3 scripts/app_store_connect.py fill --version X.Y.Z --from scratch/app-store/X.Y.Z
python3 scripts/app_store_connect.py attach-build --version X.Y.Z --build N
```
