#!/bin/bash
# Opens Prism in a Google TV emulator, to use as on a TV: "Google_TV_Prism", Google's own Google TV system image at
# 1080p (as the Google TV Streamer and Chromecast with Google TV draw their screens), made the first time, in a window.
# It builds the app when the code changed since the last time, installs it over the last one (so it stays connected),
# starts the sample server (tests/sample-server.py) unless it already runs, and opens Prism.
#
# The Mac's keys are the remote: the arrow keys move, Return selects (hold it for more), Escape goes back. The
# emulator's own remote is in its toolbar's ⋯ (Extended Controls), under Directional pad, with Back and Home.
#
# Before it has connected, Connect shows the sample server's door for TVs on the home network (127.0.0.1:4182, through
# `adb reverse`, as the emulator can't see the Mac's Bonjour), which lets the TV in after five seconds. To try your own
# server instead, choose Change Server and type its address on your home network.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:$PATH"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
AVD=Google_TV_Prism
IMAGE='system-images;android-36;google-tv;arm64-v8a'
PORT=5560     # So it's emulator-5560, apart from tests/googletv-screens.py's.
SERIAL="emulator-$PORT"
ADB="$ANDROID_HOME/platform-tools/adb"
APK=googletv/app/build/outputs/apk/debug/app-debug.apk
STAMP=googletv/app/build/tried

commit=$(git rev-parse HEAD 2>/dev/null || echo unknown)
if [ ! -f "$APK" ] || [ "$(cat "$STAMP" 2>/dev/null)" != "$commit" ]; then
    echo "Building Prism for Google TV…"
    googletv/build.sh >/dev/null
    echo "$commit" > "$STAMP"
fi

tests/sample-server.py --start

if ! grep -qx "$AVD" <<< "$("$ANDROID_HOME/emulator/emulator" -list-avds)"; then
    echo "Making the $AVD emulator…"
    for candidate in /opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home "$(/usr/libexec/java_home -v 17+ 2>/dev/null || true)"; do
        if [ -n "$candidate" ] && [ -x "$candidate/bin/java" ]; then export JAVA_HOME="$candidate"; break; fi
    done
    for avdmanager in "$ANDROID_HOME"/cmdline-tools/latest/bin/avdmanager "$ANDROID_HOME"/cmdline-tools/legacy/bin/avdmanager; do
        [ -x "$avdmanager" ] && break
    done
    echo no | "$avdmanager" create avd -n "$AVD" -k "$IMAGE" -d tv_1080p >/dev/null
fi

if ! grep -q "^$SERIAL" <<< "$("$ADB" devices)"; then
    # The remote's keys from the Mac's keyboard, the D-pad in Extended Controls, and the Mac's graphics.
    config="$HOME/.android/avd/$AVD.avd/config.ini"
    grep -v -e '^hw.keyboard=' -e '^hw.dPad=' -e '^hw.gpu.enabled=' -e '^hw.gpu.mode=' -e '^hw.ramSize=' "$config" > "$config.new" || true
    printf 'hw.keyboard=yes\nhw.dPad=yes\nhw.gpu.enabled=yes\nhw.gpu.mode=host\nhw.ramSize=4096\n' >> "$config.new"
    mv "$config.new" "$config"
    echo "Starting the Google TV…"
    nohup "$ANDROID_HOME/emulator/emulator" -avd "$AVD" -port "$PORT" -gpu host >/dev/null 2>&1 </dev/null &
fi
"$ADB" -s "$SERIAL" wait-for-device
for _ in $(seq 180); do
    [ "$("$ADB" -s "$SERIAL" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break
    sleep 2
done
# The sample server is the Mac's 127.0.0.1; this makes it the TV's own.
"$ADB" -s "$SERIAL" reverse tcp:4180 tcp:4180 >/dev/null
"$ADB" -s "$SERIAL" reverse tcp:4181 tcp:4181 >/dev/null
"$ADB" -s "$SERIAL" reverse tcp:4182 tcp:4182 >/dev/null
"$ADB" -s "$SERIAL" reverse tcp:4183 tcp:4183 >/dev/null

app=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["applicationId"])' "$(dirname "$APK")/output-metadata.json")
"$ADB" -s "$SERIAL" install -r "$APK" >/dev/null
# A copy under another ID (an earlier signing prefix) would be a second Prism on the TV's home screen.
for other in $("$ADB" -s "$SERIAL" shell pm list packages | tr -d '\r' | sed -n 's/^package://p' | grep '\.MediaManager\.googletv$' || true); do
    [ "$other" = "$app" ] || "$ADB" -s "$SERIAL" uninstall "$other" >/dev/null || true
done
"$ADB" -s "$SERIAL" shell am start -n "$app/prism.tv.MainActivity" --es state "'connect:https://127.0.0.1:4182'" >/dev/null
echo "Prism is open on the $AVD emulator."
