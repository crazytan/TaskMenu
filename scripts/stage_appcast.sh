#!/usr/bin/env bash
# Sign a published release for in-app updates and add it to docs/appcast.xml.
#
#   scripts/stage_appcast.sh <x.y.z>
#   scripts/stage_appcast.sh --check-live
#
# Run on the release Mac after the GitHub release is public, from a checkout of
# current main. Downloads the published DMG, so what gets signed is what users
# download. The private key is read from the login keychain by Sparkle's
# sign_update and is never printed. Nothing is published here: committing and
# pushing docs/appcast.xml does that. --check-live then compares the live feed.
set -euo pipefail

feed_url="https://taskmenu.crazytan.dev/appcast.xml"
key_account="${SPARKLE_KEY_ACCOUNT:-TaskMenu}"
cd "$(dirname "${BASH_SOURCE[0]}")/.."

if [[ "${1:-}" == --check-live ]]; then
  # The site answers unknown paths with the home page and status 200, so only
  # the exact bytes count.
  live="$(mktemp)"
  trap 'rm -f "$live"' EXIT
  curl -fsS "$feed_url" -o "$live"
  cmp "$live" docs/appcast.xml && echo "live feed: matches docs/appcast.xml"
  exit
fi

version="${1:-}"
if [[ $# -ne 1 || ! "$version" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]]; then
  echo "usage: $0 <x.y.z> | --check-live" >&2
  exit 64
fi
if [[ -n "$(git status --porcelain -- docs/appcast.xml)" ]]; then
  echo "docs/appcast.xml has uncommitted changes; commit or discard them first." >&2
  exit 65
fi

work="$(mktemp -d)"
mount="$work/mount"
cleanup() {
  hdiutil detach -quiet "$mount" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

name="TaskMenu-$version.dmg"
release="https://github.com/crazytan/TaskMenu/releases/download/v$version"
curl -fLsS "$release/$name" -o "$work/$name"
curl -fLsS "$release/$name.sha256" -o "$work/$name.sha256"
(cd "$work" && shasum -a 256 -c "$name.sha256")

mkdir "$mount"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$work/$name"
app="$mount/TaskMenu.app"
scripts/verify_app.sh --channel direct --app "$app"
xcrun stapler validate -q "$work/$name"

info() { plutil -extract "$1" raw "$app/Contents/Info.plist"; }
if [[ "$(info CFBundleShortVersionString)" != "$version" || "$(info SUFeedURL)" != "$feed_url" ]]; then
  echo "The DMG holds version $(info CFBundleShortVersionString) with feed $(info SUFeedURL)." >&2
  exit 65
fi

# sign_update ships with the Sparkle version that project-direct.yml pins.
xcodegen generate --quiet --spec project-direct.yml
tools="$PWD/build/sparkle-tools"
xcodebuild -resolvePackageDependencies -project TaskMenuDirect.xcodeproj -scheme TaskMenu \
  -clonedSourcePackagesDirPath "$tools" > /dev/null
"$tools/artifacts/sparkle/Sparkle/bin/sign_update" --account "$key_account" "$work/$name" > "$work/signature.txt"
scripts/verify_update_signature.swift "$app" "$work/$name" "$work/signature.txt"

scripts/extract_changelog.sh "$version" > "$work/notes.md"
python3 scripts/generate_appcast.py \
  --feed docs/appcast.xml \
  --version "$version" \
  --build "$(info CFBundleVersion)" \
  --minimum-system "$(info LSMinimumSystemVersion)" \
  --notes "$work/notes.md" \
  --signature "$work/signature.txt" \
  --dmg "$work/$name"

echo "Added $version to docs/appcast.xml. Commit and push it to publish the update."
