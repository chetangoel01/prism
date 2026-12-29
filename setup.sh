#!/bin/sh
# Sets up a Prism server on this Mac, or on Linux in Docker, in one line:
#
#     curl -fsSL https://raw.githubusercontent.com/chetangoel01/prism/main/setup.sh | sh
#
# or, from a copy of the repository, `sh setup.sh`. This part only checks the computer, installs Homebrew's Python on a
# Mac (the one the helper runs on) and finds server/; server/setup.py does the rest. On Linux, Python 3.10, Docker
# Engine and Tailscale are the person's to install, as their install differs on each distribution, as Homebrew is on a
# Mac; compose comes with the server's image. Piped, this script's stdin is the script itself,
# so setup.py reads the answers from the terminal, and server/ comes from the repository's archive, or from the one
# MEDIA_MANAGER_ARCHIVE names (a fork's, or the VM test's). Safe to run again.
#
# Prism's setup window runs `sh setup.sh --answers FILE` from its own copy of setup.sh and server/, as a LaunchAgent
# with no terminal. Before setup.py, it does everything that needs root in one step (server/as-root.sh: Apple's command
# line tools, Homebrew, Tailscale's service and the VPN tunnel, each only when it's missing), through macOS's own
# password dialog, after root has checked its copies of the files it runs against the hashes in
# MEDIA_MANAGER_ROOT_SHA256, which come from the app's signed bundle. Then it becomes setup.py, which takes the answers
# from FILE.
#
# Both ways, setup writes its progress to ~/media-server/state/setup-progress.jsonl, one JSON event per line, for the
# app: this script starts the file, and everything after it appends. On a Mac, what it installs outside ~/media-server
# goes to setup-added.txt beside it, for the uninstall (server/uninstall-root.sh), which removes only what was there:
# this script makes the file, once, so when it was made says when the list began.
set -eu
ARCHIVE=${MEDIA_MANAGER_ARCHIVE:-https://github.com/chetangoel01/prism/archive/refs/heads/main.tar.gz}
BREW=/opt/homebrew/bin/brew
STATE=$HOME/media-server/state
PROGRESS=$STATE/setup-progress.jsonl
LOG=$HOME/Library/Logs/media-server/setup.log
ADDED=$STATE/setup-added.txt
FREE=10     # GB setup needs: 6.2 at most with a VPN config, measured in the VM, and room for Homebrew's updates.
ANSWERS= mode=terminal
if [ "${1:-}" = --answers ] && [ $# = 2 ]; then
  ANSWERS=$2 mode=app
fi

# A JSON string's inside: backslashes and quotes escaped, lines joined by \n.
json() { printf '%s' "$1" | awk '{ gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); printf "%s%s", (NR > 1 ? "\\n" : ""), $0 }'; }

# STEP STATE DETAIL [MORE], where MORE is further fields, each after a comma.
event() {
  printf '{"t": %s, "step": "%s", "state": "%s", "detail": "%s"%s}\n' "$(date +%s)" "$1" "$2" "$(json "$3")" "${4:-}" \
    >> "$PROGRESS"
}

error() { printf ', "error": "%s"' "$(json "$1")"; }

# The run's end, after the step that failed has said so.
fail() {
  printf '%s\n' "$1" >&2
  event run failed "" "$(error "$1")"
  exit 1
}

step=checks
stop() {
  event "$step" failed "" "$(error "$1")"
  fail "$1"
}

# The formulae Homebrew installed since BEFORE, what `brew list --formula -1` said then, or - where it couldn't say,
# added to setup-added.txt. Where Homebrew can't say, then or now, none are: setup can't tell what it installed.
record_formulae() {
  [ "$1" != - ] || return 0
  now=$("$BREW" list --formula -1 2>/dev/null) || return 0
  # From the environment, as macOS's awk takes no line break in a -v value.
  printf '%s\n' "$now" | BEFORE=$1 awk '
    BEGIN {n = split(ENVIRON["BEFORE"], had, "\n"); for (i = 1; i <= n; i++) seen[had[i]] = 1}
    NF && !($0 in seen) {print "formula " $0}' >> "$ADDED" || true
}

# Homebrew's Python on a Mac, which setup.py and the helper run on, where it's missing: about half a minute. It goes in
# setup-added.txt with what came with it, also where Homebrew then fails.
homebrew_python() {
  step=python
  if [ -x "$PYTHON" ]; then
    event python skipped ""
  else
    printf '%s\n' "Installing Python with Homebrew."
    event python running "Installing Python."
    before=$("$BREW" list --formula -1 2>/dev/null) || before=-
    if ! "$BREW" install --quiet python; then
      record_formulae "$before"
      stop "Homebrew couldn’t install Python. Run setup again."
    fi
    record_formulae "$before"
    event python done ""
  fi
}

mkdir -p "$STATE"
: > "$PROGRESS"
event run running "" ", \"mode\": \"$mode\", \"pid\": $$"
event checks running ""

computer=Mac
case "$(uname -s)" in
  Darwin)
    [ -e "$ADDED" ] || : > "$ADDED"
    [ "$(uname -m)" = arm64 ] || stop "Prism's server needs a Mac with Apple silicon."
    version=$(sw_vers -productVersion)
    [ "${version%%.*}" -ge 15 ] || stop "This Mac has macOS $version. Prism's server needs macOS 15 or later."
    PYTHON=/opt/homebrew/bin/python3
    if [ -z "$ANSWERS" ]; then
      step=homebrew
      [ -x "$BREW" ] || stop 'Prism needs Homebrew. Install it with this line, then run setup again:
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
      event clt skipped ""
      event homebrew skipped ""
      homebrew_python
      step=checks
    fi ;;
  Linux)
    computer=computer
    [ -z "$ANSWERS" ] || stop "Prism sets up a server only on the Mac it runs on."
    case "$(uname -m)" in
      x86_64 | aarch64) ;;
      *) stop "Prism's server needs a 64-bit Intel, AMD or ARM computer." ;;
    esac
    PYTHON=$(command -v python3) && "$PYTHON" -c 'import sys; sys.exit(sys.version_info < (3, 10))' ||
      stop "Prism needs Python 3.10 or later. Install it from your distribution's packages, then run setup again."
    command -v docker >/dev/null ||
      stop "Prism needs Docker Engine. Docker's steps for each distribution are at
