#!/bin/sh
# The part of uninstalling (uninstall.sh) that can need root, in one step, so the Mac's password is asked once, and
# before anything is removed, so a password not given leaves everything as it was:
#
#     sh server/uninstall-root.sh list HOME [APP]
#     sudo sh server/uninstall-root.sh remove PERSON HOME PROGRESS [APP]
#
# list needs no root and changes nothing. It prints what remove would take off this Mac, a line each, and `root` last
# when any of it needs root, in which case remove runs as root; otherwise it runs as PERSON, whose home is HOME:
#
#     services             the server's LaunchAgents (local.media-manager.*), stopped and removed
#     vpn                  the VPN tunnel: its LaunchDaemon, the folder only root changes and its log
#     tailscale            Tailscale, which setup installed: this Mac signs out of the tailnet, its service stops
#     serve                the front door's entries in `tailscale serve`, on a Tailscale that stays
#     cask NAME            a Homebrew cask setup installed (Jellyfin)
#     formula NAME         a Homebrew formula setup installed, or that came with one
#     homebrew             Homebrew itself, which setup installed, and which holds nothing else
#     homebrew-stays N     Homebrew, which setup installed, stays: it holds N packages setup didn't
#     clt                  Apple's command line tools, which setup installed, with Homebrew gone
#     power SLEEP RESTART  the sleep on power, and the start after a power cut, as they were before setup
#     power-kept           this Mac kept awake on power, as setup may have set it before it kept a record: it stays
#     firewall PATH        a program of the server's the application firewall lists
#     app PATH             Prism.app, in a folder PERSON can't change
#
# Only what setup added comes off. Setup writes what it installs outside ~/media-server to
# ~/media-server/state/setup-added.txt (as-root.sh, setup.sh and setup.py's brew()), so what was on the Mac before
# stays: `homebrew`, `clt`, `formula NAME`, `cask NAME`, and `power SLEEP RESTART`, the values it changed. The record is
# the person's to change, and root acts on it, so `homebrew` and `clt` count only where their receipts say they were
# installed after setup began. A server set up before setup kept that record has the rest by when each was installed:
# since setup first made ~/media-server (from five minutes before, for a clock that moved) and before the record began,
# Homebrew and the command line tools by their package receipts, and a formula by its INSTALL_RECEIPT.json, when it's
# one setup installs or came with one. Jellyfin's cask is setup's when setup.json says setup installed Jellyfin, as
# setup never takes over one it didn't.
#
# remove goes in order: the services stop first, so nothing they run is taken from under them; Tailscale signs out while
# it still answers; Homebrew's packages go as PERSON, as Homebrew refuses root, all at once, or where one is needed by a
# package that stays, each it can; Homebrew goes only once nothing else is in it, and Apple's tools only once Homebrew,
# which needs them, is gone. A part that can't be done is said, and the rest go on: it exits 3 when something was left,
# apart from any other failure, after which uninstall.sh removes nothing. What it does goes to PROGRESS ("-" for none)
# as PERSON, a line each, `step SENTENCE` or `left SENTENCE`, as uninstall.sh and Prism follow it, and to stdout.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
BREW=/opt/homebrew/bin/brew
CELLAR=/opt/homebrew/Cellar
CASKROOM=/opt/homebrew/Caskroom
CLT=/Library/Developer/CommandLineTools
VPN_LABEL=local.media-manager.vpn
VPN_PLIST=/Library/LaunchDaemons/$VPN_LABEL.plist
VPN_PARENT="/Library/Application Support/Media Manager"
VPN_LOG=/Library/Logs/media-manager-vpn.log
# The formulae setup installs by name (the rest come with them): setup.sh's Python, as-root.sh's, and setup.py's.
KNOWN='python@3.* node@22 ffmpeg qrencode unar uv cmake ninja pkgconf boost libtorrent-rasterbar qtbase qttools tailscale
wireguard-go wireguard-tools'
# The server's LaunchAgents, by the label's end: each service, the weekly update, and setup's own jobs.
AGENTS='jellyfin radarr sonarr prowlarr bazarr seerr audiobookshelf shelfmark qbittorrent frontdoor update setup media media-check'

usage() {
  echo "Usage: sh uninstall-root.sh list HOME [APP]"
  echo "       sudo sh uninstall-root.sh remove PERSON HOME PROGRESS [APP]"
  exit 2
}
[ $# -ge 2 ] || usage
MODE=$1
case $MODE in
  list) HOMEDIR=$2 APP=${3:-} PERSON=$(id -un) PROGRESS=- ;;
  remove) [ $# -ge 4 ] || usage; PERSON=$2 HOMEDIR=$3 PROGRESS=$4 APP=${5:-} ;;
  *) usage ;;
