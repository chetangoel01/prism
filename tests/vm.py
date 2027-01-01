#!/usr/bin/env python3
"""The tests of a server without Docker that need a Mac of their own, in throwaway macOS 15 VMs made with tart:

    tests/vm.py drive          whether programs started by launchd can read and write the media where it might be
    tests/vm.py vpn CONFIG     the native VPN tunnel, with a Proton WireGuard config that has NAT-PMP on
    tests/vm.py sites CONFIG   the proxy that sends Prowlarr's VPN sites through that tunnel, with the same config
    tests/vm.py base           only the base VM that drive, vpn and sites copy, made if it isn't there yet
    tests/vm.py setup [CONFIG] setup.sh from the one line on a clean macOS 15, again (with the VPN config), and after a
                               restart
    tests/vm.py tailscale      setup with the real Tailscale, up to its sign-in link and no further
    tests/vm.py app            setup from Prism's setup window on a clean macOS 15, from its first run to ready
    tests/vm.py kinds          setup on a clean macOS 15 for books alone, then for all three kinds, then without books
    MACOS=27 tests/vm.py prism [CONFIG]  Set Up pressed in the built Prism itself, on a clean macOS 27, to ready
    MACOS=27 tests/vm.py fresh [CONFIG]  a Mac as it comes: Prism from install.sh, Set Up to ready, TVs, a restart,
                               and uninstalled, from the app and in Terminal
    tests/vm.py docker [CONFIG] setup.sh from the one line on a clean Ubuntu 24.04, the Docker install, in an Ubuntu VM,
                               with Ubuntu's docker.io, then Docker's own packages; with CONFIG, a Proton WireGuard
                               config with NAT-PMP on, its downloads too

Everything runs inside the VM, with its own passwordless sudo; nothing is installed on this Mac but tart, which must be
there already (brew trust openai/tools && brew install openai/tools/tart), and for fresh, tart's guest agent, which it
copies into a Mac as it comes (brew install openai/tools/tart-guest-agent). Homebrew's tools and qbittorrent-nox, built
from its newest release tag, are kept in a base VM, media-manager-vm-base, which holds nothing secret. drive and vpn run
on a copy of it, and setup and tailscale on a copy of the image as it comes, each deleted at the end with everything in
it. All of them download, so they run only after the owner's typed "yes, test downloads". `tart delete
media-manager-vm-base` removes the base once they're done. Results go to results/vm-*.json, which name no address, port
or key.

drive: a second disk attached to the VM and a disk image are made into volumes, beside a folder in the home folder, and
each program that touches the media is started by a LaunchAgent to write and read a file on each: Homebrew's Python (the
helper), Homebrew's node (Audiobookshelf and Seerr run on copies of it), qbittorrent-nox (through its torrent creator,
which reads one file and writes another), and Radarr from its release (adding a root folder, which Radarr checks it can
write). Each is ok, refused, or stalled when it doesn't answer within a minute, as on the server. Radarr starts one
release behind, updates itself, and is asked again, since a program replaced by an update can lose a permission it had.

vpn: the tunnel from server/, installed by install-vpn.sh, with qbittorrent-nox as its LaunchAgent's own program, as
setup starts it, and a Debian torrent slowed so it's downloading through every phase. It checks,
in order: qBittorrent is bound to the tunnel's utun by name; a socket bound to the utun leaves through the tunnel (its
public address differs from the VM's own); the VM's default route doesn't change; qBittorrent's own fetches go to a
proxy nobody listens on, so a torrent added by URL fails, and turning the proxy off in the Web UI is put back; NAT-PMP
gives a port, qBittorrent listens on it and is reachable there from this Mac, on the public address NAT-PMP names; with wireguard-go killed, qBittorrent is
bound to 192.0.2.1 within 10 seconds and back on the tunnel once it is; a bind by address is put back to the utun;
reconnect is taken; a second interface given the tunnel's address stops downloads with the sentence; with another
program's utun saved (a stand-in with its own default route), and a boot as it can go, the daemon stopped, /var/run
emptied and qBittorrent's LaunchAgent loaded before the daemon, qBittorrent waits for the tunnel, the daemon sets the
saved bind to nowhere, and qBittorrent comes back on the tunnel without sending anything through the other; one Debian
torrent finishes through all of that, and a second, with the tunnel left
alone, gives a clean speed; qBittorrent sent nothing on any interface but the tunnel's utuns and the loopback the whole
time, while it did on the tunnel (tcpdump's per-process filter), with its packets and bytes per interface; the daemon's
log has no private key; and after a restart the tunnel and qBittorrent's bind come back by themselves (the capture
stops before it). Torrents are handed over as Radarr and Sonarr do, as files. The config goes into the VM only, on
stdin; the file named here is left as it is.

sites: the tunnel as vpn has it, and server/vpn-proxy.py as setup starts it, a LaunchAgent on Apple's Python, listening
on 127.0.0.1:4175. It checks, in order: before the tunnel is up, the proxy answers 503; once it is, the daemon's status
names the VPN's DNS server, and the proxy listens on 127.0.0.1 only; an https site (CONNECT) and an http:// one fetched
through it see an address that isn't the VM's own; a name the VPN's DNS doesn't know gets 502; a private address and
the Mac's own services get 403; with the tunnel's daemon booted out, it answers 503 within 45 seconds, and carries
sites again once the daemon is back; and through all of it, the proxy sent nothing on any interface but the tunnel's
utuns and the loopback, while it did on the tunnel (tcpdump's per-process filter, by its pid). The config goes into the
VM only, on stdin, and is deleted with it.

setup: the checkout is served inside the VM as the one line fetches it, and the real `curl … | sh` runs in a terminal
the test types the answers into once each question shows. A stand-in at Homebrew's path answers as Tailscale signed in
(tests/fixture/tailscale), so nothing joins a tailnet. Setup runs several times, then the VM restarts. After the runs
that finish, through the helper setup installed and with read-only questions only: every service is running, the
server has the name given, the front door answers /hello for the stand-in's owner, a phone pairs with a code, the media
folders are there, and settings.json and the services' LaunchAgents are mode 600.

After the first run: the password setup showed is the one in the Keychain, it signs in to each service's web page and
a wrong one doesn't, and no log has it; and a book goes into the book folder as a person adds one, an audiobook in one
m4b and its EPUB in an author's folder: Audiobookshelf finds it, and the helper lists it, opens its EPUB, plans its
removal without removing it, plays it from Audiobookshelf's stream port and makes the copy a phone keeps, with
Homebrew's ffmpeg. Bazarr listens on 127.0.0.1 only, has the settings and English profile asked for and follows Radarr
and Sonarr over SignalR, with the services' settings folder at mode 700; a short movie file given to Radarr reaches
Bazarr over that feed, Bazarr lists it as missing English, and its search asks the sites (the number of results is
noted, as the sites come and go); after a Restart through Bazarr's own API, launchd starts it again. The helper's
media answer says each program can list the media folder, each is refused with the
folder at mode 000, and Radarr gives no answer while stopped with SIGSTOP (again with qBittorrent, after the VPN run).
Radarr, Sonarr and Prowlarr are signed with setup's identity as local.media-manager.<name>, with every other program and
library in their folders (qbittorrent-nox too, after the VPN run). The front door and Audiobookshelf run on setup's
signed copies of Homebrew's Python and node, as local.media-manager.helper and .audiobookshelf, and Bazarr on its venv's
copy, as .bazarr: each LaunchAgent names
the copy, and its running process is the copy itself, not Homebrew's. Every service's program but Jellyfin's and
Seerr's is signed with setup's identity, and setup's one-off LaunchAgents are gone. Setup's last step gave Radarr and
Sonarr their root folders, Jellyfin its libraries' folders, and Seerr has both libraries on. Radarr's own updater is
off, and setup.py --update, told Radarr and Bazarr are older releases and that Homebrew's Python and node changed,
installs the newest Radarr in its major from Radarr's list, checked against the list's SHA-256 and signed, and the
newest Bazarr in 1.6, checked against GitHub's SHA-256, and makes the three copies again and starts their services on
them; the weekly update's LaunchAgent is loaded. The password signs in to Bazarr's form too. Then the runs that must stop,
each with a sentence naming the helper: a media folder that doesn't answer it (a pipe the probe waits on stands in for
a drive that holds its reads), one it can't write, and a VPN config whose
server never answers, which must leave no daemon, folder or wireguard-go behind. Later, setup again with a stand-in
`fdesetup` saying FileVault is on shows FileVault's notice and names the password without showing it, and with the
password gone from the Keychain and automatic login off, setup shows the same password, puts it back and asks for
automatic login. What setup showed goes to results/setup-*.txt, and each step's terminal, rendered by Quick Look, to
results/pictures/.

With a config, setup runs with it after the dead one, which turns on downloads: it builds qBittorrent and installs the
tunnel. tcpdump watches qBittorrent from its first start. Then the helper says the VPN is up with qBittorrent inside it
on the forwarded port, Radarr and Sonarr send their downloads to qBittorrent under the helper's categories, and
qBittorrent refuses a request under another name (DNS rebinding). The dead config given then stops setup and puts the
working one back, and the tunnel comes back on it; the same working config as a new file brings the tunnel up on it.
install-vpn.sh copied alone, without vpn.py beside it, stops and says so, and the tunnel keeps running.
The run after offers to keep the config and leaves the VPN's daemon as it was. Then the VPN test's checks run on the
server setup made, from the public address to the traffic summary, the helper lists both Debian downloads with no
warning, and the private key is nowhere setup showed, logged or saved but the root folder's copy. Before the restart
qBittorrent is stopped with the Mac's own interface saved as its bind, and tcpdump runs from boot as a LaunchDaemon:
after it the tunnel comes back, the daemon's log says it set the saved bind to nowhere, and qBittorrent sent nothing
outside the tunnel from boot. The free space on the VM's disk is noted every five seconds, for how much setup takes at most
and keeps.

Every run writes setup's progress file. After the first run, its events are checked in Terminal's order: setup.sh's run
event first, then setup.py's with its pid, each row ending done or skipped, progress never going down, and ready, then
the run's done, last. Before the restart, setup runs as Prism's setup window runs it (app_runs()): its copy of setup.sh
and server/, an answers file and the LaunchAgent from the contract, with MEDIA_MANAGER_ROOT_SHA256 computed here from
server/. With no app, the job has no MEDIA_MANAGER_APP, so setup.sh runs the root step through osascript itself. The clone's authorizationdb gives the admin right without the password dialog, so the root step's real code
runs with nobody there; vm.py refuses that change anywhere but a clone it made. A changed as-root.sh stops setup before
anything runs as root. With Homebrew's real Tailscale formula, not running, the root step starts tailscaled as a root
service with admin its operator, and setup.py, as admin, shows the sign-in link in its event; Stop, SIGINT to setup.py's
pid, gives a stopped event. Carry On with the stand-in back needs no root part, asks no password, ends in ready with
app mode's order and leaves no password or pairing code in setup.log. Its events go to
results/setup-from-Prism-events.jsonl.

app: the same runs on a clean macOS 15, so Carry On sets the server up from nothing, with the media folder in
Documents (a link to ~/Media), so each program is asked about one at a time, each with its own allow events. Results go
to results/vm-setup-app.json.

MACOS=26 runs setup on macOS 26 in place of 15, as media-manager-setup-26, its results in results/vm-setup-26.json.

prism (MACOS=27, which Prism needs): one run from the built Prism itself, build/Prism.app. The answers file fills its
questions, as for Change Answers, and its own click word presses Set Up, so the app's own code makes the media folders,
copies the WireGuard file and its setup, writes the job and starts it. Media on the VM's own disk asks nothing, and the
clone's authorizationdb stands in for the password dialog. With CONFIG, the root step, which the app runs itself as
setup.sh asks it to (so macOS's dialog names Prism), installs the tunnel and setup deletes the app's copy of the file. It ends at ready, with the app on its last page asking this Mac's helper for a
pairing code, then the server checks. Results go to results/vm-prism.json, the events to
results/setup-from-the-app-events.jsonl.

kinds: setup from the one line on a clean macOS 15 with the stand-in Tailscale, answered for books alone: Homebrew gets
nothing movies and shows need, the progress says which services it leaves out, and only Prowlarr, Audiobookshelf,
Shelfmark and the front door run, each signing in with the password. Shelfmark listens on 127.0.0.1 alone, on setup's
signed copy of Python, can write the book folder, finds books through Open Library and asks Prowlarr for copies without
an error. Then setup again for all three kinds adds the rest without building Shelfmark again, with every check of a
server, its folders and a book added. Then again for movies and TV shows, which stops Audiobookshelf and Shelfmark,
keeps their settings and the book folder, and leaves the helper offering no books.

tailscale: setup with the real Tailscale, which it installs as Homebrew's root service, as far as the sign-in link. The
test stops setup there, so nothing signs in.

fresh (MACOS=27): macOS 27 as a new Mac comes, Cirrus Labs' vanilla image, without Apple's command line tools or
Homebrew, and with its sleep set back to ten minutes on power. This Mac serves build/Prism.dmg and its SHA-256, from
./release.sh, or ./release.sh --test for a copy that isn't notarized, as a release, and install.sh, at the address the
VM reaches it at. Notarized, the download as a browser saves it, marked as downloaded, passes Gatekeeper with the app
inside it, both notarized, and its ticket stapled. install.sh refuses a download that doesn't match its SHA-256, and a
copy that isn't notarized unless told, installing nothing; then the one line installs Prism, signed with the hardened
runtime, and opens it. Set Up, with TVs on, asks for the password once, for Apple's tools, Homebrew and keeping the Mac
awake (and the VPN, with CONFIG), installs them and ends at ready, with the prism mode's checks of the app's part and
the server. Then the Mac stays awake on power, and a TV on the VM's network finds the server with Bonjour, gets its
/hello without the owner, asks to connect as an LG TV, is allowed through the helper as the server's Prism allows it,
and calls with its key over HTTPS. After a restart the server's checks pass again, the TVs' door answers and the Mac is
still kept awake. Then Uninstall Prism…, pressed in Prism's settings, keeping the media: Prism, ~/media-server, the
services, the VPN, the Keychain items, Homebrew and Apple's tools go, the Mac sleeps again as it did, and the media and
Tailscale (which was there before) stay. Prism is installed and set up again, and its password step asks for the same
three; then the uninstall's one line in Terminal, answered yes and yes to the media, removes it all, media too. After
each uninstall, the Mac is compared with a snapshot taken before install.sh (SNAPSHOT): nothing added since may be
Prism's or setup's, and nothing that was there may be gone. Tailscale is the stand-in at the Tailscale app's own command
line, as a Mac with the App Store's Tailscale signed in has it. Results go to results/vm-fresh.json, the events to
results/setup-on-a-new-mac-events.jsonl, install.sh's output to results/fresh-install.txt, the Terminal uninstall's to
results/fresh-uninstall.txt, and each comparison to results/uninstall-*.txt.
"""
import base64
import collections
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
BASE = 'media-manager-vm-base'
# macOS 15, the oldest setup supports, or with MACOS=26 the newest, for setup; MACOS=27, which Prism needs, for prism.
MACOS = os.environ.get('MACOS', '15')
IMAGE = {'15': 'ghcr.io/cirruslabs/macos-sequoia-base:latest', '26': 'ghcr.io/cirruslabs/macos-tahoe-base:latest',
         '27': 'ghcr.io/cirruslabs/macos-golden-gate-base:latest'}[MACOS]
DOCKER = sys.argv[1:2] == ['docker']     # The Docker install's test, in an Ubuntu VM. The rest are on macOS.
HOME = '/home/admin' if DOCKER else '/Users/admin'
NOWHERE = '192.0.2.1'
FOLDER = '/Library/Application Support/Media Manager/vpn'
STATE = f'{HOME}/media-manager'
QBITTORRENT = 'http://127.0.0.1:8080'
RADARR = 'http://127.0.0.1:7878'
COLLISION = 'Downloads are stopped: this network gave the Mac the VPN’s own address, {}.'
CLOSED = {'proxy_type': 'SOCKS5', 'proxy_ip': '127.0.0.1', 'proxy_port': 9, 'proxy_bittorrent': False,     # As vpn.py
          'proxy_peer_connections': False, 'proxy_rss': True, 'proxy_misc': True, 'proxy_hostname_lookup': True,
          'resolve_peer_countries': False}
DEBIAN = 'https://cdimage.debian.org/debian-cd/current/{}/bt-cd/'
passed = {}
current = None     # The VM vm() runs in.
MADE = set()     # The clones this run made: the only VMs whose security settings it may change.


def vm(script, input=None, check=True, timeout=900, name=None, retry=True):
    """A shell script run in the VM as its admin user, through tart's guest agent. When tart can't reach the agent, the
    script never ran: it's tried again for two minutes (but a restart, retry=False, which may have), and then it fails
    whatever check says, since an answer of nothing would pass any check for nothing."""
    for _ in range(40 if retry else 1):
        done = subprocess.run(['tart', 'exec', '-i', name or current, '/bin/bash', '-lc', script], input=input,
                              capture_output=True, text=True, timeout=timeout)
        if not (done.returncode and 'Failed to connect to the VM' in done.stderr):
            break
        if retry:
            time.sleep(3)
    else:
        if not retry:
            return ''
        raise SystemExit(f'tart couldn’t reach the VM’s guest agent for two minutes: {done.stderr.strip()[-300:]}')
    if check and done.returncode:
        raise SystemExit(f'In the VM, this failed ({done.returncode}): {script[:120]}\n{done.stderr[-800:]}')
    return done.stdout


def until(test, seconds):
    """Whether test comes true within seconds, asked every second."""
    end = time.time() + seconds
    while time.time() < end:
        try:
            if test():
                return True
        except (SystemExit, ValueError, KeyError, IndexError, TypeError, AttributeError, subprocess.TimeoutExpired):
            pass
        time.sleep(1)
    return False


def check(name, result):
    passed[name] = result = result if isinstance(result, str) else bool(result)     # A match counts as true.
    print(('pass  ' if result is True or result == 'ok' else 'FAIL  ' if not isinstance(result, str) else '      ')
          + f'{name}' + (f': {result}' if isinstance(result, str) else ''), flush=True)


def agent(label, arguments, environment=None, keep_alive=False, after=None):
    """A LaunchAgent of the VM's admin user, loaded at once and at each login. With after, a path, as setup.py's
    agent(): started only once the path is there."""
    plist = {'Label': f'local.media-manager.{label}', 'ProgramArguments': arguments, 'RunAtLoad': not after,
             'KeepAlive': {'PathState': {after: True}} if after else keep_alive,
             **({'EnvironmentVariables': environment} if environment else {})}
    path = f'{HOME}/Library/LaunchAgents/local.media-manager.{label}.plist'
    vm(f'mkdir -p {HOME}/Library/LaunchAgents && cat > {path} && launchctl bootstrap gui/$(id -u) {path}',
       input=plistlib.dumps(plist).decode())


