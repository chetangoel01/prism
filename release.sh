#!/bin/sh
# Makes Prism's download, for a Mac that has never seen Xcode: build/Prism.dmg, with Prism.app inside it signed with this
# Mac's Developer ID, with the hardened runtime and a secure timestamp, and both notarized by Apple and stapled, so
# Gatekeeper opens them with no warning, offline too. Beside it, build/Prism.dmg.sha256, which install.sh checks.
#
#     ./release.sh              build/Prism.dmg, notarized
#     ./release.sh --publish    the same, then a GitHub release of this commit with both files, so install.sh and the
#                               releases page get them (needs gh, signed in, and this commit pushed)
#     ./release.sh --test       a copy for tests/vm.py fresh: signed as build.sh signs it, hardened, not notarized
#
# It needs, on this Mac: Xcode, as build.sh does; a "Developer ID Application" certificate of the team in
# Signing.xcconfig (Xcode › Settings › Accounts › Manage Certificates… › + › Developer ID Application); and notarytool's
# saved login, made once with `xcrun notarytool store-credentials prism-notary --apple-id EMAIL --team-id TEAM`, which
# asks for an app-specific password from account.apple.com (NOTARY_PROFILE names another).
#
# The version is this commit's date, as YEAR.MONTH.DAY, and its build number the count of commits up to it, unless
# PRISM_VERSION names another; a second release on the same day needs one, as a release's tag is v and its version.
set -eu
cd "$(dirname -- "$0")"
PROFILE=${NOTARY_PROFILE:-prism-notary}
APP=build/Prism.app
DMG=build/Prism.dmg
mode=release
case ${1:-} in
  '') ;;
  --publish) mode=publish ;;
  --test) mode=test ;;
  *) echo "Usage: ./release.sh [--publish | --test]" >&2; exit 2 ;;
esac
[ $# -le 1 ] || { echo "Usage: ./release.sh [--publish | --test]" >&2; exit 2; }
fail() { printf '%s\n' "$1" >&2; exit 1; }

if [ $mode = publish ]; then
  command -v gh >/dev/null || fail "--publish needs GitHub's gh, signed in."
  [ -z "$(git status --porcelain)" ] || fail "--publish makes a release of a commit: commit or put away these changes first."
  git fetch --quiet origin main && git merge-base --is-ancestor HEAD origin/main ||
    fail "--publish makes a release of a commit on main: push this one there first."
fi
VERSION=${PRISM_VERSION:-$(git log -1 --format=%cd --date=format:%Y.%m.%d | awk -F. '{printf "%d.%d.%d", $1, $2, $3}')}
BUILD=$(git rev-list --count HEAD)
printf '%s\n' "$VERSION" | grep -Eq '^[0-9]+(\.[0-9]+){1,2}$' || fail "PRISM_VERSION must be numbers and dots, as 2026.12.25."

# The Developer ID, of the team build.sh signs for when there is one.
team=$(sed -n 's/^DEVELOPMENT_TEAM *= *//p' Signing.xcconfig local/Signing.xcconfig 2>/dev/null | tail -n 1)
identity=
if [ $mode != test ]; then
  # By its hash, as a keychain can hold two of the same name.
  identity=$(security find-identity -v -p codesigning | grep -v REVOKED |
             grep "\"Developer ID Application: .*${team:+($team)}\"\$" | awk '{print $2}' | head -n 1)
  [ -n "$identity" ] || fail "This Mac's keychain has no Developer ID Application certificate${team:+ of team $team}. Make one in
Xcode › Settings › Accounts › Manage Certificates… › + › Developer ID Application, then run this again."
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 ||
    fail "notarytool has no saved login called $PROFILE. Make it once with:
xcrun notarytool store-credentials $PROFILE --apple-id EMAIL --team-id ${team:-TEAM}"
fi

echo "Building Prism $VERSION ($BUILD)."
rm -rf "$APP"     # build.sh builds into what's there, which keeps the ticket stapled to the last release's app.
sh build.sh >/dev/null
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD" "$APP/Contents/Info.plist"
# Signed again, as the Info.plist changed: with the Developer ID for a release, or the one build.sh used for a test.
# The hardened runtime either way, so the test runs Prism as a release runs. Prism asks for no entitlements.
if [ $mode = test ]; then
  # build.sh's certificate, by its hash, or ad hoc when it signed so.
  rm -f build/codesign[0-9]*
  (cd build && codesign -d --extract-certificates Prism.app 2>/dev/null) || true
  identity=-
  [ ! -f build/codesign0 ] || identity=$(shasum -a 1 build/codesign0 | awk '{print toupper($1)}')
  rm -f build/codesign[0-9]*
  codesign --force --options runtime --timestamp=none --sign "$identity" "$APP"
else
  codesign --force --options runtime --timestamp --sign "$identity" "$APP"
fi
codesign --verify --strict --deep "$APP" || fail "Prism.app's signature didn't verify."

# Apple's notary, and its ticket stapled to what it accepted, so Gatekeeper needn't ask Apple when it opens it.
notarize() {
  echo "Notarizing $(basename "$1"), which takes a few minutes."
  xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --timeout 1h --output-format plist > build/notary.plist ||
    true
  if [ "$(plutil -extract status raw -o - build/notary.plist 2>/dev/null)" != Accepted ]; then
    id=$(plutil -extract id raw -o - build/notary.plist 2>/dev/null) || id=
    [ -z "$id" ] || xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || true
    fail "Apple's notary didn't accept $(basename "$1")."
  fi
}
if [ $mode != test ]; then
  rm -f build/Prism.zip
  ditto -c -k --keepParent "$APP" build/Prism.zip
  notarize build/Prism.zip
  rm -f build/Prism.zip
  xcrun stapler staple -q "$APP"
fi

# The disk image: Prism.app beside a link to Applications, to drag it to.
rm -rf build/dmg "$DMG" "$DMG.sha256"
mkdir build/dmg
ditto "$APP" build/dmg/Prism.app
ln -s /Applications build/dmg/Applications
hdiutil create -quiet -volname Prism -srcfolder build/dmg -format UDZO -ov "$DMG"
rm -rf build/dmg
if [ $mode != test ]; then
  codesign --force --timestamp --sign "$identity" "$DMG"
  notarize "$DMG"
  xcrun stapler staple -q "$DMG"
  spctl --assess --type open --context context:primary-signature "$DMG" 2>/dev/null &&
    spctl --assess --type execute "$APP" 2>/dev/null || fail "Gatekeeper doesn't accept what was notarized."
fi
(cd build && shasum -a 256 Prism.dmg > Prism.dmg.sha256)

if [ $mode = publish ]; then
  tag=v$VERSION
  gh release view "$tag" >/dev/null 2>&1 && fail "There is a release $tag already. Name another with PRISM_VERSION."
  gh release create "$tag" "$DMG" "$DMG.sha256" --target "$(git rev-parse HEAD)" --title "Prism $VERSION" \
    --notes "Prism for a Mac with Apple silicon and macOS 27. Open Prism.dmg and drag Prism to Applications, or run this in Terminal:

\`\`\`sh
curl -fsSL https://raw.githubusercontent.com/$(gh repo view --json nameWithOwner -q .nameWithOwner)/main/install.sh | sh
\`\`\`

Then choose Make This Mac the Server in Prism to set up a server, or Connect to use one." >/dev/null
  echo "Released $tag: $(gh release view "$tag" --json url -q .url)"
fi
printf '%s\n' "$PWD/$DMG"