esac
ROOT=false
[ "$(id -u)" != 0 ] || ROOT=true
if ! $ROOT && [ "$PERSON" != "$(id -un)" ]; then
  echo "Run it as $PERSON, or with sudo."
  exit 2
fi
[ -d "$HOMEDIR" ] && [ "$(stat -f %Su "$HOMEDIR")" = "$PERSON" ] || { echo "$HOMEDIR isn't $PERSON's home."; exit 2; }
UID_OF=$(id -u "$PERSON")
SERVER=$HOMEDIR/media-server
RECORD=$SERVER/state/setup-added.txt
cd /     # Homebrew, run as PERSON, needs a folder PERSON can read.

as_person() {
  if $ROOT; then sudo -u "$PERSON" -H "$@"; else "$@"; fi
}

brew_() {
  as_person env HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1 \
    HOMEBREW_NO_ANALYTICS=1 "$BREW" "$@"
}

# What remove does, said, and in PROGRESS for whoever follows it, written as PERSON, so the file stays theirs and root
# never writes through a link put in its place.
tell() {
  printf '%s\n' "$2"
  [ "$PROGRESS" = - ] || printf '%s %s\n' "$1" "$2" | as_person /bin/sh -c 'cat >> "$1"' sh "$PROGRESS"
}
step() { tell step "$1"; }
LEFT=0
left() {
  LEFT=3
  tell left "$1"
}
# All a program said when it failed, for whoever looks into what was left: here, or in PROGRESS, where Prism skips it.
detail() {
  if [ "$PROGRESS" = - ]; then
    printf '%s\n' "$1" | sed 's/^/    /'
  else
    printf '%s\n' "$1" | sed 's/^/detail /' | as_person /bin/sh -c 'cat >> "$1"' sh "$PROGRESS"
  fi
}
# Homebrew's own words for why: its last error, or its last line. It prints errors at once and the rest when it ends.
why() { printf '%s\n' "$1" | awk 'NF {last = $0} /^Error: / {error = substr($0, 8)} END {print error != "" ? error : last}'; }

birth() { stat -f %B "$1" 2>/dev/null; }

# When setup began on this Mac (its folder's birth, five minutes early for a clock that moved), and when its record
# did: what setup installed in between is found by when it was installed. Without the folder, setup never ran here.
SINCE='' UNTIL='' BEGAN=''
if [ -d "$SERVER" ]; then
  SINCE=$(($(birth "$SERVER") - 300))
  BEGAN=$SINCE
  UNTIL=$(birth "$RECORD") || UNTIL=''
  UNTIL=${UNTIL:-9999999999}
  # A record begun as setup first ran, as setup.sh begins it, leaves nothing to find by time.
  if [ "$UNTIL" -lt $((SINCE + 360)) ]; then SINCE=''; fi
fi

recorded() { [ ! -f "$RECORD" ] || awk -v kind="$1" '$1 == kind {print $2}' "$RECORD"; }

# Whether a time is in setup's unrecorded time.
unrecorded() { [ -n "$SINCE" ] && [ "${1%.*}" -ge "$SINCE" ] && [ "${1%.*}" -lt "$UNTIL" ]; }

# A package receipt's install time, as pkgutil gives it.
installed_at() { pkgutil --pkg-info "$1" 2>/dev/null | awk '$1 == "install-time:" {print $2}'; }

added_formulae() {
  [ -d "$CELLAR" ] || return 0
  {
    recorded formula
    for receipt in "$CELLAR"/*/*/INSTALL_RECEIPT.json; do
      [ -f "$receipt" ] || continue
      name=$(basename "$(dirname "$(dirname "$receipt")")")
      time=$(plutil -extract time raw -o - "$receipt" 2>/dev/null) || continue
      unrecorded "$time" || continue
      known=false
      for pattern in $KNOWN; do
        # shellcheck disable=SC2254     # A pattern, as python@3.*.
        case $name in $pattern) known=true ;; esac
      done
      $known || [ "$(plutil -extract installed_as_dependency raw -o - "$receipt" 2>/dev/null)" = true ] || continue
      echo "$name"
    done
  } | sort -u | while read -r name; do
    [ ! -d "$CELLAR/$name" ] || echo "$name"
  done
}