def boot(name, disk=None, agent=True):
    """The VM started, and answering through tart's guest agent; with agent False, from an image without one, once
    guest_agent() has put it in."""
    subprocess.Popen(['tart', 'run', '--no-graphics', *([f'--disk={disk}'] if disk else []), name],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if not agent:
        guest_agent(name)
    if not until(lambda: vm('true', timeout=20, name=name) == '', 300):
        raise SystemExit(f'{name} did not answer within 5 minutes.')


def ssh(name, script, input=b''):
    """A shell script run in the VM over ssh, as its admin user with the image's password, admin: the way into a Mac
    as it comes, which has no guest agent for vm()."""
    address = subprocess.run(['tart', 'ip', '--wait', '60', name], capture_output=True, text=True).stdout.strip()
    with tempfile.TemporaryDirectory() as folder:
        askpass = Path(folder) / 'askpass'
        askpass.write_text('#!/bin/sh\necho admin\n')
        askpass.chmod(0o700)
        return subprocess.run(
            ['ssh', '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=/dev/null', '-o', 'LogLevel=ERROR',
             '-o', 'PubkeyAuthentication=no', '-o', 'ConnectTimeout=10', f'admin@{address}', script],
            input=input, capture_output=True, timeout=120,
            env={**os.environ, 'SSH_ASKPASS': str(askpass), 'SSH_ASKPASS_REQUIRE': 'force', 'DISPLAY': ':0'})


def guest_agent(name):
    """tart's guest agent, which vm() needs, put into a VM whose image has none, the vanilla one: this Mac's copy, in
    /usr/local/bin and not Homebrew's place, which stays as a new Mac has it, started at login as the base images start
    it (its RPC part is what tart exec uses), then a restart, so the automatic login starts it."""
    found = shutil.which('tart-guest-agent') or shutil.which('tart-guest-agent', path='/opt/homebrew/bin')
    if not found:
        raise SystemExit('fresh copies tart’s guest agent into its VM, so it needs one here: '
                         'brew install openai/tools/tart-guest-agent')
    if not until(lambda: ssh(name, 'true').returncode == 0, 300):
        # The VM's network is a local one to macOS, so its Local Network privacy asks for whatever runs this: Terminal
        # can be allowed it, a LaunchAgent's Python is refused without asking.
        raise SystemExit(f'{name} did not answer ssh within 5 minutes. Run fresh from Terminal, with Local Network '
                         'allowed for it in System Settings › Privacy & Security, and this Mac kept awake.')
    plist = plistlib.dumps({
        'Label': 'org.cirruslabs.tart-guest-agent',
        'ProgramArguments': ['/usr/local/bin/tart-guest-agent', '--run-agent'],
        'EnvironmentVariables': {
            'PATH': '/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin',
            'TERM': 'xterm-256color'},
        'WorkingDirectory': '/Users/admin', 'RunAtLoad': True, 'KeepAlive': True,
        'StandardOutPath': '/tmp/tart-guest-agent.log', 'StandardErrorPath': '/tmp/tart-guest-agent.log'})
    sudo = 'echo admin | sudo -S -p "" '
    for script, data in (('cat > /tmp/tart-guest-agent', Path(os.path.realpath(found)).read_bytes()),
                         ('cat > /tmp/tart-guest-agent.plist', plist),
                         (f'{sudo}mkdir -p /usr/local/bin && '
                          f'{sudo}install -m 755 /tmp/tart-guest-agent /usr/local/bin/ && '
                          f'{sudo}install -m 644 -o root -g wheel /tmp/tart-guest-agent.plist '
                          '/Library/LaunchAgents/org.cirruslabs.tart-guest-agent.plist && '
                          'rm /tmp/tart-guest-agent /tmp/tart-guest-agent.plist && '
                          # And sudo without a password, as the base images have it, which clean() takes for granted.
                          f'{sudo}sh -c \'echo "admin ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/admin-nopasswd && '
                          'chmod 440 /etc/sudoers.d/admin-nopasswd\'', b'')):
        done = ssh(name, script, data)
        if done.returncode:
            raise SystemExit(f'Putting tart’s guest agent in {name} failed: {done.stderr.decode()[-400:]}')
    ssh(name, f'{sudo}shutdown -r now')
    time.sleep(30)


QBITTORRENT_INI = r'''[LegalNotice]
Accepted=true

[BitTorrent]
Session\InterfaceAddress=192.0.2.1
Session\DefaultSavePath=/Users/admin/qbt/downloads

[Preferences]
Connection\UPnP=false
WebUI\Address=127.0.0.1
WebUI\Port=8080
WebUI\LocalHostAuth=false
'''


def make_base():
    """Once: Homebrew's Python, node and wireguard tools, qbittorrent-nox built from its newest release tag, and
    qBittorrent as a LaunchAgent bound to nowhere, so a failed run doesn't build it all again. Nothing in it is secret."""
    global current
    subprocess.run(['tart', 'clone', IMAGE, BASE], check=True)
    boot(BASE)
    current = BASE
    vm('brew install python node wireguard-go wireguard-tools cmake ninja pkgconf boost libtorrent-rasterbar',
       timeout=3600)
    vm('brew install qtbase qttools || brew install qt', timeout=3600)
    vm(r'''set -e
tag=$(git ls-remote --tags --refs https://github.com/qbittorrent/qBittorrent 'release-*' | sed 's#.*/##' |
      grep -E '^release-[0-9.]+$' | sort -V | tail -1)
mkdir -p ~/qbt/downloads ~/qbt/profile/qBittorrent/config && cd ~/qbt
curl -fsSL "https://github.com/qbittorrent/qBittorrent/archive/refs/tags/$tag.tar.gz" | tar xz
cmake -S qBittorrent-$tag -B build -G Ninja -DGUI=OFF -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$(brew --prefix)"
cmake --build build
cp build/qbittorrent-nox.app/Contents/MacOS/qbittorrent-nox ~/qbt/qbittorrent-nox     # On macOS it builds as an app.''',
       timeout=7200)
    vm('cat > ~/qbt/profile/qBittorrent/config/qBittorrent.ini', input=QBITTORRENT_INI)
    agent('qbittorrent', [f'{HOME}/qbt/qbittorrent-nox', f'--profile={HOME}/qbt/profile'], keep_alive=True)
    # Without it, the base was saved without its last minute of writes: the link, qbittorrent-nox and its LaunchAgent.
    vm('sync')
    subprocess.run(['tart', 'stop', BASE], check=True)


def start(name, disk=None):
    """A copy of the base, with qBittorrent started at login."""
    global current
    if BASE not in subprocess.run(['tart', 'list', '--quiet'], capture_output=True, text=True).stdout.split():
        make_base()
    subprocess.run(['tart', 'clone', BASE, name], check=True)
    boot(name, disk)
    current = name
    if not until(lambda: qbittorrent('app/preferences')['current_interface_address'] == NOWHERE, 120):
        raise SystemExit('qBittorrent’s Web API did not answer without a login within two minutes.')


def finish(name, results):
    results.parent.mkdir(exist_ok=True)
    results.write_text(json.dumps(passed, indent=2, ensure_ascii=False))
    subprocess.run(['tart', 'stop', name], capture_output=True)
    subprocess.run(['tart', 'delete', name], capture_output=True)
    checks = [v for k, v in passed.items() if not k.endswith(' is')]     # Not what a disk is: that's a record.
    print(f'{sum(v is True or v == "ok" for v in checks)} of {len(checks)} passed. '
          f'{results.relative_to(ROOT)}')


def qbittorrent(method, form=None):
    """qBittorrent's Web API in the VM, through its bypass for localhost."""
    data = ' '.join(f'--data-urlencode {json.dumps(f"{k}={v}")}' for k, v in (form or {}).items())
    reply = vm(f'curl -fsS {data} {QBITTORRENT}/api/v2/{method}', timeout=60)
    return json.loads(reply) if reply.strip()[:1] in ('{', '[') else reply


# drive

PROBE_PYTHON = r'''
import json, os, sys
folder, out = sys.argv[1], sys.argv[2]
try:
    os.makedirs(folder, exist_ok=True)
    path = os.path.join(folder, 'probe.txt')
    with open(path, 'w') as f:
        f.write('written')
    result = 'ok' if open(path).read() == 'written' and 'probe.txt' in os.listdir(folder) else 'read back wrong'
except OSError as error:
    result = f'refused ({error.strerror})'
with open(out, 'w') as f:
    f.write(result)
'''

PROBE_NODE = r'''
const fs = require('fs'), path = require('path');
const [folder, out] = process.argv.slice(2);
let result;
try {
  fs.mkdirSync(folder, {recursive: true});
  const file = path.join(folder, 'probe.txt');
  fs.writeFileSync(file, 'written');
  result = fs.readFileSync(file, 'utf8') === 'written' && fs.readdirSync(folder).includes('probe.txt') ? 'ok' : 'read back wrong';
} catch (error) { result = `refused (${error.code})`; }
fs.writeFileSync(out, result);
'''


def outcome(path, seconds=60):
    """What a probe wrote, or stalled when it wrote nothing in time."""
    found = []
    until(lambda: found.append(vm(f'cat {path}').strip()) or found[-1], seconds)
    return found[-1] if found and found[-1] else 'stalled'


def radarr(method, body=None, key=''):
    data = f"-H 'Content-Type: application/json' -d {json.dumps(json.dumps(body))}" if body is not None else ''
    return vm(f"curl -sS --max-time 60 -o /dev/null -w '%{{http_code}}' -H 'X-Api-Key: {key}' {data} "
              f"{RADARR}/api/v3/{method}", check=False, timeout=90).strip()     # 000: no answer in time.


def drive():
    disk = Path(tempfile.mkdtemp(prefix='media-manager-vm-')) / 'media.img'
    with open(disk, 'wb') as file:
        file.truncate(8 * 1024 ** 3)     # A second disk of 8 GiB, sparse.
    name = 'media-manager-drive'
    try:
        start(name, disk)
        listing = vm('diskutil list')
        whole = re.search(r'\*8\.\d GB\s+(disk\d+)', listing)[1]
        vm(f'sudo diskutil eraseDisk APFS Media {whole}', timeout=120)
        vm('hdiutil create -size 2g -fs APFS -volname Images -type SPARSE ~/images && hdiutil attach ~/images.sparseimage',
           timeout=120)
        volumes = {'home folder': f'{HOME}/media', 'second disk': '/Volumes/Media', 'disk image': '/Volumes/Images'}
        for volume, place in volumes.items():
            if place.startswith('/Volumes'):
                info = vm(f'diskutil info {place}')
                kind = ', '.join(re.findall(r'(?m)^\s*(?:Device Location|Removable Media|Protocol):[ \t]*(\S.*)$', info))
                passed[f'{volume} is'] = kind
                print(f'      {volume}: {kind}')

        vm('mkdir -p ~/probes && cat > ~/probes/probe.py', input=PROBE_PYTHON)
        vm('cat > ~/probes/probe.js', input=PROBE_NODE)
        for program, command in (('python', ['/opt/homebrew/bin/python3', f'{HOME}/probes/probe.py']),
                                 ('node', ['/opt/homebrew/bin/node', f'{HOME}/probes/probe.js'])):
            for volume, place in volumes.items():
                label = f'probe-{program}-{volume.replace(" ", "-")}'
                agent(label, [*command, f'{place}/{program}', f'{HOME}/probes/{label}.txt'])
                check(f'{program} from launchd on the {volume}', outcome(f'{HOME}/probes/{label}.txt'))

        # qbittorrent-nox: its torrent creator reads a file there and writes a .torrent beside it.
        for volume, place in volumes.items():
            vm(f'mkdir -p {place}/torrents && head -c 1048576 /dev/urandom > {place}/torrents/probe.bin')
            try:
                task = qbittorrent('torrentcreator/addTask', {'sourcePath': f'{place}/torrents/probe.bin',
                                                              'torrentFilePath': f'{place}/torrents/probe.torrent',
                                                              'private': 'true', 'startSeeding': 'false'})['taskID']
            except SystemExit:
                check(f'qbittorrent-nox from launchd on the {volume}', 'not tested: it has no torrent creator')
                continue
            finished = task and until(lambda: qbittorrent(f'torrentcreator/status?taskID={task}')[0]['status']
                                      in ('Finished', 'Failed'), 60)
            state = qbittorrent(f'torrentcreator/status?taskID={task}')[0] if finished else {}
            check(f'qbittorrent-nox from launchd on the {volume}',
                  'ok' if state.get('status') == 'Finished' and vm(f'test -s {place}/torrents/probe.torrent && echo yes').strip()
                  else f'refused ({state.get("errorMessage")})' if state else 'stalled')

        # Radarr a build behind its newest release, so it can update itself. Within the same major version: Radarr
        # won't install a major update by itself ("please update manually").
        key = secrets.token_hex(16)
        releases = json.loads(vm('curl -fsSL https://api.github.com/repos/Radarr/Radarr/releases?per_page=20'))
        newest = next(r for r in releases if not r['prerelease'])
        behind = next(r for r in releases[releases.index(newest) + 1:]
                      if r['tag_name'].split('.')[0] == newest['tag_name'].split('.')[0])
        older = next(a['browser_download_url'] for a in behind['assets']
                     if 'osx' in a['name'] and 'arm64' in a['name'] and 'app' not in a['name'] and a['name'].endswith('.tar.gz'))
        vm(f'mkdir -p ~/apps && curl -fsSL {older} | tar xz -C ~/apps', timeout=600)
        agent('radarr', [f'{HOME}/apps/Radarr/Radarr', '-nobrowser', f'-data={HOME}/apps/radarr-data'],
              {'RADARR__AUTH__APIKEY': key}, keep_alive=True)
        if not until(lambda: radarr('system/status', key=key) == '200', 180):
            raise SystemExit('Radarr did not answer within 3 minutes.')
        version = json.loads(vm(f"curl -fsS -H 'X-Api-Key: {key}' {RADARR}/api/v3/system/status"))['version']

        def root_folders(suffix):
            for volume, place in volumes.items():
                vm(f'mkdir -p {place}/movies{suffix}')
                answer = radarr('rootfolder', {'path': f'{place}/movies{suffix}'}, key)
                check(f'Radarr {"after" if suffix else "before"} its update adds a root folder on the {volume}',
                      'ok' if answer == '201' else 'stalled' if answer in ('', '000') else f'refused (HTTP {answer})')
        root_folders('')
        radarr('command', {'name': 'ApplicationUpdate'}, key)
        updated = until(lambda: json.loads(vm(f"curl -fsS -H 'X-Api-Key: {key}' {RADARR}/api/v3/system/status"))
                        ['version'] != version, 900)
        check('Radarr updated itself', updated)
        if updated:
            root_folders('-after-update')
    finally:
        finish(name, ROOT / 'results/vm-drive.json')
        shutil.rmtree(disk.parent, ignore_errors=True)


# vpn

PUBLIC_ADDRESS = r'''
import socket, sys
s = socket.socket()
s.settimeout(10)
if len(sys.argv) > 1:
    s.setsockopt(socket.IPPROTO_IP, 25, socket.if_nametoindex(sys.argv[1]))     # IP_BOUND_IF, as libtorrent binds.
s.connect(("api.ipify.org", 80))
s.sendall(b"GET / HTTP/1.0\r\nHost: api.ipify.org\r\n\r\n")
print(s.recv(4096).split(b"\r\n\r\n")[-1].decode().strip())
'''

# The public address the provider's gateway forwards from, by NAT-PMP (opcode 0). Proton's can differ from the one
# connections leave from, which is what a website sees.
FORWARDED_ADDRESS = r'''
import socket, struct, sys
utun, address = sys.argv[1:]
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.IPPROTO_IP, 25, socket.if_nametoindex(utun))
s.bind((address, 0))
s.settimeout(3)
s.sendto(struct.pack('!BB', 0, 0), (address.rsplit('.', 1)[0] + '.1', 5351))
print(socket.inet_ntoa(s.recv(16)[8:12]))
'''

# What qBittorrent saves when it's bound to an interface by name, here one another program holds.
SAVED = r'''
import re, sys
path, name = sys.argv[1:]
text = re.sub(r'(?m)^Session\\Interface(Name|Address)?=.*\n', '', open(path).read())
text = text.replace('[BitTorrent]\n', f'[BitTorrent]\nSession\\Interface={name}\nSession\\InterfaceAddress=\nSession\\InterfaceName={name}\n', 1)
open(path, 'w').write(text)
'''
NOWHERE_SAVED = 'Session\\Interface=, Session\\InterfaceAddress=192.0.2.1, Session\\InterfaceName='
LABEL = 'local.media-manager.qbittorrent'
PLIST = f'{HOME}/Library/LaunchAgents/{LABEL}.plist'
INI = f'{HOME}/qbt/profile/qBittorrent/config/qBittorrent.ini'
STANDIN = 'utun99'     # The tunnel never gets it: wireguard-go takes the lowest free number.
TUNNEL_STARTED = '/var/run/wireguard'     # setup.py's: qBittorrent's LaunchAgent waits for it.
DAEMON_PLIST = '/Library/LaunchDaemons/local.media-manager.vpn.plist'
tunnels = set()     # Every utun the tunnel has had: its traffic may be on any of them.


def status():
    return json.loads(vm(f'cat "{FOLDER}/status.json"'))


def saved_bind(ini):
    """qBittorrent's saved bind, its three lines in the order the daemon writes them."""
    return vm(rf"grep '^Session\\Interface' {ini}", check=False).strip().replace('\n', ', ')


def bound():
    """What qBittorrent is bound to: an address when it has one, which wins over an interface's name, or the name."""
    preferences = qbittorrent('app/preferences')
    return preferences['current_interface_address'] or preferences['current_network_interface']


def tunnel_up():
    s = status()
    if s['up'] and time.time() - s['updated'] < 30 and s['interface'] and bound() == s['interface']:
        tunnels.add(s['interface'])
        return True
    return False


def default_route():
    return vm("route -n get default | awk '/interface:/ {print $2}'").strip()


def stop_qbittorrent():
    """qBittorrent's LaunchAgent booted out and gone from launchd, so it can be bootstrapped again at once."""
    vm(f'launchctl bootout gui/$(id -u)/{LABEL}', check=False)
    until(lambda: vm(f'launchctl print gui/$(id -u)/{LABEL} >/dev/null 2>&1 || echo gone', check=False).strip() == 'gone', 30)


def first():
    return next((t for t in qbittorrent('torrents/info') if 'amd64' in t['name']), {})


def downloading():
    """The first torrent unfinished and coming in, so the phase after it has traffic to leak."""
    torrent = first()
    return torrent.get('progress', 1) < 1 and torrent.get('dlspeed', 0) > 0


def closed():
    preferences = qbittorrent('app/preferences')
    return all(preferences.get(key) == value for key, value in CLOSED.items())


def debian(arch):
    """The address of this week's Debian netinst torrent for arch. Debian's server answers 500 now and then."""
    listing = DEBIAN.format(arch)
    return listing + re.search(rf'href="(debian-[0-9.]+-{arch}-netinst\.iso\.torrent)"',
                               vm(f'curl -fsSL --retry 5 --retry-all-errors {listing}'))[1]


def add(url):
    """As Radarr and Sonarr do: they fetch the .torrent themselves and hand qBittorrent the file."""
    vm(f'curl -fsSL --retry 5 --retry-all-errors -o /tmp/add.torrent {url} && curl -fsS -F torrents=@/tmp/add.torrent {QBITTORRENT}/api/v2/torrents/add')


def capture(name):
    """tcpdump of everything qBittorrent sends and receives, on every interface, each packet with its interface. All of
    them, since each new tunnel can have a new utun."""
    vm(f"sudo sh -c 'nohup tcpdump -i pktap,all -Q proc=qbittorrent-nox -U -w /tmp/{name}.pcap >/dev/null 2>&1 &'; sleep 2")


def captured(name):
    vm(f"sudo pkill -f 'tcpdump.*{name}.pcap'; sleep 2", check=False)
    return vm(f'sudo tcpdump -r /tmp/{name}.pcap -n -k I 2>/dev/null').splitlines()


def traffic(lines, inside):
    """From tcpdump -k I lines: packets and bytes of payload per interface, and the flows on interfaces not inside,
    most first."""
    per, flows = {}, {}
    for line in lines:
        interface = re.match(r'\S+ \((\w+)', line)
        if not interface:
            continue
        size = re.search(r'length (\d+)', line)
        packets, total = per.get(interface[1], (0, 0))
        per[interface[1]] = (packets + 1, total + (int(size[1]) if size else 0))
        if interface[1] not in inside:
            ends = re.search(r'IP6? (\S+) > (\S+?):', line)
            flow = f'{interface[1]} ' + (' <> '.join(sorted(ends.groups())) if ends else line[:80])
            flows[flow] = flows.get(flow, 0) + 1
    return per, sorted(flows.items(), key=lambda item: -item[1])[:10]


def private_key(config):
    return re.search(r'^\s*PrivateKey\s*=\s*(\S+)', config, re.M | re.I)[1]


def vpn(config_path):
    config = Path(config_path).read_text()
    name = 'media-manager-vpn'
    try:
        start(name)
        for file in ('vpn.py', 'install-vpn.sh'):
            vm(f'mkdir -p ~/server && cat > ~/server/{file}', input=(ROOT / 'server' / file).read_text())
        # qBittorrent as setup starts it: qbittorrent-nox as its LaunchAgent's own program, from the base, bound to
        # nowhere.
        if not until(lambda: bound() == NOWHERE, 60):
            raise SystemExit('qBittorrent was not running bound to nowhere within a minute.')
        vm(f'mkdir -p {STATE}')
        lan = default_route()
        vm('cat > /tmp/wg.conf', input=config)
        print(vm(f'sudo sh ~/server/install-vpn.sh /tmp/wg.conf {STATE} {QBITTORRENT} {INI}; rm -f /tmp/wg.conf',
                 check=False, timeout=180).strip())
        check('the tunnel comes up and qBittorrent is bound to its utun by name', until(tunnel_up, 120))
        # From here, qBittorrent's LaunchAgent as setup makes it: started once the tunnel has been.
        stop_qbittorrent()
        agent('qbittorrent', [f'{HOME}/qbt/qbittorrent-nox', f'--profile={HOME}/qbt/profile'], after=TUNNEL_STARTED)
        until(tunnel_up, 120)
        # From here to the restart: none of it may be outside the tunnel, and some on it shows the filter catches it.
        capture('qbittorrent')
        tunnel_checks(STATE, INI, lan, private_key(config))
        vm('sudo shutdown -r now', check=False, timeout=30, retry=False)
        time.sleep(30)
        check('after a restart the tunnel and qBittorrent’s bind come back by themselves', until(tunnel_up, 300))
        check('the VM’s default route is still its own after all of it', default_route() == lan)
    finally:
        finish(name, ROOT / 'results/vm-vpn.json')     # Deleting the VM deletes its copy of the config.


# sites

SITE_PROXY_PORT = 4175     # setup.py's
ECHO = 'https://api.ipify.org'     # Answers with the address a connection came from.


def proxied(url):
    """What the proxy in the VM answers for url, as Prowlarr asks it: its own code (CONNECT's, for https), and the
    page."""
    out = vm(f"curl -s -m 30 -x http://127.0.0.1:{SITE_PROXY_PORT} -w '\\n%{{http_connect}} %{{http_code}}' "
             f"{shlex.quote(url)}", check=False, timeout=90)
    page, _, codes = out.rstrip('\n').rpartition('\n')
    connect, code = (codes.split() + ['000', '000'])[:2]
    return (connect if url.startswith('https:') else code), page.strip()


def sites(config_path):
    config = Path(config_path).read_text()
    name = 'media-manager-sites'
    try:
        start(name)
        for file in ('vpn.py', 'install-vpn.sh', 'vpn-proxy.py'):
            vm(f'mkdir -p ~/server && cat > ~/server/{file}', input=(ROOT / 'server' / file).read_text())
        if not until(lambda: bound() == NOWHERE, 60):
            raise SystemExit('qBittorrent was not running bound to nowhere within a minute.')
        vm(f'mkdir -p {STATE}')
        lan = default_route()
        vm('cat > /tmp/public.py', input=PUBLIC_ADDRESS)
        own = vm('/usr/bin/python3 /tmp/public.py').strip()
        agent('vpn-proxy', ['/usr/bin/python3', '-I', f'{HOME}/server/vpn-proxy.py', f'{FOLDER}/status.json',
                            str(SITE_PROXY_PORT)], keep_alive=True)
        check('before the tunnel is up, the proxy answers 503', until(lambda: proxied(ECHO)[0] == '503', 30))
        # Its process, or processes, should /usr/bin/python3 start the real one as a second: the capture follows them.
        pids = sorted(vm("pgrep -f 'server/vpn-proxy.py'", check=False).split())
        which = ' or '.join(f'pid={pid}' for pid in pids)
        vm(f"sudo sh -c 'nohup tcpdump -i pktap,all -Q \"{which}\" -U -w /tmp/sites.pcap >/dev/null 2>&1 &'; sleep 2")

        vm('cat > /tmp/wg.conf', input=config)
        print(vm(f'sudo sh ~/server/install-vpn.sh /tmp/wg.conf {STATE} {QBITTORRENT} {INI}; rm -f /tmp/wg.conf',
                 check=False, timeout=180).strip())
        check('the tunnel comes up', until(tunnel_up, 120))
        check('the daemon’s status names the VPN’s DNS server', until(lambda: bool(status().get('dns')), 15))
        listening = vm(f'lsof -nP -iTCP:{SITE_PROXY_PORT} -sTCP:LISTEN', check=False)
        check('the proxy listens on 127.0.0.1 only', f'127.0.0.1:{SITE_PROXY_PORT}' in listening
              and f'*:{SITE_PROXY_PORT}' not in listening)

        through = vm(f'/usr/bin/python3 /tmp/public.py {status()["interface"]}').strip()
        code, page = proxied(ECHO)
        check('an https site through the proxy sees an address that isn’t the Mac’s own',
              code == '200' and re.fullmatch(r'[0-9.]+', page) is not None and page != own)
        passed['the address an https site saw is the tunnel’s own, as a bound socket sees it, is'] = page == through
        code, page = proxied('http://api.ipify.org/')
        check('and an http:// site too', code == '200' and re.fullmatch(r'[0-9.]+', page) is not None and page != own)
        check('a name the VPN’s DNS doesn’t know gets 502', proxied('https://no-such-site.invalid/')[0] == '502')
        check('a private address gets 403', proxied('http://192.168.64.1/')[0] == '403')
        check('and so do the Mac’s own services', proxied('http://127.0.0.1:8080/')[0] == '403')

        vm('sudo launchctl bootout system/local.media-manager.vpn', check=False, timeout=60)
        check('with the tunnel’s daemon booted out, the proxy answers 503 within 45 seconds',
              until(lambda: proxied(ECHO)[0] == '503', 45))
        check('and still does a little later', proxied(ECHO)[0] == '503' and proxied('http://api.ipify.org/')[0] == '503')
        vm(f'sudo launchctl bootstrap system {DAEMON_PLIST}', check=False, timeout=60)
        check('with the daemon back, the proxy carries sites again',
              until(lambda: tunnel_up() and proxied(ECHO)[0] == '200', 180))

        check('the proxy ran as the same process the whole time, so the capture saw all it sent',
              bool(pids) and sorted(vm("pgrep -f 'server/vpn-proxy.py'", check=False).split()) == pids)
        vm("sudo pkill -f 'tcpdump.*sites.pcap'; sleep 2", check=False)
        lines = vm('sudo tcpdump -r /tmp/sites.pcap -n -k I 2>/dev/null').splitlines()
        per, outside = traffic(lines, tunnels | {'lo0'})
        passed['what the proxy sent, per interface (packets, bytes), is'] = json.dumps(per)
        check('the proxy sent nothing outside the tunnel and the loopback, the whole time',
              not outside and any(interface.startswith('utun') for interface in per))
        for flow, count in outside:
            print(f'      outside: {flow} ({count})')
        check('the VM’s default route is still its own', default_route() == lan)
    finally:
        finish(name, ROOT / 'results/vm-sites.json')     # Deleting the VM deletes its copy of the config.


def tunnel_checks(state, ini, lan, key):
    """The VPN test's checks of a tunnel that's up, with capture('qbittorrent') already running: state is the helper's
    state folder, where a reconnect is asked for, and ini the settings qBittorrent saves when it quits."""
    address = status()['address']

    # First, the one the design rests on: a socket bound to the utun leaves through the tunnel.
    vm('cat > /tmp/public.py', input=PUBLIC_ADDRESS)
    own = vm('/usr/bin/python3 /tmp/public.py').strip()
    through = vm(f'/usr/bin/python3 /tmp/public.py {status()["interface"]}').strip()
    check('a socket bound to the tunnel’s utun leaves through the tunnel', bool(through) and through != own)
    check('the VM’s default route is still its own', default_route() == lan)

    check('qBittorrent’s own fetches go to a proxy nobody listens on, BitTorrent’s don’t', until(closed, 10))
    # Slowed, so it's still downloading through every phase below; it's sped up after them.
    qbittorrent('transfer/setDownloadLimit', {'limit': 500000})
    add(debian('amd64'))

    # qBittorrent fetching a .torrent itself would leave on the LAN without the proxy: with it, nothing is added.
    url = debian('arm64')
    qbittorrent('torrents/add', {'urls': url, 'stopped': 'true'})
    time.sleep(15)
    check('a torrent added by URL fails instead of being fetched outside the tunnel',
          not any('arm64' in t['name'] for t in qbittorrent('torrents/info')))
    qbittorrent('app/setPreferences', {'json': json.dumps({'proxy_type': 'None', 'proxy_misc': False})})
    check('the proxy turned off in the Web UI is put back within 10 seconds', until(closed, 10))

    check('NAT-PMP gives a port and qBittorrent listens on it',
          until(lambda: status()['port'] and qbittorrent('app/preferences')['listen_port'] == status()['port'], 120))
    vm('cat > /tmp/forwarded.py', input=FORWARDED_ADDRESS)
    forwarded = vm(f'/usr/bin/python3 /tmp/forwarded.py {status()["interface"]} {address}').strip()
    with socket.socket() as probe:
        probe.settimeout(10)
        check('qBittorrent is reachable on the forwarded port from outside',
              probe.connect_ex((forwarded, status()['port'])) == 0)

    check('the first Debian torrent is downloading before the tunnel is killed', until(downloading, 300))
    vm(f'sudo pkill -9 -f "{FOLDER}/wireguard-go"')
    check('with the tunnel killed, qBittorrent is bound to nowhere within 10 seconds',
          until(lambda: bound() == NOWHERE, 10))
    check('the tunnel comes back and qBittorrent with it', until(tunnel_up, 90))

    # Wrong, and the old way: bound by the address, a second interface holding it would carry the traffic.
    qbittorrent('app/setPreferences', {'json': json.dumps({'current_network_interface': '',
                                                           'current_interface_address': address})})
    check('a bind by address is put back to the utun within 10 seconds', until(tunnel_up, 10))

    vm(f'launchctl kickstart -k gui/$(id -u)/{LABEL}')
    check('qBittorrent started again comes back bound to the tunnel', until(tunnel_up, 60))

    check('the first torrent is downloading before a reconnect', until(downloading, 180))
    vm(f'touch {state}/vpn-reconnect')
    check('reconnect is taken within 10 seconds',
          until(lambda: vm(f'test -e {state}/vpn-reconnect || echo taken').strip() == 'taken', 10))
    check('and the tunnel is back after it', until(tunnel_up, 90))

    # Bound by name, a clash doesn't carry qBittorrent's traffic. Downloads stop anyway, with the reason, so a bind
    # by address from the Web UI between two checks can't use it either.
    check('the first torrent is downloading before a clash', until(downloading, 180))
    vm(f'sudo ifconfig lo0 alias {address}/32')
    check('a second interface with the tunnel’s address stops downloads and says why',
          until(lambda: status()['problem'] == COLLISION.format(address) and bound() == NOWHERE, 15))
    vm(f'sudo ifconfig lo0 -alias {address}')
    check('and downloads start again once it’s gone', until(tunnel_up, 90))

    # A utun name qBittorrent saved can be another program's by its next start: another VPN's, or Tailscale's, as at
    # a boot. A stand-in, with a default route scoped to it, saved as qBittorrent saves a name, then a boot as it can
    # go: the daemon gone and /var/run emptied, and the login that starts qBittorrent before the daemon's first check.
    vm(f'sudo /opt/homebrew/bin/wireguard-go {STANDIN} && sleep 2 && '
       f'sudo ifconfig {STANDIN} inet 10.99.0.2/32 10.99.0.2 alias && sudo ifconfig {STANDIN} up && '
       f'sudo route -q -n add -inet default -interface {STANDIN} -ifscope {STANDIN}')
    check('the first torrent is downloading before qBittorrent stops', until(downloading, 180))
    stop_qbittorrent()
    check('with qBittorrent stopped, the daemon sets its saved bind to nowhere', until(lambda: saved_bind(ini) == NOWHERE_SAVED, 30))
    vm(f'/usr/bin/python3 - {ini} {STANDIN}', input=SAVED)
    time.sleep(12)
    print('      saved: ' + saved_bind(ini))
    check('and leaves a bind saved after that, once each time it stops', saved_bind(ini) != NOWHERE_SAVED)
    vm(f'sudo launchctl bootout system/local.media-manager.vpn; sudo rm -rf {TUNNEL_STARTED}', check=False)
    capture('stale')
    vm(f'launchctl bootstrap gui/$(id -u) {PLIST}')
    time.sleep(15)
    check('qBittorrent, its LaunchAgent loaded before the VPN’s daemon, waits for the tunnel',
          vm('pgrep -x qbittorrent-nox', check=False).strip() == '')
    logged = int(vm(f'sudo wc -l < {VPN_LOG}').strip() or 0)
    vm(f'sudo launchctl bootstrap system {DAEMON_PLIST}')
    check('qBittorrent started after that comes back bound to the tunnel', until(tunnel_up, 120))
    check('the VPN’s daemon set its saved bind to nowhere first', 'its saved bind is set to nowhere' in vm(
        f'sudo tail -n +{logged + 1} {VPN_LOG}', check=False))
    time.sleep(20)     # Started on its saved bind, the experiment saw the stand-in used for 20 seconds.
    per, outside = traffic(captured('stale'), {status()['interface'], 'lo0'})
    check('and it sent nothing through the other utun meanwhile, or anywhere but the tunnel',
          not outside and STANDIN not in tunnels)
    if outside:
        print(f'      outside the tunnel: {outside}')
    vm(f"sudo pkill -f 'wireguard-go {STANDIN}'", check=False)

    check('the first torrent was still downloading after every phase', first().get('progress', 1) < 1)
    qbittorrent('transfer/setDownloadLimit', {'limit': 0})
    check('the first Debian torrent finishes', until(lambda: first().get('progress') == 1, 2400))

    # A clean speed: the arm64 netinst, with the tunnel left alone, from its first byte to its last.
    add(url)
    arm = lambda: next((t for t in qbittorrent('torrents/info') if 'arm64' in t['name']), {})
    added = time.time()
    check('the second Debian torrent starts', until(lambda: arm().get('downloaded', 0) > 0, 300))
    begun = time.time()
    check('and finishes', until(lambda: arm().get('progress') == 1, 1800))
    seconds = max(1, time.time() - begun)
    passed['clean download is'] = (f'{round(arm()["size"] / 1e6)} MB in {round(seconds)} s, '
                                   f'{round(arm()["size"] / 1e6 / seconds, 1)} MB/s, first byte after {round(begun - added)} s')
    print(f'      {passed["clean download is"]}')

    per, outside = traffic(captured('qbittorrent'), tunnels | {'lo0'})
    per.setdefault(lan, (0, 0))
    passed['qBittorrent’s traffic is'] = '; '.join(
        f'{interface} {packets:,} packets, {total:,} bytes of payload'
        for interface, (packets, total) in sorted(per.items(), key=lambda item: -item[1][0]))
    print(f'      {passed["qBittorrent’s traffic is"]}')
    check('qBittorrent sent its traffic on the tunnel (the filter works)', any(i in tunnels for i in per))
    check('qBittorrent sent nothing outside the tunnel, on the LAN or anywhere else, through all of it', not outside)
    if outside:
        print(f'      outside the tunnel: {outside}')
    check('the daemon’s log has no private key',
          vm('sudo grep -cFf /dev/stdin /Library/Logs/media-manager-vpn.log', input=key + '\n', check=False).strip() == '0')


# setup

SETUP_STATE = f'{HOME}/media-server/state'
# What the checks run in the VM: Homebrew's Python and ffmpeg, and the helper, on a Mac; on Ubuntu, its own Python,
# and ffmpeg and the helper in the server's container, which has the state and media folders at their own paths.
PYTHON = '/usr/bin/python3' if DOCKER else '/opt/homebrew/bin/python3'
FFMPEG, FFPROBE = (('docker exec media-manager ffmpeg', 'docker exec media-manager ffprobe') if DOCKER else
                   ('/opt/homebrew/bin/ffmpeg', '/opt/homebrew/bin/ffprobe'))
HELPER = (f'docker exec -i media-manager python3 {SETUP_STATE}/helper.py' if DOCKER else
          f'MEDIA_MANAGER_HOME={SETUP_STATE} {SETUP_STATE}/helper.py')
MEDIA = f'{HOME}/Media/media' if DOCKER else f'{HOME}/Media'     # Where the movies, shows and books folders are.
SEEN = '/data/media' if DOCKER else MEDIA     # That folder, as the services see it.
SERVED = 'http://127.0.0.1:8000'
ONE_LINE = f'curl -fsSL {SERVED}/setup.sh | MEDIA_MANAGER_ARCHIVE={SERVED}/media-manager.tar.gz sh'
OWNER = 'owner@example.com'     # The stand-in Tailscale's login.
# Setup's first questions, which kinds of media the server is for, one each; Return keeps each as it was, which on a
# new server is all three.
KINDS = {'movies': 'Movies', 'shows': 'TV shows', 'books': 'Books'}
# The services each kind needs, as setup.py's NEEDED has them; Prowlarr and the front door are on every server.
NEEDS = {'movies': ('jellyfin', 'radarr', 'seerr', 'bazarr'), 'shows': ('jellyfin', 'sonarr', 'seerr', 'bazarr'),
         'books': ('audiobookshelf', 'shelfmark')}
QUESTIONS = [*((kind, rf'{word}\? \[[yY]/[nN]\] ', '') for kind, word in KINDS.items()),
             ('media folder', r'should your .* go\? ', ''), ('server name', r'call this server\? ', 'Media Server'),
             ('VPN config', r'WireGuard config file\? ', '')]
if not DOCKER:     # On a Mac, last: whether TVs, iPhones and iPads on its home network use it, through the front door's door there.
    QUESTIONS.append(('TVs', r'on this home network use the server without Tailscale\? \[[yY]/[nN]\] ', ''))
SETUP_INI = f'{HOME}/media-server/data/qbittorrent/qBittorrent/config/qBittorrent.ini'
VPN_LOG = '/Library/Logs/media-manager-vpn.log'
BOOT_CAPTURE = '/Library/LaunchDaemons/local.media-manager-test.capture.plist'     # tcpdump from boot.
DAEMON = "sudo launchctl print system/local.media-manager.vpn | awk '$1 == \"pid\" {print $3}'"
# The free space on the VM's disk every five seconds, in KB, for how much setup takes at most: its builds are removed.
FREE_SPACE = "while :; do df -k / | awk 'NR == 2 {print $4}' >> /tmp/free.log; sleep 5; done\n"


def clean(name, image=IMAGE):
    """A copy of the macOS image as it comes, for setup. The base already has setup's packages and a qBittorrent on
    port 8080, which would hide setup's own steps and hold its port."""
    global current
    subprocess.run(['tart', 'clone', image, name], check=True)
    MADE.add(name)
    # The image's 50 GB leaves about 17 free. 8 GB and 4 cores, a base MacBook Air's memory, so every timing and
    # measurement is a low-end Mac's. Its screen too: the image's 1024 by 768 is too short for Prism's Setup window,
    # which macOS then shrinks, so Set Up moves out from under prism's click.
    subprocess.run(['tart', 'set', name, '--disk-size', '100', '--memory', '8192', '--cpu', '4',
                    '--display', '1470x956'], check=True)
    boot(name, agent=image != VANILLA)
    current = name
    vm('yes | sudo diskutil repairDisk disk0 >/dev/null 2>&1; sudo diskutil apfs resizeContainer disk0s2 0 >/dev/null', check=False)
    # The image's sudo needs no password for a command, but asks for one for sudo -v, which setup runs before its root
    # steps. The test types none.
    vm("echo 'Defaults verifypw=any' | sudo tee /etc/sudoers.d/media-manager-test >/dev/null")
    # Awake on power, as setup's root step leaves a server, so its power part asks for the password only in `fresh`,
    # which puts a new Mac's sleep back.
    vm('sudo pmset -c sleep 0; if pmset -g cap | grep -qw autorestart; then sudo pmset -a autorestart 1; fi')


def serve_checkout():
    """This checkout as the one line fetches it, served inside the VM: setup.sh and an archive of the repository."""
    listed = subprocess.run(['git', 'ls-files', '--cached', '--others', '--exclude-standard'], cwd=ROOT,
                            capture_output=True, text=True, check=True).stdout.splitlines()
    files = [f for f in listed if f.startswith(('server/', 'tests/')) or f in ('setup.sh', 'README.md')]
    with tempfile.TemporaryDirectory() as folder:
        archive = Path(folder) / 'media-manager.tar.gz'
        subprocess.run(['tar', '--no-xattrs', '-czf', archive, '-s', ',^,media-manager/,', *files], cwd=ROOT, check=True)
        subprocess.run(['tart', 'exec', '-i', current, '/bin/bash', '-lc', 'mkdir -p ~/serve && cat > ~/serve/media-manager.tar.gz'],
                       input=archive.read_bytes(), check=True)
    vm('cat > ~/serve/setup.sh', input=(ROOT / 'setup.sh').read_text())
    vm('nohup /usr/bin/python3 -m http.server 8000 --bind 127.0.0.1 --directory ~/serve >/dev/null 2>&1 &')
    if not until(lambda: vm(f"curl -s -o /dev/null -w '%{{http_code}}' {SERVED}/setup.sh") == '200', 30):
        raise SystemExit('The checkout could not be served in the VM.')


class Terminal:
    """A command in a terminal in the VM, as a person runs it: each answer typed once its question shows, and all it
    shows kept, with where each answer was typed, for the pictures."""

    def __init__(self, command):
        import fcntl, pty, struct, termios
        self.master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 40, 110, 0, 0))
        self.process = subprocess.Popen(['tart', 'exec', '-i', '-t', current, '/bin/bash', '-lc', command],
                                        stdin=slave, stdout=slave, stderr=slave, close_fds=True)
        os.close(slave)
        self.seen, self.steps = b'', []

    def read(self, seconds):
        """What came within seconds: b'' once the terminal has closed, None if nothing came."""
        import select
        if not select.select([self.master], [], [], seconds)[0]:
            return None
        try:
            chunk = os.read(self.master, 65536)
        except OSError:
            chunk = b''
        self.seen += chunk
        return chunk

    def text(self):
        return self.seen.decode(errors='replace').replace('\r\n', '\n')

    def expect(self, pattern, seconds):
        """The first match of pattern in what it shows, waiting up to seconds; None if it ends or the time runs out."""
        end = time.time() + seconds
        while time.time() < end:
            found = re.search(pattern, self.text())
            if found or self.read(1) == b'':
                return found or re.search(pattern, self.text())
        return None

    def answer(self, step, text):
        self.steps.append((step, len(self.text())))
        os.write(self.master, text.encode() + b'\r')

    def finish(self, seconds):
        """Its exit status once it ends, or None if it's still going after seconds."""
        end = time.time() + seconds
        while time.time() < end and self.process.poll() is None:
            self.read(1)
        while self.read(0.5):
            pass
        self.steps.append(('end', len(self.text())))
        return self.process.poll()

    def stop(self):
        self.process.kill()
        self.process.wait(10)


