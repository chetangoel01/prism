#!/bin/sh
# Makes "Prism on Apple TV", "Prism on Google TV" and "Prism on LG TV" in ~/Applications, for trying the TV apps as on a
# TV. Each opens Prism in its simulator (tv/try.sh, googletv/try.sh, webos/try.sh) from a copy of the code of its own, in
# ~/Developer/prism-tv-simulators,
# which each opening first brings up to date from GitHub: from the branch named in that folder's `branch` file, of the
# repository this checkout comes from (run again, it points the copy there).
#
#   tests/tv-simulators.sh [branch]     main unless a branch is named
#
# Needs Xcode with its tvOS simulator (xcodebuild -downloadPlatform tvOS); for Google TV, Java 17 or later and the
# Android SDK with the emulator and the Google TV image (googletv/build.sh says which); for LG TV, LG's webOS TV
# simulator (webos/try.sh says where).
set -eu
ROOT=$(cd "$(dirname -- "$0")/.." && pwd)
DIR="$HOME/Developer/prism-tv-simulators"
mkdir -p "$DIR" "$HOME/Applications"
echo "${1:-$(cat "$DIR/branch" 2>/dev/null || echo main)}" > "$DIR/branch"
branch=$(cat "$DIR/branch")
# Over HTTPS, which needs no key from the apps that open it: prism is public.
origin=$(git -C "$ROOT" remote get-url origin | sed 's#^git@github.com:#https://github.com/#')
# A copy from another repository (the code moved) is made again from this one: it is only ever fetched into.
if [ -d "$DIR/code/.git" ] && [ "$(git -C "$DIR/code" remote get-url origin)" != "$origin" ]; then
  rm -rf "$DIR/code"
fi
if [ ! -d "$DIR/code/.git" ]; then
  git clone --quiet --branch "$branch" "$origin" "$DIR/code"
fi
# This Mac's own values (local/, which git leaves out), for the same bundle ids as its own builds: the simulators keep
# the Prism they have, and its connection.
if [ -d "$ROOT/local" ] && { [ -L "$DIR/code/local" ] || [ ! -e "$DIR/code/local" ]; }; then
  ln -sfn "$(cd -P "$ROOT/local" && pwd)" "$DIR/code/local"
  info=$(git -C "$DIR/code" rev-parse --path-format=absolute --git-common-dir)/info
  mkdir -p "$info"
  grep -q -x /local "$info/exclude" 2>/dev/null || echo /local >> "$info/exclude"
fi

cat > "$DIR/open.sh" <<'OPEN'
#!/bin/sh
# What "Prism on Apple TV", "Prism on Google TV" and "Prism on LG TV" run: the code brought up to date from GitHub (the
# branch in `branch`), then that TV's simulator opened with Prism (tv/try.sh, googletv/try.sh or webos/try.sh). Made by
# tests/tv-simulators.sh.
set -eu
DIR=$(cd "$(dirname -- "$0")" && pwd)
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
branch=$(cat "$DIR/branch" 2>/dev/null || echo main)
cd "$DIR/code"
# The apps share this copy of the code: one brings it up to date at a time (opening two at once broke a fetch).
lock="$DIR/.updating"
find "$lock" -maxdepth 0 -mmin +2 -exec rmdir {} \; 2>/dev/null || true
tries=0
until mkdir "$lock" 2>/dev/null; do
  tries=$((tries + 1)); [ "$tries" -lt 90 ] || break; sleep 1
done
if git fetch --quiet origin "$branch"; then
  git checkout --quiet --force --detach FETCH_HEAD
else
  echo "Couldn't reach GitHub: opening the code as it was last time."
fi
rmdir "$lock" 2>/dev/null || true
echo "Prism $(git log -1 --format='%h, %cd' --date=format-local:'%b %-d, %H:%M')"
case "${1:-}" in
  appletv) exec tv/try.sh ;;
  googletv) exec googletv/try.sh ;;
  lgtv) exec webos/try.sh ;;
  *) echo "usage: open.sh appletv|googletv|lgtv" >&2; exit 2 ;;
esac
OPEN
chmod +x "$DIR/open.sh"

# The Mac app's icon, when Prism is installed, for each.
icon=""
for app in "$HOME/Applications/Prism.app" /Applications/Prism.app; do
  for found in "$app"/Contents/Resources/*.icns; do
    [ -f "$found" ] && { icon=$found; break 2; }
  done
done

make_app() {     # name, word for open.sh, the TV's name in what it says
  script=$(mktemp)
  cat > "$script" <<SCRIPT
on run
	set title to "$1"
	set opener to quoted form of (POSIX path of (path to home folder) & "Developer/prism-tv-simulators/open.sh")
	set logFile to quoted form of (POSIX path of (path to home folder) & "Library/Logs/$1.log")
	display notification "Bringing Prism up to date and starting the $3..." with title title
	try
		do shell script opener & " $2 > " & logFile & " 2>&1"
		display notification "The arrow keys move, Return selects and Escape goes back." with title title
	on error
		set lastLines to do shell script "tail -n 12 " & logFile
		display dialog "Prism didn't open on the $3." & return & return & lastLines with title title buttons {"OK"} default button 1 with icon caution
	end try
end run
SCRIPT
  rm -rf "$HOME/Applications/$1.app"
  osacompile -o "$HOME/Applications/$1.app" "$script"
  rm -f "$script"
  if [ -n "$icon" ]; then
    cp "$icon" "$HOME/Applications/$1.app/Contents/Resources/applet.icns"
    touch "$HOME/Applications/$1.app"
  fi
  echo "$HOME/Applications/$1.app"
}
make_app "Prism on Apple TV" appletv "Apple TV"
make_app "Prism on Google TV" googletv "Google TV"
make_app "Prism on LG TV" lgtv "LG TV"
