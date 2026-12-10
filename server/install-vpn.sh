#!/bin/sh
# Installs the VPN tunnel on a server Mac without Docker, as root (setup asks for the password once):
#
#     sudo sh server/install-vpn.sh CONFIG STATE QBITTORRENT_URL QBITTORRENT_INI
#
# CONFIG is the provider's WireGuard config, with port forwarding on (Proton: NAT-PMP). STATE is the helper's state
# folder, where its reconnect leaves a request. QBITTORRENT_INI is qBittorrent's settings file, whose saved bind the
# daemon sets to nowhere while qbittorrent-nox isn't running. The person can change /opt/homebrew and their own home, so what root
# runs is copied into a folder only root can change: vpn.py, Homebrew's wireguard-go and wg, and the config, which only
# root reads. Then the LaunchDaemon is (re)started. Run it again after Homebrew updates wireguard-go or wireguard-tools,
# or with a new config. Safe to run again. A config that doesn't come up within a minute leaves nothing behind: the
# config from before goes back in use, or with none before, the daemon is removed.
set -eu
[ "$(id -u)" = 0 ] || { echo "Run it with sudo."; exit 1; }
[ $# = 4 ] || { echo "Usage: sudo sh install-vpn.sh CONFIG STATE QBITTORRENT_URL QBITTORRENT_INI"; exit 1; }
CONFIG=$1 STATE=$2 QBITTORRENT=$3 INI=$4
HERE=$(cd "$(dirname -- "$0")" && pwd)
PARENT="/Library/Application Support/Media Manager"
FOLDER="$PARENT/vpn"
LABEL=local.media-manager.vpn
PLIST="/Library/LaunchDaemons/$LABEL.plist"
LOG=/Library/Logs/media-manager-vpn.log

for tool in wireguard-go wg; do
  [ -x "/opt/homebrew/bin/$tool" ] || { echo "$tool is missing. brew install wireguard-go wireguard-tools installs it."; exit 1; }
done
# Everything it installs is checked before the tunnel from before is touched, so a missing one leaves that running.
[ -r "$HERE/vpn.py" ] || { echo "vpn.py isn’t beside install-vpn.sh in $HERE."; exit 1; }
[ -r "$CONFIG" ] || { echo "Can't read the VPN's config at $CONFIG."; exit 1; }

# A fresh folder, so nothing in it from before (a link, an old status) is written through or read. Its parent becomes
# root's first, so nothing can be put back in between. The config from before waits beside it until the new one is up.
BEFORE="$PARENT/wg.conf.before"
launchctl bootout "system/$LABEL" 2>/dev/null || true
mkdir -p "$PARENT"
chown root:wheel "$PARENT"
chmod 755 "$PARENT"
rm -f "$BEFORE"
[ -f "$FOLDER/wg.conf" ] && install -o root -g wheel -m 600 "$FOLDER/wg.conf" "$BEFORE"
rm -rf "$FOLDER"
mkdir -m 755 "$FOLDER"
install -o root -g wheel -m 755 "$HERE/vpn.py" "$FOLDER/vpn.py"
install -o root -g wheel -m 755 /opt/homebrew/bin/wireguard-go "$FOLDER/wireguard-go"
install -o root -g wheel -m 755 /opt/homebrew/bin/wg "$FOLDER/wg"
install -o root -g wheel -m 600 "$CONFIG" "$FOLDER/wg.conf"

cat > "$PLIST.new" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$LABEL</string>
	<key>ProgramArguments</key>
	<array><string>/usr/bin/python3</string><string>-I</string><string>$FOLDER/vpn.py</string><string>$STATE</string><string>$QBITTORRENT</string><string>$INI</string></array>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><true/>
	<key>StandardOutPath</key><string>$LOG</string>
	<key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PLIST
chown root:wheel "$PLIST.new"
chmod 644 "$PLIST.new"
mv "$PLIST.new" "$PLIST"

start() {
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    launchctl bootstrap system "$PLIST" 2>/dev/null && break
    sleep 1
  done
}

# Up within a minute, or the reason, from the daemon's own status.
up() {
  for _ in $(seq 60); do
    answer=$(/usr/bin/python3 -I -c 'import json, sys, time
s = json.load(open(sys.argv[1]))
if time.time() - s["updated"] < 120: print("up" if s["up"] else s["problem"] or "")' "$FOLDER/status.json" 2>/dev/null) || answer=
    case $answer in
      up) return 0 ;;
      ?*) why=$answer; return 1 ;;
    esac
    sleep 1
  done
  why="The VPN didn’t come up within a minute. Check that its config is a current one from your VPN, with port forwarding on."
  return 1
}

start
if up; then
  rm -f "$BEFORE"
  echo "The VPN is up."
  exit 0
fi
launchctl bootout "system/$LABEL" 2>/dev/null || true
if [ -f "$BEFORE" ]; then
  install -o root -g wheel -m 600 "$BEFORE" "$FOLDER/wg.conf"
  rm -f "$BEFORE" "$FOLDER/status.json"
  start
  echo "$why The config from before is back in use."
else
  rm -rf "$PLIST" "$FOLDER"
  echo "$why"
fi
exit 1