COLUMNS, ROW, PAD, BAR = 110, 16, 14, 28     # The terminal's size, as Terminal sets it, and its picture's measures.
ANSI = {0: '#000', 1: '#c33', 2: '#3a3', 3: '#cc3', 4: '#36c', 5: '#c3c', 6: '#3cc', 7: '#fff'}


def picture(text, path, title):
    """What a terminal window shows at the end of text, as a PNG rendered from HTML by Quick Look, which renders a
    page 1024 points square: up to 58 rows, the newest. The QR code's half blocks are stretched to close their rows."""
    import html
    lines = []
    for line in text.split('\n'):
        plain = re.sub(r'\x1b\[[0-9;]*m', '', line)
        lines += [line] if len(plain) <= COLUMNS or '\x1b' in line else \
            [plain[i:i + COLUMNS] for i in range(0, len(plain), COLUMNS)]
    rows = []
    for line in lines[-58:]:
        spans, style = [], {}
        for part in re.split(r'(\x1b\[[0-9;]*m)', line):
            codes = re.fullmatch(r'\x1b\[([0-9;]*)m', part)
            if codes:
                for code in [int(c) for c in codes[1].split(';') if c] or [0]:
                    if code == 0:
                        style = {}
                    elif 30 <= code <= 37 or 40 <= code <= 47:
                        style['color' if code < 40 else 'background'] = ANSI[code % 10]
            elif part:
                css = ';'.join(f'{k}:{v}' for k, v in style.items())
                spans.append(f'<span style="{css}">{html.escape(part)}</span>' if css else html.escape(part))
        rows.append(f'<div class="{"q" if re.search("[█▀▄]", line) else "r"}"><span>{"".join(spans) or " "}</span></div>')
    width, height = 2 * PAD + 900, BAR + 2 * PAD + max(40, len(rows)) * ROW
    page = Path(path).with_suffix('.html')
    page.write_text(f'''<!DOCTYPE html><html><head><meta charset="utf-8"><style>
body {{ margin: 0; background: #fff; }}
.w {{ width: {width}px; height: {height}px; background: #1e1e1e; border-radius: 10px; overflow: hidden; }}
.t {{ height: {BAR}px; line-height: {BAR}px; background: #3a3a3a; color: #bbb; font: 13px -apple-system; text-align: center; position: relative; }}
.t i {{ position: absolute; top: 8px; width: 12px; height: 12px; border-radius: 6px; }}
.s {{ padding: {PAD}px; color: #e6e6e6; font: 13px Menlo, monospace; white-space: pre; }}
.r, .q {{ height: {ROW}px; line-height: {ROW}px; overflow: hidden; }}
.q span {{ display: inline-block; transform: scaleY(1.35); }}
</style></head><body><div class="w"><div class="t"><i style="left: 10px; background: #ff5f57"></i><i style="left: 30px;
background: #febc2e"></i><i style="left: 50px; background: #28c840"></i>{html.escape(title)}</div>
<div class="s">{"".join(rows)}</div></div></body></html>''')
    try:     # Quick Look has hung on the host for 20 minutes: the picture is left out then.
        subprocess.run(['qlmanage', '-t', '-s', '2048', '-o', page.parent, page], capture_output=True, timeout=120)
    except subprocess.TimeoutExpired:
        print(f'      Quick Look didn’t render {path.name}', flush=True)
    made = Path(f'{page}.png')
    # From the top left: an offset of 0 0 reads as none, and crops from the middle.
    subprocess.run(['sips', '-c', str(2 * height), str(2 * width), '--cropOffset', '1', '1', made, '--out', path],
                   capture_output=True)
    made.unlink(missing_ok=True)
    page.unlink()


def pictures(label):
    """Each step of a setup run as the terminal showed it when an answer was typed, and at the end."""
    text = (ROOT / f'results/setup-{label}.txt').read_text()
    steps = json.loads((ROOT / f'results/setup-{label}-steps.json').read_text())
    folder = ROOT / 'results/pictures'
    folder.mkdir(parents=True, exist_ok=True)
    for number, (step, offset) in enumerate(steps, 1):
        picture(text[:offset], folder / f'setup-{label}-{number}.png',
                f'setup ({label}): ' + ('the end' if step == 'end' else f'the {step}'))


def run_setup(label, answers=QUESTIONS):
    """The one line, answered in order, and its transcript saved to results/."""
    terminal = Terminal(ONE_LINE)
    for step, question, text in answers:
        if not terminal.expect(question, 900):
            Path(ROOT / f'results/setup-{label}.txt').write_text(terminal.text())
            raise SystemExit(f'Setup ({label}) did not ask for the {step}. results/setup-{label}.txt has what it showed.')
        terminal.answer(step, text)
    status = terminal.finish(5400)
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / f'results/setup-{label}.txt').write_text(terminal.text())
    (ROOT / f'results/setup-{label}-steps.json').write_text(json.dumps(terminal.steps))
    pictures(label)
    if status != 0 and DOCKER:     # What went wrong is in the VM's logs, which go with the VM.
        (ROOT / f'results/setup-{label}-log.txt').write_text(vm(
            'tail -n 300 ~/media-server/logs/setup.log; docker ps -a; for c in $(docker ps -a --format "{{.Names}}" | '
            'grep -vx gluetun); do docker logs --tail 30 "$c" 2>&1; done', check=False, timeout=600))
    elif status != 0:
        # And where a front door that runs but doesn't answer is: its sockets (a healthy one listens on both ports and
        # has started dns-sd, forks = 1), its stack, whether it answers within three more minutes, and how long a
        # reverse lookup of 127.0.0.1 takes, which Python's HTTP server makes between binding and listening.
        (ROOT / f'results/setup-{label}-log.txt').write_text(vm(
            'tail -n 300 ~/Library/Logs/media-server/setup.log; echo; echo frontdoor.log:; '
            'tail -n 60 ~/Library/Logs/media-server/frontdoor.log; launchctl print gui/$(id -u)/local.media-manager.frontdoor; '
            "pid=$(launchctl print gui/$(id -u)/local.media-manager.frontdoor | awk '$1 == \"pid\" {print $3}'); "
            'echo sockets:; lsof -nP -a -p "$pid" -iTCP; echo stack:; sudo sample "$pid" 2 2>&1 | head -n 200; '
            'n=0; until curl -s -m 2 -o /dev/null http://127.0.0.1:4171/ || [ $n -ge 90 ]; do n=$((n + 1)); sleep 2; done; '
            'echo "answered after $((n * 2)) more seconds (180: not at all)"; '
            "echo getfqdn:; /usr/bin/time -p perl -e 'alarm 120; exec @ARGV' /opt/homebrew/bin/python3 -c "
            "'import socket; print(socket.getfqdn(\"127.0.0.1\"))' 2>&1",
            check=False, timeout=600))
    return status, terminal.text()


def helper(request=None, *arguments):
    reply = vm(f'{HELPER} {" ".join(arguments)}', input=json.dumps(request) if request else '', check=False)
    try:
        return json.loads(reply)
    except ValueError:
        return reply


def door(method, path, body=None, key=None):
    """The front door on 127.0.0.1, as Tailscale's serve hands it a request from the stand-in's owner."""
    headers = f"-H 'Tailscale-User-Login: {OWNER}' -H 'Content-Type: application/json'"
    if key:
        headers += f" -H 'Authorization: Bearer {key}'"
    data = '--data-binary @-' if body is not None else ''
    reply = vm(f'curl -s -X {method} {headers} {data} http://127.0.0.1:4171{path}', input=json.dumps(body) if body else '',
               check=False)
    try:
        return json.loads(reply)
    except ValueError:
        return {'ok': False, 'message': reply[-300:]}


def server_checks(when):
    """Read-only questions to the helper setup installed, and a pairing through its front door."""
    services = helper({'action': 'services'})
    rows = ((services.get('data') or {}).get('services', []) if isinstance(services, dict) else [])
    check(f'{when}: the helper answers', bool(rows))
    for row in rows:
        check(f'{when}: {row["id"]} is running', row.get('running') is True)
    # What the apps read first, from Jellyfin, Radarr, Sonarr, Seerr and qBittorrent, on a server that may have no
    # qBittorrent yet.
    for action in ('downloads', 'library', 'requests'):
        reply = helper({'action': action})
        check(f'{when}: the helper answers {action}', isinstance(reply, dict) and reply.get('ok') is True)
    info = helper({'action': 'serverInfo'})
    check(f'{when}: the server has the name given', isinstance(info, dict) and (info.get('data') or {}).get('name') == 'Media Server')
    check(f'{when}: the front door answers /hello for the owner', (door('GET', '/hello').get('data') or {}).get('owner') == OWNER)
    code = re.search(r'Pairing code: (\S+)', str(helper(None, '--pair')))
    paired = door('POST', '/pair', {'code': code.group(1) if code else '', 'name': 'Test iPhone'})
    key = (paired.get('data') or {}).get('key')
    check(f'{when}: a phone pairs with a code through the front door', bool(key))
    check(f'{when}: the paired phone’s key works', bool(key) and door('POST', '/call', {'action': 'serverInfo'}, key).get('ok') is True)
    check(f'{when}: the media folders are there', vm(f'ls {MEDIA}', check=False).split() ==
          sorted(['books', 'movies', 'shows'] + ['downloads'] * (not DOCKER)))
    if DOCKER:
        check(f'{when}: settings.json, .env and the password’s file are mode 600', {mode(f'{HOME}/media-server/{f}') for f in
              ('state/settings.json', '.env', 'password')} == {'600'})
        return
    # The front door's LaunchAgent holds no key, and install-frontdoor.sh writes it as it always has.
    modes = vm(f'stat -f "%Lp %N" {SETUP_STATE}/settings.json $(ls ~/Library/LaunchAgents/local.media-manager.*.plist | '
               'grep -v frontdoor)', check=False)
    check(f'{when}: settings.json and the services’ LaunchAgents are mode 600',
          bool(modes.strip()) and all(line.startswith('600 ') for line in modes.strip().splitlines()))


def mode(path):
    """A file's permissions, in octal: 600."""
    return vm(f'{PYTHON} -c "import os, sys; print(format(os.stat(sys.argv[1]).st_mode & 0o777, \'o\'))" {path}',
              check=False).strip()


def listening(port):
    """Where something listens on port, one line each: the address and port, as lsof or ss shows them."""
    return vm(f"ss -ltnH 'sport = :{port}'" if DOCKER else f'lsof -nP -iTCP:{port} -sTCP:LISTEN | tail -n +2',
              check=False).strip().splitlines()


APPS = f'{HOME}/media-server/apps'
SIGNED = {'radarr': 'Radarr', 'sonarr': 'Sonarr', 'prowlarr': 'Prowlarr'}     # qbittorrent-nox comes with a VPN.
# The services that run on setup's copy of an interpreter: the copy, and its name.
COPIES = {'frontdoor': (f'{APPS}/runtime/media-manager-helper', 'helper'),
          'audiobookshelf': (f'{APPS}/runtime/audiobookshelf', 'audiobookshelf'),
          'seerr': (f'{APPS}/runtime/seerr', 'seerr'),
          'bazarr': (f'{APPS}/bazarr/venv/bin/bazarr', 'bazarr'),
          'shelfmark': (f'{APPS}/runtime/shelfmark-venv/bin/shelfmark', 'shelfmark')}
UNSIGNED = ('jellyfin',)     # Signed by its developer.
# Each service's LaunchAgent: its program, how that's signed, and what its process runs now.
AGENT_PROGRAMS = r"""
import json, os, pathlib, plistlib, re, subprocess
found = {}
for path in sorted((pathlib.Path.home() / 'Library/LaunchAgents').glob('local.media-manager.*.plist')):
    plist = plistlib.loads(path.read_bytes())
    if not plist.get('KeepAlive'):
        continue
    program = plist['ProgramArguments'][0]
    shown = subprocess.run(['codesign', '-dvv', program], capture_output=True, text=True).stderr
    status = subprocess.run(['launchctl', 'print', f"gui/{os.getuid()}/{plist['Label']}"], capture_output=True,
                            text=True).stdout
    pid = re.search(r'\bpid = (\d+)', status)
    found[plist['Label'].rsplit('.', 1)[1]] = {
        'program': program, 'identifier': (re.findall(r'^Identifier=(.*)$', shown, re.M) or [''])[0],
        'signed': 'Authority=Media Manager local signing' in shown, 'pid': pid.group(1) if pid else '',
        'running': subprocess.run(['ps', '-o', 'comm=', '-p', pid.group(1)], capture_output=True,
                                  text=True).stdout.strip() if pid else ''}
print(json.dumps(found))
"""


def agent_programs():
    return json.loads(vm(f'/opt/homebrew/bin/python3 -I -c {shlex.quote(AGENT_PROGRAMS)}', check=False) or '{}')


def on_copies(found, when='', services=tuple(COPIES)):
    """Whether each service on a copy runs it, as itself: its LaunchAgent names it, it's signed as
    local.media-manager.<name>, and the process is the copy, not Homebrew's own program it was made from."""
    good = all(found.get(service, {}).get('program') == COPIES[service][0] == found[service]['running']
               and found[service]['identifier'] == f'local.media-manager.{COPIES[service][1]}' and found[service]['signed']
               for service in services)
    if not good:
        print(f'      {when}{ {s: found.get(s) for s in services} }')
    return good


def signed_as(app, program):
    """Whether setup's identity signed the program as local.media-manager.<program>, and every other program and
    library in its folder, so each loads."""
    shown = vm(f'codesign -dvv {APPS}/{app}/{program} 2>&1', check=False)
    others = vm(f"cd {APPS}/{app} && for f in $(find . -type f -perm -u+x -o -type f -name '*.dylib'); do "
                'file -b "$f" | grep -q Mach-O && { codesign -dvv "$f" 2>&1 | grep -q "Authority=Media Manager local signing" '
                '|| echo "$f"; }; done', check=False).split()
    if others:
        print(f'      not signed by setup in {app}: {others[:5]}')
    return (f'Identifier=local.media-manager.{program.lower()}' in shown
            and 'Authority=Media Manager local signing' in shown and not others)


# The media folders each service was given at the end of setup.
FOLDERS = r"""
import json, pathlib, urllib.request
state = pathlib.Path.home() / 'media-server/state'
settings = json.loads((state / 'settings.json').read_text())
def get(url, headers):
    with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=30) as reply:
        return json.loads(reply.read())
found = {app: sorted(f['path'].rstrip('/') for f in get(f"{settings[app]['url']}/api/v3/rootfolder",
                                                         {'X-Api-Key': settings[app]['key']}))
         for app in ('radarr', 'sonarr')}
found['jellyfin'] = sorted(f"{v['Name']}: {','.join(v['Locations'])}" for v in get(
    f"{settings['jellyfin']['url']}/Library/VirtualFolders",
    {'Authorization': f"MediaBrowser Token=\"{settings['jellyfin']['key']}\""}))
seerr = json.loads((pathlib.Path.home() / 'media-server/data/seerr/settings.json').read_text())
found['seerr'] = sorted(f"{l['name']}: {l['enabled']}" for l in seerr['jellyfin']['libraries'])
print(json.dumps(found))
"""


