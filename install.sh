#!/bin/sh
# Puts Prism on this Mac, from nothing, in one line:
#
#     curl -fsSL https://raw.githubusercontent.com/chetangoel01/prism/main/install.sh | sh
#
# It downloads Prism.dmg from the newest release, checks it against the release's SHA-256 and that Gatekeeper accepts
# it, signed with a Developer ID and notarized by Apple, puts Prism.app in Applications in place of any older copy, and
# opens it. Then Make This Mac the Server, in Prism, sets up a server, Homebrew and all, or Connect uses one. Run again,
# it updates Prism. Nothing here needs the Mac's password, Xcode or Homebrew.
#
# PRISM_RELEASE names another place with Prism.dmg and Prism.dmg.sha256, such as a fork's releases or the VM test's
# server; a copy release.sh --test made isn't notarized, and installs only with PRISM_NOT_NOTARIZED=1.
set -eu
RELEASE=${PRISM_RELEASE:-https://github.com/chetangoel01/prism/releases/latest/download}
fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

[ "$(uname -s)" = Darwin ] || fail "Prism is a Mac app. To set up a server on Linux, see setup.sh in the same repository."
[ "$(uname -m)" = arm64 ] || fail "Prism needs a Mac with Apple silicon."
version=$(sw_vers -productVersion)
[ "${version%%.*}" -ge 27 ] || fail "This Mac has macOS $version, and Prism needs macOS 27 or later. Update it in System Settings › General › Software Update, then run this again."

folder=$(mktemp -d)
mounted=
trap '[ -z "$mounted" ] || hdiutil detach -quiet -force "$folder/mount" 2>/dev/null; rm -rf "$folder"' EXIT
echo "Downloading Prism."
curl -fL --retry 3 --retry-all-errors --progress-bar -o "$folder/Prism.dmg" "$RELEASE/Prism.dmg" &&
  curl -fsSL --retry 3 --retry-all-errors -o "$folder/Prism.dmg.sha256" "$RELEASE/Prism.dmg.sha256" ||
  fail "Prism couldn't be downloaded from $RELEASE. Check this Mac is online, then run this again."
(cd "$folder" && shasum -a 256 -c Prism.dmg.sha256 >/dev/null 2>&1) ||
  fail "The download doesn't match its release's SHA-256, so nothing was installed. Run this again."
mkdir "$folder/mount"
hdiutil attach -quiet -nobrowse -noautoopen -readonly -mountpoint "$folder/mount" "$folder/Prism.dmg" ||
  fail "The download didn't open as a disk image, so nothing was installed. Run this again."
mounted=1
app="$folder/mount/Prism.app"
[ -d "$app" ] && codesign --verify --strict --deep "$app" 2>/dev/null ||
  fail "Prism.app in the download isn't whole or isn't signed, so nothing was installed."
# What Gatekeeper asks of an app downloaded in a browser. curl marks nothing as downloaded, so it's asked here, and
# notarized it must be whatever this Mac's Gatekeeper is set to: with its checks off, spctl accepts any app, though it
# still says where the app's signature comes from.
if [ -z "${PRISM_NOT_NOTARIZED:-}" ]; then
  assessed=$(spctl --assess --verbose --type execute "$app" 2>&1) &&
    printf '%s\n' "$assessed" | grep -qx 'source=Notarized Developer ID' ||
    fail "Apple hasn't notarized this copy of Prism, so nothing was installed."
fi

# Where Prism is already, or Applications; the person's own Applications when they can't write to that.
target=/Applications/Prism.app
[ -d "$target" ] || [ ! -d "$HOME/Applications/Prism.app" ] || target=$HOME/Applications/Prism.app
if [ ! -w "$(dirname "$target")" ]; then
  target=$HOME/Applications/Prism.app
  mkdir -p "$HOME/Applications"
fi
if pgrep -xq MediaManager; then
  echo "Quitting Prism, to put the new one in its place."
  pkill -x MediaManager || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -xq MediaManager || break; sleep 1; done
fi
rm -rf "$target.new"
ditto "$app" "$target.new" || fail "Prism couldn't be copied to $(dirname "$target")."
rm -rf "$target"
mv "$target.new" "$target"
installed=$(defaults read "$target/Contents/Info" CFBundleShortVersionString 2>/dev/null) || installed=
echo "Prism${installed:+ $installed} is in $(dirname "$target")."
open "$target" 2>/dev/null || echo "Open it from $(dirname "$target") once you're at this Mac."
