#!/bin/sh
# Opens Prism in an Apple TV simulator, to use as on a TV: "Apple TV 4K (Prism)", an Apple TV 4K (4th generation) at
# 4K, made the first time, shown in Xcode's Device Hub. It builds the app when the code changed since the last time,
# installs it over the last one (so it stays connected), starts the sample server (tests/sample-server.py) unless it
# already runs, and opens Prism.
#
# Device Hub has no Siri Remote of its own, so the Mac's keys are the remote: the arrow keys move, Return selects,
# and Escape goes back, as the remote's Back (Menu) button does.
#
# Before it has connected, Connect shows the sample server's door for TVs on the home network (127.0.0.1:4182), which
# lets the TV in after five seconds. To try your own server instead, choose Change Server: Connect lists the servers it
# finds on the network, or type its address there.
set -eu
cd "$(dirname -- "$0")/.."
export PATH="/opt/homebrew/bin:$PATH"
NAME='Apple TV 4K (Prism)'
TYPE=com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-4th-generation-4K
APP=tv/build/DerivedData/Build/Products/Debug-appletvsimulator/Prism.app
STAMP=tv/build/tried

commit=$(git rev-parse HEAD 2>/dev/null || echo unknown)
if [ ! -d "$APP" ] || [ "$(cat "$STAMP" 2>/dev/null)" != "$commit" ]; then
  echo "Building Prism for the Apple TV…"
  tv/build.sh sim >/dev/null
  echo "$commit" > "$STAMP"
fi

tests/sample-server.py --start

udid=$(xcrun simctl list devices -j | python3 -c '
import json, sys
name = sys.argv[1]
found = [d for ds in json.load(sys.stdin)["devices"].values() for d in ds if d["name"] == name and d.get("isAvailable", True)]
print(found[0]["udid"] if found else "")' "$NAME")
if [ -z "$udid" ]; then
  runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
tvos = [r for r in json.load(sys.stdin)["runtimes"] if r["platform"] == "tvOS" and r["isAvailable"]]
print(max(tvos, key=lambda r: [int(p) for p in r["version"].split(".")])["identifier"] if tvos else "")')
  if [ -z "$runtime" ]; then
    echo "There's no Apple TV simulator in Xcode yet: run  xcodebuild -downloadPlatform tvOS  first." >&2
    exit 1
  fi
  echo "Making the $NAME simulator…"
  udid=$(xcrun simctl create "$NAME" "$TYPE" "$runtime")
fi

echo "Starting the Apple TV…"
xcrun simctl bootstatus "$udid" -b >/dev/null
bundle=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")
xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1 || true
xcrun simctl install "$udid" "$APP"
sleep 1     # Launching straight after a terminate can land on the Home Screen instead.
SIMCTL_CHILD_MEDIA_MANAGER_STATE='connect:https://127.0.0.1:4182' xcrun simctl launch "$udid" "$bundle" >/dev/null
open -b com.apple.dt.Devices
echo "Prism is open on $NAME, in Device Hub."