def signing_checks():
    """Each program macOS asks about the media for is signed with setup's own identity, as local.media-manager.<its
    name>, so a permission given to it outlasts updates. And setup gave each service its media folders at the end."""
    for app, program in SIGNED.items():
        check(f'{program} is signed with setup’s identity, and the rest of its folder too', signed_as(app, program))
    programs = agent_programs()
    check('the front door, Audiobookshelf, Shelfmark, Seerr and Bazarr run on setup’s signed copies of Homebrew’s '
          'Python and node, as themselves', on_copies(programs))
    unsigned = sorted(s for s, row in programs.items() if s not in UNSIGNED and not row['signed'])
    check('every service’s program but Jellyfin’s is signed with setup’s identity', bool(programs) and not unsigned)
    if unsigned:
        print(f'      not signed: {unsigned}')
    check('setup’s one-off LaunchAgents are gone', vm('ls ~/Library/LaunchAgents', check=False).split().count(
        'local.media-manager.media-check.plist') + vm('ls ~/Library/LaunchAgents', check=False).split().count(
        'local.media-manager.media.plist') == 0)
    folder_checks()


def folder_checks():
    found = json.loads(vm(f'{PYTHON} -I -c {shlex.quote(FOLDERS)}', check=False) or '{}')
    check('Radarr and Sonarr have their root folders, Jellyfin its libraries’ folders, and Seerr both libraries on',
          found == {'radarr': [f'{SEEN}/movies'], 'sonarr': [f'{SEEN}/shows'],
                    'jellyfin': [f'Movies: {SEEN}/movies', f'Shows: {SEEN}/shows'],
                    'seerr': ['Movies: True', 'Shows: True']})
    if found.get('seerr') != ['Movies: True', 'Shows: True'] or len(found) != 4:
        print(f'      {found}')


def media_checks(when):
    """The helper's media answer, each program listing the media folder through its own process. Then two stand-ins: the
    folder at mode 000, which every program is refused, as macOS refuses one whose permission it took away, and Radarr
    stopped with SIGSTOP, which gives no answer, as a program does while macOS waits on its question."""
    def states():
        reply = helper({'action': 'media'})
        rows = (reply.get('data') or {}).get('media', []) if isinstance(reply, dict) else []
        return {row['service']: row['state'] for row in rows}
    found = states()
    check(f'{when}: the helper says each program can list the media folder', bool(found) and set(found.values()) == {'ok'})
    if set(found.values()) != {'ok'}:
        print(f'      {found}')
    was = mode('~/Media')
    vm('chmod 000 ~/Media')
    try:
        found = states()
    finally:
        vm(f'chmod {was} ~/Media')
    check(f'{when}: with the media folder at mode 000, it says each is refused',
          bool(found) and set(found.values()) == {'refused'})
    if DOCKER:
        return
    pid = vm("launchctl print gui/501/local.media-manager.radarr | awk '$1 == \"pid\" {print $3}'").strip()
    vm(f'kill -STOP {pid}')
    try:
        found = states()
    finally:
        vm(f'kill -CONT {pid}')
    check(f'{when}: with Radarr stopped, it says Radarr gives no answer and the rest can list it',
          found.pop('radarr', None) == 'no answer' and bool(found) and set(found.values()) == {'ok'})


def update_checks():
    """Radarr's own updater is off, and setup.py --update, the weekly run, moves it to its newest release in its major:
    told it has an older one, it downloads that release, checks it against the SHA-256 in Radarr's list, and starts it."""
    key = json.loads(vm(f'cat {SETUP_STATE}/settings.json'))['radarr']['key']
    def radarr_api(path):     # {} when Radarr doesn't answer, so the check fails rather than the run.
        return json.loads(vm(f"curl -s -H 'X-Api-Key: {key}' http://127.0.0.1:7878/api/v3/{path}", check=False) or '{}')
    check('Radarr’s own updater is off', radarr_api('config/host').get('updateMechanism') == 'external')
    numbers = lambda release: tuple(int(n) for n in release['version'].split('.'))
    newest = max((r for r in radarr_api('update') if r['version'].split('.')[0] == '7'), key=numbers)['version']
    latest = json.loads(vm(f'curl -fsSL {BAZARR_LATEST}', check=False) or '{}').get('tag_name', '').removeprefix('v')
    bazarr_newest = latest if latest.startswith('1.6.') else '1.6.0'     # A later minor waits for setup.
    before = agent_programs()
    vm(f'/opt/homebrew/bin/python3 -I -c {shlex.quote(OLDER)} {SETUP_STATE}/setup.json')
    done = vm(f'/opt/homebrew/bin/python3 -I {SETUP_STATE}/setup.py --update; echo "exit $?"', check=False)
    check('setup.py --update, told Radarr is older and Homebrew’s Python and node changed, finishes',
          done.strip().endswith('exit 0'))
    if not done.strip().endswith('exit 0'):
        print(''.join(f'      {line}\n' for line in done.strip().splitlines()[-8:]), end='')
    after = {}
    check('and the front door, Audiobookshelf and Bazarr start again on new copies, signed as before',
          until(lambda: after.update(agent_programs()) or all(after.get(s, {}).get('pid') not in ('', before.get(s, {}).get('pid'))
                                                              for s in COPIES), 60) and on_copies(after, 'after the update: '))
    check('and all three answer again', until(lambda: (door('GET', '/hello').get('data') or {}).get('owner') == OWNER and vm(
        "curl -s -o /dev/null -o /dev/null -w '%{http_code}' http://127.0.0.1:13378/status http://127.0.0.1:6767/api/system/status",
        check=False) == '200401', 120))
    bazarr_key = json.loads(vm(f'cat {SETUP_STATE}/settings.json'))['bazarr']['key']
    status = json.loads(vm(f"curl -s -H 'X-API-KEY: {bazarr_key}' http://127.0.0.1:6767/api/system/status", check=False)
                        or '{}')
    check('and Bazarr, told it’s older, runs the newest release in its minor, checked against GitHub’s SHA-256',
          (status.get('data') or {}).get('bazarr_version') == bazarr_newest
          and json.loads(vm(f'cat {SETUP_STATE}/setup.json'))['installed']['bazarr'] == bazarr_newest)
    check('and Radarr runs the newest release in its major, as setup.json says',
          radarr_api('system/status').get('version') == newest
          and json.loads(vm(f'cat {SETUP_STATE}/setup.json'))['installed']['radarr'] == newest)
    check('and its root folder is still there and readable',
          [f['accessible'] for f in radarr_api('rootfolder') or []] == [True])
    check('and the new release is signed with setup’s identity, as Radarr', signed_as('radarr', 'Radarr'))
    check('the weekly update’s LaunchAgent is loaded',
          vm('launchctl print gui/501/local.media-manager.update >/dev/null && echo loaded', check=False).strip() == 'loaded')


# setup.json saying Radarr is an older release of its major and Bazarr of its minor, as they are until the weekly update
# runs, and that the copies came from other builds of Homebrew's Python and node, as after Homebrew upgrades them.
OLDER = """
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
found = json.loads(path.read_text())
found['installed']['radarr'] = found['installed']['radarr'].split('.')[0] + '.0.0.0'
found['installed']['bazarr'] = '1.6.0'
found['copies'] = {name: '0' * 64 for name in found['copies']}
path.write_text(json.dumps(found))
"""
BOOK = f'{MEDIA}/books/Test Author/A Test Book'
# The smallest EPUB Audiobookshelf reads: its mimetype first and stored, the container, the package and one page.
EPUB = r"""
import zipfile
page = '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>One</title></head><body><p>It begins here.</p></body></html>'
nav = ('<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>'
       '<body><nav epub:type="toc"><ol><li><a href="one.xhtml">One</a></li></ol></nav></body></html>')
opf = ('<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">'
       '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">test-book</dc:identifier>'
       '<dc:title>A Test Book</dc:title><dc:creator>Test Author</dc:creator><dc:language>en</dc:language>'
       '<meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>'
       '<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
       '<item id="one" href="one.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="one"/></spine></package>')
container = ('<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
             '<rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
with zipfile.ZipFile('A Test Book.epub', 'w', zipfile.ZIP_DEFLATED) as book:
    book.writestr(zipfile.ZipInfo('mimetype'), 'application/epub+zip', zipfile.ZIP_STORED)
    for name, text in (('META-INF/container.xml', container), ('book.opf', opf), ('nav.xhtml', nav), ('one.xhtml', page)):
        book.writestr(name, text)
"""
# Audiobookshelf signed in as setup's admin, with the password on stdin, its library scanned, and the item
# waited for: its id once it has both its audiobook and its ebook.
SCAN = r"""
import json, sys, time, urllib.request
URL = 'http://127.0.0.1:13378'
def api(path, body=None, token=None, headers={}):
    request = urllib.request.Request(URL + path, None if body is None else json.dumps(body).encode(),
                                     {'Content-Type': 'application/json', **headers,
                                      **({'Authorization': 'Bearer ' + token} if token else {})})
    with urllib.request.urlopen(request, timeout=30) as reply:
        text = reply.read()
    return json.loads(text) if text.strip().startswith(b'{') else {}
password = sys.stdin.read().strip()
user = api('/login', {'username': 'admin', 'password': password}, headers={'x-return-tokens': 'true'})['user']
token = user['accessToken']
library = api('/api/libraries', token=token)['libraries'][0]['id']
api(f'/api/libraries/{library}/scan', {}, token=token)
found = ''
for _ in range(60):
    for item in api(f'/api/libraries/{library}/items?limit=0', token=token)['results']:
        media = item.get('media') or {}
        if media.get('numAudioFiles') and media.get('ebookFormat'):
            found = item['id']
    if found:
        break
    time.sleep(2)
api('/logout', {}, headers={'x-refresh-token': user.get('refreshToken') or ''})
print(found)
"""

# Each service's web page signed in to as admin, with the password on stdin and with a wrong one: whether the
# right one is taken and the wrong one refused. qBittorrent is left out: on this Mac its Web UI takes any password.
LOGINS = r"""
import json, sys, urllib.error, urllib.parse, urllib.request
password = sys.stdin.read().strip()
class Stay(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None
def answer(url, body, form=False, headers={}):
    data = urllib.parse.urlencode(body).encode() if form else json.dumps(body).encode()
    request = urllib.request.Request(url, data, {'Content-Type': 'application/x-www-form-urlencoded' if form else
                                                 'application/json', **headers})
    try:
        with urllib.request.build_opener(Stay).open(request, timeout=30) as reply:
            return reply.status, reply.headers.get('Location') or ''
    except urllib.error.HTTPError as error:
        return error.code, error.headers.get('Location') or ''
def signs_in(service, secret):
    if service == 'jellyfin':
        client = 'MediaBrowser Client="test", Device="test", DeviceId="test", Version="1"'
        return answer('http://127.0.0.1:8096/Users/AuthenticateByName', {'Username': 'admin', 'Pw': secret},
                      headers={'Authorization': client})[0] == 200
    if service == 'audiobookshelf':
        return answer('http://127.0.0.1:13378/login', {'username': 'admin', 'password': secret})[0] == 200
    if service == 'bazarr':
        return answer('http://127.0.0.1:6767/api/system/account?action=login', {'username': 'admin', 'password': secret},
                      form=True)[0] == 204
    if service == 'seerr':     # It signs in with Jellyfin's admin.
        return answer('http://127.0.0.1:5055/api/v1/auth/jellyfin', {'username': 'admin', 'password': secret})[0] == 200
    if service == 'shelfmark':
        return answer('http://127.0.0.1:8084/api/auth/login', {'username': 'admin', 'password': secret})[0] == 200
    port = {'radarr': 7878, 'sonarr': 8989, 'prowlarr': 9696}[service]     # A form that sends you on, or back to it.
    status, location = answer(f'http://127.0.0.1:{port}/login', {'username': 'admin', 'password': secret}, form=True)
    return status == 302 and 'loginFailed' not in location
print(json.dumps({service: [signs_in(service, password), not signs_in(service, password + 'x')]
                  for service in sys.argv[1:] or ('jellyfin', 'radarr', 'sonarr', 'prowlarr', 'seerr', 'audiobookshelf',
                                                  'shelfmark', 'bazarr')}))
"""

# A copy of the book to keep, asked of the helper (its command in the shell) as a phone asks: the reply's line, then the
# file, which the server's ffmpeg made. Whether the reply was ok, and the file in the state folder, as kept.m4b.
KEEP = r"""
import json, subprocess, sys
request = {'action': 'download', 'what': 'book', 'id': sys.argv[1], 'device': 'Test iPhone', 'language': '', 'plays': [],
           'height': 0}
data = subprocess.run(sys.argv[2], shell=True, input=json.dumps(request).encode(), capture_output=True).stdout
reply, _, kept = data.partition(b'\n')
open(sys.argv[3] + '/kept.m4b', 'wb').write(kept)
print(json.loads(reply).get('ok'))
"""


def book_checks(when):
    """A book added as a person adds one, in an author's folder: an audiobook in one file and its EPUB. Audiobookshelf
    finds it, and the helper lists it, opens its EPUB, plans its removal (read only), plays it and makes a copy to keep."""
    vm(f'mkdir -p "{BOOK}" && cd "{BOOK}" && {FFMPEG} -loglevel error -y -f lavfi '
       '-i sine=frequency=440:duration=60 -c:a aac -metadata title="A Test Book" -metadata artist="Test Author" '
       f'"{BOOK}/A Test Book.m4b" && {PYTHON} -I -c {shlex.quote(EPUB)}')
    item = vm(f'{PYTHON} -I -c {shlex.quote(SCAN)}', input=saved_password(), check=False).strip()
    check(f'{when}: Audiobookshelf finds the book, with its audiobook and its EPUB', bool(item))
    # The helper reads Audiobookshelf at most every two minutes, and the front door's read-ahead may have read it just
    # before the book came: a phone sees the book within that, so the check waits as long.
    book, end = {}, time.time() + 150
    while not book and time.time() < end:
        listed = helper({'action': 'bookLibrary'})
        books = ((listed.get('data') or {}).get('books') or []) if isinstance(listed, dict) else []
        book = next((b for b in books if b.get('title') == 'A Test Book'), {})
        if not book:
            time.sleep(10)
    check(f'{when}: the helper lists the book, its author, audiobook and ebook',
          book.get('authors') == ['Test Author'] and bool(book.get('ebook'))
          and 55 < float((book.get('audiobook') or {}).get('duration') or 0) < 65)
    item = book.get('id') or item
    opened = helper({'action': 'ebook', 'id': item, 'have': ''})
    check(f'{when}: the helper opens its EPUB from the book folder', isinstance(opened, dict) and opened.get('ok') is True
          and bool((opened.get('data') or {}).get('digest')))
    plan = helper({'action': 'deletePlan', 'what': 'book', 'id': item})
    check(f'{when}: removing it is planned as its own folder, ebook and audiobook (read only)',
          isinstance(plan, dict) and plan.get('ok') is True
          and [i.get('kind') for i in (plan.get('data') or {}).get('items') or []] == ['ebook', 'audiobook'])
    played = helper({'action': 'play', 'what': 'book', 'id': item, 'device': 'Test iPhone', 'fromStart': True,
                     'maxBitrate': 0, 'burn': -1, 'audio': -1})
    url = str((played.get('data') or {}).get('url') or '') if isinstance(played, dict) else ''
    # The phone's address for it is the stand-in tailnet's; here it is asked on this Mac.
    local = re.sub(r'^http://[^/]+', 'http://127.0.0.1:13378', url)
    check(f'{when}: it plays from Audiobookshelf at its stream port', ':13378/public/session/' in url and vm(
        f"curl -s -o /dev/null -r 0-1023 -w '%{{http_code}} %{{content_type}}' '{local}'", check=False).startswith(('200 audio', '206 audio')))
    kept = vm(f'{PYTHON} -I -c {shlex.quote(KEEP)} {item} {shlex.quote(HELPER)} {SETUP_STATE} && '
              f'{FFPROBE} -v error -show_entries format=duration -of csv=p=0 {SETUP_STATE}/kept.m4b; rm -f {SETUP_STATE}/kept.m4b',
              check=False).split()
    check(f'{when}: a phone can keep it, as one MP4 of its length', kept[:1] == ['True'] and len(kept) == 2
          and re.fullmatch(r'\d+(\.\d+)?', kept[1]) is not None and 55 < float(kept[1]) < 65)


BAZARR_LATEST = 'https://api.github.com/repos/morpheus65535/bazarr/releases/latest'
# A movie as a person has one: a short file in its folder, Night of the Living Dead (1968), which subtitle sites have.
# Radarr is given it without a search; then Bazarr, which should learn of it over Radarr's live feed, lists it as
# missing English, and its search asks the sites. The number of results is noted, not checked: the sites come and go.
BAZARR_SEARCH = r"""
import json, pathlib, shutil, subprocess, sys, time, urllib.parse, urllib.request
home = pathlib.Path.home()
settings = json.loads((home / 'media-server/state/settings.json').read_text())
ffmpeg, movies, seen = sys.argv[1].split(), pathlib.Path(sys.argv[2]), sys.argv[3]     # seen: movies, as Radarr sees it.
def call(url, header, key, body=None, form=False, timeout=60):
    data = None if body is None else urllib.parse.urlencode(body).encode() if form else json.dumps(body).encode()
    request = urllib.request.Request(url, data, {header: key, 'Content-Type': 'application/x-www-form-urlencoded' if form
                                                 else 'application/json'})
    with urllib.request.urlopen(request, timeout=timeout) as reply:
        text = reply.read()
    return json.loads(text) if text.strip()[:1] in (b'{', b'[') else text
def radarr(path, body=None):
    return call(f'http://127.0.0.1:7878/api/v3/{path}', 'X-Api-Key', settings['radarr']['key'], body)
def bazarr(path, body=None, timeout=60):
    return call(f'http://127.0.0.1:6767/api/{path}', 'X-API-KEY', settings['bazarr']['key'], body, True, timeout)
found = {}
movie = radarr('movie/lookup/tmdb?tmdbId=10331')
folder = movies / f"{movie['title']} ({movie['year']})"
# Bazarr fetches a movie's missing subtitles as the live feed brings it, so an earlier check's are cleared first.
shutil.rmtree(folder, ignore_errors=True)
folder.mkdir(parents=True)
subprocess.run([*ffmpeg, '-loglevel', 'error', '-y', '-f', 'lavfi', '-i',
                'testsrc=size=640x360:rate=24:duration=20', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=20',
                '-c:v', 'libx264', '-c:a', 'aac', '-metadata:s:a:0', 'language=eng',
                str(folder / f"{movie['title'].replace(' ', '.')}.{movie['year']}.1080p.BluRay.x264.mkv")], check=True)
added = radarr('movie', {**movie, 'qualityProfileId': radarr('qualityprofile')[0]['id'], 'path': f'{seen}/{folder.name}',
                         'rootFolderPath': seen, 'monitored': True,
                         'addOptions': {'searchForMovie': False}})
for _ in range(60):
    if radarr(f"movie/{added['id']}").get('hasFile'):
        break
    time.sleep(2)
found['radarr'] = bool(radarr(f"movie/{added['id']}").get('hasFile'))
def listed():
    return [m for m in bazarr('movies?start=0&length=-1')['data'] if m['radarrId'] == added['id']]
for _ in range(45):
    if listed():
        break
    time.sleep(2)
found['live'] = bool(listed())
if not found['live']:     # So the rest still runs.
    bazarr('system/tasks', {'taskid': 'update_movies'})
    for _ in range(60):
        if listed():
            break
        time.sleep(2)
for _ in range(30):     # Bazarr lists the movie before it has looked for subtitles beside it.
    row = (listed() or [{}])[0]
    if row.get('missing_subtitles'):
        break
    time.sleep(2)
found['profile'] = row.get('profileId')
found['missing'] = sorted(s.get('code2') for s in row.get('missing_subtitles') or [])
found['wanted'] = any(m['radarrId'] == added['id'] for m in bazarr('movies/wanted?start=0&length=-1')['data'])
try:
    results = bazarr(f"providers/movies?radarrid={added['id']}", timeout=600)
    found['search'] = len(results['data'] if isinstance(results, dict) else results)
except Exception as error:
    found['search'] = repr(error)[:200]
print(json.dumps(found))
"""
BAZARR_LOG = f'{HOME}/media-server/data/bazarr/log/bazarr.log'
# Whether Bazarr's settings hold Radarr's and Sonarr's keys as settings.json has them, never the keys themselves.
KEYS = r"""
import json, pathlib, re
data = pathlib.Path.home() / 'media-server/data'
settings = json.loads((data.parent / 'state/settings.json').read_text())
config = (data / 'bazarr/config/config.yaml').read_text()
for app in ('radarr', 'sonarr'):
    found = re.search(app + r':\n(?:  .*\n)*?  apikey: (\S+)', config) or re.search(f'"{app}": {{[^}}]*"apikey": "([^"]+)"', config)
    print(app, 'key in Bazarr matches' if found and found[1].strip("'") == settings[app]['key'] else 'key in Bazarr differs')
"""


def bazarr_checks(when):
    """Bazarr as setup made it: on this Mac only, its settings and English profile as asked, its settings file mode
    600, Radarr's and Sonarr's live feeds connected; a movie given to Radarr reaches it, it lists the movie as missing
    English, and its search asks the sites; then a Restart through its own API, after which launchd starts it again,
    as its launcher would have."""
    key = json.loads(vm(f'cat {SETUP_STATE}/settings.json'))['bazarr']['key']
    def get(path):
        return json.loads(vm(f"curl -s -H 'X-API-KEY: {key}' http://127.0.0.1:6767/api/{path}", check=False) or 'null')
    found = listening(6767)
    check(f'{when}: Bazarr listens on this computer only', bool(found) and all('127.0.0.1:6767' in l for l in found))
    found = get('system/settings') or {}
    general, subsync = found.get('general') or {}, found.get('subsync') or {}
    asked = {'auto_update': False, 'use_radarr': True, 'use_sonarr': True, 'movie_default_profile': 1,
             'serie_default_profile': 1, 'movie_default_enabled': True, 'serie_default_enabled': True,
             'use_embedded_subs': True, 'ignore_pgs_subs': True, 'ignore_vobsub_subs': True, 'ignore_ass_subs': False,
             'hi_extension': 'sdh', 'wanted_search_frequency': 6, 'wanted_search_frequency_movie': 6,
             'enabled_providers': ['yifysubtitles', 'subtitlecat', 'gestdown', 'subf2m', 'bsplayer']}
    wrong = {k: general.get(k) for k, v in asked.items() if general.get(k) != v}
    wrong.update({k: subsync.get(k) for k, v in (('use_subsync', True), ('use_subsync_threshold', False),
                                                 ('use_subsync_movie_threshold', False), ('no_fix_framerate', False))
                  if subsync.get(k) != v})
    if (found.get('auth') or {}).get('type') != 'form':
        wrong['auth'] = (found.get('auth') or {}).get('type')
    if (found.get('analytics') or {}).get('enabled') is not False:
        wrong['analytics'] = (found.get('analytics') or {}).get('enabled')
    check(f'{when}: Bazarr has the settings asked for: its updater off, English by default, picture subtitles not '
          'counted, the five sites, every subtitle synced, a search every 6 hours, its login form', not wrong)
    if wrong:
        print(f'      {wrong}')
    profiles = get('system/languages/profiles') or []
    check(f'{when}: Bazarr has one profile, English', [(p['name'], [i['language'] for i in p['items']]) for p in profiles]
          == [('English', ['en'])])
    check(f'{when}: the services’ settings folder, where Bazarr’s settings file holds keys, is mode 700',
          mode('~/media-server/data') == '700')
    log = vm(f'cat {BAZARR_LOG}', check=False)
    feeds = 'SignalR client for Radarr is connected' in log and 'SignalR client for Sonarr is connected' in log
    check(f'{when}: Bazarr follows Radarr and Sonarr over their live feeds', feeds)
    if not feeds:
        print(vm(f'{PYTHON} -I -c {shlex.quote(KEYS)}; grep -h SignalR ~/media-server/data/radarr/logs/radarr.txt '
                 '~/media-server/data/sonarr/logs/sonarr.txt | tail -n 6', check=False))
    shown = vm(f'{PYTHON} -I -c {shlex.quote(BAZARR_SEARCH)} {shlex.quote(FFMPEG)} {MEDIA}/movies {SEEN}/movies 2>&1',
               check=False, timeout=1200)
    try:
        found = json.loads(shown.strip().splitlines()[-1])
    except (IndexError, ValueError):
        found = {}
        print(f'      {shown[-500:]}')
    check(f'{when}: Radarr keeps a movie file given to it', found.get('radarr') is True)
    check(f'{when}: Bazarr learns of the movie from Radarr’s live feed, without a sync', found.get('live') is True)
    check(f'{when}: Bazarr gives it the English profile and lists it as missing English',
          found.get('profile') == 1 and found.get('missing') == ['en'] and found.get('wanted') is True)
    check(f'{when}: a subtitle search for it asks the sites and answers', isinstance(found.get('search'), int))
    passed[f'{when}: the number of results the subtitle search gave is'] = str(found.get('search'))
    if not all(found.get(k) for k in ('radarr', 'live', 'wanted')):
        print(f'      {found}')
    def pid():     # Its main.py, which linuxserver.io's launcher starts again in its container, as launchd does here.
        return vm("docker exec bazarr pgrep -f bazarr/main.py" if DOCKER else
                  "launchctl print gui/501/local.media-manager.bazarr | awk '$1 == \"pid\" {print $3}'", check=False).strip()
    before = pid()
    vm(f"curl -s -m 10 -H 'X-API-KEY: {key}' -d action=restart http://127.0.0.1:6767/api/system", check=False)
    check(f'{when}: after a Restart from Bazarr’s own API, it starts again and answers', until(
        lambda: pid() not in ('', before) and vm("curl -s -o /dev/null -w '%{http_code}' -H 'X-API-KEY: " + key +
                                              "' http://127.0.0.1:6767/api/system/status", check=False) == '200', 120))


def helper_data(request):
    reply = helper(request)
    return (reply.get('data') or {}) if isinstance(reply, dict) else {}


