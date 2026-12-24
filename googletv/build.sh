#!/bin/bash
# Builds the Google TV app: ./googletv/build.sh, or ./googletv/build.sh release.
# Needs Java 17 or later and the Android SDK (platform 36, build tools). On a Mac with Homebrew:
#   brew install openjdk@21 && sdkmanager "platforms;android-37.2" "build-tools;36.1.0" "platform-tools"
# The app is at googletv/app/build/outputs/apk/<debug|release>/app-<debug|release>.apk; put it on a TV with
#   adb connect <the TV's address> && adb install -r <that file>
set -euo pipefail
cd "$(dirname "$0")"

if [ -z "${JAVA_HOME:-}" ]; then
    for candidate in /opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home /usr/local/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
                     "$(/usr/libexec/java_home -v 17+ 2>/dev/null || true)"; do
        if [ -n "$candidate" ] && [ -x "$candidate/bin/java" ]; then export JAVA_HOME="$candidate"; break; fi
    done
fi
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
[ -d "$ANDROID_HOME" ] || { echo "No Android SDK at $ANDROID_HOME. Set ANDROID_HOME." >&2; exit 1; }

# Gradle reads the SDK's place from local.properties; keep any other line there (such as prism.applicationIdPrefix).
touch local.properties
grep -v '^sdk.dir=' local.properties > local.properties.new || true
echo "sdk.dir=$ANDROID_HOME" >> local.properties.new
mv local.properties.new local.properties

case "${1:-debug}" in
    release) ./gradlew --quiet assembleRelease; echo "$PWD/app/build/outputs/apk/release/app-release.apk" ;;
    *) ./gradlew --quiet assembleDebug; echo "$PWD/app/build/outputs/apk/debug/app-debug.apk" ;;
esac
