#!/bin/sh
# Takes Prism off this Mac, and the server setup made, in one line:
#
#     curl -fsSL https://raw.githubusercontent.com/chetangoel01/prism/main/uninstall.sh | sh
#
# or `sh uninstall.sh` from a copy of the repository, or Uninstall Prism… in Prism's settings, which runs its own copy.
# It says what it will remove and asks first. What setup added comes off: the services and ~/media-server, their logs,
# the VPN tunnel, the server's passwords and signing keychain, what setup installed with Homebrew, and Homebrew,
# Tailscale and Apple's command line tools where setup installed them (server/uninstall-root.sh, which knows which).
# Prism goes too, with its settings, pictures and offline downloads. What was on the Mac before setup stays, and so
# does the media, unless the second question, or --media, says to delete it: the movies, shows, books and downloads
# folders in the media folder setup made, by those names as setup wrote them, so never ~/Movies or ~/Downloads. Where
# the part that needs root leaves something, setup's record of what it installed stays in ~/media-server, so the
# uninstall, run again, can finish.
#
#     sh uninstall.sh [--list] [--yes] [--media | --keep-media]
#
# --list says what would go and changes nothing; --yes doesn't ask, and keeps the media without --media. Piped, add
# them after `sh -s --`. The part that needs root asks for the Mac's password once, before anything is removed.
#
# Prism runs it as `uninstall.sh --yes [--media] --after-root --progress FILE --wait PID`, once it has run that part
# itself (its own dialog names Prism). Each step goes to FILE, a line each, as uninstall-root.sh writes them: `step
# SENTENCE` and `left SENTENCE`, then `quit` when only Prism's own files are left, which go once process PID, Prism, has
# quit, and `end` after them, or `end` alone where it stopped before. --list says, for Prism, `part SENTENCE` for each
# thing that goes, `stays SENTENCE`, `media PATH` and `media-size SIZE` where there's media, and `root` when the part
# that needs root has something to do.
set -eu
SOURCE=${PRISM_SOURCE:-https://raw.githubusercontent.com/chetangoel01/prism/main}
SERVER=$HOME/media-server
STATE=$SERVER/state
LOGS=$HOME/Library/Logs/media-server
SIGNING=$HOME/Library/Keychains/media-manager-signing.keychain-db
# The programs setup signs, by their signing identifiers, which macOS's privacy settings list.
SIGNED='helper audiobookshelf shelfmark seerr bazarr radarr sonarr prowlarr qbittorrent-nox'
# Caches that builds setup ran made before setup kept them in ~/media-server/apps: npm's, pnpm's, node-gyp's, pip's, and
# Next.js's settings. Each goes only if it was made while setup ran (uninstall-root.sh's rule).
CACHES='.npm Library/pnpm Library/Caches/pnpm Library/Caches/node-gyp Library/Caches/pip Library/Preferences/nextjs-nodejs'

list=false yes=false media='' after_root=false progress=- wait=''
while [ $# -gt 0 ]; do
  case $1 in
    --list) list=true ;;
    --yes) yes=true ;;
    --media) media=yes ;;
    --keep-media) media=no ;;
    --after-root) after_root=true ;;
    --progress) progress=$2; shift ;;
    --wait) wait=$2; shift ;;
    *) echo "Usage: sh uninstall.sh [--list] [--yes] [--media | --keep-media]" >&2; exit 2 ;;
  esac
  shift
done

fail() {
  printf '%s\n' "$1" >&2
  [ "$progress" = - ] || printf 'left %s\nend\n' "$1" >> "$progress"
  exit 1
}
step() {
  printf '%s\n' "$1"
  [ "$progress" = - ] || printf 'step %s\n' "$1" >> "$progress"
}
LEFT=''
left() {
  LEFT="$LEFT
$1"
  printf '%s\n' "$1"
  [ "$progress" = - ] || printf 'left %s\n' "$1" >> "$progress"
}

[ "$(uname -s)" = Darwin ] ||
  fail "This uninstalls Prism from a Mac. A server on Linux is its Docker containers and ~/media-server, which it doesn’t remove yet."
[ "$(id -u)" != 0 ] || fail "Run it as yourself, without sudo: it asks for your Mac’s password when it needs it."
me=$(id -un)

# Its own folder, or, piped, the root step downloaded beside a copy of it.
case $0 in     # Piped, $0 is the shell's own name.
  *uninstall.sh) source=$(cd "$(dirname -- "$0")" && pwd) ;;
  *) source='' ;;
esac
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
if [ -n "$source" ]; then
  cp "$source/server/uninstall-root.sh" "$folder/" 2>/dev/null || fail "server/uninstall-root.sh isn’t beside uninstall.sh."
