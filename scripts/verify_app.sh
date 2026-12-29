#!/usr/bin/env bash
# Check what a signed TaskMenu.app contains, for the channel it will ship on.
#
#   verify_app.sh --channel direct|appstore --app <TaskMenu.app>
#
# Source conditions cannot prove what landed in a built app. The direct build
# must carry everything an update needs, because a missing piece only shows when
# users cannot install the next version. The App Store build must carry none of
# it (App Review guideline 2.4.5(vii)). Reads no secrets and changes nothing.
set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }

channel=""
app=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --channel) channel="${2:-}"; shift 2 ;;
    --app) app="${2:-}"; shift 2 ;;
    *) die "unknown argument: $1" ;;
  esac
done
[[ "$channel" == direct || "$channel" == appstore ]] || die "--channel must be direct or appstore"
[[ -d "$app/Contents" ]] || die "--app must name an existing app bundle"

plist="$app/Contents/Info.plist"
info() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist" 2>/dev/null || true; }
# Output is captured before each grep: with pipefail, `grep -q` closing the
# pipe early would otherwise count as a failure.
entitlements() { codesign -d --entitlements - --xml "$1" 2>/dev/null | plutil -convert xml1 -o - -; }
team() { codesign -dvv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }

bundle_id="$(info CFBundleIdentifier)"
executable="$app/Contents/MacOS/$(info CFBundleExecutable)"
widget="$app/Contents/PlugIns/TaskMenuWidget.appex"
framework="$app/Contents/Frameworks/Sparkle.framework"

codesign --verify --deep --strict "$app" || die "the app signature is invalid"
app_team="$(team "$app")"
[[ -n "$app_team" && "$app_team" != "not set" ]] || die "the app is not signed by a team"
[[ -d "$widget" ]] || die "TaskMenuWidget.appex is missing"

for bundle in "$app" "$widget"; do
  granted="$(entitlements "$bundle")"
  for key in com.apple.security.app-sandbox com.apple.security.application-groups keychain-access-groups; do
    grep -q "$key" <<<"$granted" || die "$(basename "$bundle") lacks the entitlement $key"
  done
  ! grep -Eq 'com\.apple\.security\.cs\.|get-task-allow' <<<"$granted" \
    || die "$(basename "$bundle") has a debugging or code-signing exception"
done

app_entitlements="$(entitlements "$app")"
linked="$(otool -L "$executable")"
sparkle_files="$(find "$app/Contents" -iname '*sparkle*' -o -name Autoupdate -o -name Updater.app -o -name Installer.xpc)"

if [[ "$channel" == appstore ]]; then
  # App Store Connect refuses an upload whose widget has no display name.
  plutil -extract CFBundleDisplayName raw "$app/Contents/PlugIns/TaskMenuWidget.appex/Contents/Info.plist" >/dev/null 2>&1 ||
    die "the widget has no CFBundleDisplayName"
  [[ -z "$sparkle_files" ]] || die "Sparkle is in the App Store build"
  ! grep -qi sparkle <<<"$linked" || die "the App Store build links Sparkle"
  for key in SUFeedURL SUPublicEDKey SUEnableInstallerLauncherService SUEnableAutomaticChecks; do
    [[ -z "$(info "$key")" ]] || die "the App Store build sets $key"
  done
  ! grep -q temporary-exception <<<"$app_entitlements" \
    || die "the App Store build has a temporary-exception entitlement"
  text="$(strings -a "$executable")"
  ! grep -Eq 'SPUStandardUpdater|appcast\.xml|api\.github\.com|buymeacoffee|Automatically check for updates' <<<"$text" \
    || die "the App Store build contains update code or the Buy Me a Coffee link"
  grep -q StoreKit.framework <<<"$linked" || die "the App Store build does not link StoreKit, so it can't sell tips"
else
  grep -q Sparkle.framework <<<"$linked" || die "the app does not link Sparkle"
  ! grep -q StoreKit.framework <<<"$linked" || die "the direct download links StoreKit"
  [[ "$(info SUFeedURL)" == https://* ]] || die "SUFeedURL is not an https URL"
  key_length="$(info SUPublicEDKey | base64 -D 2>/dev/null | wc -c | tr -d ' ')" || key_length=0
  [[ "$key_length" == 32 ]] \
    || die "SUPublicEDKey is missing or malformed; set SPARKLE_PUBLIC_ED_KEY in project-direct.yml"
  [[ "$(info SUEnableInstallerLauncherService)" == YES ]] || die "the installer launcher service is off"
  [[ "$(info SUEnableAutomaticChecks)" == YES ]] || die "automatic checks are off"
  for name in "$bundle_id-spks" "$bundle_id-spki"; do
    grep -Fq "<string>$name</string>" <<<"$app_entitlements" || die "the mach-lookup exception for $name is missing"
  done
  # Sparkle refuses to start when the app has its own copy of the services.
  [[ ! -e "$app/Contents/XPCServices" ]] || die "XPC services sit outside Sparkle.framework"
  for part in "" /Versions/B/Autoupdate /Versions/B/Updater.app \
    /Versions/B/XPCServices/Installer.xpc /Versions/B/XPCServices/Downloader.xpc; do
    [[ -e "$framework$part" ]] || die "Sparkle.framework$part is missing"
    [[ "$(team "$framework$part")" == "$app_team" ]] \
      || die "Sparkle.framework$part is not signed by team $app_team; use the exported app, not the archive"
  done
fi

echo "$channel build $(info CFBundleShortVersionString) ($(info CFBundleVersion)): pass"
