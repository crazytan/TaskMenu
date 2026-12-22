#!/bin/bash
# Builds a checkout and opens it as an isolated UI test copy with fake tasks.
#
#   ui_test_copy.sh <checkout> <label> [launch flags...]
#
# The copy gets its own name and bundle id, and loses the URL schemes and the
# widget, so it cannot be confused with, or take sign-in from, the installed app.
# Only a copy previously opened from the same path is quit.
set -euo pipefail

if [ $# -lt 2 ]; then
  sed -n '2,8p' "$0" >&2
  exit 2
fi
checkout="$(cd "$1" && pwd -P)"
label="$2"
shift 2
if ! [[ "$label" =~ ^[A-Za-z0-9-]+$ ]]; then
  echo "Label may only contain letters, digits and hyphens." >&2
  exit 2
fi

name="TaskMenuTest-$label"
out="$checkout/scratch/ui-test"
app="$out/$name.app"
binary="$app/Contents/MacOS/TaskMenu"
log="$out/build.log"
mkdir -p "$out"
cd "$checkout"

# The testing window never signs in, so dummy values are enough.
if [ ! -f Config.xcconfig ]; then
  cat > Config.xcconfig <<'EOF'
GOOGLE_CLIENT_ID = dummy-client-id.apps.googleusercontent.com
GOOGLE_REDIRECT_SCHEME = com.googleusercontent.apps.dummy-client-id
EOF
fi

echo "Building $(git rev-parse --short HEAD)$([ -z "$(git status --porcelain)" ] || echo ' plus uncommitted changes')..."
if ! xcodebuild build -project TaskMenu.xcodeproj -scheme TaskMenu \
  -configuration Debug -destination "platform=macOS" \
  -derivedDataPath "$out/DerivedData" CODE_SIGNING_ALLOWED=NO > "$log" 2>&1; then
  grep -E "error:|BUILD FAILED" "$log" | sort -u | head -20 >&2 || true
  echo "Build failed. Full log: $log" >&2
  exit 1
fi

copy_pids() { ps -axo pid=,command= | awk -v b="$binary" '{ p = $1; sub(/^ *[0-9]+ +/, ""); if (index($0, b) == 1) print p }'; }
for pid in $(copy_pids); do
  kill "$pid" || true
  for _ in {1..25}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
done

rm -rf "$app"
ditto "$out/DerivedData/Build/Products/Debug/TaskMenu.app" "$app"
rm -rf "$app/Contents/PlugIns"
plist="$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "dev.crazytan.TaskMenu.uitest.$label" "$plist"
plutil -replace CFBundleName -string "$name" "$plist"
plutil -replace CFBundleDisplayName -string "$name" "$plist"
if plutil -extract CFBundleURLTypes xml1 -o /dev/null "$plist" >/dev/null 2>&1; then
  plutil -remove CFBundleURLTypes "$plist"
fi
codesign --force --deep --sign - "$app" 2>> "$log"

open -n -g "$app" --args --testing-window "$@"
sleep 3
pid="$(copy_pids | head -1)"
if [ -z "$pid" ]; then
  echo "$name did not stay open. Look in ~/Library/Logs/DiagnosticReports/." >&2
  exit 1
fi
echo "Opened $name"
echo "  bundle id  dev.crazytan.TaskMenu.uitest.$label"
echo "  pid        $pid   (quit with: kill $pid)"
echo "  app        $app"