elif ! $after_root; then
  curl -fsSL --retry 3 --retry-all-errors -o "$folder/uninstall-root.sh" "$SOURCE/server/uninstall-root.sh" ||
    fail "The uninstall couldn’t download its other part from $SOURCE. Check this Mac is online, then run it again."
fi

# Each Prism.app here, and the ids its own files go by: its bundle's, or, with Prism gone already, the ones its files
# are named for.
apps='' ids=''
for app in /Applications/Prism.app "$HOME/Applications/Prism.app"; do
  if [ -x "$app/Contents/MacOS/MediaManager" ]; then
    apps="$apps$app
"
    id=$(defaults read "$app/Contents/Info" CFBundleIdentifier 2>/dev/null) && ids="$ids$id
"
  fi
done
if [ -z "$ids" ]; then
  for path in "$HOME"/Library/Preferences/*.MediaManager.plist "$HOME/Library/Application Support"/*.MediaManager \
              "$HOME"/Library/Caches/*.MediaManager; do
    [ ! -e "$path" ] || ids="$ids$(basename "$path" .plist)
"
  done
fi
ids=$(printf '%s' "$ids" | sort -u)
system_app=''
case $apps in /Applications/Prism.app*) system_app=/Applications/Prism.app ;; esac

# Prism's own files: each app, and its settings, pictures, offline downloads and the rest macOS keeps for it, a path a
# line.
prism_files() {
  printf '%s' "$apps"
  for id in $ids; do
    for path in "Library/Application Support/$id" "Library/Caches/$id" "Library/HTTPStorages/$id" \
                "Library/HTTPStorages/$id.binarycookies" "Library/WebKit/$id" \
                "Library/Saved Application State/$id.savedState" "Library/Preferences/$id.plist"; do
      [ ! -e "$HOME/$path" ] || echo "$HOME/$path"
    done
  done
}

# A command, ended after SECONDS, for one a slow disk can keep going, as du on a network disk: its status, or 143.
within() {
  seconds=$1
  shift
  "$@" &
  pid=$!
  (sleep "$seconds"; kill "$pid" 2>/dev/null) >/dev/null 2>&1 &
  watch=$!
  wait "$pid" && status=0 || status=$?
  kill "$watch" 2>/dev/null || true
  return "$status"
}
# The size of the paths on stdin, a line each, as Finder gives it, or nothing when du takes more than a minute.
size() {
  set --
  while IFS= read -r path; do
    [ ! -e "$path" ] || set -- "$@" "$path"
  done
  [ $# -gt 0 ] || { echo "0 KB"; return 0; }
  # du says 1 where it can't read a folder, and sizes the rest.
  sizes=$(within 60 du -sk "$@" 2>/dev/null) && status=0 || status=$?
  [ "$status" -le 1 ] || return 0
  printf '%s\n' "$sizes" | awk '{kb += $1} END {
    b = kb * 1024
    if (b >= 1e9) printf "%.1f GB", b / 1e9; else if (b >= 1e6) printf "%.0f MB", b / 1e6; else printf "%.0f KB", b / 1e3 }'
}
# A size, as " (SIZE)", where there is one.
sized() { [ -z "$1" ] || printf ' (%s)' "$1"; }
birth() { stat -f %B "$1" 2>/dev/null; }

# The media folder setup made, from its answers, and the folders setup made in it, by their names as setup wrote them:
# a Mac's disk ignores case, so in a home folder given as the media folder, movies is ~/Movies, which isn't setup's.
media_folder=''
if [ -f "$STATE/setup.json" ]; then
  media_folder=$(plutil -extract media raw -o - "$STATE/setup.json" 2>/dev/null) || media_folder=''
fi
media_parts=''
if [ -n "$media_folder" ] && [ -d "$media_folder" ]; then
  named=$(ls -1A "$media_folder" 2>/dev/null) || named=''
  for name in movies shows books downloads; do
    if [ -d "$media_folder/$name" ] && [ ! -L "$media_folder/$name" ] && printf '%s\n' "$named" | grep -qx "$name"; then
      media_parts="$media_parts $name"
    fi
  done
fi

# What setup and the server made outside ~/media-server, a line each: setup's caches, made while it ran, before it kept
# them inside; and, since setup began, Jellyfin's keys and the cache of Python entry points Bazarr's subtitle providers
# keep.
caches=''
if [ -d "$SERVER" ]; then
  since=$(($(birth "$SERVER") - 300))
  until=$(birth "$STATE/setup-added.txt") || until=''
  # A record begun as setup first ran was begun by a setup that kept its caches inside.
  if [ -n "$until" ] && [ "$until" -lt $((since + 360)) ]; then CACHES=''; fi
  for cache in $CACHES; do
    made=$(birth "$HOME/$cache") || continue
    if [ "$made" -ge "$since" ] && { [ -z "$until" ] || [ "$made" -lt "$until" ]; }; then
      caches="$caches$cache
"
    fi
  done
  # The keys Jellyfin signs its sign-ins with, which .NET keeps in the home folder, where setup installed Jellyfin.
  if plutil -extract installed.jellyfin raw -o - "$STATE/setup.json" >/dev/null 2>&1; then
    made=$(birth "$HOME/.aspnet/DataProtection-Keys") || made=''
    if [ -n "$made" ] && [ "$made" -ge "$since" ]; then caches="$caches.aspnet/DataProtection-Keys
"; fi
  fi
  made=$(birth "$HOME/Library/Caches/Python Entry Points") || made=''
  if [ -n "$made" ] && [ "$made" -ge "$since" ]; then caches="${caches}Library/Caches/Python Entry Points
"; fi
fi

keychain_items() {
  for service in Prism 'Media Manager' 'Media Manager signing'; do
    security find-generic-password -a admin -s "$service" >/dev/null 2>&1 && echo "$service"
  done
  return 0
}
front_door_key() { grep -s -n -F "MEDIA_MANAGER_CALLER=phone" "$HOME/.ssh/authorized_keys" | grep -F "$STATE/helper.py"; }

# What the root step says is here.
if $after_root; then
  rooted=''
else
  rooted=$(sh "$folder/uninstall-root.sh" list "$HOME" "$system_app") ||
    fail "The uninstall couldn’t read what setup installed: $rooted"
fi
has() { printf '%s\n' "$rooted" | grep -q "^$1\( \|\$\)"; }
words() { printf '%s\n' "$rooted" | sed -n "s/^$1 //p"; }
commas() {     # one, two and three
  awk 'NF {a[n++] = $0} END {for (i = 0; i < n; i++) printf "%s%s", a[i], (i == n - 2 ? " and " : i < n - 2 ? ", " : "")}'
}

# What will go, and what stays, a sentence each.
parts='' stays=''
part() { parts="$parts$1
"; }
stay() { stays="$stays$1
"; }
if [ -n "$(prism_files)" ]; then
  part "Prism, with its settings, pictures and offline downloads$(sized "$(prism_files | size)")"
fi
if has services || [ -d "$SERVER" ]; then
  part "The server’s services, and ~/media-server, with their apps, settings and logs$(sized "$(printf '%s\n' "$SERVER" "$LOGS" | size)")"
fi
has vpn && part "The VPN tunnel for downloads"
has tailscale && part "Tailscale, which setup installed: this Mac leaves your tailnet"
has serve && part "The server’s address on your tailnet (Tailscale stays)"
has 'cask jellyfin' && part "Jellyfin.app"
formulae=$(words formula)
if [ -n "$formulae" ]; then
  part "$(printf '%s\n' "$formulae" | grep -c .) Homebrew packages setup installed: $(printf '%s\n' "$formulae" | commas)"
fi
has homebrew && part "Homebrew, which setup installed"
has clt && part "Apple’s command line tools, which setup installed"
has power && part "This Mac’s sleep setting goes back to what it was before setup"
if [ -n "$(keychain_items)" ] || [ -e "$SIGNING" ]; then
  part "The server’s passwords and its signing keychain, in your Keychain"
fi
front_door_key >/dev/null && part "The front door’s key in ~/.ssh/authorized_keys"
if [ -n "$caches" ]; then
  # shellcheck disable=SC2088     # A tilde to read, not to expand.
  part "What setup and the server made outside ~/media-server: $(printf '%s' "$caches" | sed 's|^|~/|' | commas)"
fi
if has clt; then
  stay "macOS’s record of Apple’s command line tools, and their empty folder, /Library/Developer, which macOS keeps: Software Update may still offer the tools"
fi
if has power-kept; then
  stay "This Mac staying awake on power, which setup may have set: System Settings › Energy changes it"
fi
if has 'homebrew-stays'; then
  stay "Homebrew, which setup installed, as $(words homebrew-stays) of its packages aren’t setup’s"
fi
stay "Anything that was on this Mac before setup"
media_size='' media_stays=''
if [ -n "$media_parts" ]; then
  media_size=$(for name in $media_parts; do echo "$media_folder/$name"; done | size)
  media_stays="Your media in $media_folder: $(for name in $media_parts; do echo "$name"; done | commas)$(sized "$media_size"), unless you choose to delete it
"
fi

if $list; then
  printf '%s' "$parts" | sed -n 's/^./part &/p'
  printf '%s' "$stays" | sed -n 's/^./stays &/p'
  if [ -n "$media_parts" ]; then
    echo "media $media_folder"
    [ -z "$media_size" ] || echo "media-size $media_size"
  fi
  if has root; then echo root; fi
  exit 0
fi

if ! printf '%s' "$parts" | grep -q .; then
  echo "Prism isn’t on this Mac, and neither is a server setup made."
  [ "$progress" = - ] || echo end >> "$progress"
  exit 0
fi

# Asked, from the terminal, as piped this script's stdin is the script.
ask() {
  printf '%s ' "$1"
  answer=''
  read -r answer < /dev/tty || answer=''
  case $answer in [yY] | [yY][eE][sS]) return 0 ;; *) return 1 ;; esac
}
if ! $yes; then
  [ -r /dev/tty ] || fail "Nothing was removed: run it in Terminal, or add --yes."
  echo "This removes from this Mac:"
  printf '%s' "$parts" | sed 's/^/  • /'
  echo "These stay:"
  printf '%s' "$media_stays$stays" | sed 's/^/  • /'
  ask "Uninstall Prism? [y/N]" || { echo "Nothing was removed."; exit 0; }
  if [ -n "$media_parts" ] && [ -z "$media" ]; then
    # shellcheck disable=SC2086
    if ask "Also delete your media, $(for name in $media_parts; do echo "$name"; done | commas) in $media_folder$(sized "$media_size")? It can’t be undone. [y/N]"; then
      media=yes
    fi
  fi
fi
[ "$media" = yes ] || media=no

# Prism quits first, so it doesn't write its settings back after they go. Started by Prism, it quits itself later.
if [ -z "$wait" ] && pgrep -xq MediaManager; then
  echo "Quitting Prism."
  pkill -x MediaManager || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -xq MediaManager || break; sleep 1; done
fi

root_left=false
jellyfin=''
if has 'cask jellyfin'; then
  jellyfin=$(defaults read /Applications/Jellyfin.app/Contents/Info CFBundleIdentifier 2>/dev/null) || jellyfin=''
fi

# The root step, through sudo here, before anything else, so a password not given leaves everything as it was.
if ! $after_root; then
  if has root; then
    echo "The uninstall needs your Mac’s password once."
    sudo -v || fail "Nothing was removed: the uninstall needs your Mac’s password."
    run() { sudo /bin/sh "$@"; }
  else
    run() { /bin/sh "$@"; }
  fi
  status=0
  run "$folder/uninstall-root.sh" remove "$me" "$HOME" "$progress" "$system_app" || status=$?
  case $status in
    0) ;;
    3) root_left=true ;;     # It said what it left.
    *) fail "The uninstall stopped on something it didn’t expect, before Prism’s own files. Run it again: it goes on from there." ;;
  esac
elif [ "$progress" != - ] && grep -q '^left ' "$progress" 2>/dev/null; then
  root_left=true     # Prism ran it, and it said what it left.
fi
if $root_left; then LEFT="$LEFT
root"; fi

# The server's passwords in the login Keychain, and setup's signing keychain, which is on the search list.
if [ -n "$(keychain_items)" ] || [ -e "$SIGNING" ]; then
  step "Removing the server’s passwords from your Keychain."
  for service in Prism 'Media Manager' 'Media Manager signing'; do
    for _ in 1 2 3 4 5; do
      security delete-generic-password -a admin -s "$service" >/dev/null 2>&1 || break
    done
  done
  if [ -e "$SIGNING" ]; then
    security delete-keychain "$SIGNING" 2>/dev/null || rm -f "$SIGNING"
  fi
  [ -z "$(keychain_items)" ] || left "Some of the server’s passwords are still in your Keychain, named Prism or Media Manager."
fi

# The privacy settings macOS keeps for the server's programs.
for id in $(for name in $SIGNED; do echo "local.media-manager.$name"; done) $jellyfin; do
  tccutil reset All "$id" >/dev/null 2>&1 || true
done

if front_door_key >/dev/null; then
  step "Removing the front door’s key from ~/.ssh/authorized_keys."
  keys=$HOME/.ssh/authorized_keys
  if ! { awk -v state="$STATE/helper.py" '!(index($0, "MEDIA_MANAGER_CALLER=phone") && index($0, state))' "$keys" \
           > "$keys.prism" && chmod 600 "$keys.prism" && mv "$keys.prism" "$keys"; }; then
    rm -f "$keys.prism"
    left "The front door’s key is still in ~/.ssh/authorized_keys."
  fi
fi

if [ -n "$caches" ]; then
  step "Removing what setup and the server made outside ~/media-server."
  printf '%s' "$caches" > "$folder/caches"
  while IFS= read -r cache; do
    [ -n "$cache" ] || continue     # Never the home folder itself.
    rm -rf "${HOME:?}/$cache" 2>/dev/null || left "Some of ~/$cache is still there: macOS kept it from being removed."
  done < "$folder/caches"
  rmdir "$HOME/.aspnet" 2>/dev/null || true
fi

if [ -d "$SERVER" ] || [ -d "$LOGS" ]; then
  step "Removing ~/media-server."
  chmod -R u+w "$SERVER" 2>/dev/null || true
  if $root_left && [ -f "$STATE/setup-added.txt" ]; then
    # All but setup's record and its answers, in the folders they were made in, as the uninstall, run again, reads
    # what's setup's from them and from when the folder was made.
    for path in "$SERVER"/* "$SERVER"/.[!.]*; do
      [ "$path" = "$STATE" ] || rm -rf "$path" 2>/dev/null || true
    done
    for path in "$STATE"/* "$STATE"/.[!.]*; do
      case ${path##*/} in setup-added.txt | setup.json) ;; *) rm -rf "$path" 2>/dev/null || true ;; esac
    done
    rm -rf "$LOGS" 2>/dev/null || true
    left "Setup’s record of what it installed stays in ~/media-server, so the uninstall, run again, can remove what’s left."
  else
    rm -rf "$SERVER" "$LOGS" 2>/dev/null || true
    [ ! -e "$SERVER" ] || left "Some of ~/media-server is still there: macOS kept it from being removed."
  fi