https://docs.docker.com/engine/install/ Then run setup again."
    docker buildx version >/dev/null 2>&1 ||
      printf '%s\n' "Docker's buildx isn't installed, so setup builds with Docker's older builder. Install buildx (docker-buildx-plugin from Docker, docker-buildx on Ubuntu) to keep setup working once Docker removes that builder."
    docker info >/dev/null 2>&1 ||
      stop "Docker isn't answering you. If it's running, add yourself to the docker group with \`sudo usermod -aG docker $(id -un)\`, log out and in again, then run setup again."
    command -v tailscale >/dev/null || stop 'Prism needs Tailscale. Install it with this line, then run setup again:
curl -fsSL https://tailscale.com/install.sh | sh' ;;
  *) stop "Prism's server runs on a Mac with Apple silicon, or on Linux in Docker." ;;
esac

kb=$(df -kP "$HOME" | awk 'NR == 2 {print $4}')
[ "$kb" -ge $((FREE * 1000000000 / 1024)) ] ||
  stop "This $computer has $(awk "BEGIN {printf \"%.0f\", $kb * 1024 / 1e9}") GB free. Setup needs about $FREE GB, with your media on top. Make room, then run setup again."

case $0 in     # Piped, $0 is the shell's own name.
  *setup.sh) source=$(cd "$(dirname -- "$0")" && pwd) ;;
  *) source= ;;
esac
if [ -z "$source" ]; then
  source=$(mktemp -d)
  trap 'rm -rf "$source"' EXIT
  curl -fsSL "$ARCHIVE" | tar -xz -C "$source" --strip-components 1 2>/dev/null ||
    stop "Setup couldn't download Prism from $ARCHIVE. Check this $computer is online, then run setup again."
fi

if [ -z "$ANSWERS" ]; then
  event checks done ""
  "$PYTHON" "$source/server/setup.py" < /dev/tty
  exit
fi

