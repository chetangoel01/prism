#!/bin/bash
# Opens Prism in LG's webOS TV simulator, to use as on an LG TV. The simulator is LG's own (webOS TV SDK, "webOS TV 24
# Simulator" or newer): download it from LG's developer site, unzip it into ~/Developer/webos-simulator, or set
# WEBOS_SIMULATOR to its .app. It runs the app's page and its service (webos/service) as a TV does, with the service
# on this Mac's network, so the app finds servers with Bonjour as a TV at home would.
#
# This builds the app (webos/build.sh --test), starts the sample server (tests/sample-server.py) unless it already
# runs, gives the simulator the app's service, and opens Prism in it. The sample server's door for TVs on the home
# network shows on Connect as "Sample Server", and lets the TV in after five seconds. To try your own server instead,
# choose Change Server and type its address on your home network.
#
# The Mac's keys are the remote: the arrow keys move, Return selects (hold it for more), Escape or Backspace goes back.
# The simulator's remote (its Remote Control button) has LG's own Back, Home, the colour keys and the media keys; the
# pointer is the Magic Remote's.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:$PATH"

simulator="${WEBOS_SIMULATOR:-}"
if [ -z "$simulator" ]; then
    simulator=$(ls -d "$HOME"/Developer/webos-simulator/*/webOS_TV_*_Simulator*.app /Applications/webOS_TV_*_Simulator*.app 2>/dev/null \
                | tail -n 1 || true)
fi
if [ -z "$simulator" ] || [ ! -d "$simulator" ]; then
    echo "No webOS TV simulator found. Download it from https://webostv.developer.lge.com (webOS TV SDK, Simulator)," >&2
    echo "unzip it into ~/Developer/webos-simulator, or set WEBOS_SIMULATOR to its .app." >&2
    exit 1
fi
version=$(basename "$simulator" | sed -n 's/^webOS_TV_\([0-9]*\)_Simulator.*/\1/p')
binary=$(defaults read "$simulator/Contents/Info.plist" CFBundleExecutable)

echo "Building Prism for LG TV…"
webos/build.sh --test >/dev/null
tests/sample-server.py --start

# The simulator runs the JS services its settings list: this app's, in place of any other build's.
settings="$HOME/Library/Application Support/webOS TV $version Simulator"
mkdir -p "$settings"
python3 - "$settings/webos-tv-simulator-$version.json" "$PWD/webos/build/service" <<'PYTHON'
import json
import os
import sys
path, service = sys.argv[1:]
try:
    with open(path) as file:
        settings = json.load(file)
except (OSError, ValueError):
    settings = {}
internal = settings.setdefault('internal', {})
internal.setdefault('appEntries', [])
kept = [entry for entry in internal.get('jsServices', [])
        if os.path.isdir(entry.get('dirPath', '')) and not entry['dirPath'].endswith('/webos/build/service')]
internal['jsServices'] = kept + [{'dirPath': service, 'isActive': True}]
with open(path, 'w') as file:
    json.dump(settings, file, indent='\t')
PYTHON

# Opened again, so it reads the service and the app as they are now.
pkill -f "$simulator/Contents/MacOS/$binary" 2>/dev/null && sleep 1 || true
open -n "$simulator" --args "$PWD/webos/build/app" '{}'
echo "Prism is open in the webOS TV $version simulator."
