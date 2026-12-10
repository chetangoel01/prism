#!/bin/sh
# Builds the iPhone and iPad app from the command line.
#   ios/build.sh sim       for the simulator (the default)
#   ios/build.sh device    for an iPhone, signed by Xcode's own account (automatic signing)
#   ios/build.sh unsigned  for an iPhone, unsigned, to sign with ios/sign.sh where Xcode has no account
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
*) echo "usage: ios/build.sh [sim|device|unsigned]" >&2; exit 2 ;;
esac