added_casks() {
  {
    recorded cask
    if plutil -extract installed.jellyfin raw -o - "$SERVER/state/setup.json" >/dev/null 2>&1; then
      echo jellyfin
    fi
  } | sort -u | while read -r name; do
    [ ! -d "$CASKROOM/$name" ] || echo "$name"
  done
}

added() {     # homebrew or clt, by its receipt, PKG: recorded and installed since setup began, or in its unrecorded time
  time=$(installed_at "$2")
  [ -n "$time" ] || return 1
  if [ -f "$RECORD" ] && grep -qx "$1" "$RECORD"; then
    [ -n "$BEGAN" ] && [ "${time%.*}" -ge "$BEGAN" ]
  else
    unrecorded "$time"
  fi
}

# The first values setup's power part found, which it changed.
power_before() { [ ! -f "$RECORD" ] || awk '$1 == "power" {print $2, $3; exit}' "$RECORD"; }

ac() { pmset -g custom 2>/dev/null | awk -v key="$1" '/^[^ \t]/ {on = /^AC Power/} on && $1 == key {print $2; exit}'; }

tailscale_cli() {
  for path in /opt/homebrew/bin/tailscale /Applications/Tailscale.app/Contents/MacOS/Tailscale; do
    if [ -x "$path" ]; then
      echo "$path"
      return
    fi
  done
}

# The front door's entries in serve, as install-frontdoor.sh adds them: HTTPS at / to its port, and the tailnet forward.
serve_entries() {
  cli=$(tailscale_cli)
  [ -n "$cli" ] || return 0
  status=$(as_person "$cli" serve status --json 2>/dev/null) || return 0
  printf '%s\n' "$status" | grep -q '"Proxy": *"http://127.0.0.1:4171"' && echo https
  printf '%s\n' "$status" | grep -q '"TCPForward": *"127.0.0.1:4172"' && echo tcp
  return 0
}

# Homebrew's LaunchDaemon for tailscaled, by the name it has had and has.
tailscale_daemons() {
  for plist in /Library/LaunchDaemons/homebrew.mxcl.tailscale.plist /Library/LaunchDaemons/sh.brew.tailscale.plist; do
    [ ! -e "$plist" ] || basename "$plist"
  done
}

