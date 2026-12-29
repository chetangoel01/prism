#!/bin/sh
# Everything setup does as root, each part only when it's asked for, so the Mac's password is asked once:
#
#     sudo sh server/as-root.sh PERSON PROGRESS [clt] [homebrew] [tailscale] \
#         [vpn CONFIG STATE QBITTORRENT_URL QBITTORRENT_INI] [power]
#
# clt installs Apple's command line tools as Homebrew's installer does; homebrew, Homebrew from its signed .pkg;
# tailscale, Homebrew's Tailscale with tailscaled as a root service, so it starts at boot without a login, and PERSON as
# its operator, so the sign-in and `tailscale serve` that follow run as PERSON; vpn, wireguard-go and wireguard-tools
# and the tunnel (install-vpn.sh, beside this file, with the arguments it takes); power keeps the Mac awake while it's
# plugged in (its display still sleeps), and where the Mac can, has it start up by itself after a power cut, as a Mac
# comes set to sleep, and a server asleep can't be reached. Homebrew's commands run as PERSON, as
# Homebrew refuses root. In Terminal, setup.py runs it with sudo; from Prism's setup window, setup.sh runs a copy that
# root checked against the hashes the app was built with. Each part appends its events to PROGRESS, setup's progress
# file, as PERSON, so the file stays theirs and root never writes through a link put in its place, and what it installed
# to setup-added.txt beside it, for the uninstall (uninstall-root.sh): `clt`, `homebrew`, `formula NAME` for each
# formula Homebrew installed, those that came with one too, and `power SLEEP AUTORESTART`, the values it changed, with
# AUTORESTART - where the Mac can't.
set -eu
[ "$(id -u)" = 0 ] || { echo "Run it with sudo."; exit 1; }
usage() {
  echo "Usage: sudo sh as-root.sh PERSON PROGRESS [clt] [homebrew] [tailscale] [vpn CONFIG STATE QBITTORRENT_URL QBITTORRENT_INI] [power]"
  exit 1
}
[ $# -ge 2 ] || usage
PERSON=$1 PROGRESS=$2
shift 2
HERE=$(cd "$(dirname -- "$0")" && pwd)
cd /     # Homebrew, run as PERSON, needs a folder PERSON can read.
BREW=/opt/homebrew/bin/brew
TAILSCALE=/opt/homebrew/bin/tailscale
CLT=/Library/Developer/CommandLineTools
# The team ID of the Developer ID that signs Homebrew's .pkg, read off pkgutil --check-signature of release 7.0.20.
HOMEBREW_TEAM=927JGANW46

clt=false homebrew=false tailscale=false vpn=false power=false
while [ $# -gt 0 ]; do
  case $1 in
    clt) clt=true ;;
    homebrew) homebrew=true ;;
    tailscale) tailscale=true ;;
    power) power=true ;;
    vpn) [ $# -ge 5 ] || usage; vpn=true CONFIG=$2 STATE=$3 QBITTORRENT=$4 INI=$5; shift 4 ;;
    *) usage ;;
  esac
  shift
done

# A JSON string's inside: backslashes and quotes escaped, lines joined by \n.
json() { printf '%s' "$1" | awk '{ gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); printf "%s%s", (NR > 1 ? "\\n" : ""), $0 }'; }

# STEP STATE DETAIL [ERROR]
event() {
  error=
  [ -z "${4:-}" ] || error=", \"error\": \"$(json "$4")\""
  printf '{"t": %s, "step": "%s", "state": "%s", "detail": "%s"%s}\n' "$(date +%s)" "$1" "$2" "$(json "$3")" "$error" |
    sudo -u "$PERSON" /bin/sh -c 'cat >> "$1"' sh "$PROGRESS"
}

step=password
stop() {
  echo "$1"
  event "$step" failed "" "$1"
  exit 1
}

as_person() { sudo -u "$PERSON" -H "$@"; }

missing() { ! as_person "$BREW" list "$@" >/dev/null 2>&1; }

ADDED=$(dirname -- "$PROGRESS")/setup-added.txt
added() { sudo -u "$PERSON" /bin/sh -c 'cat >> "$1"' sh "$ADDED"; }
formulae() { as_person "$BREW" list --formula -1 2>/dev/null; }
# The formulae installed since BEFORE, what formulae() said then, or - where it couldn't say, as lines of
# setup-added.txt; where it can't say, then or now, of NAMES, those asked for, the ones now installed. BEFORE comes in
# from the environment, as macOS's awk takes no line break in a -v value.
new_formulae() {
  before=$1
  shift
  if [ "$before" != - ] && now=$(formulae); then
    printf '%s\n' "$now" | BEFORE=$before awk '
      BEGIN {n = split(ENVIRON["BEFORE"], had, "\n"); for (i = 1; i <= n; i++) seen[had[i]] = 1}
      NF && !($0 in seen) {print "formula " $0}'
  else
    for name in "$@"; do
      if ! missing "$name"; then echo "formula $name"; fi
    done
  fi
}

event password done ""

if $clt; then
  step=clt
  event clt running "Installing Apple’s command line tools, which takes several minutes."
  # As Homebrew's installer does: this file makes softwareupdate list the tools.
  placeholder=/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
  touch "$placeholder"
  label=$(softwareupdate -l 2>/dev/null | grep -B 1 -E 'Command Line Tools' | awk -F'*' '/^ *\*/ {print $2}' |
          sed -e 's/^ *Label: //' -e 's/^ *//' | sort -V | tail -n 1)
  [ -z "$label" ] || softwareupdate -i "$label" || true
  rm -f "$placeholder"
  [ -e "$CLT/usr/bin/git" ] || stop "Apple’s command line tools didn’t install. Install them with \`xcode-select --install\` in Terminal, then run setup again."
  xcode-select --switch "$CLT"
  echo clt | added
  event clt done ""