# From here, Prism's setup window. Its ports, before the password, so a clash doesn't wait until after the root step:
# each one setup needs, unless setup installed what's there.
installed() { plutil -extract "installed.$1" raw -o - "$STATE/setup.json" >/dev/null 2>&1; }
while read -r port name; do
  key=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')
  if nc -z 127.0.0.1 "$port" < /dev/null > /dev/null 2>&1 && ! installed "$key"; then
    stop "Another program is using port $port, which $name needs. Quit or remove it, then run setup again."
  fi
done <<PORTS
8096 Jellyfin
7878 Radarr
8989 Sonarr
9696 Prowlarr
5055 Seerr
13378 Audiobookshelf
6767 Bazarr
4171 Front door
PORTS
VPN=$STATE/setup-vpn.conf     # The WireGuard file the app copied here, while it waits for the tunnel.
if [ -f "$VPN" ] && ! installed qbittorrent && nc -z 127.0.0.1 8080 < /dev/null > /dev/null 2>&1; then
  stop "Another program is using port 8080, which qBittorrent needs. Quit or remove it, then run setup again."
fi
if [ -e /Applications/Jellyfin.app ] && ! installed jellyfin; then
  stop "Jellyfin is already on this Mac. Setup doesn’t take over a Jellyfin it didn’t install. Remove Jellyfin.app, then run setup again."
fi
event checks done ""
event questions done ""

# What needs root this time, and the password dialog only then: the command line tools and Homebrew where they're
# missing; Tailscale's service unless it's signed in, or runs with this person as its operator; keeping the Mac awake
# on power, which a Mac comes without, as setup.py's sleeps() reads it; and a waiting VPN file, last, as its arguments
# follow the parts.
parts= what=
need() {
  parts="$parts $1"
  what="$what
$2"
}
sleeps() {
  capable=$(pmset -g cap 2>/dev/null | grep -cw autorestart) || capable=0
  pmset -g custom 2>/dev/null | awk -v capable="$capable" '
    /^[^ \t]/ { ac = /^AC Power/ }
    ac && $1 == "sleep" && $2 != 0 { found = 1 }
    ac && $1 == "autorestart" && $2 == 0 && capable > 0 { found = 1 }
    END { exit !found }'
}
[ -e /Library/Developer/CommandLineTools/usr/bin/git ] || need clt "Apple’s command line tools"
[ -x "$BREW" ] || need homebrew Homebrew
tailscale=
for path in /opt/homebrew/bin/tailscale /Applications/Tailscale.app/Contents/MacOS/Tailscale; do
  if [ -z "$tailscale" ] && [ -x "$path" ]; then
    tailscale=$path
  fi
done
state= operator=
if [ -n "$tailscale" ]; then
  state=$("$tailscale" status --json 2>/dev/null | plutil -extract BackendState raw -o - - 2>/dev/null) || state=
  operator=$("$tailscale" debug prefs 2>/dev/null | plutil -extract OperatorUser raw -o - - 2>/dev/null) || operator=
fi
if [ "$state" != Running ] && [ "$operator" != "$(id -un)" ]; then
  need tailscale Tailscale
fi
if sleeps; then
  need power "keeping this Mac awake"
fi
if [ -f "$VPN" ]; then
  need vpn "the VPN"
fi

# Each row the root step leaves out is skipped, in the order the app lists them. A Tailscale that isn't signed in but
# needs no root is setup.py's to sign in.
signed() {
  if [ "$state" = Running ]; then
    event tailscale skipped "Tailscale is already signed in."
  fi
}
step=password
if [ -z "$parts" ]; then
  for part in password clt homebrew; do
    event $part skipped ""
  done
  signed
  event vpn skipped ""
