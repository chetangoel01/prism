#!/bin/bash
# Builds Prism for LG TV (webOS): ./webos/build.sh, or ./webos/build.sh --test for the build the tests and the LG TV
# simulator open, which also reads the words a test starts it with (see Preview in webos/app/js/server.js). That one is
# never packed for a TV.
#
# The app is in webos/build/app and its service in webos/build/service, as the TV runs them; with LG's command line
# tools (npm install -g @webos-tools/cli), they are also packed as webos/build/<app id>_<version>_all.ipk, to put on a TV
# in Developer Mode with
#   ares-setup-device (once), then ares-install --device <the TV> webos/build/<that file>
set -euo pipefail
cd "$(dirname "$0")"

testing=""
[ "${1:-}" = "--test" ] && testing=1

# The app's ID starts as the other apps' do: BUNDLE_ID_PREFIX in Signing.xcconfig, then in local/Signing.xcconfig when
# that's there, the last value winning; com.example without either. LG's IDs are lowercase letters, digits and dots,
# each part starting with a letter, so the prefix is made so.
prefix=""
for file in ../Signing.xcconfig ../local/Signing.xcconfig; do
    [ -f "$file" ] || continue
    found=$(sed -n 's/^[[:space:]]*BUNDLE_ID_PREFIX[[:space:]]*=[[:space:]]*\([^[:space:]]*\).*/\1/p' "$file" | tail -n 1)
    if [ -n "$found" ]; then prefix="$found"; fi
done
prefix=$(python3 -c '
import re, sys
parts = re.sub(r"[^a-z0-9.]", "", sys.argv[1].lower()).split(".")
print(".".join(("x" + p if p[0].isdigit() else p) for p in parts if p) or "com.example")' "${prefix:-com.example}")
app_id="$prefix.prism"
service_id="$app_id.service"

version=$(sed -n "s/^var APP_VERSION = '\([0-9.]*\)';/\1/p" app/js/app.js)
listed=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' app/appinfo.json)
if [ "$version" != "$listed" ]; then
    echo "APP_VERSION in app/js/app.js ($version) and the version in app/appinfo.json ($listed) differ." >&2
    exit 1
fi

rm -rf build/app build/service
mkdir -p build
cp -R app build/app
cp -R service build/service
python3 - "$app_id" "$service_id" <<'PYTHON'
import json
import sys
app_id, service_id = sys.argv[1:]
for path, change in (('build/app/appinfo.json', lambda d: d.update(id=app_id)),
                     ('build/service/package.json', lambda d: d.update(name=service_id)),
                     ('build/service/services.json', lambda d: (d.update(id=service_id), d['services'][0].update(name=service_id)))):
    with open(path) as file:
        data = json.load(file)
    change(data)
    with open(path, 'w') as file:
        json.dump(data, file, indent=4)
        file.write('\n')
PYTHON

if [ -n "$testing" ]; then
    echo 'var PRISM_TESTING = true;' > build/app/js/testing.js
    python3 -c '
import sys
path = sys.argv[1]
look = "<script src=\"js/look.js\" defer></script>"
text = open(path).read()
open(path, "w").write(text.replace(look, "<script src=\"js/testing.js\" defer></script>\n    " + look))' build/app/index.html
fi

rm -f build/*.ipk
if [ -z "$testing" ] && command -v ares-package >/dev/null 2>&1; then
    ares-package --no-minify build/app build/service --outdir build >/dev/null
    ls build/*.ipk
else
    echo "$PWD/build/app"
fi