def download_checks(when):
    """What setup with a VPN config set up: the helper sees the tunnel and qBittorrent inside it, Radarr and Sonarr
    send their downloads to qBittorrent under the categories the helper knows, and qBittorrent answers only to this
    Mac's own names, so a web page can't reach it under a name of its own that points here."""
    vpn = {}
    check(f'{when}: the helper says the VPN is up, with qBittorrent inside it and on its forwarded port',
          until(lambda: vpn.update(helper_data({'action': 'vpn'})) or (vpn.get('healthy') and vpn.get('protected')
                                                                      and vpn.get('portMatches')), 120))
    settings = json.loads(vm(f'cat {SETUP_STATE}/settings.json'))
    for app, port, field, category in (('radarr', 7878, 'movieCategory', 'radarr'), ('sonarr', 8989, 'tvCategory', 'tv-sonarr')):
        clients = json.loads(vm(f"curl -fsS -H 'X-Api-Key: {settings[app]['key']}' http://127.0.0.1:{port}/api/v3/downloadclient"))
        fields = {f['name']: f.get('value') for client in clients for f in client['fields']}
        check(f'{when}: {app.title()} sends its downloads to qBittorrent, as {category}',
              [(c['implementation'], c['enable']) for c in clients] == [('QBittorrent', True)] and fields.get(field) == category)
    hosts = {host: vm(f"curl -s -o /dev/null -w '%{{http_code}}' -H 'Host: {host}' {QBITTORRENT}/api/v2/app/version", check=False)
             for host in ('127.0.0.1:8080', 'localhost:8080', 'rebind.example:8080')}
    check(f'{when}: qBittorrent answers to this Mac’s own names and refuses another',
          hosts == {'127.0.0.1:8080': '200', 'localhost:8080': '200', 'rebind.example:8080': '401'})
    if hosts.get('rebind.example:8080') != '401':
        print(f'      {hosts}')


def no_key(key):
    """Whether the private key is in nothing setup showed, logged or saved, the failure captures included, but the
    root folder's copy of the config, which shows the search finds it."""
    shown = [path.read_text(errors='replace') for path in (ROOT / 'results').glob('setup-*.txt')]
    found = vm(f'sudo grep -rlFf /dev/stdin {HOME}/Library/Logs {HOME}/media-server "{Path(FOLDER).parent}" '
               '/Library/Logs/media-manager-vpn.log',
               input=key + '\n', check=False).splitlines()
    return not any(key in text for text in shown) and found == [f'{FOLDER}/wg.conf']


def saved_password():
    return vm(f'cat {HOME}/media-server/password', check=False).strip() if DOCKER else keychain()


def keychain():
    return vm('security find-generic-password -a admin -s Prism -w', check=False).strip()


def dead_config():
    """A WireGuard config whose server never answers: a new key, and a peer at a documentation address."""
    def key():
        return base64.b64encode(os.urandom(32)).decode()
    return (f'[Interface]\nPrivateKey = {key()}\nAddress = 192.0.2.2/32\n\n[Peer]\nPublicKey = {key()}\n'
            'AllowedIPs = 0.0.0.0/0\nEndpoint = 192.0.2.20:51820\n')


def with_config(path):
    return [(step, question, path if step == 'VPN config' else text) for step, question, text in QUESTIONS]


def with_kinds(kinds):
    """The answers for a server for these kinds alone: y for each, n for the rest."""
    return [(step, question, ('y' if step in kinds else 'n') if step in KINDS else text)
            for step, question, text in QUESTIONS]


def needed(kinds):
    return {service for kind in kinds for service in NEEDS[kind]}


# What a VPN config that never came up could leave: the daemon, its folder and plist, and a wireguard-go.
LEFT = ('sudo launchctl print system/local.media-manager.vpn >/dev/null 2>&1 && echo daemon; '
        f'sudo test -e "{Path(FOLDER).parent}" && sudo ls "{Path(FOLDER).parent}"; '
        'test -e /Library/LaunchDaemons/local.media-manager.vpn.plist && echo plist; pgrep -x wireguard-go')
# Prism's setup window: setup.sh --answers, as the LaunchAgent the app makes, with no terminal.

SOURCE = f'{HOME}/media-server/source'     # The app's copy of setup.sh and server/.
PROGRESS = f'{SETUP_STATE}/setup-progress.jsonl'
SETUP_LOG = f'{HOME}/Library/Logs/media-server/setup.log'
SETUP_JOB = 'local.media-manager.setup'
ROOT_FILES = ('as-root.sh', 'install-vpn.sh', 'vpn.py')     # What root runs, checked against the app's hashes.
MISMATCH = 'Prism’s setup files don’t match this copy of Prism, so setup ran nothing as root.'
STOPPED = 'Setup stopped. Run it again to carry on where it left off.'
# Each row the app shows, which a finished run ends with done or skipped; the allow rows unless `allow` is skipped.
# Written as words to split: quoted one by one, the password step's id beside the next one reads to a secrets scanner as
# a password and its value.
ROWS = ('checks questions clt homebrew password tailscale vpn jellyfin radarr sonarr prowlarr bazarr seerr audiobookshelf '
        'shelfmark qbittorrent frontdoor').split()
ALLOWS = [f'allow.{program}' for program in ('helper', 'jellyfin', 'radarr', 'sonarr', 'qbittorrent', 'audiobookshelf',
                                             'shelfmark', 'bazarr')]
SERVICES = ['jellyfin', 'radarr', 'sonarr', 'prowlarr', 'bazarr', 'seerr', 'audiobookshelf', 'shelfmark', 'qbittorrent',
            'frontdoor']
# Each mode's order, by each row's first event; `allow` is the first allow event. Terminal's clt and homebrew come from
# setup.sh before the questions, which setup.py asks.
TERMINAL_ORDER = [*'run checks questions allow password tailscale vpn'.split(), *SERVICES, 'ready']
APP_ORDER = [*'run checks questions password clt homebrew tailscale vpn allow'.split(), *SERVICES, *ALLOWS[1:], 'ready']


def root_hashes():
    """MEDIA_MANAGER_ROOT_SHA256 as the app's build makes it, from this checkout's server/."""
    return '\n'.join(f'{hashlib.sha256((ROOT / "server" / name).read_bytes()).hexdigest()}  {name}'
                     for name in ROOT_FILES)


def no_password_dialog(name):
    """The admin right without macOS's password dialog, so the root step's real code runs with nobody at the VM.
    Refused anywhere but a clone this run made: never the base, the dev VM or this Mac."""
    if name != current or name not in MADE or name in (BASE, 'media-manager-setup-dev'):
        raise SystemExit(f'Refusing to change the security settings of {name}: it isn’t a clone this test made.')
    vm('sudo security authorizationdb write system.privilege.admin allow', name=name)


def app_setup(answers, change=''):
    """Setup started as Prism starts it: its copy of setup.sh and server/ in ~/media-server/source, the answers file
    (mode 600) and the LaunchAgent from the contract, the job before booted out, as one that exited stays loaded. change
    is a command run in the copy first. The progress file goes first, so nothing reads the run before's end."""
    with tempfile.TemporaryDirectory() as folder:
        archive = Path(folder) / 'source.tar.gz'
        subprocess.run(['tar', '--no-xattrs', '--exclude', '__pycache__', '-czf', archive, 'setup.sh', 'server'],
                       cwd=ROOT, check=True)
        subprocess.run(['tart', 'exec', '-i', current, '/bin/bash', '-lc',
                        f'rm -rf {SOURCE} && mkdir -p {SOURCE} && tar -xzf - -C {SOURCE}'],
                       input=archive.read_bytes(), check=True)
    if change:
        vm(f'cd {SOURCE} && {change}')
    vm(f'mkdir -p {SETUP_STATE} {Path(SETUP_LOG).parent} && rm -f {PROGRESS} && umask 077 && '
       f'cat > {SETUP_STATE}/setup-answers.json', input=json.dumps(answers))
    plist = {'Label': SETUP_JOB, 'RunAtLoad': True, 'StandardOutPath': SETUP_LOG, 'StandardErrorPath': SETUP_LOG,
             'ProgramArguments': ['/bin/sh', f'{SOURCE}/setup.sh', '--answers', f'{SETUP_STATE}/setup-answers.json'],
             'EnvironmentVariables': {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'LANG': 'en_US.UTF-8',
                                      'MEDIA_MANAGER_ROOT_SHA256': root_hashes()}}
    vm(f'cat > {SETUP_STATE}/setup-agent.plist && launchctl bootout gui/$(id -u)/{SETUP_JOB} 2>/dev/null; '
       f'launchctl bootstrap gui/$(id -u) {SETUP_STATE}/setup-agent.plist', input=plistlib.dumps(plist).decode())


def events():
    found = []
    for line in vm(f'cat {PROGRESS}', check=False).splitlines():
        try:
            found.append(json.loads(line))
        except ValueError:
            pass
    return found


def ended(found):
    return any(e.get('step') == 'run' and e.get('state') in ('done', 'failed', 'stopped') for e in found)


def app_wait(test, seconds):
    """The progress file's events once test passes on them or the run ends, or after seconds."""
    end = time.time() + seconds
    while True:
        found = events()
        if test(found) or ended(found) or time.time() > end:
            return found
        time.sleep(5)


def climbs(found):
    """Whether progress never goes down. The shell's events and as-root.sh's carry none."""
    shown = [e['progress'] for e in found if 'progress' in e]
    return bool(shown) and all(a <= b for a, b in zip(shown, shown[1:]))


def sequence_checks(label, found, mode, order):
    """A finished run's events: run first, from setup.sh in this mode, then setup.py's with its pid, and in app mode
    the same pid, as setup.sh becomes setup.py; each row ends done or skipped; progress never goes down; the rows start
    in this mode's order; and ready, then the run's done, last."""
    final = {}
    for e in found:
        final[e.get('step')] = e.get('state')
    runs = [e for e in found if e.get('step') == 'run' and e.get('state') == 'running']
    check(f'{label}: setup.sh writes the run first, in {mode} mode, then setup.py with its pid',
          len(runs) == 2 and found[0] is runs[0] and runs[0].get('mode') == mode and bool(runs[1].get('pid'))
          and (mode != 'app' or runs[0].get('pid') == runs[1].get('pid')))
    rows = ROWS + (ALLOWS if final.get('allow') != 'skipped' else [])
    order = [step for step in order if not (step.startswith('allow.') and final.get('allow') == 'skipped')]
    unfinished = {row: final.get(row) for row in rows if final.get(row) not in ('done', 'skipped')}
    check(f'{label}: each row ends done or skipped', not unfinished)
    if unfinished:
        print(f'      {unfinished}')
    check(f'{label}: progress never goes down, and ends at 1', climbs(found) and found[-1].get('progress') == 1)
    first = []
    for e in found:
        step = 'allow' if str(e.get('step')).startswith('allow') and 'allow' not in first else e.get('step')
        if step not in first:
            first.append(step)
    seen = [step for step in first if step in order]
    expected = [step for step in order if step in seen]
    check(f'{label}: the rows start in {mode} mode’s order', seen == expected and len(seen) == len(order))
    if seen != expected or len(seen) != len(order):
        print(f'      {seen}')
    check(f'{label}: ready, then the run’s done, last', len(found) > 1 and found[-2].get('step') == 'ready'
          and found[-1].get('step') == 'run' and found[-1].get('state') == 'done')


def app_runs(media, label, first=False):
    """Prism's setup window's runs, in the VM's clone: with as-root.sh changed, which must stop setup before anything
    runs as root; with the real Tailscale formula, not running, so the root step starts tailscaled as a root service and
    makes admin its operator, as far as the sign-in link, where Stop (SIGINT to setup.py's pid, from its run event) must
    give a stopped event; then with the stand-in Tailscale signed in, so Carry On needs no root part, asks no password
    and ends in ready. first: no run before these finished, so Carry On's is the first to, and its ready event calls
    the password (the one the stopped run made) new. The authorizationdb change lets the root step run with nobody
    there: in this clone only."""
    no_password_dialog(current)
    vm('rm -f /opt/homebrew/bin/tailscale && brew install --quiet tailscale && brew link --overwrite --quiet tailscale',
       timeout=1800)
    answers = {'media': media, 'name': 'Media Server', 'vpn': None}

    app_setup(answers, "{ echo 'touch /var/tmp/as-root-ran'; cat server/as-root.sh; } > as-root && mv as-root "
                       "server/as-root.sh")
    found = app_wait(lambda found: False, 600)
    failed = [e for e in found if e.get('state') == 'failed']
    check(f'{label}: a changed as-root.sh stops setup before anything runs as root, with a sentence',
          [e.get('step') for e in failed] == ['password', 'run'] and all(MISMATCH in e.get('error', '') for e in failed)
          and vm('test -e /var/tmp/as-root-ran && echo ran; pgrep -x tailscaled', check=False).strip() == '')
    if not failed:
        print(f'      {found[-3:]}')

    app_setup(answers)
    found = app_wait(lambda found: any(e.get('step') == 'tailscale' and e.get('state') == 'asking' for e in found),
                     2400)
    asking = [e for e in found if e.get('step') == 'tailscale' and e.get('state') == 'asking']
    check(f'{label}: the root step asks for the password, for Tailscale, in the system’s dialog',
          any(e.get('step') == 'password' and e.get('state') == 'asking' and e.get('detail') ==
              'Prism’s setup needs your Mac’s password once, for Tailscale.' for e in found)
          and any(e.get('step') == 'password' and e.get('state') == 'done' for e in found))
    daemon = vm('ps -axo user=,comm= | grep tailscaled; tailscale debug prefs', check=False)
    check(f'{label}: and starts tailscaled as a root service, with admin its operator',
          re.search(r'^root .*/tailscaled$', daemon, re.M) is not None and '"OperatorUser": "admin"' in daemon)
    check(f'{label}: setup.py, as admin, writes the sign-in link in a tailscale asking event',
          bool(asking) and re.match(r'https://login\.tailscale\.com/\S+$', asking[0].get('link', '')) is not None)
    pid = ([e['pid'] for e in found if e.get('step') == 'run' and 'pid' in e and 'mode' not in e] or [0])[0]
    if pid:
        vm(f'kill -INT {pid}', check=False)
    found = app_wait(lambda found: False, 120)
    check(f'{label}: Stop (SIGINT to setup.py’s pid) gives a stopped event, with the sentence, and ends the sign-in',
          bool(pid) and found[-1].get('step') == 'run' and found[-1].get('state') == 'stopped'
          and found[-1].get('detail') == STOPPED and found[-2].get('state') == 'stopped' and climbs(found)
          and vm("pgrep -f 'tailscale up'", check=False).strip() == '')
    vm(f'launchctl bootout gui/$(id -u)/{SETUP_JOB}', check=False)     # As the app does 10 seconds after Stop.

    # Carry On, signed in: the stand-in in place of the formula's link.
    vm('rm -f /opt/homebrew/bin/tailscale && cat > /opt/homebrew/bin/tailscale && '
       'chmod 755 /opt/homebrew/bin/tailscale', input=(ROOT / 'tests/fixture/tailscale').read_text())
    start = time.time()
    app_setup(answers)
    found = app_wait(lambda found: False, 5400)
    passed[f'{label}: Carry On took, minutes, is'] = str(round((time.time() - start) / 60))
    finished = bool(found) and found[-1].get('step') == 'run' and found[-1].get('state') == 'done'
    check(f'{label}: Carry On finishes', finished)
    results = ROOT / 'results' / f'setup-{label.replace(" ", "-")}'
    results.parent.mkdir(exist_ok=True)
    if not finished:
        Path(f'{results}-log.txt').write_text(vm(f'tail -n 200 {SETUP_LOG}', check=False))
        print(f'      {found[-3:]}')
    Path(f'{results}-events.jsonl').write_text(''.join(json.dumps(e) + '\n' for e in found))
    sequence_checks(label, found, 'app', APP_ORDER)
    check(f'{label}: with nothing needing root, it asks no password', any(
        e.get('step') == 'password' and e.get('state') == 'skipped' for e in found)
          and not any(e.get('step') == 'password' and e.get('state') == 'asking' for e in found))
    ready = found[-2] if len(found) > 1 else {}
    downloads = any(e.get('step') == 'qbittorrent' and e.get('state') == 'done' for e in found)
    # The password is new at the end of the first run that finishes, whichever run made it.
    check(f'{label}: ready names the server and what’s left: an indexer, a VPN without downloads, the password',
          ready.get('name') == 'Media Server' and ready.get('todo') == [
              {'id': 'indexer', 'url': 'http://127.0.0.1:9696'}, *[{'id': 'vpn'}] * (not downloads),
              {'id': 'password', 'new': first}])
    secret = keychain()
    check(f'{label}: setup.log has no password, and no pairing code', bool(secret) and vm(
        f'grep -cF -e {shlex.quote(secret)} -e "Pairing code" {SETUP_LOG}', check=False).strip() == '0')
    return found


LOGIN_WINDOW = '/Library/Preferences/com.apple.loginwindow'     # autoLoginUser: who the Mac logs in as by itself.
# A stand-in at Homebrew's path, ahead of macOS's own on setup's PATH, that says FileVault is on.
FDESETUP = '#!/bin/sh\necho "FileVault is On."\n'


def setup(config_path=None):
    """Setup on a clean macOS 15, from the one line to the first phone's pairing code, with the stand-in Tailscale; with
    a config that never comes up; with a VPN config, setup again with it, which turns on downloads, then with the dead
    one, which puts it back, then with it again as a new file; then setup again, which must change nothing, with a
    stand-in saying FileVault is on; then with the password gone from the Keychain; then a restart, after which
    everything answers again."""
    config = Path(config_path).read_text() if config_path else ''
    name, results = ('media-manager-setup', 'vm-setup') if MACOS == '15' else (f'media-manager-setup-{MACOS}', f'vm-setup-{MACOS}')
    try:
        clean(name)
        vm('cat > /opt/homebrew/bin/tailscale && chmod 755 /opt/homebrew/bin/tailscale',
           input=(ROOT / 'tests/fixture/tailscale').read_text())
        serve_checkout()
        # Only the loop goes to the background, where a command's stdin is /dev/null.
        vm('cat > /tmp/free.sh; nohup sh /tmp/free.sh >/dev/null 2>&1 &', input=FREE_SPACE)
        start = time.time()
        status, shown = run_setup('first')
        passed['setup took, minutes, is'] = str(round((time.time() - start) / 60))
        check('setup finished', status == 0)
        check('setup showed the pairing code', 'Pairing code:' in shown)
        sequence_checks('the first run', events(), 'terminal', TERMINAL_ORDER)
        found = re.search(r'with this password: (\S+)', shown)
        secret = found[1] if found else ''
        check('setup showed the password, the one in the Keychain', bool(secret) and keychain() == secret)
        logins = vm(f'{PYTHON} -I -c {shlex.quote(LOGINS)}', input=keychain(), check=False)
        check('the password signs in to each service’s web page, and a wrong one doesn’t',
              logins.strip()[:1] == '{' and all(all(v) for v in json.loads(logins).values()))
        if logins.strip()[:1] != '{' or not all(all(v) for v in json.loads(logins).values()):
            print(f'      {logins.strip()[-300:]}')
        check('setup logged no password',
              bool(secret) and vm('grep -rlFf /dev/stdin ~/Library/Logs', input=secret + '\n', check=False).strip() == '')
        check('and doesn’t ask for automatic login, as the VM logs in by itself', 'Automatically log in as' not in shown)
        server_checks('after setup')
        book_checks('after setup')
        bazarr_checks('after setup')
        media_checks('after setup')
        signing_checks()
        update_checks()

        # The media check, which stops setup before any service uses the folder: a probe that gets no answer (a pipe
        # it waits on stands in for a drive that holds its reads), and a folder it can't write.
        vm('mkfifo ~/Media/.media-manager-check')
        status, shown = run_setup('media-stalled')
        vm('rm -f ~/Media/.media-manager-check')
        check('a media folder that doesn’t answer the helper stops setup with a sentence',
              status != 0 and 'The helper got no answer from' in shown)
        vm('chmod 555 ~/Media')
        status, shown = run_setup('media-refused')
        vm('chmod 755 ~/Media')
        check('a media folder the helper can’t write stops setup with a sentence',
              status != 0 and 'The helper can’t use' in shown)

        # A config whose server never answers, on a server without the VPN: setup stops, says so, leaves nothing.
        vm('umask 077 && cat > /tmp/dead.conf', input=dead_config())
        status, shown = run_setup('dead', with_config('/tmp/dead.conf'))
        check('a VPN config that never comes up stops setup with a sentence',
              status != 0 and 'The VPN didn’t come up within a minute.' in shown)
        left = vm(LEFT, check=False).split()
        check('and leaves no VPN daemon, folder or wireguard-go behind', not left)
        if left:
            print(f'      left: {left}')
        if config:
            lan = default_route()
            # From qBittorrent's first start, which setup makes bound to nowhere until the VPN's daemon binds it.
            capture('qbittorrent')
            vm('umask 077 && cat > /tmp/wg.conf', input=config)
            start = time.time()
            status, shown = run_setup('vpn', with_config('/tmp/wg.conf'))
            passed['setup with a VPN took, minutes, is'] = str(round((time.time() - start) / 60))
            check('setup with a VPN finished', status == 0)
            check('and no longer leaves a VPN config to get', 'Get a WireGuard config' not in shown)
            check('the tunnel comes up and qBittorrent is bound to its utun by name', until(tunnel_up, 120))
            download_checks('after setup with a VPN')
            server_checks('after setup with a VPN')
            media_checks('after setup with a VPN')
            check('qbittorrent-nox is signed with setup’s identity', signed_as('qbittorrent', 'qbittorrent-nox'))

            # The dead config on a server whose VPN works: setup stops, and the working config goes back in use.
            status, shown = run_setup('dead-again', with_config('/tmp/dead.conf'))
            check('a new config that never comes up stops setup, and the config from before is back',
                  status != 0 and 'The config from before is back in use.' in shown)
            check('and the tunnel comes back on it, with qBittorrent', until(tunnel_up, 120))
            # A new config that comes up: the same one as a new file, as the test has only one real config.
            vm('cp /tmp/wg.conf /tmp/new.conf')
            status, shown = run_setup('new-config', with_config('/tmp/new.conf'))
            vm('rm -f /tmp/wg.conf /tmp/new.conf')
            check('setup with a new config finishes', status == 0)
            check('and the tunnel comes up on it, with qBittorrent', until(tunnel_up, 120))
            daemon = vm(DAEMON).strip()
            # A stand-in for a copy missing a file: install-vpn.sh alone, which must stop before the tunnel is touched.
            vm('mkdir -p /tmp/lone && cat > /tmp/lone/install-vpn.sh', input=(ROOT / 'server/install-vpn.sh').read_text())
            lone = vm(f'sudo sh /tmp/lone/install-vpn.sh /tmp/lone/wg.conf {SETUP_STATE} {QBITTORRENT} {SETUP_INI}; '
                      'echo "exit $?"', check=False)
            vm('rm -rf /tmp/lone')
            check('install-vpn.sh without vpn.py beside it stops and says so',
                  'vpn.py isn’t beside install-vpn.sh in /tmp/lone.' in lone and lone.strip().endswith('exit 1'))
            check('and the tunnel from before keeps running', vm(DAEMON).strip() == daemon and tunnel_up())
        vm('rm -f /tmp/dead.conf')
        vm('cat > /opt/homebrew/bin/fdesetup && chmod 755 /opt/homebrew/bin/fdesetup', input=FDESETUP)
        status, shown = run_setup('again')
        vm('rm -f /opt/homebrew/bin/fdesetup')
        check('setup again finished', status == 0)
        check('setup again says FileVault keeps the Mac from logging in by itself (a stand-in says it’s on)',
              'FileVault is on, so this Mac can’t log in by itself.' in shown)
        check('setup again names the password in the Keychain and doesn’t show it',
              'with the password in your login Keychain' in shown and bool(secret) and secret not in shown)
        if config:
            check('setup again offers to keep the VPN config', 'keep the one you gave before' in shown)
            check('and leaves the VPN’s daemon running as it was', bool(daemon) and vm(DAEMON).strip() == daemon)
        server_checks('after setup again')

        # The password gone from the Keychain: the services still have it, so setup puts the same one back and shows it.
        # Without automatic login too, which setup then asks for. Put back before the restart.
        vm('security delete-generic-password -a admin -s Prism >/dev/null')
        vm(f'sudo defaults delete {LOGIN_WINDOW} autoLoginUser')
        status, shown = run_setup('keychain')
        vm(f'sudo defaults write {LOGIN_WINDOW} autoLoginUser admin')
        check('with the password gone from the Keychain, setup shows the same one again and puts it back',
              status == 0 and bool(secret) and f'with this password: {secret}' in shown and keychain() == secret)
        check('without automatic login, setup asks for it', '“Automatically log in as”' in shown)
        # Prism's setup window on the server the one line made: its root step, Stop and Carry On.
        app_runs(MEDIA, 'from Prism')
        server_checks('after setup from Prism')
        free = [int(kb) for kb in vm('cat /tmp/free.log', check=False).split()]
        if free:
            passed['setup used at most, GB, is'] = str(round((free[0] - min(free)) * 1024 / 1e9, 1))
            passed['setup left used, GB, is'] = str(round((free[0] - free[-1]) * 1024 / 1e9, 1))
        if config:
            tunnel_checks(SETUP_STATE, SETUP_INI, lan, private_key(config))
            listed = helper_data({'action': 'downloads'})
            check('the helper lists both Debian downloads, with no warning',
                  sum('debian' in row.get('name', '') for row in listed.get('downloads') or []) == 2
                  and listed.get('warnings') == [])
            check('setup showed, logged and saved no private key', no_key(private_key(config)))
            # The worst stale name qBittorrent could have saved for the next boot: the Mac's own interface. tcpdump
            # watches it from boot, before the login that starts it.
            stop_qbittorrent()
            until(lambda: saved_bind(SETUP_INI) == NOWHERE_SAVED, 30)     # The running daemon's reset, before it's saved.
            vm(f'/usr/bin/python3 - {SETUP_INI} {lan}', input=SAVED)
            time.sleep(12)
            print('      saved for the restart: ' + saved_bind(SETUP_INI))
            check(f'{lan} is still saved as qBittorrent’s bind before the restart', lan in saved_bind(SETUP_INI))
            logged = int(vm(f'sudo wc -l < {VPN_LOG}').strip() or 0)
            vm(f'sudo tee {BOOT_CAPTURE} >/dev/null', input=plistlib.dumps({
                'Label': 'local.media-manager-test.capture', 'RunAtLoad': True,
                'ProgramArguments': ['/usr/sbin/tcpdump', '-i', 'pktap,all', '-Q', 'proc=qbittorrent-nox', '-U', '-w',
                                     '/var/tmp/boot.pcap']}).decode())
        vm('sudo shutdown -r now', check=False, retry=False)
        time.sleep(30)
        if not until(lambda: vm('true', timeout=20) == '', 300):
            raise SystemExit('The VM did not come back after its restart.')
        # Everything comes back by itself, within five minutes: Seerr is the last to answer.
        until(lambda: all(row.get('running') for row in helper({'action': 'services'})['data']['services'])
              and helper({'action': 'requests'}).get('ok') is True, 300)
        server_checks('after a restart')
        if config:
            check('after a restart the tunnel and qBittorrent’s bind come back by themselves', until(tunnel_up, 300))
            check('the daemon set the saved bind to nowhere at boot, before qBittorrent started',
                  'its saved bind is set to nowhere' in vm(f'sudo tail -n +{logged + 1} {VPN_LOG}', check=False))
            time.sleep(20)
            vm(f'sudo launchctl bootout system/local.media-manager-test.capture; sudo rm -f {BOOT_CAPTURE}', check=False)
            per, outside = traffic(vm('sudo tcpdump -r /var/tmp/boot.pcap -n -k I 2>/dev/null', check=False).splitlines(),
                                   tunnels | {'lo0'})
            check('with the Mac’s own interface saved, qBittorrent sent nothing on it from boot, or anywhere but the '
                  'tunnel (its calls from the daemon on the loopback show the capture works)', 'lo0' in per and not outside)
            if outside:
                print(f'      outside the tunnel: {outside}')
            check('the VM’s default route is still its own after all of it', default_route() == lan)
    finally:
        finish(name, ROOT / f'results/{results}.json')     # Deleting the VM deletes its copy of the config.


