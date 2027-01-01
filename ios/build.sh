#!/bin/sh
# Builds the iPhone and iPad app from the command line.
#   ios/build.sh sim       for the simulator (the default)
#   ios/build.sh device    for an iPhone, signed by Xcode's own account (automatic signing)
#   ios/build.sh unsigned  for an iPhone, unsigned, to sign with ios/sign.sh where Xcode has no account
#   ios/build.sh store     for the App Store: an .ipa to upload, signed for distribution by Xcode's account, without the
#                          screen tests' words (Preview, STORE). Its build number is BUILD, or the day and minute in UTC.
#                          With UPLOAD=1 Xcode's account sends it to App Store Connect as well.
# It prints the built app's path.
set -eu
cd "$(dirname -- "$0")"
case "${1:-sim}" in
sim)
  xcodebuild -project MediaManager.xcodeproj -scheme MediaManager -configuration Debug -derivedDataPath build/DerivedData \
    -destination 'generic/platform=iOS Simulator' ARCHS=arm64 build -quiet
  echo "$PWD/build/DerivedData/Build/Products/Debug-iphonesimulator/MediaManager.app" ;;
device)
  xcodebuild -project MediaManager.xcodeproj -scheme MediaManager -configuration Release -derivedDataPath build/DerivedData \
    -destination 'generic/platform=iOS' -allowProvisioningUpdates build -quiet
  echo "$PWD/build/DerivedData/Build/Products/Release-iphoneos/MediaManager.app" ;;
unsigned)
  xcodebuild -project MediaManager.xcodeproj -scheme MediaManager -configuration Release -derivedDataPath build/DerivedData \
    -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build -quiet
  echo "$PWD/build/DerivedData/Build/Products/Release-iphoneos/MediaManager.app" ;;
store)
  # Each upload needs a build number above the last: the day, then the minute of the day, in UTC. 18:45 UTC on
  # January 1, 2027 is 20270101.1125. Two numbers, not one, as 202701011845 would be too big for a 32-bit integer.
  now=$(date -u +%s)
  build=${BUILD:-$(date -u -r "$now" +%Y%m%d).$((now % 86400 / 60))}
  rm -rf build/MediaManager.xcarchive build/store
  xcodebuild -project MediaManager.xcodeproj -scheme MediaManager -configuration Release -derivedDataPath build/DerivedData \
    -destination 'generic/platform=iOS' -archivePath build/MediaManager.xcarchive -allowProvisioningUpdates \
    CURRENT_PROJECT_VERSION="$build" SWIFT_ACTIVE_COMPILATION_CONDITIONS='STORE $(inherited)' archive -quiet
  mkdir -p build/store
  destination=export
  [ "${UPLOAD:-}" = 1 ] && destination=upload
  cat > build/store/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$destination</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST
  xcodebuild -exportArchive -archivePath build/MediaManager.xcarchive -exportPath build/store \
    -exportOptionsPlist build/store/ExportOptions.plist -allowProvisioningUpdates -quiet
  [ "$destination" = upload ] && echo "Sent to App Store Connect as build $build." || echo "$PWD/build/store/MediaManager.ipa" ;;
*) echo "usage: ios/build.sh [sim|device|unsigned|store]" >&2; exit 2 ;;
esac
