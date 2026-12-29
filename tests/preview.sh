#!/bin/sh
# Opens the built app on the stand-in for the server (tests/fixture/stand-in.py), so nothing real changes.
# Usage: tests/preview.sh [busy|idle|warning|offline|trouble|changing|down|adding|empty|new|first]
cd "$(dirname -- "$0")/.."
rm -f "${TMPDIR:-/tmp}/media-manager-fixture-${1:-busy}.json"
MEDIA_MANAGER_FIXTURE="${1:-busy}" MEDIA_MANAGER_SSH="$PWD/tests/fixture/stand-in.py" \
  exec "build/Prism.app/Contents/MacOS/MediaManager"
