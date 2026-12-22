#!/bin/bash
# Builds, tests or opens a PR checkout without trusting its build files, and
# runs its code in a sandbox with no network and no access to your files.
#
#   isolated.sh check    <checkout> <label>
#   isolated.sh appstore <checkout> <label>
#   isolated.sh test     <checkout> <label> <TestClass>... | --all
#   isolated.sh ui       <checkout> <label> [launch flags...]
#
# Every command first refuses changes to files that can run code during a build.
# The Xcode project is regenerated from project.yml, never taken from the PR.
# Run this from your own checkout, never the copy inside the PR. Fetch
# origin/main first. After the owner approves flagged build files, set
# ALLOW_BUILD_INPUTS=<full HEAD sha>; it applies to that commit only.
set -euo pipefail

usage() { sed -n '2,15p' "$0" >&2; exit 2; }
fail() { echo "$1" >&2; exit "${2:-1}"; }

[ $# -ge 3 ] || usage
mode="$1"; checkout="$(cd "$2" && pwd -P)"; label="$3"; shift 3
case "$mode" in check|appstore|test|ui) ;; *) usage ;; esac
[[ "$label" =~ ^[A-Za-z0-9-]+$ ]] || fail "Label may only contain letters, digits and hyphens." 2
[ "$mode" != test ] || [ $# -gt 0 ] || fail "Name the test classes to run, or pass --all." 2
case "$(cd "$(dirname "$0")" && pwd -P)/" in
  "$checkout"/*) fail "Run this script from your own checkout, not the one under review." 2 ;;
esac

cd "$checkout"
head_sha="$(git rev-parse HEAD)"
base="$(git merge-base origin/main HEAD)"
id="dev.crazytan.TaskMenu.uitest.$label"
name="TaskMenuTest-$label"
out="$checkout/scratch/isolated"
src="$out/src"
mkdir -p "$out"

# --- Files that can run code while building ---------------------------------
changed() { { git diff --name-only --no-renames "$base" -- "$@"; git ls-files -o --exclude-standard -- "$@"; } | sort -u; }
risky="$(changed project.yml scripts ':(glob)**/*.xcconfig' ':(glob)**/Package.swift' ':(glob)**/Package.resolved' .gitmodules)"
links="$({ git ls-files -s | awk '$1 == "120000" || $1 == "160000"' | cut -f2
  git ls-files -o --exclude-standard | while IFS= read -r f; do [ ! -L "$f" ] || echo "$f"; done; } | sort -u | grep -vxE 'CLAUDE\.md|\.claude/skills/[a-z-]+' || true)"
if [ -n "$risky$links" ] && [ "${ALLOW_BUILD_INPUTS:-}" != "$head_sha" ]; then
  echo "Not building. These can run code or reach outside the checkout:" >&2
  printf '%s\n%s\n' "$risky" "$links" | sed '/^$/d; s/^/  /' >&2
  fail "Show the owner these changes. If they approve, set ALLOW_BUILD_INPUTS=$head_sha" 3
fi
notes="$(changed AGENTS.md CLAUDE.md .agents .claude .github ':(glob)**/*.entitlements' ':(glob)**/Info.plist')"
[ -z "$notes" ] || { echo "Read these closely (agent instructions, CI, permissions):"; echo "$notes" | sed 's/^/  /'; }