# What a folder holds, by name.
entries() {
  for path in "$1"/*; do
    [ ! -e "$path" ] || basename "$path"
  done
}

# The server's own programs, wherever the application firewall lists them.
firewall_entries() {
  [ -d "$SERVER" ] || return 0
  /usr/libexec/ApplicationFirewall/socketfilterfw --listapps 2>/dev/null |
    sed -n 's/^[0-9]* *: *//p' | sed 's/[[:space:]]*$//' |
    while IFS= read -r path; do
      case $path in
        "$SERVER"/*) echo "$path" ;;
        /Applications/Jellyfin.app*) [ -z "$JELLYFIN" ] || echo "$path" ;;
      esac
    done
}

# What's here to remove, as list prints it.
FORMULAE=$(added_formulae)
CASKS=$(added_casks)
JELLYFIN=
printf '%s\n' "$CASKS" | grep -qx jellyfin && JELLYFIN=yes
OTHERS=0
if [ -x "$BREW" ]; then
  OTHERS=$( {
    entries "$CELLAR" | grep -v -x -F "$(printf '%s\n' "$FORMULAE" | grep . || echo /)" || true
    entries "$CASKROOM" | grep -v -x -F "$(printf '%s\n' "$CASKS" | grep . || echo /)" || true
  } | grep -c . || true)
fi
HOMEBREW='' CLT_GOES='' TAILSCALE=''
if [ -x "$BREW" ] && added homebrew sh.brew.homebrew; then
  if [ "$OTHERS" = 0 ]; then HOMEBREW=goes; else HOMEBREW=stays; fi
fi
if [ -e "$CLT/usr/bin/git" ] && added clt com.apple.pkg.CLTools_Executables && { [ ! -x "$BREW" ] || [ "$HOMEBREW" = goes ]; }; then
  CLT_GOES=yes
fi
printf '%s\n' "$FORMULAE" | grep -qx tailscale && TAILSCALE=yes
POWER=$(power_before) || POWER=
if [ -n "$POWER" ]; then     # Only where it's still as setup left it.
  [ "$(ac sleep)" = 0 ] || POWER=
fi

if [ "$MODE" = list ]; then
  root=false
  ls "$HOMEDIR"/Library/LaunchAgents/local.media-manager.*.plist >/dev/null 2>&1 && echo services
  if [ -e "$VPN_PLIST" ] || [ -e "$VPN_PARENT" ] || [ -e "$VPN_LOG" ]; then
    echo vpn
    root=true
  fi
  if [ -n "$TAILSCALE" ]; then
    echo tailscale
    if [ -n "$(tailscale_daemons)" ] || [ -e /Library/Tailscale ]; then root=true; fi
  elif [ -n "$(serve_entries)" ]; then
    echo serve
  fi
  printf '%s\n' "$CASKS" | sed -n 's/^./cask &/p'
  printf '%s\n' "$FORMULAE" | sed -n 's/^./formula &/p'
  case $HOMEBREW in
    goes) echo homebrew; root=true ;;
    stays) echo "homebrew-stays $OTHERS" ;;
  esac
  if [ -n "$CLT_GOES" ]; then
    echo clt
    root=true
  fi
  if [ -n "$POWER" ]; then
    echo "power $POWER"
    root=true
  elif [ -d "$SERVER" ] && ! grep -q '^power ' "$RECORD" 2>/dev/null && [ "$(ac sleep)" = 0 ]; then
    echo power-kept     # Kept awake, by setup before it kept a record, or by the person.
  fi
  firewall_entries | while IFS= read -r path; do echo "firewall $path"; done
  [ -z "$(firewall_entries)" ] || root=true
  if [ -n "$APP" ] && [ -d "$APP" ] && ! as_person test -w "$(dirname "$APP")"; then
    echo "app $APP"
    root=true
  fi
  if $root; then echo root; fi
  exit 0
fi

# remove

# The services, first, so nothing they run goes from under them: each LaunchAgent booted out, the programs it left
# running ended, and its plist removed, so a later step that fails can't bring them back at the next login.
plists=$(ls "$HOMEDIR"/Library/LaunchAgents/local.media-manager.*.plist 2>/dev/null || true)
if [ -n "$plists" ] || [ -d "$SERVER" ]; then
  step "Stopping the server’s services."
  labels=$(for name in $AGENTS; do echo "local.media-manager.$name"; done
           printf '%s\n' "$plists" | sed -n 's#.*/\(local\.media-manager\.[^/]*\)\.plist$#\1#p')
  for label in $(printf '%s\n' "$labels" | sort -u); do
    launchctl bootout "gui/$UID_OF/$label" 2>/dev/null || true
  done
  if [ -d "$SERVER" ]; then
    pkill -U "$UID_OF" -f "$SERVER/" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      pgrep -U "$UID_OF" -f "$SERVER/" >/dev/null 2>&1 || break
      sleep 1
    done
    pkill -9 -U "$UID_OF" -f "$SERVER/" 2>/dev/null || true
  fi
  printf '%s\n' "$plists" | while IFS= read -r plist; do
    [ -z "$plist" ] || as_person rm -f "$plist"
  done
fi

# The VPN tunnel: its daemon takes the tunnel down as it stops (vpn.py).
if [ -e "$VPN_PLIST" ] || [ -e "$VPN_PARENT" ] || [ -e "$VPN_LOG" ]; then
  if $ROOT; then
    step "Removing the VPN tunnel."
    launchctl bootout "system/$VPN_LABEL" 2>/dev/null || true
    pkill -f "$VPN_PARENT/vpn/wireguard-go" 2>/dev/null || true
    rm -rf "$VPN_PLIST" "$VPN_PARENT" "$VPN_LOG"
  else
    left "The VPN tunnel needs your Mac’s password to remove. Run the uninstall again in Terminal."
  fi
fi

# Tailscale: setup's signs this Mac out and stops, and its state goes; one that was here before keeps everything but
# the front door's entries.
CLI=$(tailscale_cli)
if [ -n "$TAILSCALE" ]; then
  step "Signing this Mac out of Tailscale."
  [ -z "$CLI" ] || as_person "$CLI" logout >/dev/null 2>&1 || "$CLI" logout >/dev/null 2>&1 || true
  if [ -n "$(tailscale_daemons)" ] || [ -e /Library/Tailscale ]; then
    if $ROOT; then
      # As as-root.sh started it: root has no Homebrew cache to read the formula from, so it reads PERSON's.
      cache=$(as_person "$BREW" --cache 2>/dev/null) || cache=
      env HOME=/var/root HOMEBREW_CACHE="$cache" HOMEBREW_NO_AUTO_UPDATE=1 "$BREW" services stop tailscale \
        >/dev/null 2>&1 || true
      for plist in $(tailscale_daemons); do
        launchctl bootout "system/${plist%.plist}" 2>/dev/null || true
        rm -f "/Library/LaunchDaemons/$plist"
      done
      pkill -x tailscaled 2>/dev/null || true
      rm -rf /Library/Tailscale /var/run/tailscaled.socket /opt/homebrew/var/log/tailscaled.log
      # brew services, run as root, took root's ownership of the formula's paths, which PERSON's brew then can't remove.
      owner=$(stat -f %Su "$CELLAR")
      [ ! -d "$CELLAR/tailscale" ] || chown -R "$owner" "$CELLAR/tailscale"
      for link in /opt/homebrew/opt/tailscale /opt/homebrew/var/homebrew/linked/tailscale; do
        [ ! -L "$link" ] || chown -h "$owner" "$link"
      done
    else
      left "Tailscale’s service needs your Mac’s password to remove. Run the uninstall again in Terminal."
    fi
  fi
elif [ -n "$CLI" ]; then
  entries=$(serve_entries)
  if [ -n "$entries" ]; then
    step "Taking the server off your tailnet."
    case $entries in *https*) as_person "$CLI" serve --https=443 --set-path=/ off >/dev/null 2>&1 || true ;; esac
    case $entries in *tcp*) as_person "$CLI" serve --tcp=4172 off >/dev/null 2>&1 || true ;; esac
    [ -z "$(serve_entries)" ] ||
      left "Tailscale still shares the server: \`tailscale serve --tcp=4172 off\` and \`tailscale serve --https=443 off\` take it off."
  fi