def app():
    """Prism's setup window on a clean macOS 15, from its first run to ready (app_runs()), with the media folder in
    Documents, as a link to ~/Media, so each program is asked about one at a time with its own allow events, then the
    checks of a server setup made."""
    name = 'media-manager-setup-app'
    try:
        clean(name)
        # As the app makes them, in the folder chosen.
        vm('mkdir -p ~/Media/movies ~/Media/shows ~/Media/books ~/Media/downloads ~/Documents && '
           'ln -s ~/Media ~/Documents/Media')
        app_runs(f'{HOME}/Documents/Media', 'from Prism', first=True)
        server_checks('after setup from Prism')
        check('the helper’s media answer for one program names only that program',
              helper(None, '--media', '10', 'radarr') == {'radarr': 'ok'})
    finally:
        finish(name, ROOT / 'results/vm-setup-app.json')


# Shelfmark's own answers, asked with its key as Prism asks: its release sources, a book found through Open Library, the
# copies Prowlarr finds of it (none, with no indexer yet, but no error), and whether it can write the book folder.
SHELFMARK = r"""
import json, sys, urllib.parse, urllib.request
settings = json.loads(open(sys.argv[1]).read())['shelfmark']
def get(path, body=None):
    request = urllib.request.Request(settings['url'] + path, json.dumps(body).encode() if body is not None else None,
                                     {'X-Api-Key': settings['key'], 'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(request, timeout=120) as reply:
            return json.loads(reply.read())
    except Exception as error:
        return {'error': str(error)[:200]}
found = {'sources': get('/api/release-sources'), 'writes': get('/api/settings/downloads/action/test_destination', {})}
books = get('/api/metadata/search?' + urllib.parse.urlencode({'query': 'Pride and Prejudice', 'limit': 5}))
found['books'] = len(books.get('books') or []) if isinstance(books, dict) else 0
book = ((books.get('books') or [{}])[0]) if isinstance(books, dict) else {}
found['releases'] = get('/api/releases?' + urllib.parse.urlencode(
    {'provider': book.get('provider') or 'openlibrary', 'book_id': book.get('provider_id') or book.get('id') or '',
     'source': 'prowlarr'})) if book else {}
print(json.dumps(found))
"""


def agents():
    """The services this Mac's LaunchAgents start."""
    return {name.split('.')[-2] for name in vm('ls ~/Library/LaunchAgents', check=False).split()
            if name.startswith('local.media-manager.') and name.endswith('.plist')} & set(SERVICES)


def kinds_checks(when, kinds, before=()):
    """A server for these kinds alone: the helper offers them, lists only their services and each runs, a LaunchAgent
    starts each and none starts the rest, the password signs in to each one's web page, and what a kind it no longer has
    kept (its settings and its media folder) is still there."""
    needs = needed(kinds) | {'prowlarr', 'frontdoor'}
    info = helper_data({'action': 'serverInfo'})
    check(f'{when}: the helper says the server is for {", ".join(kinds)}', info.get('media') == kinds)
    if info.get('media') != kinds:
        print(f'      {info}')
    rows = helper_data({'action': 'services'}).get('services') or []
    listed = {row.get('id') for row in rows} - {'qbittorrent', 'vpn-proxy'}     # Those come with a VPN.
    good = listed == needs - {'frontdoor'} and all(row.get('running') is True for row in rows)
    check(f'{when}: the helper lists their services alone, each running', good)
    if not good:
        print(f'      {[(row.get("id"), row.get("running")) for row in rows]}')
    started = agents() - {'qbittorrent'}
    check(f'{when}: a LaunchAgent starts each of them, and none the rest', started == needs)
    if started != needs:
        print(f'      {sorted(started)}')
    logins = vm(f'{PYTHON} -I -c {shlex.quote(LOGINS)} {" ".join(sorted(needs - {"frontdoor"}))}', input=keychain(),
                check=False)
    check(f'{when}: the password signs in to each of their web pages, and a wrong one doesn’t',
          logins.strip()[:1] == '{' and all(all(v) for v in json.loads(logins).values()))
    if logins.strip()[:1] != '{' or not all(all(v) for v in json.loads(logins).values()):
        print(f'      {logins.strip()[-300:]}')
    check(f'{when}: the media folders of every kind it was for are there', set(vm(f'ls {MEDIA}', check=False).split())
          == {*kinds, *before, 'downloads'})
    kept = [service for kind in before if kind not in kinds for service in NEEDS[kind] if service not in needs]
    if kept:
        check(f'{when}: what {", ".join(kept)} keep is still there', all(
            vm(f'test -d ~/media-server/data/{service} && echo yes', check=False).strip() == 'yes'
            for service in kept if service != 'jellyfin'))
    unneeded = [e.get('step') for e in events() if e.get('unneeded')]
    check(f'{when}: setup said which services the kinds chosen don’t need', set(unneeded) == set(SERVICES) - needs
          - {'qbittorrent', 'frontdoor', 'prowlarr'})


def shelfmark_checks(when):
    """Shelfmark as setup leaves it: on 127.0.0.1 alone, on its signed copy of Python, with Prowlarr its only source
    and the book folder where it puts books, and Open Library finding books."""
    # Gunicorn's worker holds its parent's socket: one address, on two lines.
    check(f'{when}: Shelfmark listens on 127.0.0.1 alone',
          {line.split()[8] for line in listening(8084) if len(line.split()) > 8} == {'127.0.0.1:8084'})
    check(f'{when}: Shelfmark runs on setup’s signed copy of Homebrew’s Python, as itself',
          on_copies(agent_programs(), services=('shelfmark',)))
    found = json.loads(vm(f'{PYTHON} -I -c {shlex.quote(SHELFMARK)} {SETUP_STATE}/settings.json', check=False) or '{}')
    sources = found.get('sources')
    names = sorted(s.get('name') for s in sources if s.get('enabled', s.get('available', True))) \
        if isinstance(sources, list) else sources
    check(f'{when}: Prowlarr is Shelfmark’s only source', names == ['prowlarr'])
    check(f'{when}: Shelfmark can write the book folder', (found.get('writes') or {}).get('success') is True)
    check(f'{when}: Open Library finds books through Shelfmark', (found.get('books') or 0) > 0)
    releases = found.get('releases') or {}
    check(f'{when}: and Shelfmark asks Prowlarr for copies without an error', isinstance(releases, dict)
          and not releases.get('error') and 'releases' in releases)
    if names != ['prowlarr'] or (found.get('writes') or {}).get('success') is not True or not found.get('books') \
            or releases.get('error'):
        print(f'      {json.dumps({**found, "sources": names})[:600]}')     # The sources by name: their list is long.


def kinds():
    """Setup from the one line on a clean macOS 15, with the stand-in Tailscale, for books alone, then again for all
    three kinds, then again for movies and TV shows, which stops what books need and keeps what they keep."""
    name = 'media-manager-kinds'
    try:
        clean(name)
        vm('cat > /opt/homebrew/bin/tailscale && chmod 755 /opt/homebrew/bin/tailscale',
           input=(ROOT / 'tests/fixture/tailscale').read_text())
        serve_checkout()
        vm('cat > /tmp/free.sh; nohup sh /tmp/free.sh >/dev/null 2>&1 &', input=FREE_SPACE)
        start = time.time()
        status, shown = run_setup('books', with_kinds(['books']))
        passed['setup for books took, minutes, is'] = str(round((time.time() - start) / 60))
        check('setup for books finished', status == 0)
        check('setup asked where the books go', 'Where should your books go?' in shown)
        check('setup showed the pairing code', 'Pairing code:' in shown)
        left_out = sorted(set(SERVICES) - needed(['books']) - {'prowlarr', 'qbittorrent', 'frontdoor'})
        at = TERMINAL_ORDER.index('questions') + 1
        sequence_checks('setup for books', events(), 'terminal',
                        [*TERMINAL_ORDER[:at], *left_out, *(s for s in TERMINAL_ORDER[at:] if s not in left_out)])
        check('Homebrew got nothing for movies or shows (no unar or Python 3.13)',
              vm('ls /opt/homebrew/opt', check=False).split().count('unar') == 0)
        kinds_checks('for books', ['books'])
        shelfmark_checks('for books')
        free = [int(kb) for kb in vm('cat /tmp/free.log', check=False).split()]
        if free:
            passed['setup for books used at most, GB, is'] = str(round((free[0] - min(free)) * 1024 / 1e9, 1))
        built = vm(f'stat -f %m {APPS}/runtime/shelfmark-venv/pyvenv.cfg', check=False).strip()

        start = time.time()
        status, shown = run_setup('all', with_kinds(['movies', 'shows', 'books']))
        passed['setup again for all three took, minutes, is'] = str(round((time.time() - start) / 60))
        check('setup again for all three finished', status == 0)
        kinds_checks('for all three', ['movies', 'shows', 'books'])
        server_checks('for all three')
        folder_checks()
        check('and Shelfmark wasn’t built again', bool(built) and vm(
            f'stat -f %m {APPS}/runtime/shelfmark-venv/pyvenv.cfg', check=False).strip() == built)
        shelfmark_checks('for all three')
        book_checks('for all three')

        status, shown = run_setup('video', with_kinds(['movies', 'shows']))
        check('setup again for movies and TV shows finished', status == 0)
        kinds_checks('for movies and TV shows', ['movies', 'shows'], ['books'])
        check('and nothing listens where Audiobookshelf and Shelfmark did', not listening(13378) and not listening(8084))
        books = helper({'action': 'bookLibrary'})
        check('the helper no longer offers books', isinstance(books, dict) and books.get('ok') is not True)
    finally:
        finish(name, ROOT / 'results/vm-kinds.json')


PRISM = ROOT / 'build/Prism.app'
# Prism's click word, at Set Up on its questions page, from the window's top left corner, in a window 760 by 720.
SET_UP = 'setup:questions click:685,678'


def prism(config_path=None):
    """One run from the built Prism, on a clean macOS 27 (see the module's notes), to ready."""
    if MACOS != '27' or not PRISM.is_dir():
        raise SystemExit('prism runs with MACOS=27, after ./build.sh.')
    config = Path(config_path).read_text() if config_path else ''
    name = 'media-manager-setup-prism'
    try:
        clean(name)
        vm('cat > /opt/homebrew/bin/tailscale && chmod 755 /opt/homebrew/bin/tailscale',
           input=(ROOT / 'tests/fixture/tailscale').read_text())
        no_password_dialog(current)
        with tempfile.TemporaryDirectory() as folder:
            archive = Path(folder) / 'Prism.tar.gz'
            subprocess.run(['tar', '--no-xattrs', '-czf', archive, PRISM.name], cwd=PRISM.parent, check=True)
            subprocess.run(['tart', 'exec', '-i', current, '/bin/bash', '-lc',
                            'rm -rf /Applications/Prism.app && tar -xzf - -C /Applications'],
                           input=archive.read_bytes(), check=True)
        from_the_app('from the app', config, 'setup-from-the-app', root=['the VPN'] if config else [])
    finally:
        finish(name, ROOT / 'results/vm-prism.json')     # Deleting the VM deletes its copy of the config.


def from_the_app(label, config, results_name, root, tvs=False, order=APP_ORDER):
    """Set Up pressed in /Applications/Prism.app, with the answers given as Change Answers fills them, to ready, then
    the checks of the app's own part and of the server. root names the parts the password dialog is for, as the app
    names them, in order; none, and there is none. The run's events, which it returns, go to results/."""
    answers_file = f'{SETUP_STATE}/setup-answers.json'
    # The questions as Change Answers fills them: the app reads the answers file at launch.
    vpn = f'{HOME}/wg.conf' if config else None
    if config:     # In the home folder itself, which macOS asks nobody about, as it would ~/Downloads.
        vm(f'umask 077 && cat > {vpn}', input=config)
    vm(f'mkdir -p {HOME}/Media {SETUP_STATE} && umask 077 && cat > {answers_file}',
       input=json.dumps({'media': f'{HOME}/Media', 'name': 'Media Server', 'vpn': vpn, 'tvs': tvs}))
    # The click lands three seconds after the window opens; a VM slower than that gets another launch.
    results = ROOT / 'results' / results_name
    results.parent.mkdir(exist_ok=True)     # A fresh clone has none.
    for _ in range(3):
        vm(f"open -n /Applications/Prism.app --env 'MEDIA_MANAGER_STATE={SET_UP}'")
        if until(lambda: events() != [], 60):
            break
        # screencapture, run by the guest agent, can wait on a privacy question for good.
        vm("perl -e 'alarm 20; exec @ARGV' screencapture -x /tmp/screen.png", check=False)
        vm('pkill -x MediaManager', check=False)
    started = events() != []
    check(f'{label}: Set Up, pressed in the app, starts setup', started)
    if not started:
        # What the screen showed instead, as the last launch left it.
        Path(f'{results}-screen.png').write_bytes(subprocess.run(
            ['tart', 'exec', current, 'cat', '/tmp/screen.png'], capture_output=True).stdout)
        return []
    found = app_wait(lambda found: False, 5400)
    finished = bool(found) and found[-1].get('step') == 'run' and found[-1].get('state') == 'done'
    check(f'{label}: and setup finishes', finished)
    Path(f'{results}-events.jsonl').write_text(''.join(json.dumps(e) + '\n' for e in found))
    if not finished:
        Path(f'{results}-log.txt').write_text(vm(f'tail -n 200 {SETUP_LOG}', check=False))
        print(f'      {found[-3:]}')
    answers = json.loads(vm(f'cat {answers_file}', check=False) or '{}')
    check(f'{label}: the app writes the answers at mode 600, naming its own copy of the WireGuard file',
          vm(f'stat -f %Lp {answers_file}', check=False).strip() == '600' and answers == {
              'media': f'{HOME}/Media', 'name': 'Media Server', 'vpn': f'{SETUP_STATE}/setup-vpn.conf' if config
              else None, 'tvs': tvs})
    check(f'{label}: and makes the four media folders, so setup never touches the folder', vm(
        f'cd {HOME}/Media && ls -d movies shows books downloads', check=False).split() == [
        'books', 'downloads', 'movies', 'shows'])     # As ls lists them, in order.
    job = plistlib.loads(vm(f'cat {SETUP_STATE}/setup-agent.plist', check=False).encode() or plistlib.dumps({}))
    check(f'{label}: the job is the contract’s, on the app’s copy of setup, with the hashes the app was built with',
          job.get('Label') == SETUP_JOB and job.get('ProgramArguments') == [
              '/bin/sh', f'{SOURCE}/setup.sh', '--answers', answers_file]
          and (job.get('EnvironmentVariables') or {}).get('MEDIA_MANAGER_ROOT_SHA256') == root_hashes()
          and vm(f'diff -r -x __pycache__ /Applications/Prism.app/Contents/Resources/setup {SOURCE} && echo same',
                 check=False).strip() == 'same')
    sequence_checks(label, found, 'app', order)
    if root:
        sentence = ('Prism’s setup needs your Mac’s password once, for '
                    + (', '.join(root[:-1]) + ' and ' if root[1:] else '') + root[-1] + '.')
        check(f'{label}: one password dialog, for {", ".join(root)}',
              [e.get('detail') for e in found if e.get('step') == 'password' and e.get('state') == 'asking'] == [sentence])
    else:
        check(f'{label}: with nothing needing root, no password dialog',
              any(e.get('step') == 'password' and e.get('state') == 'skipped' for e in found))
    if config:
        check(f'{label}: the root step installs the VPN’s tunnel',
              any(e.get('step') == 'vpn' and e.get('state') == 'done' for e in found)
              and vm(f"sudo test -f '{FOLDER}/wg.conf' && echo there", check=False).strip() == 'there')
        check(f'{label}: setup deletes the app’s copy of the WireGuard file, and sets up downloads',
              vm(f'test -e {SETUP_STATE}/setup-vpn.conf || echo gone', check=False).strip() == 'gone'
              and any(e.get('step') == 'qbittorrent' and e.get('state') == 'done' for e in found))
    # setup.py makes no pairing code from the setup window, so a code is the app's, from its last page.
    made = found[-2].get('t', 0) if len(found) > 1 else 0
    check(f'{label}: on its last page, the app asks this Mac’s helper for a pairing code', until(lambda: (
        json.loads(vm(f'cat {SETUP_STATE}/phones.json', check=False) or '{}').get('code') or {}).get(
        'expires', 0) > made, 60))
    secret = keychain()
    check(f'{label}: setup.log has no password', bool(secret) and vm(
        f'grep -cF -e {shlex.quote(secret)} {SETUP_LOG}', check=False).strip() == '0')
    server_checks(f'after setup {label}')
    return found


# fresh

VANILLA = 'ghcr.io/cirruslabs/macos-golden-gate-vanilla:latest'     # macOS 27 as it comes: no Homebrew, no Apple tools.
DMG = ROOT / 'build/Prism.dmg'
TAILSCALE_APP = '/Applications/Tailscale.app/Contents/MacOS/Tailscale'
TV_PORT = 4173     # setup.py's: the front door's door on the home network.
# Tailscale, signed in already, is skipped as the password is asked, before the root step installs Apple's tools and
# Homebrew.
FRESH_ORDER = [*'run checks questions password tailscale clt homebrew vpn allow'.split(), *SERVICES, *ALLOWS[1:],
               'ready']
AC_SLEEP = "pmset -g custom | awk '/^[^ \\t]/ {ac = /^AC Power/} ac && $1 == \"sleep\" {print $2}'"
# What the uninstall must leave as it found it, a line each, a kind and a value: the files where Prism and its setup
# write, but what macOS itself keeps changing; the packages macOS has receipts for; launchd's jobs and daemons; the login
# Keychain's items and the keychains searched; the power settings on AC; the command line tools' path; and the apps'
# settings domains. The home folder's walk leaves out the folders macOS guards, where Prism writes nothing: reading
# Desktop, Documents, Downloads or other apps' data puts a privacy question on the VM's screen that nobody answers, and
# the walk would wait on it for good. Should it wait on another, it stops after 10 minutes and says so.
SNAPSHOT = r"""
sudo find /Applications /Library /opt /usr/local /private/etc /private/var/root /private/var/db/receipts -xdev \
  \( -path /Library/Caches -o -path /Library/Logs/DiagnosticReports -o -path /Library/Updates -o -path /Library/Trial \
     -o -path '/Library/Application Support/CrashReporter' -o -path /Library/Apple/System/Library/CoreServices \
     -o -path /private/var/root/Library/Caches -o -path /private/var/root/Library/Containers \
     -o -path '/private/var/root/Library/Group Containers' -o -path '/private/var/root/Library/Daemon Containers' \) -prune \
  -o -print 2>/dev/null | sed 's/^/file /'
cd "$HOME" && perl -e 'alarm 600; exec @ARGV' find . -xdev \( -path ./Desktop -o -path ./Documents -o -path ./Downloads \
     -o -path ./Movies -o -path ./Music -o -path ./Pictures -o -path ./.Trash -o -path ./Library/Containers \
     -o -path './Library/Group Containers' -o -path './Library/Daemon Containers' -o -path './Library/Mobile Documents' \
     -o -path ./Library/CloudStorage -o -path ./Library/Mail -o -path ./Library/Messages -o -path ./Library/Safari \
     -o -path ./Library/Calendars -o -path ./Library/Reminders -o -path ./Library/HomeKit -o -path ./Library/Cookies \
     -o -path ./Library/Accounts -o -path ./Library/IdentityServices -o -path ./Library/Suggestions \
     -o -path ./Library/Sharing -o -path ./Library/Shortcuts -o -path ./Library/Biome -o -path ./Library/Metadata \
     -o -path ./Library/Trial -o -path ./Library/PersonalizationPortrait -o -path ./Library/Photos \
     -o -path './Library/Autosave Information' -o -path './Library/Application Support/AddressBook' \
     -o -path './Library/Application Support/CallHistoryDB' -o -path './Library/Application Support/com.apple.TCC' \
     -o -path './Library/Application Support/Knowledge' -o -path './Library/Application Support/FaceTime' \
     -o -path './Library/Application Support/MobileSync' -o -path './Library/Caches/com.apple.*' \
     -o -path ./Library/Logs/DiagnosticReports \) -prune -o -print 2>/dev/null | sed "s|^\\.|file $HOME|"
[ "${PIPESTATUS[0]}" != 142 ] || echo 'cut-short the home folder took more than 10 minutes'
pkgutil --pkgs | sed 's/^/package /'
launchctl list | awk 'NR > 1 && $3 !~ /^(com\.apple|application)\./ {print "job " $3}'
sudo launchctl list | awk 'NR > 1 && $3 !~ /^(com\.apple|com\.openssh\.sshd)\./ {print "daemon " $3}'
perl -e 'alarm 120; exec @ARGV' security dump-keychain 2>/dev/null | sed -n 's/^ *"svce"<blob>="\(.*\)"$/keychain \1/p'
security list-keychains -d user | sed 's/^ *"*\([^"]*\)"*$/keychains \1/'
pmset -g custom | awk '/^[^ \t]/ {ac = /^AC Power/} ac && ($1 == "sleep" || $1 == "autorestart") {print "power " $1 " " $2}'
echo "xcode-select $(xcode-select -p 2>&1)"
perl -e 'alarm 120; exec @ARGV' defaults domains | tr ',' '\n' | sed 's/^ */defaults /'
"""
# Anything of Prism's or its setup's, by name: the app, the server and its services, what setup installs.
LEFTOVER = re.compile(r'media.?manager|media-server|prism|jellyfin|radarr|sonarr|prowlarr|bazarr|seerr|audiobookshelf'
                      r'|qbittorrent|wireguard|homebrew|commandlinetools|cltools|node-gyp|/\.npm\b|pnpm|caches/pip\b'
                      r'|nextjs|tailscale|xcode-select /library/developer|/\.aspnet\b|python entry points', re.I)


def snapshot(label):
    lines = vm(SNAPSHOT, check=False, timeout=1800).splitlines()
    cut = [line for line in lines if line.startswith('cut-short ')]
    check(f'{label}: the Mac’s files are listed, to compare', not cut)
    if cut:     # Where the walk stood when it stopped.
        walked = [line for line in lines if line.startswith(f'file {HOME}/')]
        print(f'      {cut[0][len("cut-short "):]}, after {walked[-1][len("file "):] if walked else "nothing"}')
    return set(line for line in lines if not line.startswith('cut-short '))