else
  sentence="Prism’s setup needs your Mac’s password once, for $(printf '%s' "$what" |
    awk 'NF {a[n++] = $0} END {for (i = 0; i < n; i++) printf "%s%s", a[i], (i == n - 2 ? " and " : i < n - 2 ? ", " : "")}')."
  # Started by Prism, which runs the root step itself when this event names it, so macOS's dialog names Prism: it builds
  # the same command from these parts and its own hashes, and writes back the status and what root said.
  APP=${MEDIA_MANAGER_APP:-}
  REPLY=$STATE/setup-root-reply
  rm -f "$REPLY"
  if [ -n "$APP" ]; then
    event password asking "$sentence" ", \"parts\": \"${parts# }\", \"app\": $APP"
  else
    event password asking "$sentence"
  fi
  case $parts in *clt*) ;; *) event clt skipped "" ;; esac
  case $parts in *homebrew*) ;; *) event homebrew skipped "" ;; esac
  signed

  # Root runs only its own copies of as-root.sh and what it runs, in a folder only root can change, once they match
  # the hashes the app was built with. The list must name each of the three, or nothing runs.
  mismatch="Prism’s setup files don’t match this copy of Prism, so setup ran nothing as root. Install Prism again, then set it up again."
  hashes=${MEDIA_MANAGER_ROOT_SHA256:-}
  [ "$(printf '%s\n' "$hashes" | grep -c .)" = 3 ] || stop "$mismatch"
  for file in as-root.sh install-vpn.sh vpn.py; do
    [ "$(printf '%s\n' "$hashes" | grep -cE "^[0-9a-f]{64}  $file\$")" = 1 ] || stop "$mismatch"
  done
  quote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
  arguments="$(quote "$(id -un)") $(quote "$PROGRESS")$parts"
  case $parts in
    *vpn) arguments="$arguments $(quote "$VPN") $(quote "$STATE") http://127.0.0.1:8080 $(quote "$HOME/media-server/data/qbittorrent/qBittorrent/config/qBittorrent.ini")" ;;
  esac
  # mktemp's folder is in /tmp, not this person's TMPDIR, which they could swap the folder out of. Exit 86 means the
  # files didn't match; as-root.sh's output comes back on stdout when it worked and on stderr when it didn't, as
  # osascript passes on only that.
  command="folder=\$(mktemp -d /tmp/media-manager-setup.XXXXXX) || exit 1
cp $(quote "$source/server/as-root.sh") $(quote "$source/server/install-vpn.sh") $(quote "$source/server/vpn.py") \"\$folder\" &&
  cd \"\$folder\" && printf '%s\\n' '$hashes' | shasum -a 256 -c - >/dev/null 2>&1 || { cd /; rm -rf \"\$folder\"; exit 86; }
sh \"\$folder/as-root.sh\" $arguments > \"\$folder/log\" 2>&1
status=\$?
if [ \$status = 0 ]; then cat \"\$folder/log\"; else cat \"\$folder/log\" >&2; fi
cd / && rm -rf \"\$folder\"
exit \$status"
  if [ -n "$APP" ]; then
    until [ -f "$REPLY" ]; do
      kill -0 "$APP" 2>/dev/null || stop "Prism quit while setup waited for your Mac’s password. Choose Try Again."
      sleep 1
    done
    status=$(head -n 1 "$REPLY") said=$(tail -n +2 "$REPLY")
    rm -f "$REPLY"
  elif said=$(osascript -e 'on run argv' -e 'do shell script (item 1 of argv) with administrator privileges with prompt (item 2 of argv) without altering line endings' -e 'end run' "$command" "$sentence" 2>&1); then
    status=0
  else     # osascript ends what it says with the status, in brackets.
    status=$(printf '%s\n' "$said" | tail -n 1 | sed -n 's/.*(\(-\{0,1\}[0-9]\{1,\}\))$/\1/p')
  fi
  printf '%s\n' "$said"
  if [ "$status" != 0 ]; then
    case $status in
      -128) stop "Setup needs your Mac’s password to go on." ;;
      86) stop "$mismatch" ;;
    esac
    # as-root.sh said which part failed, and why, as its last event.
    failed=$(tail -n 1 "$PROGRESS" | plutil -extract error raw -o - - 2>/dev/null) ||
      stop "Setup’s steps as root stopped on something they didn’t expect. What they said is at the end of $LOG. Run setup again."
    fail "$failed"
  fi
  case $parts in *vpn) ;; *) event vpn skipped "" ;; esac
fi

homebrew_python
exec "$PYTHON" "$source/server/setup.py" --answers "$ANSWERS"