fi

# Homebrew's packages, as PERSON. All at once, when no package that stays needs any of them; otherwise Homebrew
# refuses them all, and each that can go goes, dependents first, until a round takes none.
if [ -x "$BREW" ] && [ -n "$FORMULAE$CASKS" ]; then
  step "Removing what setup installed with Homebrew."
  # A cask with what its app keeps outside ~/media-server, which Homebrew moves to the Trash (--zap), or, where that
  # can't be done, without, past whatever the first try left half done (--force).
  for cask in $CASKS; do
    if ! first=$(brew_ uninstall --zap --cask "$cask" 2>&1) && [ -d "$CASKROOM/$cask" ]; then
      if said=$(brew_ uninstall --force --cask "$cask" 2>&1); then
        [ "$PROGRESS" = - ] || detail "$first"
      else
        detail "$first"
        detail "$said"
        left "Homebrew couldn’t remove $cask: $(why "$said")"
      fi
    fi
    # What a zap that stopped half way keeps in /tmp ("Temporary files retained at").
    for folder in /private/tmp/cask-"$cask"-*; do
      [ ! -d "$folder" ] || [ "$(stat -f %Su "$folder")" != "$PERSON" ] || as_person rm -rf "$folder"
    done
  done
  # shellcheck disable=SC2086     # One word each.
  if [ -n "$FORMULAE" ] && ! brew_ uninstall --formula $FORMULAE >/dev/null 2>&1; then
    remaining=$FORMULAE
    while :; do
      before=$remaining
      for name in $remaining; do
        brew_ uninstall --formula "$name" >/dev/null 2>&1 || true
      done
      remaining=$(for name in $remaining; do [ ! -d "$CELLAR/$name" ] || echo "$name"; done)
      [ -n "$remaining" ] && [ "$remaining" != "$before" ] || break
    done
    if [ -n "$remaining" ]; then
      left "These stay in Homebrew, as other packages need them: $(printf '%s\n' "$remaining" | paste -sd ' ' -)."
    fi
  fi
  if [ "$HOMEBREW" != goes ]; then
    # Their downloads, in Homebrew's cache, which stays.
    # shellcheck disable=SC2086
    brew_ cleanup $FORMULAE $CASKS >/dev/null 2>&1 || true
  fi
fi