def uninstall_checks(label, before, media):
    """After an uninstall: what setup added is gone, what was there before Prism stays (before, from snapshot(label)), and
    the media stays or goes, as media says. What was added or went since before goes to results/, as it's read when
    something is left."""
    check(f'{label}: Prism, ~/media-server and the server’s logs are gone', vm(
        'ls -d /Applications/Prism.app ~/media-server ~/Library/Logs/media-server 2>/dev/null', check=False).strip() == '')
    check(f'{label}: the services’ LaunchAgents and the VPN’s daemon are stopped and gone', vm(
        'ls ~/Library/LaunchAgents/local.media-manager.* /Library/LaunchDaemons/local.media-manager.* 2>/dev/null; '
        'launchctl list | grep media-manager; sudo launchctl list | grep media-manager; '
        "sudo test -e '/Library/Application Support/Media Manager' && echo vpn; true", check=False).strip() == '')
    # The tools' receipts stay, as macOS keeps them in /Library/Apple, and so does their folder's empty parent,
    # /Library/Developer, which macOS's system policy won't let root remove.
    check(f'{label}: Homebrew and Apple’s command line tools, which setup installed, are gone, Homebrew’s receipt too',
          vm('test -e /opt/homebrew && echo homebrew; test -e /etc/paths.d/homebrew && echo path; '
             'ls -A /Library/Developer 2>/dev/null; pkgutil --pkgs | grep sh.brew; ls -d /private/tmp/cask-* 2>/dev/null; '
             'true', check=False).strip() == '')
    check(f'{label}: the Mac sleeps on power again, as it did before setup', vm(AC_SLEEP, check=False).strip() == '10')
    check(f'{label}: the server’s passwords and its signing keychain are gone from the Keychain', vm(
        "security dump-keychain | grep -c -e '\"svce\"<blob>=\"Prism\"' -e '\"svce\"<blob>=\"Media Manager' "
        "-e '\\.MediaManager\\.pairing'; security list-keychains -d user | grep -c media-manager", check=False).split()
          == ['0', '0'])
    check(f'{label}: Tailscale, which was there before, stays, without the server’s address', vm(
        f"test -x '{TAILSCALE_APP}' && '{TAILSCALE_APP}' serve status --json", check=False).strip()
          == '{"TCP": {}, "Web": {}}')
    folders = vm(f'cd {HOME}/Media 2>/dev/null && ls -d movies shows books downloads', check=False).split()
    if media:
        check(f'{label}: the media stays', folders == ['books', 'downloads', 'movies', 'shows'])
    else:
        check(f'{label}: the media is deleted, its folder too', not folders and vm(
            f'test -e {HOME}/Media && echo there', check=False).strip() == '')
    after = snapshot(label)
    # The test's own: the download as a browser saves it, the VPN file, the stand-in Tailscale's serve file, and /tmp.
    own = (f'file {HOME}/Prism.dmg', f'file {HOME}/wg.conf', f'file {Path(TAILSCALE_APP).parent}/', 'file /private/tmp',
           f'file {HOME}/Media')
    added = sorted(line for line in after - before if not line.startswith(own))
    gone = sorted(before - after)
    name = re.sub(r'\W+', '-', label.lower()).strip('-')
    (ROOT / 'results' / f'uninstall-{name}.txt').write_text(
        f'Added since before Prism ({len(added)}):\n' + ''.join(f'{line}\n' for line in added)
        + f'\nGone since before Prism ({len(gone)}):\n' + ''.join(f'{line}\n' for line in gone))
    kept = [line for line in added if re.match(r'(package |file /Library/Apple/System/Library/Receipts/)'
                                               r'com\.apple\.pkg\.CLTools_', line)]
    check(f'{label}: what macOS keeps of the command line tools is', f'{len(kept)} receipt lines')
    found = [line for line in added if LEFTOVER.search(line) and line not in kept]
    check(f'{label}: nothing Prism or its setup added is left', not found)
    for line in found[:20]:
        print(f'      {line}')
    if found:     # Why, where macOS's privacy settings or Homebrew kept it: what each said.
        (ROOT / 'results' / f'uninstall-{name}-why.txt').write_text(vm(
            "log show --last 60m --style compact --predicate 'subsystem == \"com.apple.TCC\"' 2>/dev/null"
            " | grep -i -e AppBundles -e jellyfin -e homebrew | tail -n 80; echo; ls -la /opt/homebrew/Caskroom/*/* 2>&1;"
            ' ls -la ~/Library/Logs/Homebrew 2>&1', check=False, timeout=300))
    # What was there before and must still be: the packages, the Keychain's items but macOS's own, which it renews,
    # the keychains searched, the power settings, the tools' path, and the files in the places setup installs to.
    lost = [line for line in gone if line.split(' ', 1)[0] in ('package', 'keychains', 'power', 'xcode-select')
            or line.startswith('keychain ') and 'apple' not in line.lower()
            or line.startswith(('file /Applications', 'file /opt', 'file /usr/local', 'file /Library/LaunchDaemons',
                                'file /Library/LaunchAgents', f'file {HOME}/Library/LaunchAgents', f'file {HOME}/.ssh'))]
    check(f'{label}: everything that was on the Mac before Prism is still there', not lost)
    for line in lost[:20]:
        print(f'      {line}')


