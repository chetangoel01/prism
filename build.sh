#!/bin/sh
set -eu
cd "$(dirname -- "$0")"
APP="build/Prism.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Packer is the phone's own file: one copy for both apps.
xcrun swiftc Sources/*.swift ios/MediaManager/Packer.swift \
  -o "$APP/Contents/MacOS/MediaManager" \
  -parse-as-library -swift-version 6 -default-isolation MainActor \
  -O -target arm64-apple-macos27.0
cp Info.plist "$APP/Contents/Info.plist"
# The bundle id's start, from Signing.xcconfig and local/Signing.xcconfig as Xcode reads them: the last value wins.
prefix=$(sed -n 's/^BUNDLE_ID_PREFIX *= *//p' Signing.xcconfig local/Signing.xcconfig 2>/dev/null | tail -n 1)
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $prefix.MediaManager" "$APP/Contents/Info.plist"
# Setup, which "Set It Up for Me" copies to ~/media-server/source, so it matches this app, and the uninstall, which
# Uninstall Prism… runs. And the SHA-256 of the files their password steps run as root, from the signed bundle: each is
# checked against these before it runs.
rm -rf "$APP/Contents/Resources/setup"
mkdir -p "$APP/Contents/Resources/setup"
cp setup.sh uninstall.sh "$APP/Contents/Resources/setup/"
rsync -a --exclude __pycache__ server "$APP/Contents/Resources/setup/"
for key in SetupRootSHA256 UninstallRootSHA256; do
  case $key in
    Setup*) sums=$(cd server && shasum -a 256 as-root.sh install-vpn.sh vpn.py) ;;
    *) sums=$(cd server && shasum -a 256 uninstall-root.sh) ;;
  esac
  plutil -insert "$key" -string "$sums" "$APP/Contents/Info.plist"
  [ "$(plutil -extract "$key" raw -o - "$APP/Contents/Info.plist")" = "$sums" ] ||
    { echo "$key didn't go into Info.plist as shasum printed it." >&2; exit 1; }
done
# The icon is an Icon Composer document. actool wants full paths, and prints its errors on standard output.
xcrun actool "$PWD/AppIcon.icon" --compile "$PWD/$APP/Contents/Resources" \
  --platform macosx --minimum-deployment-target 27.0 --app-icon AppIcon \
  --output-partial-info-plist "$PWD/build/AppIcon.plist" --errors --warnings > build/actool.log ||
  { cat build/actool.log; exit 1; }
touch "$APP"     # Or macOS keeps showing the icon it remembers.
# TMDB's logo for About Prism (About.tmdbLogo): the phone's own copy, as with Packer.
cp ios/MediaManager/TMDB.png "$APP/Contents/Resources/"
# Signed with the team's Apple Development certificate when this Mac's keychain has it, so the Keychain item that keeps
# its pairing (Helper.swift) trusts every build by the team: one signed ad hoc is trusted by that build alone, and macOS
# asks each new one whether it may read it, which the app waits on. Otherwise, as on a Mac without it, ad hoc.
team=$(sed -n 's/^DEVELOPMENT_TEAM *= *//p' Signing.xcconfig local/Signing.xcconfig 2>/dev/null | tail -n 1)
signed=
if [ -n "$team" ]; then
  for identity in $(security find-identity -v -p codesigning 2>/dev/null | grep -v REVOKED | grep '"Apple Development' | awk '{print $2}'); do
    if codesign --force --timestamp=none --sign "$identity" "$APP" 2>/dev/null &&
       codesign -dv "$APP" 2>&1 | grep -qx "TeamIdentifier=$team"; then signed=$identity; break; fi
  done
  [ -n "$signed" ] || echo "No Apple Development certificate of team $team could sign it: signed ad hoc." >&2
fi
[ -n "$signed" ] || codesign --force --sign - "$APP"
printf '%s\n' "$PWD/$APP"
