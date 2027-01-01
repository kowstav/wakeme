#!/bin/bash
# Archives the iPhone or Mac app for App Store Connect (TestFlight and the App Store).
#
#   DEVELOPMENT_TEAM=ABCDE12345 apps/ios/tools/release.sh iphone|mac [--upload]
#
# Needs a Mac signed in to the Apple Developer team in Xcode, and Config/Secrets.xcconfig with the
# production addresses and publishable keys. BUILD_NUMBER overrides the build number (default: the
# number of commits, which only grows). Without --upload it stops at a signed package in
# apps/ios/build/<app>/ for you to check; uploading publishes a build to App Store Connect.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() { echo "DEVELOPMENT_TEAM=ABCDE12345 apps/ios/tools/release.sh iphone|mac [--upload]" >&2; exit 2; }
case "${1:-}" in
  iphone) scheme=WakeMe; destination='generic/platform=iOS' ;;
  mac) scheme=WakeMeMac; destination='generic/platform=macOS' ;;
  *) usage ;;
esac
app=$1
where=export
case "${2:-}" in '') ;; --upload) where=upload ;; *) usage ;; esac
if ! [[ "${DEVELOPMENT_TEAM:-}" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "Set DEVELOPMENT_TEAM to your 10-character Apple team ID." >&2; exit 2
fi
if [ -n "$(git status --porcelain)" ]; then
  echo "Commit your changes first: a release has to match a commit." >&2; exit 2
fi
build=${BUILD_NUMBER:-$(git rev-list --count HEAD)}
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { echo "BUILD_NUMBER must be a whole number." >&2; exit 2; }

xcodegen generate
out="build/$app/$build"
[ ! -e "$out" ] || { echo "$out already exists. Move it away, or set another BUILD_NUMBER." >&2; exit 2; }
mkdir -p "$out"
cat > "$out/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$where</string>
  <key>teamID</key><string>$DEVELOPMENT_TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST

xcodebuild -project WakeMe.xcodeproj -scheme "$scheme" -configuration Release -destination "$destination" \
  -archivePath "$out/WakeMe.xcarchive" -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Automatic CURRENT_PROJECT_VERSION="$build" archive
# The store refuses a build number it has seen, and extensions that don't match their app.
find "$out/WakeMe.xcarchive/Products" -name Info.plist \( -path '*.app/Info.plist' -o -path '*.app/Contents/Info.plist' -o -path '*.appex/Info.plist' \) -print0 |
  while IFS= read -r -d '' plist; do
    [ "$(plutil -extract CFBundleVersion raw "$plist")" = "$build" ] || { echo "$plist isn't build $build." >&2; exit 1; }
  done
xcodebuild -exportArchive -archivePath "$out/WakeMe.xcarchive" -exportPath "$out" \
  -exportOptionsPlist "$out/export.plist" -allowProvisioningUpdates
echo "$app build $build: $([ $where = upload ] && echo 'uploaded to App Store Connect' || echo "package in apps/ios/$out")"