fi

if $homebrew; then
  step=homebrew
  event homebrew running "Installing Homebrew."
  # In a folder only root can change, so the package checked is the one installed.
  folder=$(mktemp -d /tmp/media-manager-homebrew.XXXXXX)
  trap 'rm -rf "$folder"' EXIT
  # GitHub's download can break off partway, and curl's own retries leave a reset connection alone. A package cut short
  # reads as unsigned, so each try is downloaded and checked whole, three at most.
  signed=false
  signature=
  for try in 1 2 3; do
    rm -f "$folder/Homebrew.pkg"
    if curl -fsSL --retry 3 --retry-all-errors -o "$folder/Homebrew.pkg" \
         https://github.com/Homebrew/brew/releases/latest/download/Homebrew.pkg; then
      signature=$(pkgutil --check-signature "$folder/Homebrew.pkg" 2>&1) || true
      echo "Homebrew.pkg, try $try, $(stat -f %z "$folder/Homebrew.pkg") bytes:"
      echo "$signature"
      if printf '%s\n' "$signature" | grep -q 'Status: signed by a developer certificate issued by Apple for distribution' &&
         printf '%s\n' "$signature" | grep -qE "^ *1\. Developer ID Installer: .*\($HOMEBREW_TEAM\)$"; then
        signed=true
        break
      fi
    fi
    [ "$try" = 3 ] || sleep 5
  done
  if ! $signed; then
    # A status means pkgutil read a whole package, and it isn't Homebrew's.
    printf '%s\n' "$signature" | grep -q 'Status:' &&
      stop "The Homebrew package setup downloaded isn’t signed by Homebrew, so setup didn’t install it. Run setup again; if it happens again, install Homebrew from brew.sh, then run setup again."
    stop "Setup couldn’t download Homebrew whole. Check the Mac is online, then run setup again."
  fi
  installer -pkg "$folder/Homebrew.pkg" -target / || stop "Homebrew’s installer failed. Run setup again."
  [ -x "$BREW" ] || stop "Homebrew didn’t install. Run setup again."
  echo homebrew | added
  event homebrew done ""
fi

if $tailscale; then
  step=tailscale
  event tailscale running "Installing Tailscale."
  if missing tailscale; then
    before=$(formulae) || before=-
    # What it installed goes in the record also where it then failed.
    if ! as_person "$BREW" install --quiet tailscale; then
      new_formulae "$before" tailscale | added
      stop "Homebrew couldn’t install Tailscale. Run setup again."
    fi
    new_formulae "$before" tailscale | added
  fi
  # Root has no Homebrew cache to read the formula from, so it reads PERSON's. What it leaves there, PERSON's next brew
  # rewrites.
  cache=$(as_person "$BREW" --cache)
  env HOME=/var/root HOMEBREW_CACHE="$cache" "$BREW" services start tailscale ||
    stop "Tailscale’s service didn’t start. Run setup again."
  # tailscaled takes a moment to start answering.
  for _ in $(seq 30); do
    "$TAILSCALE" set --operator="$PERSON" 2>/dev/null && break
    sleep 1
  done
  "$TAILSCALE" set --operator="$PERSON" || stop "Tailscale didn’t start answering. Run setup again."
fi

if $vpn; then
  step=vpn
  event vpn running "Installing the VPN tunnel."
  if missing wireguard-go wireguard-tools; then
    wanted=$(for name in wireguard-go wireguard-tools; do if missing "$name"; then echo "$name"; fi; done)
    before=$(formulae) || before=-
    # shellcheck disable=SC2086     # One word each.
    if ! as_person "$BREW" install --quiet wireguard-go wireguard-tools; then
      new_formulae "$before" $wanted | added
      stop "Homebrew couldn’t install WireGuard. Run setup again."
    fi
    # shellcheck disable=SC2086
    new_formulae "$before" $wanted | added
  fi
  # Its last line says why: the address clash, or where its log is.
  if said=$(sh "$HERE/install-vpn.sh" "$CONFIG" "$STATE" "$QBITTORRENT" "$INI" 2>&1); then
    echo "$said"
    event vpn done "The VPN is up."
  else
    echo "$said"
    stop "$(printf '%s\n' "${said:-The VPN didn’t come up.}" | tail -n 1) Run setup again once that’s fixed."
  fi
fi

# Last, and never a reason to stop: the server works without it, only not while the Mac sleeps. It has no row of its own
# in the app, so it writes no event.
if $power; then
  # The values before, the first time, for the uninstall to put back.
  if ! grep -q '^power ' "$ADDED" 2>/dev/null; then
    restart=-
    if pmset -g cap | grep -qw autorestart; then
      restart=$(pmset -g custom | awk '/^[^ \t]/ {ac = /^AC Power/} ac && $1 == "autorestart" {print $2; exit}')
    fi
    asleep=$(pmset -g custom | awk '/^[^ \t]/ {ac = /^AC Power/} ac && $1 == "sleep" {print $2; exit}')
    echo "power ${asleep:--} ${restart:--}" | added
  fi
  pmset -c sleep 0 || echo "pmset couldn’t keep this Mac awake on power."
  if pmset -g cap | grep -qw autorestart; then
    pmset -a autorestart 1 || echo "pmset couldn’t have this Mac start up after a power cut."
  fi
fi