fi

if [ "$media" = yes ] && [ -n "$media_parts" ]; then
  step "Deleting your media in $media_folder."
  for name in $media_parts; do
    chmod -R u+w "${media_folder:?}/$name" 2>/dev/null || true
    rm -rf "${media_folder:?}/$name" 2>/dev/null || left "Some of $media_folder/$name is still there."
  done
  # The folder too, where only what Finder leaves is left in it, but never the home folder.
  case ${media_folder%/} in
    "${HOME%/}" | '') ;;
    *) rm -f "$media_folder/.DS_Store" "$media_folder/.localized" 2>/dev/null || true
       rmdir "$media_folder" 2>/dev/null || true ;;
  esac
fi

# Prism's own files, once it has quit.
if [ -n "$wait" ]; then
  [ "$progress" = - ] || echo quit >> "$progress"
  for _ in $(seq 60); do kill -0 "$wait" 2>/dev/null || break; sleep 1; done
  kill "$wait" 2>/dev/null || true
fi
if [ -n "$(prism_files)$ids" ]; then
  step "Removing Prism."
  for id in $ids; do
    security delete-generic-password -a server -s "$id.pairing" >/dev/null 2>&1 || true
    defaults delete "$id" >/dev/null 2>&1 || true
    tccutil reset All "$id" >/dev/null 2>&1 || true
  done
  printf '%s' "$apps" | while IFS= read -r app; do
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" \
      >/dev/null 2>&1 || true
  done
  prism_files > "$folder/files"
  while IFS= read -r path; do
    rm -rf "$path" 2>/dev/null || true
  done < "$folder/files"
  printf '%s' "$apps" | while IFS= read -r app; do
    [ ! -d "$app" ] || echo "macOS kept Prism in $(dirname "$app"): drag it to the Trash."
  done > "$folder/kept"
  while IFS= read -r line; do left "$line"; done < "$folder/kept"
fi

[ "$progress" = - ] || echo end >> "$progress"
# Started by Prism, which has quit, it says so in a notification, or what's left in an alert, and then removes Prism's
# copy of it, which it ran from.
status=0
if [ -z "$LEFT" ]; then
  echo "Prism is uninstalled."
  [ -z "$wait" ] || osascript -e 'display notification "Prism is uninstalled." with title "Prism"' >/dev/null 2>&1 || true
else
  echo "Prism is uninstalled, but for what’s said above."
  if [ -n "$wait" ]; then
    said=$(grep '^left ' "$progress" 2>/dev/null | cut -c6- | sed 's/^/• /') || said=''
    osascript -e 'on run argv' \
      -e 'display alert "Prism is uninstalled, but for this:" message (item 1 of argv) giving up after 900' \
      -e 'end run' "$said" >/dev/null 2>&1 || true
  fi
  status=1
fi
if [ -n "$wait" ]; then
  case $source in */prism-uninstall-*) rm -rf "$source" ;; esac
fi
exit $status
