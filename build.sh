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
# The icon is an Icon Composer document. actool wants full paths, and prints its errors on standard output.
xcrun actool "$PWD/AppIcon.icon" --compile "$PWD/$APP/Contents/Resources" \
  --platform macosx --minimum-deployment-target 27.0 --app-icon AppIcon \
  --output-partial-info-plist "$PWD/build/AppIcon.plist" --errors --warnings > build/actool.log ||
  { cat build/actool.log; exit 1; }
touch "$APP"     # Or macOS keeps showing the icon it remembers.
codesign --force --sign - "$APP"
printf '%s\n' "$PWD/$APP"