# --- Clean export with a regenerated project --------------------------------
rm -rf "$src"; mkdir -p "$src"
git ls-files -co --exclude-standard | while IFS= read -r f; do
  case "$f" in TaskMenu.xcodeproj/*|.claude/*|.agents/*|.github/*) ;; *) [ ! -e "$f" ] || printf '%s\n' "$f" ;; esac
done | rsync -a --files-from=- ./ "$src/"
cat > "$src/Config.xcconfig" <<'EOF'
GOOGLE_CLIENT_ID = dummy-client-id.apps.googleusercontent.com
GOOGLE_REDIRECT_SCHEME = com.googleusercontent.apps.dummy-client-id
EOF
# XcodeGen writes its folder's name into the project, so compare one generated in
# a folder with the name the committed project was generated in.
committed="$checkout/TaskMenu.xcodeproj"
folder="$(awk '/\/\* .* \*\/ = \{$/ { g = $0 } /\/\* BuildConfig\.xcconfig \*\/,$/ { print g; exit }' "$committed/project.pbxproj" \
  | sed -nE 's/.*\/\* (.*) \*\/ = \{$/\1/p')"
matches=no
if [[ "$folder" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; then
  rm -rf "$out/compare"; mkdir -p "$out/compare"
  mv "$src" "$out/compare/$folder"
  (cd "$out/compare/$folder" && xcodegen generate --quiet)
  if diff -rq -x xcuserdata -x project.xcworkspace "$out/compare/$folder/TaskMenu.xcodeproj" "$committed" >/dev/null; then matches=yes; fi
  mv "$out/compare/$folder" "$src"
  cd "$src"
fi
[ "$matches" = yes ] || echo "Note: the committed Xcode project doesn't match project.yml. Its copy was ignored; check why."
if [ "$mode" = check ]; then echo "Build files are unchanged or approved at ${head_sha:0:7}."; exit 0; fi

# Its own bundle id keeps it out of the installed app's saved data.
awk -v id="$id" '
  /com\.apple\.security\.network\.client/ { next }
  /application-groups:$|keychain-access-groups:$/ { getline; next }
  { sub(/PRODUCT_BUNDLE_IDENTIFIER: dev\.crazytan\.TaskMenu/, "PRODUCT_BUNDLE_IDENTIFIER: " id); print }
' project.yml > project.tmp && mv project.tmp project.yml
xcodegen generate --quiet

build() { # action scheme configuration
  local log="$out/$mode.log"
  echo "Building ${head_sha:0:7}$([ -z "$(git -C "$checkout" status --porcelain)" ] || echo ' plus uncommitted changes')..."
  if ! xcodebuild "$1" -project TaskMenu.xcodeproj -scheme "$2" -configuration "$3" \
    -destination "platform=macOS" -derivedDataPath "$out/dd-$mode" \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= REGISTER_APP_GROUPS=NO > "$log" 2>&1; then
    grep -E "error:|BUILD FAILED" "$log" | sort -u | head -20 >&2 || true
    fail "Build failed. Full log: $log"
  fi
}
sign() { # app, then readable folders (tests only)
  local app="$1" rights="$out/$mode.entitlements" folder i=0; shift
  rm -f "$rights"; plutil -create xml1 "$rights"
  plutil -insert 'com\.apple\.security\.app-sandbox' -bool YES "$rights"
  if [ $# -gt 0 ]; then
    local files='com\.apple\.security\.temporary-exception\.files\.absolute-path\.read-only'
    local mach='com\.apple\.security\.temporary-exception\.mach-lookup\.global-name'
    plutil -insert 'com\.apple\.security\.get-task-allow' -bool YES "$rights"
    plutil -insert "$files" -array "$rights"; plutil -insert "$mach" -array "$rights"
    for folder in "$@"; do plutil -insert "$files.$i" -string "$folder/" "$rights"; i=$((i + 1)); done
    plutil -insert "$mach.0" -string com.apple.testmanagerd "$rights"
    plutil -insert "$mach.1" -string com.apple.dt.testmanagerd.runner "$rights"
  fi
  codesign --force --sign - --entitlements "$rights" "$app" 2>> "$out/$mode.log"
  # Never run it if the sandbox is missing or the rights aren't exactly ours.
  codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -convert xml1 -o "$out/signed.plist" -
  plutil -convert xml1 "$rights"
  cmp -s "$rights" "$out/signed.plist" || fail "The app isn't sandboxed as expected, so it was not run."
}

case "$mode" in
appstore)
  build build "TaskMenu (App Store)" AppStore
  echo "App Store build succeeded." ;;
test)
  build build-for-testing TaskMenu Debug
  products="$out/dd-test/Build/Products"
  rm -rf "$products/Debug/TaskMenu.app/Contents/PlugIns/TaskMenuWidget.appex"
  sign "$products/Debug/TaskMenu.app" "$products" "$(xcode-select -p)"
  only=()
  for class in "$@"; do [ "$class" = --all ] || only+=("-only-testing:TaskMenuTests/${class#TaskMenuTests/}"); done
  status=0
  xcodebuild test-without-building -project TaskMenu.xcodeproj -scheme TaskMenu -destination "platform=macOS" \
    -derivedDataPath "$out/dd-test" ${only[@]+"${only[@]}"} > "$out/test-run.log" 2>&1 || status=$?
  grep -E "error: -\[|\*\* TEST" "$out/test-run.log" | sort -u | head -40 || true
  grep -E "Executed [0-9]+ tests?" "$out/test-run.log" | tail -1 || true
  echo "Commit ${head_sha:0:12}. Full log: $out/test-run.log"
  exit "$status" ;;
ui)
  build build TaskMenu Debug
  app="$out/$name.app"; binary="$app/Contents/MacOS/TaskMenu"
  copy_pids() { ps -axo pid=,command= | awk -v b="$binary" '{ p = $1; sub(/^ *[0-9]+ +/, ""); if (index($0, b) == 1) print p }'; }
  for pid in $(copy_pids); do
    kill "$pid" || true
    for _ in {1..25}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
  done
  rm -rf "$app"; ditto "$out/dd-ui/Build/Products/Debug/TaskMenu.app" "$app"
  rm -rf "$app/Contents/PlugIns"
  plist="$app/Contents/Info.plist"
  plutil -replace CFBundleName -string "$name" "$plist"
  plutil -replace CFBundleDisplayName -string "$name" "$plist"
  if plutil -extract CFBundleURLTypes xml1 -o /dev/null "$plist" >/dev/null 2>&1; then plutil -remove CFBundleURLTypes "$plist"; fi
  sign "$app"
  open -n -g "$app" --args --testing-window "$@"
  sleep 3
  pid="$(copy_pids | head -1)"
  [ -n "$pid" ] || fail "$name did not stay open. Look in ~/Library/Logs/DiagnosticReports/."
  printf 'Opened %s (sandboxed, no network)\n  bundle id  %s\n  pid        %s   (quit with: kill %s)\n' "$name" "$id" "$pid" "$pid" ;;
esac
