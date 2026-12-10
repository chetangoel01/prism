#!/bin/sh
# Signs the app `ios/build.sh unsigned` built, for development, and installs it on an iPhone paired with this Mac:
#   ios/sign.sh <MediaManager.app> [the iPhone's UDID, from xcrun devicectl list devices]
# It uses Xcode's wildcard development profile for the team ("iOS Team Provisioning Profile: *", which lists the team's
# registered iPhones) and the Apple Development certificate in this Mac's keychain that the profile names. The app has
# no entitlements of its own, so the wildcard profile covers it.
set -eu
app=$1
# The team, from Signing.xcconfig and local/Signing.xcconfig as Xcode reads them: the last value wins.
root=$(cd "$(dirname -- "$0")/.." && pwd)
team=$(sed -n 's/^DEVELOPMENT_TEAM *= *//p' "$root/Signing.xcconfig" "$root/local/Signing.xcconfig" 2>/dev/null | tail -n 1)
[ -n "$team" ] || { echo "No signing team: set DEVELOPMENT_TEAM in local/Signing.xcconfig." >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The newest wildcard profile of the team that hasn't expired, and the SHA-1 of each certificate it names.
/usr/bin/python3 - "$team" "$work" <<'EOF'
import datetime, glob, hashlib, os, plistlib, subprocess, sys
team, work = sys.argv[1:]
found = []
for folder in ('~/Library/Developer/Xcode/UserData/Provisioning Profiles', '~/Library/MobileDevice/Provisioning Profiles'):
    for path in glob.glob(os.path.join(os.path.expanduser(folder), '*.mobileprovision')):
        decoded = subprocess.run(['security', 'cms', '-D', '-i', path], capture_output=True).stdout
        try:
            profile = plistlib.loads(decoded)
        except Exception:
            continue
        if (profile.get('Name') == 'iOS Team Provisioning Profile: *' and team in profile.get('TeamIdentifier', [])
                and profile['ExpirationDate'] > datetime.datetime.now()):
            found.append((profile['ExpirationDate'], path, profile))
if not found:
    sys.exit(f'No wildcard development profile for team {team}: open the project in Xcode once, signed in to the team.')
_, path, profile = max(found)
with open(os.path.join(work, 'profile'), 'w') as file:
    file.write(path)
with open(os.path.join(work, 'certificates'), 'w') as file:
    file.write(''.join(hashlib.sha1(der).hexdigest().upper() + '\n' for der in profile['DeveloperCertificates']))
EOF
identity=$(security find-identity -v -p codesigning | grep -v REVOKED | awk '{print $2}' | grep -Fx -f "$work/certificates" | head -1)
if [ -z "$identity" ]; then
  echo "This Mac's keychain has none of the certificates the team's wildcard profile names." >&2
  exit 1
fi

bundle=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")
cp "$(cat "$work/profile")" "$app/embedded.mobileprovision"
cat > "$work/entitlements.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>application-identifier</key><string>$team.$bundle</string>
  <key>com.apple.developer.team-identifier</key><string>$team</string>
  <key>get-task-allow</key><true/>
  <key>keychain-access-groups</key><array><string>$team.$bundle</string></array>
</dict></plist>
EOF
codesign --force --timestamp=none --sign "$identity" --entitlements "$work/entitlements.plist" "$app"
codesign --verify --strict "$app"
if [ -n "${2:-}" ]; then
  xcrun devicectl device install app --device "$2" "$app"
fi
