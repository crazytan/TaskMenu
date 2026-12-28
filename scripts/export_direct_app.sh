#!/usr/bin/env bash
# Export the Developer ID app from a TaskMenuDirect archive.
#
# `xcodebuild archive` signs the outside of Sparkle.framework and leaves the
# helpers inside it (Autoupdate, Updater.app and the XPC services) with ad-hoc
# signatures. Notarization rejects those, and updates could not install. The
# export step signs every nested binary with the Developer ID certificate, so
# the DMG must be made from the exported app, not from the archive.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  cat >&2 <<'EOF'
usage: export_direct_app.sh <archive> <output-dir>

Needs APPLE_TEAM_ID and the values install_developer_id_profiles.py exports:
DEVELOPER_ID_CERTIFICATE_SHA1, TASKMENU_DEVELOPER_ID_PROFILE and
TASKMENU_WIDGET_DEVELOPER_ID_PROFILE.
EOF
  exit 64
fi

for name in APPLE_TEAM_ID DEVELOPER_ID_CERTIFICATE_SHA1 TASKMENU_DEVELOPER_ID_PROFILE TASKMENU_WIDGET_DEVELOPER_ID_PROFILE; do
  if [[ -z "${!name:-}" ]]; then
    echo "Missing required value: $name" >&2
    exit 65
  fi
done

options="$(mktemp)"
trap 'rm -f "$options"' EXIT
cat > "$options" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>developer-id</string>
	<key>destination</key>
	<string>export</string>
	<key>signingStyle</key>
	<string>manual</string>
	<key>signingCertificate</key>
	<string>${DEVELOPER_ID_CERTIFICATE_SHA1}</string>
	<key>teamID</key>
	<string>${APPLE_TEAM_ID}</string>
	<key>provisioningProfiles</key>
	<dict>
		<key>dev.crazytan.TaskMenu</key>
		<string>${TASKMENU_DEVELOPER_ID_PROFILE}</string>
		<key>dev.crazytan.TaskMenu.Widget</key>
		<string>${TASKMENU_WIDGET_DEVELOPER_ID_PROFILE}</string>
	</dict>
</dict>
</plist>
EOF

xcodebuild -exportArchive \
  -archivePath "$1" \
  -exportPath "$2" \
  -exportOptionsPlist "$options"

test -d "$2/TaskMenu.app"