# Homebrew itself, once nothing is left in it, as its own uninstall script removes it: the prefix, the line its package
# adds to PATH, its receipt, and its caches and logs, PERSON's and root's (brew services ran as root).
if [ "$HOMEBREW" = goes ]; then
  if [ -n "$(entries "$CELLAR"; entries "$CASKROOM")" ]; then
    HOMEBREW=stays
    left "Homebrew stays: packages it still holds need it."
  elif $ROOT; then
    step "Removing Homebrew."
    rm -rf /opt/homebrew
    rmdir /opt 2>/dev/null || true     # Homebrew's package made it; a Mac comes without.
    grep -qx /opt/homebrew/bin /etc/paths.d/homebrew 2>/dev/null && rm -f /etc/paths.d/homebrew
    pkgutil --forget sh.brew.homebrew >/dev/null 2>&1 || true
    rm -rf /Library/Caches/Homebrew /var/root/Library/Caches/Homebrew /var/root/Library/Logs/Homebrew
    as_person rm -rf "$HOMEDIR/Library/Caches/Homebrew" "$HOMEDIR/Library/Logs/Homebrew" "$HOMEDIR/.cache/Homebrew" \
      "$HOMEDIR/.homebrew"
  else
    HOMEBREW=stays
    left "Homebrew needs your Mac’s password to remove. Run the uninstall again in Terminal."
  fi
fi

# Apple's command line tools, once Homebrew, which needs them, is gone: their folder, their receipts, and the path
# xcode-select was switched to. macOS keeps the receipts in /Library/Apple (pkgutil --forget says it forgot them), and
# its system policy keeps the empty /Library/Developer, so Software Update may still offer the tools.
if [ -n "$CLT_GOES" ] && { [ ! -x "$BREW" ] || [ "$HOMEBREW" = goes ]; }; then
  if $ROOT; then
    step "Removing Apple’s command line tools."
    said=$(rm -rf "$CLT" 2>&1) || detail "$said"
    [ ! -e "$CLT" ] || left "Some of Apple’s command line tools are still in $CLT: macOS kept them from being removed."
    for receipt in $(pkgutil --pkgs 2>/dev/null | grep -E '^com\.apple\.pkg\.CLTools_' || true); do
      said=$(pkgutil --forget "$receipt" 2>&1) || [ "$PROGRESS" = - ] || detail "pkgutil --forget $receipt: $said"
      [ "$PROGRESS" = - ] || ! pkgutil --pkg-info "$receipt" >/dev/null 2>&1 || detail "macOS kept the receipt $receipt."
    done
    xcode-select --reset 2>/dev/null || true
    link=$(readlink /var/db/xcode_select_link 2>/dev/null) || link=
    if [ -n "$link" ] && [ ! -e "$link" ]; then rm -f /var/db/xcode_select_link; fi
    if [ -d /Library/Developer ] && [ -z "$(ls -A /Library/Developer)" ]; then
      said=$(rmdir /Library/Developer 2>&1) || [ "$PROGRESS" = - ] || detail "$said"
    fi
  else
    left "Apple’s command line tools need your Mac’s password to remove. Run the uninstall again in Terminal."
  fi
fi

# The power settings setup changed, back as they were, where they're still as it left them.
if [ -n "$POWER" ]; then
  if $ROOT; then
    step "Letting this Mac sleep on power again, as it did before setup."
    # shellcheck disable=SC2086     # Two words.
    set -- $POWER
    # Quietly: pmset warns about the display's and disk's sleep, which are as they were.
    case $1 in *[!0-9]* | '') ;; *) pmset -c sleep "$1" >/dev/null 2>&1 || left "pmset couldn’t set this Mac’s sleep back." ;; esac
    case $2 in
      0 | 1) if [ "$(ac autorestart)" = 1 ]; then pmset -a autorestart "$2" >/dev/null 2>&1 || true; fi ;;
    esac
  else
    left "This Mac’s sleep needs your Mac’s password to set back, in System Settings › Energy."
  fi
fi

# The application firewall's entries for the server's programs, which macOS added as they first took connections.
if $ROOT; then
  firewall_entries | while IFS= read -r path; do
    /usr/libexec/ApplicationFirewall/socketfilterfw --remove "$path" >/dev/null 2>&1 || true
  done
fi

# Prism, where PERSON can't remove it; otherwise uninstall.sh does, last.
if [ -n "$APP" ] && [ -d "$APP" ] && ! as_person test -w "$(dirname "$APP")"; then
  if $ROOT && [ -x "$APP/Contents/MacOS/MediaManager" ]; then
    step "Removing Prism."
    rm -rf "$APP" 2>/dev/null || left "macOS kept Prism in $(dirname "$APP"): drag it to the Trash."
  else
    left "Prism needs your Mac’s password to remove from $(dirname "$APP")."
  fi
fi

exit $LEFT
