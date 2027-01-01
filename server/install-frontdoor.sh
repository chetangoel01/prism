#!/bin/sh
# Runs on the server Mac, from setup or sent by install-helper.sh. Writes the front door's settings from Tailscale,
# (re)starts its LaunchAgent and puts it on the tailnet with `tailscale serve`, next to whatever serve already has: over
# HTTPS at the ts.net name, and as a TCP forward at the tailnet IPv4 address for phones that can't look the name up.
# With MEDIA_MANAGER_PUBLIC_PORT, also on the internet for iPhones and iPads without Tailscale, with Tailscale Funnel.
# Safe to run again.
set -eu
PORT=4171
FORWARDED=4172     # The same port on the tailnet address and on 127.0.0.1.
PUBLIC_LOCAL=4176     # The public door, on 127.0.0.1 alone, behind Funnel. (4173 and 4174 are the home network's doors,
                      # and 4175 is vpn-proxy.py's.)
TAILSCALE=/opt/homebrew/bin/tailscale
[ -x "$TAILSCALE" ] || TAILSCALE=/Applications/Tailscale.app/Contents/MacOS/Tailscale     # The app's own CLI.
PYTHON=/opt/homebrew/bin/python3
DOMAIN="gui/$(id -u)"

# Setup's folder, label and Python for a new front door. One installed before keeps its own, read from its LaunchAgent,
# so running this again never moves it, and setup's own Python, a signed copy macOS asks about by name, comes in
# MEDIA_MANAGER_PYTHON. So does its door for TVs, iPhones and iPads on the home network (--lan-port), off unless setup's
# MEDIA_MANAGER_TV_PORT names a port, and kept as it was when that isn't set at all. And its public door for iPhones
# and iPads without Tailscale (frontdoor.py --public-port), at the ts.net name on the port MEDIA_MANAGER_PUBLIC_PORT
# names through Tailscale Funnel: 8443 or 10000, as Funnel offers those and 443, which is serve's for the tailnet. Off
# unless it names one; kept as it was when it isn't set at all; MEDIA_MANAGER_PUBLIC_PORT= turns it off.
STATE="$HOME/media-server/state"
LABEL=local.media-manager.frontdoor
LOG="$HOME/Library/Logs/media-server/frontdoor.log"
LAN=
FUNNEL=
for plist in "$HOME"/Library/LaunchAgents/*.plist; do
  grep -q '/frontdoor.py</string>' "$plist" 2>/dev/null || continue
  LABEL=$(/usr/libexec/PlistBuddy -c 'Print :Label' "$plist")
  STATE=$(dirname "$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:1' "$plist")")
  LOG=$(/usr/libexec/PlistBuddy -c 'Print :StandardOutPath' "$plist")
  PYTHON=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$plist")
  LAN=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments' "$plist" | awk '$1 == "--lan-port" {getline; print $1}')
  if /usr/libexec/PlistBuddy -c 'Print :ProgramArguments' "$plist" | grep -q -- '--public-port'; then
    FUNNEL=$("$PYTHON" -c 'import json, sys, urllib.parse
print(urllib.parse.urlsplit(json.load(open(sys.argv[1])).get("publicAddress") or "").port or "")' "$STATE/frontdoor.json" 2>/dev/null || true)
  fi
  break
done
WAS=$FUNNEL
PYTHON=${MEDIA_MANAGER_PYTHON:-$PYTHON}
LAN=${MEDIA_MANAGER_TV_PORT-$LAN}
FUNNEL=${MEDIA_MANAGER_PUBLIC_PORT-$FUNNEL}
case $LAN in
  '' | *[!0-9]*) LAN= DOOR= ;;
  *) DOOR="<string>--lan-port</string><string>$LAN</string>" ;;
esac
case $FUNNEL in
  8443 | 10000) PUBLIC="<string>--public-port</string><string>$PUBLIC_LOCAL</string>" ;;
  '') PUBLIC= ;;
  *) echo "MEDIA_MANAGER_PUBLIC_PORT is 8443 or 10000, the ports Funnel offers besides serve's 443."; exit 1 ;;
esac
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

# The public door's port on the internet, first: only once Funnel has it does the door open, and does a pairing code
# give its address. Funnel needs the tailnet's HTTPS certificates and its policy's funnel attribute for this Mac;
# without them `tailscale funnel` waits for them to be turned on, so it's asked only when both are there, and for
# 30 seconds at most.
if [ -n "$FUNNEL" ]; then
  NAME=$("$TAILSCALE" status --json | "$PYTHON" -c 'import json, sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))')
  if "$TAILSCALE" status --json 2>/dev/null | "$PYTHON" -c 'import json, sys; s = json.load(sys.stdin); me = s["Self"]
allowed = set(me.get("Capabilities") or []) | set(me.get("CapMap") or {})
sys.exit(me["DNSName"].rstrip(".") not in (s.get("CertDomains") or []) or not any(c == "funnel" or c.endswith("/cap/funnel") for c in allowed))' \
      && perl -e 'alarm 30; exec @ARGV' "$TAILSCALE" funnel --bg --https="$FUNNEL" "http://127.0.0.1:$PUBLIC_LOCAL" >/dev/null 2>&1; then
    echo "iPhones and iPads without Tailscale reach the front door at https://$NAME:$FUNNEL."
  else
    echo "Funnel isn't on for this Mac, so iPhones and iPads need Tailscale still. Turn on HTTPS certificates and Funnel"
    echo "for it in the Tailscale admin console (DNS, and Access controls' nodeAttrs \"funnel\"), then run this again."
    FUNNEL= PUBLIC=
  fi
fi

# frontdoor.json: the owner's login, this Mac's addresses, the server's name and its model, from Tailscale, and the
# public door's address, which a pairing code gives too.
if [ -n "$FUNNEL" ]; then
  MEDIA_MANAGER_HOME="$STATE" "$PYTHON" "$STATE/frontdoor.py" --configure --forwarded-port "$FORWARDED" \
    --public-url "https://$NAME:$FUNNEL"
else
  MEDIA_MANAGER_HOME="$STATE" "$PYTHON" "$STATE/frontdoor.py" --configure --forwarded-port "$FORWARDED"
fi

# Calls over ssh to this Mac (frontdoor.py's over_ssh), once the owner has made frontdoor-key: this Mac's own host
# key, read from its file, and the command that adds the line tying the key to the helper alone, for the owner to run.
if [ -f /etc/ssh/ssh_host_ed25519_key.pub ]; then     # Made when Remote Login is first turned on.
  printf '127.0.0.1 %s\n' "$(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)" > "$STATE/frontdoor-known-hosts"
fi
if [ -f "$STATE/frontdoor-key.pub" ] && ! grep -qF "$(cut -d' ' -f2 "$STATE/frontdoor-key.pub")" "$HOME/.ssh/authorized_keys" 2>/dev/null; then
  host=$("$PYTHON" -c 'import json, sys; print(json.load(open(sys.argv[1]))["streamHost"])' "$STATE/frontdoor.json")
  cat <<LINE
Calls run the helper directly until frontdoor-key is in ~/.ssh/authorized_keys. On this Mac, this adds it:
printf 'command="env MEDIA_MANAGER_CALLER=phone MEDIA_MANAGER_STREAM_HOST=$host MEDIA_MANAGER_HOME=$STATE $STATE/helper.py",from="127.0.0.1",restrict %s\\n' "\$(cut -d' ' -f1,2 $STATE/frontdoor-key.pub)" >> ~/.ssh/authorized_keys
LINE
fi

mkdir -p "$HOME/Library/LaunchAgents" "$(dirname "$LOG")"
cat > "$PLIST.new" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$LABEL</string>
	<key>ProgramArguments</key>
	<array><string>$PYTHON</string><string>$STATE/frontdoor.py</string><string>--port</string><string>$PORT</string><string>--forwarded-port</string><string>$FORWARDED</string>$DOOR$PUBLIC</array>
	<key>EnvironmentVariables</key>
	<dict><key>PATH</key><string>/usr/bin:/bin:/usr/sbin:/sbin</string><key>LANG</key><string>en_US.UTF-8</string><key>MEDIA_MANAGER_HOME</key><string>$STATE</string></dict>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><true/>
	<key>ThrottleInterval</key><integer>10</integer>
	<key>StandardOutPath</key><string>$LOG</string>
	<key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PLIST
mv "$PLIST.new" "$PLIST"
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
  launchctl bootstrap "$DOMAIN" "$PLIST" 2>/dev/null && break
  sleep 1
done
for _ in 1 2 3 4 5 6 7 8 9 10; do
  curl -s -o /dev/null "http://127.0.0.1:$PORT/" && break
  sleep 1
done
curl -s -o /dev/null "http://127.0.0.1:$PORT/" || { echo "The front door did not start. See $LOG."; exit 1; }
[ -z "$LAN" ] || echo "TVs, iPhones and iPads on this home network reach the front door at port $LAN, and its streams at $((LAN + 1))."
[ -f "$STATE/frontdoor-key" ] && grep ' Calls ' "$LOG" | tail -n 1

# Adds these entries; serve's other entries stay. The forward starts each connection with a PROXY line. HTTPS at the
# ts.net name needs the tailnet's HTTPS certificates, which a new tailnet has off. Only a typed ts.net name uses it;
# the apps connect at the tailnet address.
if "$TAILSCALE" status --json 2>/dev/null | "$PYTHON" -c 'import json, sys; s = json.load(sys.stdin)
sys.exit(s["Self"]["DNSName"].rstrip(".") not in (s.get("CertDomains") or []))'; then
  "$TAILSCALE" serve --bg --https=443 "http://127.0.0.1:$PORT" >/dev/null 2>&1
fi
"$TAILSCALE" serve --bg --tcp="$FORWARDED" --proxy-protocol=1 "tcp://127.0.0.1:$FORWARDED" >/dev/null 2>&1
# A public door turned off, or moved to another port, closes its old one.
if [ -n "$WAS" ] && [ "$WAS" != "$FUNNEL" ]; then
  perl -e 'alarm 30; exec @ARGV' "$TAILSCALE" funnel --https="$WAS" off >/dev/null 2>&1 || true
fi
"$TAILSCALE" serve status 2>/dev/null