class Releases:
    """This Mac serving release folders to the VM, as GitHub serves a release's files: at the address the VM reaches
    this Mac at, as the VM has no Python of its own before Apple's command line tools."""

    def __init__(self, folders):
        import functools
        import http.server
        import threading
        self.place = tempfile.TemporaryDirectory()
        for name, files in folders.items():
            (Path(self.place.name) / name).mkdir()
            for file, data in files.items():
                (Path(self.place.name) / name / file).parent.mkdir(parents=True, exist_ok=True)
                (Path(self.place.name) / name / file).write_bytes(data)
        gateway = vm("route -n get default | awk '$1 == \"gateway:\" {print $2}'").strip()
        class Quiet(http.server.SimpleHTTPRequestHandler):
            def log_message(self, *_):     # Its requests stay out of the test's output.
                pass

        handler = functools.partial(Quiet, directory=self.place.name)
        self.server = http.server.ThreadingHTTPServer((gateway, 0), handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.url = f'http://{gateway}:{self.server.server_port}'

    def close(self):
        self.server.shutdown()
        self.place.cleanup()


def tv(address, method, path, body=None, key=None):
    """A request to the server's door on the home network, from this Mac, over HTTPS as a TV makes it, trusting the
    certificate as a TV pins it: the status and the reply's JSON."""
    import http.client
    import ssl
    context = ssl.create_default_context()
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    connection = http.client.HTTPSConnection(address, TV_PORT, context=context, timeout=60)
    try:
        connection.request(method, path, body=json.dumps(body).encode() if body is not None else None,
                           headers={'Content-Type': 'application/json', **({'Authorization': f'Bearer {key}'} if key else {})})
        response = connection.getresponse()
        reply = response.read()
        try:
            return response.status, json.loads(reply)
        except ValueError:
            return response.status, {}
    except OSError:
        return 0, {}
    finally:
        connection.close()


def tv_checks(when, address):
    """A TV on the server's network, without Tailscale: it finds the server by Bonjour and its /hello, asks to connect,
    is allowed as the server's own Prism allows it, and calls with the key it gets."""
    # Browsed over ssh, which macOS lets reach the network as it is: through tart's agent, a LaunchAgent, the browse
    # itself would wait for a Local Network allowance no one gives, whatever the server says.
    browsed = ssh(current, "perl -e 'alarm 8; exec @ARGV' dns-sd -B _prism-tv._tcp local. 2>&1").stdout.decode(errors='replace')
    shown = re.search(r'\bAdd\b.*_prism-tv\._tcp', browsed)
    check(f'{when}: the server shows on the network for TVs (Bonjour)', shown)
    if not shown:     # What the front door asked for, and whether macOS's Local Network privacy refused it.
        print(vm("pgrep -lf 'dns-sd -R'; log show --last 30m --style compact --predicate "
                 "'process == \"mDNSResponder\" AND eventMessage CONTAINS[c] \"policy\"' 2>/dev/null | tail -n 15",
                 check=False), flush=True)
    status, hello = tv(address, 'GET', '/hello')
    data = hello.get('data') or {}
    check(f'{when}: a TV on the network gets /hello, with the server’s name but not its owner',
          status == 200 and data.get('name') == 'Media Server' and 'owner' not in data)
    status, asked = tv(address, 'POST', '/join', {'name': 'Living Room', 'model': 'OLED65C3PUA', 'kind': 'lgtv'})
    asking = asked.get('data') or {}
    check(f'{when}: an LG TV asks to connect and gets a number to match',
          status == 200 and re.fullmatch(r'\d{4}', str(asking.get('number', ''))) is not None)
    allowed = helper({'action': 'allow', 'id': asking.get('id', '')})
    # The front door hands the key out once, in the reply that says allowed, and then forgets the request.
    answer = {}
    until(lambda: answer.update(tv(address, 'GET', f"/join/{asking.get('id')}")[1].get('data') or {})
          or answer.get('state') == 'allowed', 30)
    key = answer.get('key') if answer.get('state') == 'allowed' else None
    check(f'{when}: allowed on the server, it gets its key', isinstance(allowed, dict) and allowed.get('ok') and bool(key))
    status, info = tv(address, 'POST', '/call', {'action': 'serverInfo'}, key=key)
    check(f'{when}: and its key works on the home network',
          status == 200 and ((info.get('data') or {}).get('name') == 'Media Server'))


def fresh(config_path=None):
    """A Mac as it comes, from Prism's one-line installer to a server TVs on its network reach (see the module's
    notes)."""
    sums = Path(f'{DMG}.sha256')
    if MACOS != '27' or not DMG.is_file() or not sums.is_file():
        raise SystemExit('fresh runs with MACOS=27, after ./release.sh or ./release.sh --test.')
    notarized = subprocess.run(['spctl', '--assess', '--type', 'open', '--context', 'context:primary-signature', DMG],
                               capture_output=True).returncode == 0
    config = Path(config_path).read_text() if config_path else ''
    name, label = 'media-manager-fresh', 'on a new Mac'
    releases = None
    try:
        clean(name, VANILLA)
        # And without Rosetta, so an Intel program anything brings along can't run, as Bazarr's unrar couldn't.
        check(f'{label}: it comes without Apple’s command line tools, Homebrew or Rosetta', vm(
            'xcode-select -p >/dev/null 2>&1 && echo tools; test -e /opt/homebrew && echo homebrew; '
            'arch -x86_64 /usr/bin/true 2>/dev/null && echo rosetta; true', check=False).strip() == '')
        vm('sudo pmset -c sleep 10')     # Asleep ten minutes after its display, as a Mac mini comes.
        # The image has Gatekeeper's checks off, unlike a Mac as it comes, and they can't be put back as a Mac has them:
        # turned on with spctl, they refuse notarized apps a Mac accepts, Homebrew's Jellyfin among them. install.sh
        # asks for a notarized copy whatever they're set to, and Homebrew's apps still wait at their downloaded-app
        # prompt with them off.
        check(f'{label}: Gatekeeper is', vm('spctl --status 2>&1', check=False).strip() + ', as the image has it')
        # Tailscale from the App Store, signed in: the stand-in at the app's own command line, so nothing joins a
        # tailnet and Homebrew's place stays as it comes.
        vm(f"mkdir -p '{Path(TAILSCALE_APP).parent}' && cat > '{TAILSCALE_APP}' && chmod 755 '{TAILSCALE_APP}'",
           input=(ROOT / 'tests/fixture/tailscale').read_text())
        no_password_dialog(current)
        before = snapshot(label)     # The Mac before Prism, for the uninstalls at the end.
        release = {'Prism.dmg': DMG.read_bytes(), 'Prism.dmg.sha256': sums.read_bytes()}
        releases = Releases({'release': release, 'tampered': {**release, 'Prism.dmg.sha256': b'0' * 64 + b'  Prism.dmg\n'},
                             'install': {'install.sh': (ROOT / 'install.sh').read_bytes()},
                             'uninstall': {'uninstall.sh': (ROOT / 'uninstall.sh').read_bytes(),
                                           'server/uninstall-root.sh': (ROOT / 'server/uninstall-root.sh').read_bytes()}})
        line = f'curl -fsSL {releases.url}/install/install.sh | PRISM_RELEASE={releases.url}/{{}} {{}}sh'
        if notarized:
            # As a browser saves it: marked as downloaded, which Gatekeeper checks when it's opened.
            vm(f'curl -fsSL -o ~/Prism.dmg {releases.url}/release/Prism.dmg && '
               'xattr -w com.apple.quarantine "0083;$(printf %x $(date +%s));Safari;$(uuidgen)" ~/Prism.dmg')
            said = vm('spctl --assess -vv --type open --context context:primary-signature ~/Prism.dmg 2>&1; '
                      'hdiutil attach -quiet -nobrowse -readonly -mountpoint /tmp/prism-dmg ~/Prism.dmg && '
                      'spctl --assess -vv --type execute /tmp/prism-dmg/Prism.app 2>&1; '
                      # Its ticket, where stapler puts it in an app. stapler itself is one of the command line
                      # tools' stand-ins, which on a new Mac asks to install them.
                      'test -s /tmp/prism-dmg/Prism.app/Contents/CodeResources && echo ticket stapled; '
                      'hdiutil detach -quiet /tmp/prism-dmg', check=False)
            check(f'{label}: Gatekeeper opens Prism.dmg and Prism.app as downloaded, notarized and stapled',
                  said.count('source=Notarized Developer ID') == 2 and 'ticket stapled' in said)
        else:
            check(f'{label}: Gatekeeper, as downloaded, is', 'not checked: a test copy, not notarized')
            terminal = Terminal(line.format('release', ''))
            status = terminal.finish(600)
            check(f'{label}: install.sh refuses a copy Apple hasn’t notarized, and installs nothing',
                  status not in (0, None) and 'hasn’t notarized' in terminal.text().replace("'", '’')
                  and vm('test -e /Applications/Prism.app && echo there', check=False).strip() == '')
        allow = '' if notarized else 'PRISM_NOT_NOTARIZED=1 '
        terminal = Terminal(line.format('tampered', allow))
        status = terminal.finish(600)
        check(f'{label}: install.sh refuses a download that doesn’t match its SHA-256, and installs nothing',
              status not in (0, None) and 'SHA-256' in terminal.text()
              and vm('test -e /Applications/Prism.app && echo there', check=False).strip() == '')
        terminal = Terminal(line.format('release', allow))
        status = terminal.finish(900)
        (ROOT / 'results').mkdir(exist_ok=True)
        (ROOT / 'results/fresh-install.txt').write_text(terminal.text())
        signed = vm('codesign --verify --strict --deep /Applications/Prism.app && codesign -dv /Applications/Prism.app 2>&1',
                    check=False)
        check(f'{label}: the one line installs Prism in Applications, signed, with the hardened runtime',
              status == 0 and re.search(r'flags=\S*\(runtime\)', signed) is not None)
        check(f'{label}: and opens it', until(lambda: vm('pgrep -xq MediaManager && echo open', check=False).strip() == 'open', 60))
        vm('pkill -x MediaManager; sleep 2', check=False)     # Opened again below, with the test's click word.
        found = from_the_app(label, config, 'setup-on-a-new-mac', tvs=True, order=FRESH_ORDER,
                             root=['Apple’s command line tools', 'Homebrew', 'keeping this Mac awake',
                                   *['the VPN'] * bool(config)])
        final = {e.get('step'): e.get('state') for e in found}
        check(f'{label}: setup installs Apple’s command line tools and Homebrew',
              final.get('clt') == 'done' and final.get('homebrew') == 'done'
              and vm('test -x /opt/homebrew/bin/brew && xcode-select -p', check=False).strip() == '/Library/Developer/CommandLineTools')
        check(f'{label}: and keeps the Mac awake while it’s plugged in', vm(AC_SLEEP, check=False).strip() == '0')
        # Homebrew marks Jellyfin's app as downloaded, and macOS holds its first start at a prompt nobody sees.
        assessed = vm(f"grep -A 3 -F 'spctl --assess' {SETUP_LOG}", check=False)
        check(f'{label}: setup takes Homebrew’s downloaded mark off Jellyfin, once Gatekeeper accepts it',
              'accepted' in assessed and 'Notarized Developer ID' in assessed
              and vm('find /Applications/Jellyfin.app -xattrname com.apple.quarantine -print -quit', check=False).strip() == '')
        # Audiobookshelf takes only ffmpeg 5.1 and otherwise downloads an Intel-only one, which can't run here.
        books = vm(f'grep -h -e BinaryManager -e extension {HOME}/Library/Logs/media-server/audiobookshelf.log | tail -n 20',
                   check=False)
        check(f'{label}: Audiobookshelf runs on Homebrew’s ffmpeg, with its nunicode library loaded',
              'Skipping check for binaries' in books and 'Successfully loaded extension' in books
              and 'Installing binaries' not in books)
        address = subprocess.run(['tart', 'ip', name], capture_output=True, text=True).stdout.strip()
        tv_checks(label, address)
        vm('sudo shutdown -r now', check=False, timeout=30, retry=False)
        time.sleep(30)
        if not until(lambda: vm('true', timeout=20) == '', 300):
            raise SystemExit('The VM did not come back after its restart.')
        until(lambda: all(row.get('running') for row in helper({'action': 'services'})['data']['services'])
              and helper({'action': 'requests'}).get('ok') is True, 300)
        server_checks(f'{label}, after a restart')
        address = subprocess.run(['tart', 'ip', name], capture_output=True, text=True).stdout.strip()
        status, hello = tv(address, 'GET', '/hello')
        check(f'{label}, after a restart: TVs on the network reach it again',
              status == 200 and (hello.get('data') or {}).get('name') == 'Media Server')
        check(f'{label}, after a restart: still awake on power', vm(AC_SLEEP, check=False).strip() == '0')

        # Uninstall Prism… pressed in Prism's settings, keeping the media. The root step's password is the system's,
        # which no_password_dialog() lets through.
        vm('pkill -x MediaManager; sleep 2', check=False)
        vm("open -n /Applications/Prism.app --env 'MEDIA_MANAGER_STATE=window:settings uninstall:yes'")
        # Its progress file, as the app and the uninstall write it, kept as it last was: it goes with Prism's folder.
        progress = ['']

        def uninstalled():
            read = vm('cat "$(getconf DARWIN_USER_TEMP_DIR)"prism-uninstall-*/progress 2>/dev/null', check=False)
            progress[0] = read or progress[0]
            return vm('ls -d /Applications/Prism.app ~/media-server 2>/dev/null; pgrep -x MediaManager; true',
                      check=False).strip() == ''
        gone = until(uninstalled, 1800)
        (ROOT / 'results/uninstall-from-the-app-progress.txt').write_text(progress[0])
        check(f'{label}: Uninstall Prism…, in Prism’s settings, runs to the end and Prism quits', gone)
        uninstall_checks(f'{label}, uninstalled from the app', before, media=True)
        # What it left, in an alert, closed as a person reads it and clicks OK.
        vm('pkill -x osascript', check=False)

        # Prism and its server again, from nothing: its password step asks for the same as the first time, as the
        # uninstall put each back.
        terminal = Terminal(line.format('release', allow))
        check(f'{label}, after the uninstall: the one line installs Prism again', terminal.finish(900) == 0)
        vm('pkill -x MediaManager; sleep 2', check=False)
        from_the_app(f'{label}, again', config, 'setup-again-after-the-uninstall', tvs=True, order=FRESH_ORDER,
                     root=['Apple’s command line tools', 'Homebrew', 'keeping this Mac awake', *['the VPN'] * bool(config)])

        # Then the one line in Terminal, which asks, as a person answers: yes, and yes to deleting the media.
        terminal = Terminal(f'curl -fsSL {releases.url}/uninstall/uninstall.sh | PRISM_SOURCE={releases.url}/uninstall sh')
        asked = terminal.expect(r'Uninstall Prism\? \[y/N\]', 900)
        if asked:
            terminal.answer('uninstall', 'y')
        media = asked and terminal.expect(r'Also delete your media.*\[y/N\]', 120)
        if media:
            terminal.answer('media', 'y')
        status = terminal.finish(1800)
        (ROOT / 'results/fresh-uninstall.txt').write_text(terminal.text())
        check(f'{label}: the uninstall’s one line says what goes and what stays, asks, and asks about the media apart',
              bool(media) and 'This removes from this Mac:' in terminal.text() and 'These stay:' in terminal.text())
        check(f'{label}: and runs to the end, with nothing but its own words',
              status == 0 and 'Prism is uninstalled.' in terminal.text() and 'Warning' not in terminal.text())
        uninstall_checks(f'{label}, uninstalled in Terminal', before, media=False)
    finally:
        if releases:
            releases.close()
        finish(name, ROOT / 'results/vm-fresh.json')


def tailscale():
    """The real Tailscale, as far as it goes without adding a device: setup installs Homebrew's tailscaled as a root
    service and shows the sign-in link, and the test stops setup there. Nothing signs in."""
    name = 'media-manager-tailscale'
    try:
        clean(name)
        serve_checkout()
        terminal = Terminal(ONE_LINE)
        for step, question, text in QUESTIONS:
            if not terminal.expect(question, 900):
                raise SystemExit(f'Setup did not ask for the {step}.')
            terminal.answer(step, text)
        check('setup shows Tailscale’s sign-in link', bool(terminal.expect(r'https://login\.tailscale\.com/\S+', 1800)))
        terminal.stop()
        # Homebrew names the plist by its own label, sh.brew.tailscale today and homebrew.mxcl.tailscale before.
        daemon = vm('ls /Library/LaunchDaemons | grep tailscale; ps -axo user=,comm= | grep tailscaled; '
                    'tailscale debug prefs', check=False)
        root = (re.search(r'^\S+\.tailscale\.plist$', daemon, re.M) is not None
                and re.search(r'^root .*/tailscaled$', daemon, re.M) is not None)
        check('tailscaled runs as a root service, from a LaunchDaemon', root)
        check('with admin its operator, so the sign-in runs as admin', '"OperatorUser": "admin"' in daemon)
        if not root:
            print(daemon, flush=True)
    finally:
        finish(name, ROOT / 'results/vm-tailscale.json')


# docker

UBUNTU = 'ghcr.io/cirruslabs/ubuntu:latest'
CONTAINERS = ['audiobookshelf', 'bazarr', 'jellyfin', 'media-manager', 'prowlarr', 'radarr', 'seerr', 'sonarr']
DOWNLOADING = ['gluetun', 'port-sync', 'qbittorrent']     # With a VPN config.
# Where something may listen on an address other than the loopback: Jellyfin and Audiobookshelf, which phones stream
# from at the server's tailnet address, as on a Mac, and Ubuntu's own ssh.
OPEN = {'8096', '13378', '22'}


def ubuntu(name):
    """A copy of Ubuntu 24.04's image as it comes, with 8 GB and 4 cores, and Docker from Ubuntu's own archive, as a
    person installs it first, with its user in the docker group (after a restart, as after logging in again)."""
    global current
    subprocess.run(['tart', 'clone', UBUNTU, name], check=True)
    subprocess.run(['tart', 'set', name, '--disk-size', '60', '--memory', '8192', '--cpu', '4'], check=True)
    boot(name)
    current = name
    vm('sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker.io tcpdump '
       '>/dev/null && sudo usermod -aG docker admin', timeout=1800)
    restart()


def restart():
    """The VM restarted, its disk written first, and answering again."""
    vm('sync && (sleep 1; sudo shutdown -r now) >/dev/null 2>&1 &', check=False, timeout=30, retry=False)
    time.sleep(20)
    if not until(lambda: vm('systemctl is-system-running --wait >/dev/null; true', timeout=120) == '', 600):
        raise SystemExit(f'{current} did not come back within 10 minutes of a restart.')


# docker compose as setup runs it, from the server's image, which the front door's container runs.
COMPOSE = ('docker run --rm --network none --user "$(id -u):$(id -g)" --group-add "$(stat -c %g /var/run/docker.sock)" '
           '-v /var/run/docker.sock:/var/run/docker.sock -v "$HOME/media-server:$HOME/media-server" -w "$HOME/media-server" '
           '-e "HOME=$HOME/media-server/state" "$(docker inspect -f "{{.Config.Image}}" media-manager)" docker compose')


def containers():
    """Each container's name, state, when it was made and its user, as docker inspect gives them."""
    shown = vm("docker inspect -f '{{.Name}} {{.State.Status}} {{.Created}}' $(docker ps -aq)", check=False)
    return {line.split()[0].lstrip('/'): line.split()[1:] for line in shown.strip().splitlines()}


def open_listeners():
    """Each address and port something listens on that isn't the loopback."""
    shown = vm('ss -ltnH', check=False).split('\n')
    found = [line.split()[3] for line in shown if len(line.split()) > 3]
    return sorted(a for a in found if not a.startswith(('127.', '[::1]:', '[::ffff:127.')))


# Calls to qBittorrent's Web UI from wherever this runs (the host, or the server's container in the host's network):
# without a login, under another name, and with the login, and whether the refused change stuck.
# The password comes on stdin. Prints each status code, never the password or a cookie.
REFUSALS = r"""
import http.cookiejar, json, sys, urllib.error, urllib.parse, urllib.request
password = sys.stdin.read().strip()
def call(path, data=None, host=None, opener=None):
    request = urllib.request.Request('http://127.0.0.1:8080/api/v2/' + path,
                                     data=urllib.parse.urlencode(data).encode() if data is not None else None)
    if host:
        request.add_header('Host', host)
    try:
        with (opener or urllib.request.build_opener()).open(request, timeout=10) as reply:
            return reply.status, reply.read().decode()
    except urllib.error.HTTPError as error:
        return error.code, ''
signed = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
codes = {'login': call('auth/login', {'username': 'admin', 'password': password}, opener=signed)[0]}
before = json.loads(call('app/preferences', opener=signed)[1])
change = {'json': json.dumps({'dht': not before['dht'], 'listen_port': 1})}
codes.update({'version': call('app/version')[0], 'setPreferences': call('app/setPreferences', change)[0],
              'version, another name': call('app/version', host='other.example')[0],
              'setPreferences, another name': call('app/setPreferences', change, host='other.example')[0],
              'version, logged in': call('app/version', opener=signed)[0],
              'version, logged in, another name': call('app/version', host='other.example', opener=signed)[0]})
after = json.loads(call('app/preferences', opener=signed)[1])
codes['unchanged'] = all(after[key] == before[key] for key in ('dht', 'listen_port'))
print(json.dumps(codes))
"""
REFUSED = {'version': 403, 'setPreferences': 403, 'version, another name': 401, 'setPreferences, another name': 401,
           'version, logged in': 200, 'version, logged in, another name': 401, 'unchanged': True}
INSIDE = "docker exec qbittorrent curl -s -o /dev/null -w '%{http_code}'"     # In Gluetun's network, past the bypass.
GLUETUN_API = 'docker exec gluetun wget -q -O- -T 4 http://127.0.0.1:8000/v1/'


def qbit_inside(path):
    reply = vm(f'docker exec qbittorrent curl -fsS --max-time 5 http://127.0.0.1:8080/api/v2/{path}', check=False)
    try:
        return json.loads(reply)
    except ValueError:
        return None


def network(container):
    """The container's network namespace, as the kernel names it."""
    return vm(f'docker exec {container} readlink /proc/1/ns/net', check=False).strip()


def same_network():
    """Whether qBittorrent is in Gluetun's network namespace now, not one Gluetun had before it restarted."""
    return network('gluetun').startswith('net:') and network('gluetun') == network('qbittorrent')


def on_forwarded_port():
    """Gluetun healthy, qBittorrent in its network, bound to tun0 and listening on the port it forwards, with DHT on
    (port-sync turns it off and on after a port change)."""
    try:
        port = json.loads(vm(f'{GLUETUN_API}portforward', check=False))['port']
    except (ValueError, KeyError):
        return False
    preferences = qbit_inside('app/preferences') or {}
    return (vm("docker inspect -f '{{.State.Health.Status}}' gluetun", check=False).strip() == 'healthy' and port > 0
            and preferences.get('listen_port') == port and preferences.get('current_network_interface') == 'tun0'
            and preferences.get('dht') is True and same_network())


def downloaded():
    """What the test's torrent has downloaded, in bytes."""
    found = [t for t in qbit_inside('torrents/info?category=radarr') or [] if t['name'].startswith('debian-')]
    return found[0]['downloaded'] if found else -1


def vpn_change(seconds):
    """The helper's VPN change once it's no longer running, or the last one seen."""
    seen = {}
    until(lambda: seen.update(helper_data({'action': 'vpn'}).get('change') or {}) or seen.get('state') in ('done', 'failed'),
          seconds)
    return seen


def key_kept(key):
    """Whether the WireGuard private key is only in its own file: in nothing setup showed or logged, no other file of
    the server's, no container's log, and nothing `docker inspect` shows. Counts only."""
    shown = [path.read_text(errors='replace') for path in (ROOT / 'results').glob('setup-docker*.txt')]
    found = vm('umask 077 && cat > /tmp/key && sudo grep -rlFf /tmp/key ~/media-server ~/Media /tmp --exclude=key; '
               'for c in $(docker ps -aq); do docker logs "$c" 2>&1; docker inspect "$c"; done | grep -cFf /tmp/key; '
               'rm -f /tmp/key', input=key + '\n', check=False).split()
    return not any(key in text for text in shown) and found == [f'{HOME}/media-server/wireguard_private_key', '0']


def bridge():
    """The Docker network Gluetun's container is on, by the name its bridge has on the host."""
    return 'br-' + vm("docker network inspect media-server_default -f '{{.Id}}'").strip()[:12]


def start_captures():
    """tcpdump on Gluetun's bridge, which carries everything its network sends and nothing else, and on the VM's own
    interface, where that traffic leaves beside the host's own."""
    outside = vm("ip route get 192.0.2.1 | awk '{for (i = 1; i < NF; i++) if ($i == \"dev\") print $(i + 1)}'").strip()
    vm(f"sudo sh -c 'nohup tcpdump -n -i {bridge()} -U -w /tmp/bridge.pcap >/dev/null 2>&1 & "
       f"nohup tcpdump -n -i {outside} -U -w /tmp/outside.pcap >/dev/null 2>&1 &'; sleep 2")
    return outside


def capture_report(outside):
    """What Gluetun's network sent during the captures, beyond WireGuard to one of Proton's servers in Gluetun's list,
    qBittorrent's Web UI as Docker publishes it (with the bridge's gateway) and what never leaves the bridge (ARP, IPv6
    link-local multicast). ICMP errors to
    a Proton server are allowed too: WireGuard packets still arriving for the tunnel as it was before the restart, at a
    port nothing listens on now. Then what the computer sent from its own interface, by protocol, port and whether it
    went to Proton, the router or elsewhere: there Gluetun's traffic leaves under the computer's own address, beside
    the computer's own. Lines and counts only; no address is kept."""
    vm('sudo pkill tcpdump; sleep 1', check=False)
    servers = json.loads(vm('docker run --rm $(docker inspect -f "{{.Config.Image}}" gluetun) format-servers -protonvpn '
                            '-format json', timeout=300))
    proton = {ip for server in servers for ip in server.get('ips', [])}
    gateway = vm("docker network inspect media-server_default -f '{{(index .IPAM.Config 0).Gateway}}'").strip()
    sent = vm(f"sudo tcpdump -nn -r /tmp/bridge.pcap 'not (tcp port 8080 and host {gateway}) and not arp and "
              f"not (ip6 dst net ff02::/16)' 2>/dev/null", check=False).strip().splitlines()
    others, tunnel, errors = [], set(), 0
    for line in sent:
        found = re.search(r' IP (\d+\.\d+\.\d+\.\d+)(?:\.(\d+))? > (\d+\.\d+\.\d+\.\d+)(?:\.(\d+))?: (.*)', line)
        if found and found[4] == '51820':
            tunnel.add(found[3] in proton)
        elif found and found[2] == '51820':
            tunnel.add(found[1] in proton)
        elif found and found[5].startswith('ICMP') and 'unreachable' in found[5] and proton & {found[1], found[3]}:
            errors += 1
        else:
            others.append(re.sub(r'\d+\.\d+\.\d+\.\d+', '<ip>', line))
    own = vm(f"ip -4 -o addr show dev {outside} | awk '{{print $4}}' | cut -d/ -f1").strip()
    router = vm("ip route show default | awk '{print $3; exit}'").strip()
    left = collections.Counter()
    for kind in ('udp', 'tcp', 'icmp'):
        for line in vm(f"sudo tcpdump -nn -r /tmp/outside.pcap 'src host {own} and {kind}' 2>/dev/null",
                       check=False).splitlines():
            found = re.search(r' > (\d+\.\d+\.\d+\.\d+)(?:\.(\d+))?:', line)
            if found:
                to = 'Proton' if found[1] in proton else 'the router' if found[1] == router else 'elsewhere'
                left[f'{kind} {found[2] or ""} to {to}'.replace('  ', ' ')] += 1
    vm('sudo rm -f /tmp/bridge.pcap /tmp/outside.pcap', check=False)
    return others, tunnel, errors, left


def docker_add(url, secret):
    """Debian's netinst, as Radarr hands qBittorrent a download: the .torrent fetched first, given with the password
    from the host, under Radarr's category, slowed so it's still downloading through what follows."""
    vm(f'umask 077 && cat > /tmp/pw && curl -fsSL --retry 5 --retry-all-errors -o /tmp/add.torrent {url} && '
       'curl -fsS -c /tmp/jar --data-urlencode username=admin --data-urlencode password@/tmp/pw '
       f'{QBITTORRENT}/api/v2/auth/login >/dev/null && curl -fsS -b /tmp/jar -F torrents=@/tmp/add.torrent -F category=radarr '
       f'-F dlLimit=300000 {QBITTORRENT}/api/v2/torrents/add; rm -f /tmp/pw /tmp/jar', input=secret)


def docker_vpn_checks(secret, key):
    """Setup's downloads: the key kept in its own file; qBittorrent's Web UI refusing every call without its login
    from outside Gluetun's network, and answering inside it; Radarr, Sonarr and the helper working through it."""
    check('the key is only in its own file, nowhere setup showed or logged, no container’s log, nothing docker inspect '
          'shows', key_kept(key))
    check('the key’s file and gluetun.env are mode 600',
          mode('~/media-server/wireguard_private_key') == mode('~/media-server/gluetun.env') == '600')
    check('the VPN connects, and qBittorrent is in its network, on the forwarded port, bound to tun0',
          until(on_forwarded_port, 420))
    check('qBittorrent’s Web UI listens on 127.0.0.1 only', all('127.0.0.1:8080' in line for line in listening(8080))
          and bool(listening(8080)))
    for where, command in (('from the host', f'{PYTHON} -I -c {shlex.quote(REFUSALS)}'),
                           ('from the server’s container', f'docker exec -i media-manager python3 -I -c {shlex.quote(REFUSALS)}')):
        reply = vm(command, input=secret, check=False)
        codes = json.loads(reply) if reply.strip()[:1] == '{' else {}
        check(f'{where}: without the login, qBittorrent refuses app/version and setPreferences (403), and under another '
              'name (401); with it, it answers (200), and the refused change didn’t stick',
              {k: v for k, v in codes.items() if k != 'login'} == REFUSED and codes.get('login') in (200, 204))
        if {k: v for k, v in codes.items() if k != 'login'} != REFUSED:
            print(f'      {codes or reply.strip()[-300:]}')
    inside = {host: vm(f"{INSIDE} {f'-H {host!r}' if host else ''} http://127.0.0.1:8080/api/v2/app/version",
                       check=False).strip() for host in ('', 'Host: other.example')}
    check('in Gluetun’s network, past the bypass, it answers without a login, and refuses another name',
          inside == {'': '200', 'Host: other.example': '401'})
    settings = json.loads(vm(f'cat {SETUP_STATE}/settings.json'))
    for app, port in (('radarr', 7878), ('sonarr', 8989)):
        tested = vm(f"curl -fsS -X POST -H 'X-Api-Key: {settings[app]['key']}' "
                    f'http://127.0.0.1:{port}/api/v3/downloadclient/testall', check=False)
        check(f'{app.title()} reaches qBittorrent with the password',
              tested.strip()[:1] == '[' and [r.get('isValid') for r in json.loads(tested)] == [True])
    vpn = helper_data({'action': 'vpn'})
    check('the helper says the VPN is up, qBittorrent inside it on its port, with its place and countries',
          vpn.get('healthy') is True and vpn.get('protected') is True and vpn.get('port', 0) > 0
          and vpn.get('portMatches') is True and bool(vpn.get('location')) and len(vpn.get('countries', [])) > 1
          and vpn.get('country') in vpn.get('countries', []))
    gluetun_ip = json.loads(vm(f'{GLUETUN_API}publicip/ip', check=False) or '{}').get('public_ip')
    own = vm('curl -s -m 10 https://ipinfo.io/ip', check=False).strip()
    through = vm('docker exec qbittorrent curl -s -m 10 https://ipinfo.io/ip', check=False).strip()
    check('qBittorrent’s network reaches the internet at the VPN’s address, not the computer’s own',
          bool(through) and through == gluetun_ip and through != own)
    return vpn


def stopped_partway():
    """A new install killed once its keys are made, at the first step it shows after that ("Starting the services"),
    before any service starts with them or Bazarr is set up, then run again: every service takes the key settings.json
    holds. Nothing is shown between saving the keys and writing Bazarr's settings, so that is as early as it can be."""
    vm(f'{COMPOSE} down --remove-orphans >/dev/null 2>&1; rm -rf ~/media-server', timeout=600)
    serve_checkout()     # The restart before stopped the server that serves it.
    terminal = Terminal(ONE_LINE)
    asked = True
    for step, question, text in QUESTIONS:
        asked = asked and bool(terminal.expect(question, 900))
        if asked:
            terminal.answer(step, text)
    stopped = asked and bool(terminal.expect(r'Starting the services', 900))
    terminal.stop()
    (ROOT / 'results/setup-docker-stopped.txt').write_text(terminal.text())
    vm('pkill -KILL -f server/setup.py; pkill -KILL -f "docker compose"; sleep 2', check=False)
    check('a new install stopped as its services start', stopped)
    status, shown = run_setup('docker-after-stop', QUESTIONS)
    check('and run again, it finishes', status == 0)
    settings = json.loads(vm(f'cat {SETUP_STATE}/settings.json'))
    answers = {app: vm(f"curl -s -o /dev/null -w '%{{http_code}}' -H 'X-Api-Key: {settings[app]['key']}' "
                       f'http://127.0.0.1:{port}/api/{version}/system/status', check=False).strip()
               for app, port, version in (('radarr', 7878, 'v3'), ('sonarr', 8989, 'v3'), ('prowlarr', 9696, 'v1'))}
    answers['bazarr'] = vm(f"curl -s -o /dev/null -w '%{{http_code}}' -H 'X-API-KEY: {settings['bazarr']['key']}' "
                           'http://127.0.0.1:6767/api/system/status', check=False).strip()
    keys = vm(f'{PYTHON} -I -c {shlex.quote(KEYS)}', check=False)
    check('and Radarr, Sonarr, Prowlarr and Bazarr each take settings.json’s key, which Bazarr holds for Radarr and Sonarr',
          set(answers.values()) == {'200'} and keys.count('matches') == 2)
    if set(answers.values()) != {'200'} or keys.count('matches') != 2:
        print(f'      {answers} {keys.strip()}')
    bazarr_checks('after a stopped install')


def docker_ce(expected):
    """Docker's own packages from its apt repository, as Docker's install page has a newcomer install them (docker-ce
    with its buildx and compose plugins), in place of Ubuntu's docker.io, whose data they keep: every container comes
    back, and setup again, with the server's image to build, builds it with buildx, says nothing about buildx and
    finishes. Removing docker.io stops its docker.socket, and docker-ce's install leaves dockerd without it ("no sockets
    found via socket activation"), so the test starts both again."""
    vm('sudo DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq docker.io docker-compose-v2 containerd runc '
       '>/dev/null && '
       'sudo install -m 755 -d /etc/apt/keyrings && '
       'sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc && '
       'echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] '
       'https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" | '
       'sudo tee /etc/apt/sources.list.d/docker.list >/dev/null && sudo apt-get update -qq && '
       'sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker-ce docker-ce-cli containerd.io '
       'docker-buildx-plugin docker-compose-plugin >/dev/null && sudo systemctl daemon-reload && '
       'sudo systemctl enable docker.socket && sudo systemctl restart docker.socket docker || '
       '{ systemctl status docker.socket --no-pager >&2; sudo journalctl -u docker -n 20 --no-pager >&2; exit 1; }',
       timeout=1800)
    check('with Docker’s own packages in place of docker.io, every container runs again',
          until(lambda: sorted(n for n, (state, _) in containers().items() if state == 'running') == expected, 300))
    image = vm('docker inspect -f "{{.Config.Image}}" media-manager').strip()
    vm(f'docker rmi -f {image} >/dev/null')
    status, shown = run_setup('docker-ce', QUESTIONS)
    check('and setup again finishes, building the server’s image with buildx and saying nothing about it',
          status == 0 and "Docker's buildx isn't installed" not in shown
          and vm(f'docker image inspect {image} >/dev/null 2>&1 && echo built', check=False).strip() == 'built')
    server_checks('with Docker’s own packages')


def real_tailscale():
    """Tailscale's own packages in place of the stand-in, never signed in: setup stops with its sign-in sentence, and
    the server's container reaches tailscaled with the host's CLI, through a restart of tailscaled and of the
    computer. No tailnet: who is asking (whois) stays the stand-in's."""
    vm('sudo rm -f /usr/local/bin/tailscale /usr/local/bin/tailscale-serve.txt && '
       'curl -fsSL https://tailscale.com/install.sh | sh >/tmp/tailscale-install.log 2>&1', timeout=900)
    status, shown = run_setup('docker-tailscale', QUESTIONS)
    check('with Tailscale installed but not signed in, setup stops and says how to sign in',
          status != 0 and 'Sign in with `sudo tailscale up --operator=admin`' in shown)
    vm("sed -i \"s|^TAILSCALE=.*|TAILSCALE='/usr/bin/tailscale'|\" ~/media-server/.env && cd ~/media-server && "
       f'{COMPOSE} up --detach media-manager >/dev/null 2>&1')

    def state():
        reply = vm('docker exec media-manager tailscale status --json', check=False)
        return json.loads(reply).get('BackendState') if reply.strip()[:1] == '{' else reply.strip()[-100:]
    check('the server’s container reaches tailscaled with the host’s CLI, and hears it isn’t signed in',
          state() == 'NeedsLogin')
    vm('sudo systemctl restart tailscaled; sleep 3')
    check('and still does after tailscaled restarts, which makes its folder in /run again', state() == 'NeedsLogin')
    restart()
    check('and after the computer restarts', until(lambda: state() == 'NeedsLogin', 300))


def port_sync_reconnects():
    """Gluetun without a forwarded port, as when Proton's server refuses one: port-sync restarts it, no sooner than 2
    minutes after its healthcheck fails, and says so where the helper shows it."""
    removed = int(vm('date +%s && docker exec gluetun rm -f /tmp/gluetun/forwarded_port'))
    seen = {}

    def noted():
        change = helper_data({'action': 'vpn'}).get('change') or {}
        seen.setdefault(change.get('state'), change)
        return 'running' in seen and change.get('state') == 'done' and change.get('message') == 'Reconnected'
    check('without a forwarded port, port-sync restarts Gluetun after 2 minutes and says so where the helper shows it',
          until(noted, 600) and seen.get('running', {}).get('message') == 'Reconnecting, as the VPN had no forwarded port'
          and seen['running']['time'] - removed >= 120)
    if not noted():
        print(f'      {seen}')
    check('and qBittorrent is back in its network on the forwarded port', until(on_forwarded_port, 300))


def docker_downloading(vpn, secret):
    """A download going through qBittorrent; Reconnect through the helper, as the apps ask for it, which restarts
    Gluetun and leaves qBittorrent in its old network until port-sync restarts it, with tcpdump watching what leaves;
    then a country change, and port-sync's own reconnect. Returns the country chosen."""
    docker_add(debian('arm64'), secret)
    check('a download through qBittorrent starts', until(lambda: downloaded() > 0, 300))
    check('and the helper lists it', any(row.get('name', '').startswith('debian-') for row in
                                         helper_data({'action': 'downloads'}).get('downloads', [])))
    # Reconnect, as the apps ask for it: docker restart gluetun, which leaves qBittorrent in its old network.
    old = network('qbittorrent')
    outside = start_captures()
    helper({'action': 'reconnect'})
    change = vpn_change(420)
    check('Reconnect through the helper finishes', change.get('state') == 'done')
    if change.get('state') != 'done':
        print(f'      {change}')
    check('and port-sync restarted qBittorrent into Gluetun’s new network, on the forwarded port',
          until(lambda: network('qbittorrent') != old and on_forwarded_port(), 300))
    got = downloaded()
    check('and the download goes on', until(lambda: downloaded() > got, 300))
    others, tunnel, errors, left = capture_report(outside)
    check('meanwhile Gluetun’s network sent nothing but WireGuard and its published Web UI', not others)
    for line in others[:10]:
        print(f'      {line}')
    check('and all of its WireGuard went to Proton’s servers', tunnel == {True})
    passed['ICMP errors to a Proton server after the restart, counted is'] = str(errors)
    print('      what the computer sent from its own interface meanwhile, packets:')
    for kind, count in left.most_common():
        print(f'        {count:6} {kind}')
    # A country change, as the apps ask for it: gluetun.env changed and the three made again.
    country = next((c for c in ('Canada', 'Switzerland', 'Netherlands') if c in vpn['countries'] and c != vpn['country']),
                   next(c for c in vpn['countries'] if c != vpn['country']))
    helper({'action': 'setCountry', 'country': country})
    change = vpn_change(900)
    check(f'a country change through the helper finishes ({country})',
          change.get('state') == 'done' and helper_data({'action': 'vpn'}).get('country') == country)
    if change.get('state') != 'done':
        print(f'      {change}')
    check('and qBittorrent is in the new network on its forwarded port', until(on_forwarded_port, 300))
    port_sync_reconnects()
    return country


def docker_test(config_path=None):
    """Setup on a clean Ubuntu 24.04 with Docker from Ubuntu's archive, from the one line to the first phone's pairing
    code, with the stand-in Tailscale; with a config, its downloads, Reconnect with a download going and a country
    change through the helper; then again, which must change nothing; then a restart, after which everything answers
    again without anyone logging in. Then a new install stopped partway and run again, Docker's own packages in place of
    Ubuntu's, and Tailscale's own packages."""
    name = 'media-manager-docker'
    config = Path(config_path).read_text() if config_path else ''
    key = re.search(r'^\s*PrivateKey\s*=\s*(\S+)', config, re.M)[1] if config else ''
    expected = sorted(CONTAINERS + (DOWNLOADING if config else []))
    try:
        ubuntu(name)
        # Tailscale's packages put its CLI in /usr/bin and make /var/run/tailscale; the stand-in keeps serve's
        # entries in a file beside it.
        vm('sudo install -m 755 /dev/stdin /usr/local/bin/tailscale && sudo install -m 666 /dev/null '
           '/usr/local/bin/tailscale-serve.txt && sudo mkdir -p /var/run/tailscale',
           input=(ROOT / 'tests/fixture/tailscale').read_text())
        serve_checkout()
        if config:
            vm('umask 077 && cat > /tmp/wg.conf', input=config)
        start = time.time()
        status, shown = run_setup('docker', with_config('/tmp/wg.conf') if config else QUESTIONS)
        vm('rm -f /tmp/wg.conf')
        passed['setup took, minutes, is'] = str(round((time.time() - start) / 60))
        check('setup finished', status == 0)
        check('setup showed the pairing code', 'Pairing code:' in shown)
        check('and a config to get only without one', ('Get a WireGuard config' in shown) == (not config))
        check('setup.sh said buildx isn’t installed, as Ubuntu’s docker.io has none, and how to get it',
              "Docker's buildx isn't installed" in shown)
        found = re.search(r'with this password: (\S+)', shown)
        secret = found[1] if found else ''
        check('setup showed the password, the one in its file', bool(secret) and saved_password() == secret)
        logins = vm(f'{PYTHON} -I -c {shlex.quote(LOGINS)}', input=secret, check=False)
        check('the password signs in to each service’s web page, and a wrong one doesn’t',
              logins.strip()[:1] == '{' and all(all(v) for v in json.loads(logins).values()))
        if logins.strip()[:1] != '{' or not all(all(v) for v in json.loads(logins).values()):
            print(f'      {logins.strip()[-300:]}')
        # The password in a file of its own for both greps, as the first would use up stdin.
        check('setup logged no password, and no container did', bool(secret) and vm(
            'umask 077 && cat > /tmp/secret && grep -rlF -f /tmp/secret ~/media-server/logs; for c in $(docker ps -aq); '
            'do docker logs "$c" 2>&1; done | grep -cF -f /tmp/secret; rm -f /tmp/secret', input=f'{secret}\n',
            check=False).strip() == '0')
        found = containers()
        check('each service runs in its own container', sorted(found) == expected
              and all(state == 'running' for state, _ in found.values()))
        listeners = open_listeners()
        check('nothing listens beyond this computer but Jellyfin, Audiobookshelf and ssh',
              {a.rsplit(':', 1)[1] for a in listeners} <= OPEN and {'8096', '13378'} <= {a.rsplit(':', 1)[1] for a in listeners})
        print(f'      {listeners}')
        local = {port: listening(port) for port in (7878, 8989, 9696, 6767, 5055, 4171, 4172)}
        check('Radarr, Sonarr, Prowlarr, Bazarr, Seerr and the front door listen on 127.0.0.1',
              all(lines and all(f'127.0.0.1:{port}' in line for line in lines) for port, lines in local.items()))
        check('every file setup and the services made is this user’s', vm(
            'find ~/media-server ~/Media \\! -user admin -print -quit', check=False).strip() == '')
        check('the services’ settings folder is mode 700', mode('~/media-server/data') == '700')
        check('the computer has no compose of its own: setup ran the server image’s',
              vm('docker compose version >/dev/null 2>&1 && echo has || echo none', check=False).strip() == 'none'
              and vm('docker exec media-manager docker compose version', check=False).startswith('Docker Compose'))
        server_checks('after setup')
        folder_checks()
        book_checks('after setup')
        bazarr_checks('after setup')
        media_checks('after setup')

        if config:
            vpn = docker_vpn_checks(secret, key)
            country = docker_downloading(vpn, secret)

        # As a setup with a new tag finds it: no image by that tag, and in the stack folder a file only root can read,
        # which Docker's older builder, sending the whole folder, couldn't. The old image stays, so the build is cached.
        image = vm('docker inspect -f "{{.Config.Image}}" media-manager').strip()
        vm(f'docker tag {image} media-manager-server:before && docker rmi {image} >/dev/null && '
           'sudo install -m 600 -o root /dev/null ~/media-server/root-only')
        before = containers()
        status, shown = run_setup('docker-again', QUESTIONS)
        check('setup again finished, naming the password’s file without showing the password',
              status == 0 and secret not in shown and f'with the password in {HOME}/media-server/password' in shown)
        check('and built the missing image, past a file in the stack folder only root can read',
              vm(f'docker image inspect {image} >/dev/null 2>&1 && echo built', check=False).strip() == 'built')
        vm('sudo rm -f ~/media-server/root-only; docker rmi media-manager-server:before >/dev/null', check=False)
        again = sorted(n for n, (_, made) in containers().items() if before.get(n, [None, None])[1] != made)
        check('and made no container again', not again)
        if again:
            print(f'      made again: {again}')
        if config:
            check('and kept the country chosen in the apps',
                  vm("grep '^SERVER_COUNTRIES=' ~/media-server/gluetun.env").strip() == f'SERVER_COUNTRIES={country}')
        server_checks('after setup again')

        got = downloaded() if config else 0
        restart()
        check('after a restart, every container runs again without a login',
              until(lambda: sorted(n for n, (state, _) in containers().items() if state == 'running') == expected, 300))
        check('and every service answers', until(lambda: all(vm(
            f"curl -s -o /dev/null -w '%{{http_code}}' http://127.0.0.1:{port}/", check=False) not in ('000', '')
            for port in (8096, 7878, 8989, 9696, 6767, 5055, 13378, 4171)), 300))
        server_checks('after a restart')
        if config:
            check('and the VPN is back, qBittorrent in its network on the forwarded port', until(on_forwarded_port, 420))
            check('and the download goes on', until(lambda: downloaded() > got, 300))

        stopped_partway()
        docker_ce(expected)
        real_tailscale()
    finally:
        finish(name, ROOT / 'results/vm-docker.json')


def main():
    # Room for what the VMs write past the image tart already holds, which their clones share. fresh runs one VM; the
    # other tests run Docker or a second VM.
    need = 60 if sys.argv[1:2] == ['fresh'] else 100
    if shutil.disk_usage(Path.home()).free < need * 1e9:
        raise SystemExit(f'This Mac needs {need} GB free for the VMs.')
    if sys.argv[1:2] == ['drive']:
        drive()
    elif sys.argv[1:2] == ['vpn'] and len(sys.argv) == 3:
        vpn(sys.argv[2])
    elif sys.argv[1:2] == ['sites'] and len(sys.argv) == 3:
        sites(sys.argv[2])
    elif sys.argv[1:] == ['base']:     # Made ahead, so a test that needs a VPN connection holds it only as it runs.
        if BASE not in subprocess.run(['tart', 'list', '--quiet'], capture_output=True, text=True).stdout.split():
            make_base()
    elif sys.argv[1:2] == ['setup'] and len(sys.argv) <= 3:
        setup(*sys.argv[2:])
    elif sys.argv[1:] == ['tailscale']:
        tailscale()
    elif sys.argv[1:] == ['app']:
        app()
    elif sys.argv[1:] == ['kinds']:
        kinds()
    elif sys.argv[1:2] == ['prism'] and len(sys.argv) <= 3:
        prism(*sys.argv[2:])
    elif sys.argv[1:2] == ['fresh'] and len(sys.argv) <= 3:
        fresh(*sys.argv[2:])
    elif sys.argv[1:2] == ['docker'] and len(sys.argv) <= 3:
        docker_test(*sys.argv[2:])
    else:
        raise SystemExit(__doc__.split('\n\n')[1])
    sys.exit(0 if all(v is True or v == 'ok' for k, v in passed.items() if not k.endswith(' is')) else 1)


if __name__ == '__main__':
    main()
