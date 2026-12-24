#!/bin/sh
# Builds the Apple TV app from the command line.
#   tv/build.sh sim       for the Apple TV simulator (the default)
#   tv/build.sh device    for an Apple TV, signed by Xcode's own account (automatic signing)
# It prints the built app's path.
set -eu
cd "$(dirname -- "$0")"
case "${1:-sim}" in
sim)
  xcodebuild -project PrismTV.xcodeproj -scheme PrismTV -configuration Debug -derivedDataPath build/DerivedData \
    -destination 'generic/platform=tvOS Simulator' ARCHS=arm64 build -quiet
  echo "$PWD/build/DerivedData/Build/Products/Debug-appletvsimulator/Prism.app" ;;
device)
  xcodebuild -project PrismTV.xcodeproj -scheme PrismTV -configuration Release -derivedDataPath build/DerivedData \
    -destination 'generic/platform=tvOS' -allowProvisioningUpdates build -quiet
  echo "$PWD/build/DerivedData/Build/Products/Release-appletvos/Prism.app" ;;
*) echo "usage: tv/build.sh [sim|device]" >&2; exit 2 ;;
esac
