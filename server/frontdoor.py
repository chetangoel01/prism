#!/opt/homebrew/bin/python3
"""Prism's front door for devices, on the server: iPhones, iPads, and Macs without an ssh key of their own.
A pipe to the same helper the Macs with keys run over ssh.

It listens on 127.0.0.1 only, twice. `tailscale serve` puts --port at https://<the server's ts.net name>/ inside the
tailnet and says who is asking in Tailscale-User-Login. A phone that doesn't use Tailscale's DNS can't look that name
up, and serve can't tell sites apart by address, so serve also forwards raw TCP from http://<the server's tailnet
IPv4>:4172 to --forwarded-port, each connection starting with a PROXY protocol line that names the device's address.
There Tailscale's whois says whose that address is, and any login header is ignored. Every request needs the owner's
login (from frontdoor.json, which frontdoor.py --configure writes) and every call a connected device's key (Authorization:
Bearer). Requests go to the helper unchanged, so its ACTIONS stays the only list of what may be done. A Mac's key runs
the helper as a Mac (MEDIA_MANAGER_CALLER=mac), any other key as a phone, and the helper is told which device's key it
was (MEDIA_MANAGER_DEVICE), so it can say who removed or didn't allow a device. A key that isn't connected is refused
with a 401, which says who removed its device ("by") for 30 days after.

    POST /call                     the helper's JSON request, as the Macs send it; its JSON reply. {"action":"ping"}
                                   is answered here at once, for the app's check that the server can be reached.
    GET  /save?request=<base64url> the helper's `download` (or `save`): its reply in the Media-Manager-Reply header (base64url JSON),
                                   then the file, kept here as it is made (Saves, below), so a device cut off part way
                                   asks again with Range: bytes=N- and If-Range: <the ETag it was given> and gets the
                                   rest (206). A refusal is a 409 with the reply as the body.
    DELETE /save?request=<base64url> the device is done with that download (it has it, or stopped it): the copy kept
                                   here goes, and its making stops, which stops Jellyfin's encoding.
    POST /pair                     {"code", "name"}: a code made on a Mac, once, gives the phone its own key.
    GET  /hello                    who the server is and pictures for the Connect screens (no key).
    POST /join                     {"name", "model", "kind"}: a device asks to connect (no key). {"id", "number", ...}
    GET  /join/<id>                waits up to 25 s for the answer; an allowed device gets its key, once (no key). A
                                   denied one is told who didn't allow it ("by"), when the helper knows.
    DELETE /join/<id>              the device stopped asking (no key).

While --forwarded-port listens, the front door is advertised on the local network (Bonjour, _mediamanager._tcp) with
its tailnet address, which is what a phone connects to.

With --lan-port it also opens a door on the home network for TVs, and iPhones and iPads at home, that don't use Tailscale,
HTTPS with the server's own certificate, which a device pins when it connects (LanDoor, below): /hello, /join and /pair
for them, /call with a TV's key for what the TV apps do and with a phone's for what it does on the tailnet, and a phone's
downloads (/save). Its streams are on --lan-stream-port (LanStream): /away/<key>/ and /play/<key>/, Jellyfin's
streams read through this door so Jellyfin's sign-in stays on the server. Nothing there answers an address that isn't
on a private network.

With --public-port it also opens a door for iPhones and iPads that don't use Tailscale, on 127.0.0.1 behind an HTTPS
proxy that gives it a public address (--public-url), such as Tailscale Funnel: the same calls with a device's key, its
streams and downloads through the same address, and asks to connect limited and ticketed (PublicDoor, below).

A reply over 1 KB goes gzipped to a device that accepts it. Tailscale's whois answer for an address is kept a minute,
as a phone opens a connection for each call it makes at once, and up to an hour while Tailscale gives no other. With no
answer now and none from the last hour, the reply is a 503. The front door also has the helper read ahead what the
screens open with (helper.py --warm): everything every ten minutes, and the books and the downloads' pictures every
minute while a device has opened a screen in the last five.

Calls go to the helper over `ssh 127.0.0.1` with frontdoor-key when that key is there and answers at start: a
LaunchAgent's processes can stall reading an external drive (book covers, ebooks, read-along), and one sshd starts
reads it as the Macs' calls do. authorized_keys ties the key to the helper alone (README, "The front door's own ssh
key"). Otherwise, and for /pair and /save, which don't read the drive, the helper runs directly.

For previews: frontdoor.py --stand-in tests/fixture/stand-in.py --port N answers from the stand-in, with no login
check and any pairing code accepted. Any key works but the stand-in's own ("stand-in-<id>"), which works while the
stand-in lists that device, and runs the helper as that device's kind. Nothing real changes. It is advertised on the
local network only when MEDIA_MANAGER_STAND_IN_NEARBY is set, at 127.0.0.1, for the simulator's Find Your Server.
"""
import argparse
import base64
import contextlib
import fcntl
import getpass
import gzip
import hashlib
import hmac
import http.server
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import socket
import socketserver
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

RELEASE = 14     # Raise it with each change to this file. Setup keeps a newer installed copy (setup.py newer_installed()).
# launchd's PATH has no Homebrew. A Mac with the Tailscale app has its CLI inside it.
TAILSCALE = shutil.which('tailscale') or next((p for p in ('/opt/homebrew/bin/tailscale',
                                                           '/Applications/Tailscale.app/Contents/MacOS/Tailscale')
                                               if os.access(p, os.X_OK)), '/opt/homebrew/bin/tailscale')
LARGEST = 200_000     # As the helper: a larger request is refused before it runs.
LONGEST = 900         # Seconds. The helper's longest call, a first subtitle extraction, can take ten minutes.
JOIN_WAIT = 40        # Seconds. The helper waits up to 25 for an answer to a device asking to join.


def options():
    parser = argparse.ArgumentParser(description='Prism front door for phones.')
    parser.add_argument('--port', type=int, default=4171)
    parser.add_argument('--forwarded-port', type=int, help="where serve's TCP forwarder sends connections by address")
    parser.add_argument('--lan-port', type=int, help='the door on the home network, for devices without Tailscale (HTTPS)')
    parser.add_argument('--lan-stream-port', type=int, help="where those devices' players read streams (HTTP); --lan-port + 1")
    parser.add_argument('--public-port', type=int,
                        help='the door for iPhones and iPads without Tailscale, on 127.0.0.1 behind an HTTPS proxy such as '
                             "Tailscale Funnel (HTTP); needs --public-url or frontdoor.json's publicAddress")
    parser.add_argument('--public-url', help='the https:// address that proxy gives that door, as devices reach it')
    parser.add_argument('--stand-in', help="the stand-in's path, for previews: no checks, nothing real")
    parser.add_argument('--configure', action='store_true', help="write frontdoor.json from Tailscale's status, then stop")
    parser.add_argument('--spool', help="the front door starts this: makes one download into saves/<name>, then stops")
    return parser.parse_args()


OPTIONS = options()
STAND_IN = OPTIONS.stand_in and str(Path(OPTIONS.stand_in).resolve())
# The helper's state folder, as it finds it: the one this file is in, beside helper.py, unless it's told another. A
# stand-in without one named gets its own, so a preview never writes a server's state (seen.json).
STATE = Path(os.environ.get('MEDIA_MANAGER_HOME') or (tempfile.mkdtemp(prefix='frontdoor-stand-in-') if STAND_IN
                                                       else Path(__file__).resolve().parent))


def configure():
    """frontdoor.json: the owner's login (the account this computer is signed in to Tailscale with), its addresses, the
    server's name (the first part of its Tailscale name, unless renamed from a Mac into server.json) and, on a Mac, its
    model, for Find Your Server."""
    status = json.loads(subprocess.run([TAILSCALE, 'status', '--json'], capture_output=True, check=True, timeout=30).stdout)
    me = status['Self']
    login = status['User'][str(me['UserID'])]['LoginName']
    name = me['DNSName'].rstrip('.')
    ipv4 = next(a for a in me['TailscaleIPs'] if '.' in a)
    try:
        hardware = subprocess.run(['/usr/sbin/system_profiler', 'SPHardwareDataType', '-json'], capture_output=True, timeout=60)
        model = json.loads(hardware.stdout)['SPHardwareDataType'][0]['machine_name']
    except (OSError, subprocess.TimeoutExpired, ValueError, KeyError, IndexError):
        model = ''
    port = OPTIONS.forwarded_port or 4172
    path = STATE / 'frontdoor.json'
    public = public_address(OPTIONS.public_url) if OPTIONS.public_url else ''
    if OPTIONS.public_url and not public:
        sys.exit('--public-url needs an https:// address, with no path.')
    with open(path.with_suffix('.new'), 'w') as file:
        json.dump({'login': login, 'address': 'https://' + name, 'ipAddress': f'http://{ipv4}:{port}', 'streamHost': ipv4,
                   'name': name.split('.')[0], 'model': model, **({'publicAddress': public} if public else {})}, file)
    os.chmod(path.with_suffix('.new'), 0o600)
    os.replace(path.with_suffix('.new'), path)
    print(f'Front door for {login} at https://{name} and http://{ipv4}:{port}' + (f', and at {public} for devices without '
                                                                                   'Tailscale' if public else ''))


def public_address(text):
    """An https:// origin as the public door's address ("https://name.example:8443"), or '' if it isn't one."""
    try:
        parts = urllib.parse.urlsplit(str(text or '').strip())
        port = parts.port
    except ValueError:
        return ''
    if parts.scheme != 'https' or not parts.hostname or parts.path not in ('', '/') or parts.query or parts.fragment \
            or parts.username or parts.password:
        return ''
    host = f'[{parts.hostname}]' if ':' in parts.hostname else parts.hostname
    return f'https://{host.lower()}' + (f':{port}' if port and port != 443 else '')


if OPTIONS.configure:
    configure()
    sys.exit()
HELPER = [STAND_IN] if STAND_IN else [sys.executable, str(Path(__file__).resolve().with_name('helper.py'))]
# A file of the Python this runs on. A Homebrew upgrade deletes the old version's files: left on them, this can't start
# the helper (sys.executable is gone) or load a module it hasn't yet, so it ends and launchd starts it on the new one.
PYTHON = Path(json.__file__).resolve()
CONFIG = {} if STAND_IN else json.loads((STATE / 'frontdoor.json').read_text())
KEY = STATE / 'frontdoor-key'
# Where devices without Tailscale reach the public door (--public-port), as its HTTPS proxy names it.
PUBLIC_URL = public_address(OPTIONS.public_url or CONFIG.get('publicAddress'))
if OPTIONS.public_port and not PUBLIC_URL:
    sys.exit("--public-port needs --public-url https://..., or a publicAddress in frontdoor.json.")


def note(words):
    """A line in the log, which is this program's standard error, with the time."""
    sys.stderr.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {words}\n")


def over_ssh():
    """The command that reaches the helper through ssh to this Mac, if the key is there and the helper answers."""
    if STAND_IN or not KEY.exists():
        return None
    command = ['/usr/bin/ssh', '-F', 'none', '-T', '-i', str(KEY), '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes',
               '-o', 'StrictHostKeyChecking=yes', '-o', f'UserKnownHostsFile={STATE / "frontdoor-known-hosts"}',
               '-o', 'ConnectTimeout=5', f'{getpass.getuser()}@127.0.0.1']
    try:
        json.loads(subprocess.run(command, input=b'{}', capture_output=True, timeout=30).stdout)     # "Unknown action."
    except (OSError, subprocess.TimeoutExpired, ValueError):
        note('Calls run the helper directly: ssh to 127.0.0.1 with frontdoor-key did not answer.')
        return None
    note('Calls go to the helper over ssh to 127.0.0.1.')
    return command


CALL = None if OPTIONS.spool else over_ssh()     # A spooler runs the helper directly, as /save always has.
# sshd drops new connections past ten at once (MaxStartups), and a phone opening Home asks for many things together.
AT_ONCE = threading.BoundedSemaphore(8)


def server_name():
    """As the helper's server_name(): the name given on a Mac, else the first part of the Tailscale name. Never fails."""
    with contextlib.suppress(OSError, ValueError, AttributeError):
        name = json.loads((STATE / 'server.json').read_text()).get('name')
        if isinstance(name, str) and name.strip():
            return name.strip()
    with contextlib.suppress(AttributeError, TypeError):
        name = CONFIG.get('name') or (urllib.parse.urlsplit(CONFIG.get('address') or '').hostname or '').split('.')[0]
        if isinstance(name, str) and name:
            return name
    return os.uname().nodename.split('.')[0] or 'the server'


def device_with(key):
    """The connected device this key belongs to, or None. Only hashes are kept; each is compared in constant time."""
    try:
        devices = json.loads((STATE / 'phones.json').read_text()).get('phones', [])
    except (OSError, ValueError):
        return None
    hashed = hashlib.sha256(key.encode()).hexdigest()
    found = None
    for device in devices:
        if hmac.compare_digest(hashed, device.get('key', '')):
            found = device
    return found


def removed_by(key):
    """The device that removed this key's device, as the helper kept it for 30 days (take_away), or None."""
    try:
        removed = json.loads((STATE / 'phones.json').read_text()).get('removed') or {}
        kept = removed.get(hashlib.sha256(key.encode()).hexdigest()) or {}
        return str(kept['by']) if time.time() - kept.get('at', 0) < 30 * 86400 else None
    except (OSError, ValueError, AttributeError, KeyError, TypeError):
        return None


SEEN, SEEN_LOCK, LAST_NOTED = STATE / 'seen.json', threading.Lock(), {}


def note_seen(id):
    """When each device last called, for Settings → Devices, written at most once a minute a device. Only the front door
    writes it."""
    now = int(time.time())
    with SEEN_LOCK:
        if now - LAST_NOTED.get(id, 0) < 60:
            return
        LAST_NOTED[id] = now
        try:
            seen = json.loads(SEEN.read_text())
        except (OSError, ValueError):
            seen = {}
        seen = {k: v for k, v in (seen if isinstance(seen, dict) else {}).items() if isinstance(v, int)}
        seen[id] = now
        with contextlib.suppress(OSError):
            with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
                os.chmod(file.name, 0o600)
                json.dump(seen, file)
            os.replace(file.name, SEEN)


UNSURE = object()     # Tailscale gave no answer, so whose device it is isn't known.


class Login:
    """What Tailscale last said of an address: the login (None for nobody's), until when that counts, and from when
    Tailscale is asked again."""

    def __init__(self):
        self.login, self.until, self.again, self.lock = UNSURE, 0, 0, threading.Lock()

    def known(self):
        return self.login if time.monotonic() < self.until else UNSURE


LOGINS, LOGINS_LOCK = {}, threading.Lock()     # A Login for each address.


def login_of(address):
    """The Tailscale login of the device at this tailnet address, from Tailscale itself: None for an address it doesn't
    know, UNSURE when it gives no answer, as on a server with far too much to do. A login holds for a minute, as a phone
    opens a connection for each call it makes at once and each asking takes a tenth of a second, and for an hour while
    Tailscale gives no answer, as an address stays its device's."""
    with LOGINS_LOCK:
        last = LOGINS.setdefault(address, Login())
    # One connection asks. The ones beside it go on with what is known, or wait to hear it.
    if not last.lock.acquire(timeout=15 if last.known() is UNSURE else 0):
        return last.known()
    try:
        known = last.known()
        if time.monotonic() < last.again:
            return known
        try:
            done = subprocess.run([TAILSCALE, 'whois', '--json', address], capture_output=True,
                                  timeout=10 if known is UNSURE else 2)
            found = {} if b'peer not found' in done.stderr else json.loads(done.stdout)
        except (OSError, subprocess.TimeoutExpired, ValueError):
            last.again = time.monotonic() + (5 if known is UNSURE else 15)
            return last.known()
        try:
            login = found['UserProfile']['LoginName'] or None
        except (KeyError, TypeError):
            login = None
        # Nobody's counts for the ones that waited to hear it, and whose it was is forgotten.
        now = time.monotonic()
        last.login, last.until, last.again = login, now + (3600 if login else 5), now + (60 if login else 5)
        return login
    finally:
        last.lock.release()


def helper_environment(kind='phone', peer='', device=''):
    """The helper's environment for a call: who asks, which device's key it came with (for "removed by"), from which
    address (for where a stream starts), and the server's address on the tailnet, for the stream's."""
    environment = dict(os.environ, MEDIA_MANAGER_CALLER=kind)
    for name in ('SSH_CONNECTION', 'MEDIA_MANAGER_PEER', 'MEDIA_MANAGER_DEVICE'):
        environment.pop(name, None)
    if peer:
        environment['MEDIA_MANAGER_PEER'] = peer
    if device:
        environment['MEDIA_MANAGER_DEVICE'] = device
    if CONFIG.get('streamHost'):
        environment['MEDIA_MANAGER_STREAM_HOST'] = CONFIG['streamHost']
    return environment


class Kept:
    """The helper kept loaded (helper.py --serve), which answers a call in a few hundredths of a second where starting
    the helper takes a fifth. Started with the front door and again whenever it ended (it ends once helper.py,
    settings.json or a Hardcover token added from the apps changes); until it says it's ready, calls run the helper as before. Not over ssh, where calls need
    sshd for the drive, nor for a stand-in."""
    def __init__(self, path=None):
        self.path = path or STATE / 'helper.sock'
        self.process, self.ready, self.lock = None, False, threading.Lock()

    def usable(self):
        with self.lock:
            if self.process is not None and self.process.poll() is None:
                return self.ready
            if CALL or STAND_IN or len(self.path.as_posix()) > 100:
                return False
            self.ready = False
            try:
                environment = dict(helper_environment(''), OBJC_DISABLE_INITIALIZE_FORK_SAFETY='YES')
                self.process = subprocess.Popen(HELPER + ['--serve', str(self.path)], stdin=subprocess.DEVNULL,
                                                stdout=subprocess.PIPE, env=environment, start_new_session=True)
            except OSError:
                self.process = None
                return False
            threading.Thread(target=self.wait_ready, args=(self.process,), daemon=True).start()
            return False

    def wait_ready(self, process):
        if process.stdout.readline().strip() == b'ready':
            with self.lock:
                self.ready = self.process is process
        process.stdout.close()

    def call(self, kind, peer, given, timeout, device=''):
        """The helper's reply, b'' if it took the call and didn't answer, or None if it never took it (run it as before).
        One that didn't take it has ended, or soon does (a change), and is started again for the calls after."""
        if not self.usable():
            return None
        answered = self.ask(kind, peer, given, timeout, device)
        if answered is None:
            with self.lock:
                process, self.ready = self.process, False
            if process is not None:
                try:
                    process.wait(2)
                except subprocess.TimeoutExpired:
                    process.terminate()
            self.usable()
        return answered

    def ask(self, kind, peer, given, timeout, device=''):
        taken = False
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
                connection.settimeout(5)
                connection.connect(str(self.path))
                who = {'caller': kind, 'peer': peer, 'streamHost': CONFIG.get('streamHost') or '', 'device': device}
                connection.sendall(json.dumps(who).encode() + b'\n' + given)
                connection.shutdown(socket.SHUT_WR)
                connection.settimeout(timeout)
                taken = connection.recv(1) == b'+'
                if not taken:
                    return None
                reply = bytearray()
                while chunk := connection.recv(1 << 20):
                    reply += chunk
                return bytes(reply)
        except OSError:
            return b'' if taken else None

    def stop(self):
        with self.lock:
            if self.process is not None and self.process.poll() is None:
                self.process.terminate()
            self.process = None


KEPT = Kept()


# Streams the server encodes itself, away from home (the helper's start_away): each in its own folder under away/,
# named by the stream's key, with what to run and its playlists. Pieces are handed out as the encoder writes them,
# whole only (it renames each when done). A piece asked for that the encoder won't reach soon starts it again from
# there, as Jellyfin does when a player seeks. It stops once it is AHEAD pieces past the player and starts again from
# where it stopped as the player comes within RESUME, so a paused or abandoned stream isn't encoded to the end; pieces
# more than BEHIND before the player are deleted. A stream nobody asked for in IDLE seconds stops, and its folder goes
# after KEEP, or when the helper marks it stopped (the app says it ended).
AWAY = STATE / 'away'
# A stream's own files, and its SDR twin's in sdr/ (an HDR picture mapped to SDR, for a phone whose screen shows no HDR).
AWAY_PATH = re.compile(r'/away/([A-Za-z0-9_-]{32})/(?:(sdr)/)?(main\.m3u8|master\.m3u8|init\.mp4|(\d{1,6})\.mp4)')
PIECE = 1     # Seconds a piece, as the helper's.
PIECE_WAIT = 25     # Seconds a request waits for a piece being encoded.
# In pieces: 24 s, 2 min, 75 s, 2 min.
GAP, AHEAD, RESUME, BEHIND = (max(round(seconds / PIECE), 1) for seconds in (24, 120, 75, 120))
IDLE, LONG_IDLE, KEEP = 90, 1800, 6 * 3600     # Seconds.


class Encoding:
    def __init__(self, name, variant):
        self.root = AWAY / name
        self.folder = self.root / variant if variant != 'main' else self.root
        self.plan = json.loads((self.root / 'session.json').read_text())
        self.command = self.plan['commands'][variant]
        self.process, self.first, self.asked, self.asked_at = None, 0, -1, time.monotonic()
        self.played = False     # A player asked for its pieces: until then only the helper started it, to have it ready.
        self.lock = threading.Lock()

    def running(self):
        return self.process is not None and self.process.poll() is None

    def done(self):
        """The pieces written whole."""
        with contextlib.suppress(OSError):
            return {int(n[:-4]) for n in os.listdir(self.folder) if n.endswith('.mp4') and n[:-4].isdigit()}
        return set()

    def newest(self, done=None):
        """The last piece written in a row from where the encoder last started (pieces past a gap are from an earlier
        start), or the one before where it started."""
        done, piece = self.done() if done is None else done, self.first
        while piece in done:
            piece += 1
        return piece - 1

    def start(self, piece):
        """Encodes from this piece on, in place of whatever was encoding."""
        self.stop()
        command = [part.replace('{start}', f'{piece * PIECE:.3f}').replace('{piece}', str(piece)) for part in self.command]
        with open(self.folder / 'encoder.log', 'ab') as log:
            log.write(f'--- from piece {piece}\n'.encode())
            log.flush()
            self.process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=log)
        self.first = piece

    def stop(self):
        if self.running():
            self.process.terminate()
            try:
                self.process.wait(5)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        self.process = None

    def wanted(self, piece):
        """Makes sure this piece is written or soon will be: notes it as the player's place and starts the encoder there
        unless it is on its way."""
        with self.lock:
            self.asked, self.asked_at = piece, time.monotonic()
            if (self.folder / f'{piece}.mp4').exists():
                return
            if not self.running() or piece < self.first or piece > self.newest() + GAP:
                self.start(piece)

    def wait_for(self, name, ready):
        """The file once `ready` says so, within PIECE_WAIT, else None (the encoder ended without it, or is too slow)."""
        path, until = self.folder / name, time.monotonic() + PIECE_WAIT
        while time.monotonic() < until:
            with self.lock:
                if ready(path):
                    return path
                if not self.running():
                    return None
            time.sleep(0.05)
        return None

    def opened(self):
        """A playlist was read: the player is starting. An encoder that never ran starts at the piece it resumes in, but
        for one of twins: Apple's player reads both, then asks for the start of the one it picks."""
        with self.lock:
            self.asked_at = time.monotonic()
            if len(self.plan['commands']) == 1 and not self.running() and not (self.folder / 'init.mp4').exists():
                self.start(self.plan['start'])

    def piece(self, piece):
        if piece >= self.plan['pieces']:
            return None
        self.wanted(piece)
        return self.wait_for(f'{piece}.mp4', lambda path: path.exists())

    def init(self):
        """The stream's start, which the encoder writes with its first piece. One that never ran starts at the piece the
        player resumes in."""
        with self.lock:
            self.asked_at = time.monotonic()
            if not self.running() and not (self.folder / 'init.mp4').exists():
                self.start(self.plan['start'])
        return self.wait_for('init.mp4', lambda path: path.exists() and (bool(self.done()) or not self.running()))

    def tend(self):
        """Once a second: stops or restarts the encoder by the player's place, and deletes pieces far behind it. False
        once the stream is over and its folder gone."""
        with self.lock:
            idle = time.monotonic() - self.asked_at
            if (self.root / 'stopped').exists() or idle > KEEP or not self.folder.exists():
                self.stop()
                shutil.rmtree(self.root, ignore_errors=True)     # Its twin's tending finds its folder gone.
                return False
            if idle > IDLE:
                self.stop()
                if idle > LONG_IDLE:     # Paused a long while: what was encoded goes, all but the stream's start.
                    for piece in self.done():
                        with contextlib.suppress(OSError):
                            (self.folder / f'{piece}.mp4').unlink()
                return True
            if self.asked < 0:
                return True
            done = self.done()
            newest = self.newest(done)
            if self.running() and newest - self.asked > AHEAD:
                self.stop()
            elif (self.played and not self.running() and self.asked <= newest < self.plan['pieces'] - 1
                  and newest - self.asked < RESUME):
                self.start(newest + 1)
            for piece in done:
                if piece < self.asked - BEHIND:
                    with contextlib.suppress(OSError):
                        (self.folder / f'{piece}.mp4').unlink()
            return True


ENCODINGS, ENCODINGS_LOCK = {}, threading.Lock()


def played(name, stream):
    """A player asks for this stream's pieces. A phone's player picks one of the twins by its screen: should the other
    have started (its playlist read too), it stops, leaving the hardware to this one."""
    stream.played = True
    with ENCODINGS_LOCK:
        twins = [found for (key, _), found in ENCODINGS.items() if key == name and found is not stream and not found.played]
    for twin in twins:
        with twin.lock:
            twin.stop()


def encoding(name, variant='main'):
    """The stream with this key (or its twin), or None if there is none (or it ended)."""
    with ENCODINGS_LOCK:
        found = ENCODINGS.get((name, variant))
        if found is None and not (AWAY / name / 'stopped').exists():
            with contextlib.suppress(OSError, ValueError, KeyError, TypeError):
                found = ENCODINGS[name, variant] = Encoding(name, variant)
        return found


HOLDING_AFTER = 120     # Seconds after the last away stream was asked for that torrents upload freely again.
PLAYING_WITHIN = 30     # Seconds since a player asked for a piece that a stream counts as playing.
HOLDS_UPLOADS = not STAND_IN


def hold_uploads(on):
    """qBittorrent's uploads held back while a stream plays away, and let go after (the helper's hold_uploads)."""
    with contextlib.suppress(OSError, subprocess.TimeoutExpired):
        subprocess.run(HELPER + ['--hold-uploads', 'on' if on else 'off'], stdin=subprocess.DEVNULL,
                       capture_output=True, timeout=60, env=helper_environment(''))


def tend_away():
    """Tends each stream once a second (Encoding.tend), and once a minute deletes the folders of streams no front door
    has tended in KEEP, from before this one started. While one plays, torrents' uploads are held back."""
    swept, played_at, holding = 0, -float(HOLDING_AFTER), (AWAY / 'held.json').exists()
    while True:
        time.sleep(1)
        with ENCODINGS_LOCK:
            tending = list(ENCODINGS.items())
        now = time.monotonic()
        if any(found.played and now - found.asked_at < PLAYING_WITHIN for _, found in tending):
            played_at = now
        if (now - played_at < HOLDING_AFTER) != holding and HOLDS_UPLOADS:
            holding = not holding
            threading.Thread(target=hold_uploads, args=(holding,), daemon=True).start()
        for key, found in tending:
            if not found.tend():
                with ENCODINGS_LOCK:
                    ENCODINGS.pop(key, None)
        if time.monotonic() - swept > 60:
            swept = time.monotonic()
            with contextlib.suppress(OSError):
                for place in AWAY.iterdir():
                    with ENCODINGS_LOCK:
                        known = any(name == place.name for name, _ in ENCODINGS)
                    if place.is_dir() and not known and ((place / 'stopped').exists()
                                                         or time.time() - place.stat().st_mtime > KEEP):
                        shutil.rmtree(place, ignore_errors=True)


def open_away(port, forwarded):
    """Says where the front door is, for the helper's addresses (away/door.json), while it runs."""
    AWAY.mkdir(mode=0o700, exist_ok=True)
    with tempfile.NamedTemporaryFile('w', dir=AWAY, delete=False) as file:
        json.dump({'pid': os.getpid(), 'port': port, 'forwarded': forwarded or 0,
                   'host': CONFIG.get('streamHost') or ('127.0.0.1' if STAND_IN else '')}, file)
    os.replace(file.name, AWAY / 'door.json')
    threading.Thread(target=tend_away, daemon=True).start()


def stop_away():
    with ENCODINGS_LOCK:
        for found in ENCODINGS.values():
            with contextlib.suppress(Exception):
                found.stop()
    with contextlib.suppress(OSError):
        (AWAY / 'door.json').unlink()


# Downloads to devices (/save), kept here as they are made, so one cut off part way (the network dropped, the app was
# closed, the front door restarted) carries on from where the device got to instead of from nothing. Each is a folder
# in saves/, named from the device's key and its request (the same request from the same device finds it again):
# request.json, what the helper said first (reply), the file as it comes (file), the name of this making of it (tag,
# which a device is given as the ETag and sends back in If-Range), and, once it is whole, its size (done), or why it
# failed (failed, a reply for the device). A spooler of its own runs the helper and writes the file (frontdoor.py
# --spool <name>), in a session of its own, so it carries on to the end while no device reads and outlives a restart
# of the front door; a device's request reads the file as it grows. A spooler that ended part way (the server
# restarted, the helper died) is started again when a device next asks: the helper makes the file again from the
# start, checked byte for byte against what is kept, and goes on from where that ends. Should it differ, the file is
# made anew under a new tag, and a device with the old one starts again (a 200, not a 206). A device starting another
# download is done with its earlier one, which goes; so does one the device says it is done with (DELETE), one nobody
# asked for in KEEP_SAVE, and, when this Mac's disk has less than ROOM free, those already whole and not being read,
# oldest first. A spooler stops, and the download fails, when the disk gets that low while it writes, checked each
# gigabyte: one under a gigabyte is never checked, so the disk can go about a gigabyte under for each device downloading.
SAVES = STATE / 'saves'
SAVE_NAME = re.compile('[0-9a-f]{32}')
KEEP_SAVE = 48 * 3600     # Seconds a download nobody asked for is kept.
ROOM = 50 * 10**9     # Bytes this Mac's disk keeps free: Jellyfin's own encodings go there too.
TRIES = 3     # Spooler runs that end part way before a download counts as failed.
READ_MARK = 30     # Seconds between notes that a device is reading a download.
SAVES_LOCK = threading.Lock()     # One request at a time makes, starts or removes a spooler.


class Save:
    def __init__(self, name):
        self.name, self.folder = name, SAVES / name

    @staticmethod
    def named(device, given):
        """The download a device's request names: the same request from the same device, however its fields are ordered,
        names the same one. None for a request that isn't JSON."""
        try:
            canonical = json.dumps(json.loads(given), sort_keys=True, separators=(',', ':'), ensure_ascii=False)
        except (ValueError, UnicodeError):
            return None
        return Save(hashlib.sha256(f'{device}\n{canonical}'.encode()).hexdigest()[:32])

    def read(self, part):
        with contextlib.suppress(OSError):
            return (self.folder / part).read_text()
        return None

    def write(self, part, text):
        """Whole or not at all, so a reader never sees half of one."""
        with tempfile.NamedTemporaryFile('w', dir=self.folder, delete=False) as file:
            file.write(text)
        os.replace(file.name, self.folder / part)

    def exists(self):
        return (self.folder / 'request.json').exists()

    def tag(self):
        return (self.read('tag') or '').strip()

    def size(self):
        """Its size once it is whole, else None."""
        with contextlib.suppress(TypeError, ValueError):
            return int(self.read('done'))
        return None

    def failure(self):
        """The reply for the device when it failed: the helper's refusal, or why it stopped."""
        return self.read('failed')

    def spooling(self):
        """Whether its spooler runs: it holds spooler.lock while it does."""
        try:
            with open(self.folder / 'spooler.lock', 'a') as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return False
        except BlockingIOError:
            return True
        except OSError:
            return False

    def last_asked(self):
        times = []
        for part in ('read', 'request.json'):
            with contextlib.suppress(OSError):
                times.append((self.folder / part).stat().st_mtime)
        return max(times, default=0)

    def noted_read(self):
        with contextlib.suppress(OSError):
            (self.folder / 'read').touch()

    def make(self, given, kind, peer, device):
        """A new download: its request, and a new tag. The device's other downloads go, as it downloads one at a time."""
        SAVES.mkdir(mode=0o700, exist_ok=True)
        for other in list(SAVES.iterdir()):
            if other.name != self.name and SAVE_NAME.fullmatch(other.name):
                with contextlib.suppress(OSError, ValueError, AttributeError):
                    if json.loads((other / 'request.json').read_text()).get('device') == device:
                        Save(other.name).remove()
        shutil.rmtree(self.folder, ignore_errors=True)
        self.folder.mkdir(mode=0o700)
        self.write('tag', secrets.token_hex(8))
        self.write('request.json', json.dumps({'request': given.decode(), 'kind': kind, 'peer': peer, 'device': device}))

    def start(self):
        """Its spooler, unless one runs or there's nothing left to make. Under SAVES_LOCK."""
        if self.size() is not None or self.failure() is not None or self.spooling():
            return
        with contextlib.suppress(OSError):
            with open(self.folder / 'spooler.log', 'ab') as log:
                subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--spool', self.name]
                                 + (['--stand-in', STAND_IN] if STAND_IN else []),
                                 stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=log,
                                 env=dict(os.environ, MEDIA_MANAGER_HOME=str(STATE)), start_new_session=True)
        # Until it holds its lock, it doesn't count as running: wait for it, or a second one would start.
        until = time.monotonic() + 10
        while not self.spooling() and self.size() is None and self.failure() is None and time.monotonic() < until:
            time.sleep(0.02)

    def remove(self):
        """It goes, and its spooler stops (which ends the helper with SIGTERM: it stops Jellyfin's encoding)."""
        if self.spooling():
            with contextlib.suppress(OSError, ValueError, TypeError):
                os.kill(int(self.read('spooler.pid')), signal.SIGTERM)
            until = time.monotonic() + 10
            while self.spooling() and time.monotonic() < until:
                time.sleep(0.05)
        shutil.rmtree(self.folder, ignore_errors=True)

    def reply(self, longest):
        """The helper's first line once it has come: (True, the reply), (False, a refusal for the device), or None if
        nothing came within `longest` seconds. A spooler that ended before it is started again (TRIES at most)."""
        until = time.monotonic() + longest
        while time.monotonic() < until:
            failed = self.failure()
            if failed is not None:
                return False, failed
            line = self.read('reply')
            if line is not None:
                return True, line
            if not self.spooling():
                with SAVES_LOCK:
                    self.start()
            time.sleep(0.1)
        return None


def spool(name):
    """frontdoor.py --spool <name>: runs the helper for this download and writes what it sends into saves/<name>/file
    (Saves, above). SIGTERM stops it, and the helper with it."""
    save = Save(name)
    if not SAVE_NAME.fullmatch(name) or not save.exists():
        return
    lock = open(save.folder / 'spooler.lock', 'a')
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return     # Another runs.
    if save.size() is not None or save.failure() is not None:
        return
    save.write('spooler.pid', str(os.getpid()))
    tries = int(save.read('tries') or 0) + 1
    save.write('tries', str(tries))

    def fail(message):
        save.write('failed', json.dumps({'ok': False, 'message': message}, ensure_ascii=False))

    if tries > TRIES:
        return fail(f'{server_name()} couldn’t finish making this download. Try again.')
    asked = json.loads(save.read('request.json'))
    stopped = []
    helper = subprocess.Popen(HELPER, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              env=helper_environment(asked['kind'], asked['peer'], asked['device']))

    def stop(*_):
        stopped.append(True)
        if helper.poll() is None:
            helper.send_signal(signal.SIGTERM)     # The helper tells Jellyfin to stop encoding.

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    try:
        helper.stdin.write(asked['request'].encode())
        helper.stdin.close()
        line = helper.stdout.readline(2_000_000)
        try:
            answer = json.loads(line)
        except ValueError:
            return None if stopped else fail(f'The helper on {server_name()} did not answer.')
        if not answer.get('ok'):
            return save.write('failed', line.decode(errors='replace').strip())
        path = save.folder / 'file'
        path.touch()
        if save.read('reply') is None:     # A spooler started again keeps the first reply, which devices were given.
            save.write('reply', line.decode(errors='replace').strip())
        # Unbuffered: each write is in the file at once, for the requests reading it.
        with open(path, 'r+b', buffering=0) as out:
            kept, at, checking, room_checked = out.seek(0, os.SEEK_END), 0, None, 0
            checking = kept > 0
            out.seek(0)
            while chunk := helper.stdout.read1(1 << 20):
                if checking:
                    same = out.read(min(len(chunk), kept - at))
                    differs = next((i for i, (a, b) in enumerate(zip(same, chunk)) if a != b), None)
                    if differs is None and len(same) == len(chunk):
                        at += len(chunk)
                        continue
                    # It differs (or what was kept ends here): from this byte on, it's written anew.
                    cut = at + (differs if differs is not None else len(same))
                    if differs is not None:
                        save.write('tag', secrets.token_hex(8))     # Before the file changes: readers check it.
                        out.truncate(cut)
                    out.seek(cut)
                    out.write(chunk[cut - at:])
                    at += len(chunk)
                    checking = False
                    continue
                out.write(chunk)
                at += len(chunk)
                if at - room_checked > 1 << 30:     # Every gigabyte.
                    room_checked = at
                    if shutil.disk_usage(save.folder).free < ROOM:
                        stop()
                        return fail(f'There isn’t room on {server_name()} to make this download.')
            code = helper.wait()
            if stopped:
                return None
            if code != 0:
                if tries >= TRIES:
                    fail(f'{server_name()} stopped making this download part way. Try again.')
                return None     # Not whole: a device asking again starts it again.
            if checking:     # Made again, it came out shorter than what was kept.
                save.write('tag', secrets.token_hex(8))
                out.truncate(at)
            save.write('done', str(at))
    finally:
        if helper.poll() is None:
            helper.send_signal(signal.SIGTERM)
            try:
                helper.wait(20)
            except subprocess.TimeoutExpired:
                helper.kill()
    return None


def tend_saves():
    """Once a minute: downloads no device asked for in KEEP_SAVE go, and failed ones after ten minutes; when the disk
    has less than ROOM free, whole ones nobody is reading go, the least lately asked for first."""
    while True:
        time.sleep(60)
        with contextlib.suppress(OSError):
            saves = [Save(f.name) for f in SAVES.iterdir() if SAVE_NAME.fullmatch(f.name)] if SAVES.is_dir() else []
            now = time.time()
            for save in saves:
                failed = save.folder / 'failed'
                if (failed.exists() and now - failed.stat().st_mtime > 600) or now - save.last_asked() > KEEP_SAVE:
                    with SAVES_LOCK:
                        save.remove()
            whole = sorted((s for s in saves if s.folder.exists() and s.size() is not None
                            and now - s.last_asked() > READ_MARK * 3), key=Save.last_asked)
            for save in whole:
                if shutil.disk_usage(STATE).free >= ROOM:
                    break
                with SAVES_LOCK:
                    save.remove()


class Door(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    server_version = 'MediaManager'
    sys_version = ''
    timeout = 120     # A client that stops sending is let go.
    device = None     # The connected device whose key the call carries.

    def log_message(self, form, *arguments):
        pass     # Lines are written in reply() without the query or any header.

    def asked(self):
        """What was asked, for the log. A stream's address is its key, which stays out of it."""
        return f"{self.command} {re.sub('/away/[^/]+', '/away/…', urllib.parse.urlsplit(self.path).path)}"

    def reply(self, status, body, kind='application/json'):
        self.send_response(status)
        self.send_header('Content-Type', kind)
        # A screen's answers are mostly words, which gzip takes to a third or less; the device unpacks them itself.
        if len(body) > 1024 and 'gzip' in self.headers.get('Accept-Encoding', ''):
            body = gzip.compress(body, 6)
            self.send_header('Content-Encoding', 'gzip')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        if self.close_connection:
            self.send_header('Connection', 'close')
        try:
            self.end_headers()
            self.wfile.write(body)
        except (ConnectionError, TimeoutError):     # As a device does when its screen goes before the answer is there.
            self.close_connection = True
            return note(f'{self.asked()} {status}, but the device had hung up')
        note(f'{self.asked()} {status}')

    def refuse(self, status, message, **more):
        # The request's body may be unread. serve reuses connections, so it would be read as the next request.
        self.close_connection = True
        self.reply(status, json.dumps({'ok': False, 'message': message, **more}).encode())

    def login(self):
        """As Tailscale's serve sets it. A request without one did not come through serve."""
        return self.headers.get('Tailscale-User-Login')

    def address(self):
        """The asking device's tailnet address, as serve passes it on."""
        forwarded = self.headers.get('X-Forwarded-For', '').split(',')[-1].strip()
        return forwarded or self.client_address[0]

    def is_his(self):
        if STAND_IN:
            return True
        login, owner = self.login(), CONFIG['login']
        if login is UNSURE:
            # The apps take it as a server that doesn't answer, and ask again. It has no words: with some, an iPhone's
            # download is refused and doesn't try again.
            self.close_connection = True     # As refuse() does.
            self.reply(503, b'{"ok": false}')
            return False
        if login is None or not hmac.compare_digest(login.encode(), owner.encode()):
            self.refuse(403, f'This device is signed in to Tailscale as {login}, not {owner}.' if login else
                        f'This device isn’t signed in to Tailscale as {owner}.')
            return False
        return True

    def has_key(self):
        given, by = self.headers.get('Authorization', ''), None
        if STAND_IN:
            # Only the stand-in's own keys are checked, so a removed device is refused as it would be by a real key.
            if not given.startswith('Bearer stand-in-'):
                return True
            found = subprocess.run(HELPER + ['--key', given[16:].strip()], capture_output=True, timeout=30)
            with contextlib.suppress(ValueError, AttributeError):
                self.device, by = (json.loads(found.stdout), None) if found.returncode == 0 else (None, json.loads(found.stdout).get('by'))
        else:
            self.device = device_with(given[7:].strip()) if given.startswith('Bearer ') else None
            by = None if self.device or not given.startswith('Bearer ') else removed_by(given[7:].strip())
        if self.device is None:
            # Who removed it, when the server knows: the device says so.
            self.refuse(401, f'This device isn’t connected to {server_name()}. Connect it again.', **({'by': by} if by else {}))
            return False
        note_seen(self.device['id'])
        return True

    def may_stream(self):
        """A stream the server encodes (away/): for the owner's devices, through serve, or a process on this Mac (the
        helper starting one), which reaches the plain port without serve's headers. Its address carries its key."""
        if type(self) is Door and not self.headers.get('Tailscale-User-Login') and not self.headers.get('X-Forwarded-For'):
            return True
        return self.is_his()

    def away(self, head=False):
        found = AWAY_PATH.fullmatch(urllib.parse.urlsplit(self.path).path)
        if not found:
            return self.refuse(404, 'Unknown address.')
        if not self.may_stream():
            return
        stream, name = encoding(found.group(1), found.group(2) or 'main'), found.group(3)
        if stream is None:
            return self.refuse(404, 'This stream has ended. Play it again.')
        if found.group(4) is not None and int(found.group(4)) >= stream.plan['pieces']:
            return self.refuse(404, 'This stream has no piece there.')
        if not head and name.endswith('.mp4'):
            played(found.group(1), stream)
        if name == 'master.m3u8':
            path = stream.root / name
        elif name == 'main.m3u8':
            stream.opened()
            path = stream.folder / name
        else:
            path = stream.init() if name == 'init.mp4' else stream.piece(int(found.group(4)))
        if path is None:
            return self.refuse(504, f'{server_name()} is slow to encode this stream.')
        self.send_file(path, 'application/vnd.apple.mpegurl' if name.endswith('.m3u8') else 'video/mp4', head,
                       quiet=found.group(4) is not None)

    def send_file(self, path, kind, head, quiet=False):
        try:
            file = open(path, 'rb')
        except OSError:
            return self.refuse(404, 'This stream has ended. Play it again.')
        with file:
            if not quiet:
                note(f'{self.asked()} 200')
            # A playlist lists a line for each piece of the title: gzipped, a two-hour one comes to a tenth.
            packed = (gzip.compress(file.read(), 6) if kind == 'application/vnd.apple.mpegurl'
                      and 'gzip' in self.headers.get('Accept-Encoding', '') else None)
            try:
                self.send_response(200)
                self.send_header('Content-Type', kind)
                if packed is not None:
                    self.send_header('Content-Encoding', 'gzip')
                self.send_header('Content-Length', str(len(packed) if packed is not None else os.fstat(file.fileno()).st_size))
                self.send_header('Cache-Control', 'no-store')
                self.end_headers()
                if head:
                    pass
                elif packed is not None:
                    self.wfile.write(packed)
                else:
                    shutil.copyfileobj(file, self.wfile, 1 << 20)
            except (BrokenPipeError, ConnectionResetError, TimeoutError):
                self.close_connection = True     # The player went away, or moved on.

    def do_HEAD(self):
        if urllib.parse.urlsplit(self.path).path.startswith('/away/'):
            return self.away(head=True)
        self.close_connection = True
        self.send_response(404)
        self.send_header('Content-Length', '0')
        self.end_headers()

    def caller(self):
        """A Mac's key runs the helper as a Mac. Any other kind, or none (phones paired before Connect), is a phone."""
        return 'mac' if (self.device or {}).get('kind') == 'mac' else 'phone'

    def body(self):
        try:
            length = int(self.headers.get('Content-Length', ''))
        except ValueError:
            self.refuse(411, 'The request has no length.')
            return None
        if not 0 <= length <= LARGEST:
            self.refuse(413, 'The request is too large.')
            return None
        return self.rfile.read(length)

    def run(self, command, given, timeout=LONGEST, kind='phone', peer='', device=''):
        try:
            with AT_ONCE if command[0] == '/usr/bin/ssh' else contextlib.nullcontext():
                done = subprocess.run(command, input=given, capture_output=True, timeout=timeout,
                                      env=helper_environment(kind, peer, device))
        except subprocess.TimeoutExpired:
            return self.refuse(504, f'{server_name()} took too long to answer.')
        except OSError:
            return self.refuse(502, f'The helper is not installed on {server_name()}.')
        if not done.stdout.strip():
            return self.unanswered()
        self.reply(200, done.stdout)

    def unanswered(self):
        """The helper ended without a word. To the apps a 502 means that it isn't installed, and they say so."""
        if not Path(HELPER[-1]).exists():
            return self.refuse(502, f'The helper is not installed on {server_name()}.')
        self.refuse(504, f'The helper on {server_name()} did not answer.')

    def join(self, given):
        """A device asking to connect: what it says it is, and where it asks from (one ask at a time from an address)."""
        try:
            fields = json.loads(given)
            asked = {'name': fields['name'], 'model': fields.get('model', ''), 'kind': fields['kind']}
        except (ValueError, KeyError, TypeError, AttributeError):
            return self.refuse(400, 'A device asking to connect gives its name and what it is.')
        self.run(HELPER + ['--join'], json.dumps({**asked, 'address': self.address()}).encode(), timeout=60)

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        if path not in ('/call', '/pair', '/join'):
            return self.refuse(404, 'Unknown address.')
        if not self.is_his() or (path == '/call' and not self.has_key()):
            return
        given = self.body()
        if given is None:
            return
        self.posted(path, given)

    def posted(self, path, given):
        """A POST whose caller and key were checked, with its body."""
        if path == '/join':
            return self.join(given)
        if path == '/call':
            # The app's check that the server can be reached, answered here at once: not queued behind Home's calls.
            if given.strip() == b'{"action":"ping"}':
                return self.reply(200, b'{"ok": true, "data": {}}')
            kind = self.caller()
            # Which device's key: the helper says who removed or didn't allow a device by it.
            device = str((self.device or {}).get('id') or '')
            device = device if re.fullmatch('[0-9a-f]{8}', device) else ''
            answered = KEPT.call(kind, self.address(), given, LONGEST, device)
            if answered is not None:
                if not answered.strip():
                    return self.unanswered()
                return self.reply(200, answered)
            # Over ssh the key's forced command says phone; a Mac's call asks for a command that says mac instead, and
            # each names the device.
            asked = ['caller=mac'] * (kind == 'mac') + [f'device={device}'] * bool(device)
            command = CALL + asked if CALL else HELPER
            return self.run(command, given, kind=kind, peer=self.address(), device=device)
        if STAND_IN:
            try:
                name = str(json.loads(given).get('name') or 'iPhone')[:60]
            except (ValueError, AttributeError):
                name = 'iPhone'
            return self.reply(200, json.dumps({'ok': True, 'data': {'key': 'stand-in', 'id': '00000000', 'name': name}}).encode())
        self.run(HELPER + ['--redeem'], given)     # The helper checks the code under its lock and counts wrong tries.

    def do_DELETE(self):
        parts = urllib.parse.urlsplit(self.path)
        path = parts.path
        if path == '/save':
            if self.is_his() and self.has_key() and (given := self.save_request(parts.query)) is not None:
                self.forget_save(given)
            return
        if not re.fullmatch('/join/[0-9a-f]{8}', path):
            return self.refuse(404, 'Unknown address.')
        if self.is_his():
            self.run(HELPER + ['--join-cancel', path[6:]], b'', timeout=60)

    def do_GET(self):
        parts = urllib.parse.urlsplit(self.path)
        if parts.path.startswith('/away/'):
            return self.away()
        if parts.path == '/hello':
            if self.is_his():
                self.run(HELPER + ['--hello'], b'', timeout=60)
            return
        if parts.path.startswith('/join/'):
            if not re.fullmatch('/join/[0-9a-f]{8}', parts.path):
                return self.refuse(404, 'Unknown address.')
            if self.is_his():
                self.run(HELPER + ['--join-wait', parts.path[6:]], b'', timeout=JOIN_WAIT)
            return
        if parts.path != '/save':
            return self.refuse(404, 'Unknown address.')
        if not self.is_his() or not self.has_key():
            return
        given = self.save_request(parts.query)
        if given is not None:
            self.save(given)

    def save_request(self, query):
        """The download request in /save's query, or None once refused."""
        try:
            encoded = urllib.parse.parse_qs(query)['request'][0]
            given = base64.urlsafe_b64decode(encoded + '=' * (-len(encoded) % 4))
            if json.loads(given).get('action') not in ('save', 'download'):
                raise ValueError
        except (KeyError, ValueError, AttributeError, TypeError):
            return self.refuse(400, 'A download needs a download request.')
        if len(given) > LARGEST:
            return self.refuse(413, 'The request is too large.')
        return given

    def asked_from(self):
        """Where a device asks a download to go on from: N of `Range: bytes=N-`, with the tag it was given
        (If-Range). (0, '') for the whole file, also for any other kind of range."""
        found = re.fullmatch(r'bytes=(\d{1,15})-', self.headers.get('Range', '').strip())
        tag = self.headers.get('If-Range', '').strip()
        return (int(found[1]), tag) if found and tag else (0, '')

    def save(self, given):
        device = str((self.device or {}).get('id') or '')
        save = Save.named(device, given)
        if save is None:
            return self.refuse(400, 'A download needs a download request.')
        start, tag = self.asked_from()
        with SAVES_LOCK:
            if save.exists() and save.failure() is not None:
                save.remove()     # Asked again after it failed: it starts again.
            if not save.exists():
                save.make(given, self.caller(), self.address(), device)
            save.noted_read()
            save.start()
        replied = save.reply(LONGEST)
        if replied is None:
            with SAVES_LOCK:
                save.remove()
            return self.unanswered()
        ok, line = replied
        if not ok:
            with SAVES_LOCK:
                save.remove()
            self.close_connection = True
            return self.reply(409, line.encode())
        made = save.tag()
        whole = save.size()
        # Only from where this making of it has got to the device: another making (a new tag) starts it again.
        if start and (tag != f'"{made}"' or (whole is not None and start > whole)):
            start = 0
        note(f'GET /save {206 if start else 200}' + (f' from {start}' if start else ''))
        try:
            self.send_response(206 if start else 200)
            self.send_header('Content-Type', 'video/mp4')
            self.send_header('Media-Manager-Reply', base64.urlsafe_b64encode(line.encode()).decode())
            self.send_header('ETag', f'"{made}"')
            self.send_header('Accept-Ranges', 'bytes')
            self.send_header('Cache-Control', 'no-store')
            if whole is not None:     # Already whole: its length is known.
                self.send_header('Content-Length', str(whole - start))
                if start:
                    self.send_header('Content-Range', f'bytes {start}-{whole - 1}/{whole}')
            else:
                # Chunked, so a copy cut short ends without the last chunk, inside a chunk (send_saved).
                self.send_header('Transfer-Encoding', 'chunked')
                if start:
                    # Not HTTP's grammar (the end isn't known yet): only Prism's apps ask, and the Mac checks the start alone.
                    self.send_header('Content-Range', f'bytes {start}-*/*')
            self.end_headers()
            self.send_saved(save, made, start, whole is None)
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            pass     # The device went away: what it has is kept for when it asks again.
        self.close_connection = True

    def send_saved(self, save, made, at, chunked):
        """The file from `at` as it grows, until it is whole. Ends without the last chunk when the download failed or
        was made anew under another tag, so the device doesn't keep it.

        Each chunk's closing CRLF goes out with the next chunk, so however the connection ends early (this process
        ends, the device's network drops, serve's forwarder closes it), it ends inside a chunk. Apple's downloads take
        a connection closed between two whole chunks as the end of the file, finished; inside one, as cut off, and go on
        from there with a Range of their own (tried Dec 12, 2026)."""
        marked, closing = time.monotonic(), b''
        try:
            file = open(save.folder / 'file', 'rb')
        except OSError:
            return
        with file:
            while True:
                file.seek(at)
                chunk = file.read(1 << 20)
                if save.tag() != made:     # Read after the check: a new making writes its tag before the file.
                    return
                if chunk:
                    self.wfile.write(closing + b'%x\r\n' % len(chunk) + chunk if chunked else chunk)
                    closing = b'\r\n'
                    at += len(chunk)
                    if time.monotonic() - marked > READ_MARK:
                        marked = time.monotonic()
                        save.noted_read()
                    continue
                whole = save.size()
                if whole is not None and at >= whole:
                    if chunked:
                        self.wfile.write(closing + b'0\r\n\r\n')
                    save.noted_read()
                    return
                if whole is None and save.failure() is not None or not save.exists():
                    return
                if whole is None and not save.spooling():
                    with SAVES_LOCK:
                        save.start()     # It ended part way: made again, checked against what's kept.
                time.sleep(0.2)

    def forget_save(self, given):
        save = Save.named(str((self.device or {}).get('id') or ''), given)
        if save is None:
            return self.refuse(400, 'A download needs a download request.')
        with SAVES_LOCK:
            save.remove()
        self.reply(200, b'{"ok": true, "data": {}}')


class ForwardedDoor(Door):
    """A connection from serve's TCP forwarder: its first line is "PROXY TCP4 <device> <server> <port> <port>", and
    the login is whoever Tailscale says has the device's address. A connection without that line gets no answer."""
    from_login = from_address = None

    def login(self):
        return self.from_login

    def address(self):
        return self.from_address

    def handle(self):
        line = self.rfile.readline(108).split()     # The protocol's longest line is 107 bytes.
        if len(line) == 6 and line[0] == b'PROXY' and line[1] in (b'TCP4', b'TCP6'):
            self.from_address = line[2].decode()
            self.from_login = login_of(self.from_address)
            super().handle()


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def server_bind(self):
        """HTTPServer's, without its reverse lookup of the address for server_name, which nothing here uses: the
        lookup goes through mDNSResponder, and while it waits the port is bound but not listening."""
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

    def handle_error(self, request, client_address):
        """A device that hung up while it was being heard is a line in the log. Anything else is Python's whole page."""
        if isinstance(sys.exc_info()[1], (ConnectionError, TimeoutError)):
            return note('A device hung up.')
        note('This went wrong:')
        super().handle_error(request, client_address)


# The home network (--lan-port), for a TV that doesn't use Tailscale: an Apple TV, a Google TV or an LG TV on the same network as
# the server, and an iPhone or an iPad without Tailscale at home. It answers only an address on a private network
# (LanServer.verify_request), never one on the internet or the tailnet, and only those: /hello, /join and /pair for their
# kinds, /call with a TV's key for what the TV apps do (TV_ACTIONS: their screens, playing, their own settings, Discover
# and its requests, the server's downloads paused, resumed or taken off the list, never deleted; a TV removes only
# itself), and with an iPhone's or an iPad's key for what it does on the tailnet, with its downloads (/save). A Mac's key
# is refused, as it runs the helper as the owner. It speaks HTTPS with this server's own certificate (lan/cert.pem, made
# once), which a device pins the first time it connects and checks every time after.
# Players read streams over plain HTTP on --lan-stream-port, as Apple's player can't be told to trust a pinned
# certificate: the server's own encodings by their keys (/away/<key>/, as on the tailnet), and Jellyfin's and
# Audiobookshelf's through this door (/play/<key>/), each under a key of its own, so Jellyfin's sign-in, which a stream's
# address carries, never goes over the network. Every address in a reply there is changed to these. Bonjour says where
# the door is, as _prism-tv._tcp with the server's address on the network.
TV_KINDS = ('appletv', 'googletv', 'lgtv')
HOME_KINDS = TV_KINDS + ('iphone', 'ipad')     # Who connects at the home network's door.
TV_ACTIONS = frozenset({
    'ping', 'screen', 'library', 'episodes', 'episodeStill', 'movieLogo', 'search', 'title', 'genres', 'abouts', 'serverInfo',
    'play', 'played', 'link', 'thumbnails', 'subtitles', 'markWatched', 'leaveWatching', 'preferences', 'setPreferences',
    'removeDevice', 'downloads', 'pictures', 'services', 'books', 'bookLibrary',
    'browse', 'requests', 'about', 'request', 'person', 'chart', 'explore', 'pause', 'resume', 'remove',
    'bookAbout', 'bookLibraryCover',
})
LAN = STATE / 'lan'
TOKENS = ('api_key', 'apikey')     # How Jellyfin's addresses carry its sign-in, as names are compared in lower case.
LAN_PLAYS = {}     # A stream key: (where Jellyfin is, its sign-in, the folder the key reaches, when it was last read).
LAN_PLAYS_LOCK = threading.Lock()
LAN_PLAY_HOURS = 12
# The requests to connect asked at this door, by id: the address that asked, which alone may wait on the answer or call it
# off here, so no other device on the network collects a key it didn't ask for.
LAN_JOINS = {}
LAN_JOINS_LOCK = threading.Lock()


def lan_certificate():
    """This server's own certificate for the home network, made the first time: a TV pins it when it connects."""
    LAN.mkdir(mode=0o700, parents=True, exist_ok=True)
    certificate, key = LAN / 'cert.pem', LAN / 'key.pem'
    if not (certificate.exists() and key.exists()):
        openssl = shutil.which('openssl') or '/usr/bin/openssl'
        subprocess.run([openssl, 'ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', str(key)],
                       check=True, capture_output=True, timeout=30)
        os.chmod(key, 0o600)
        subprocess.run([openssl, 'req', '-new', '-x509', '-sha256', '-key', str(key), '-out', str(certificate), '-days', '7300',
                        '-subj', '/CN=Prism'], check=True, capture_output=True, timeout=30)
    return certificate, key


def is_nearby(address):
    """An address on a private network: the home network's, or this Mac itself. Not the tailnet's, which has its own door."""
    try:
        ip = ipaddress.ip_address(str(address).split('%')[0])
    except ValueError:
        return False
    if ip.version == 6 and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    if ip in ipaddress.ip_network('100.64.0.0/10') or ip in ipaddress.ip_network('fd7a:115c:a1e0::/48'):
        return False
    return ip.is_loopback or ip.is_link_local or ip.is_private


def lan_address():
    """This server's address on its home network, the one its default route leaves by, or ''. Nothing is sent."""
    with contextlib.suppress(OSError), socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        probe.connect(('192.0.2.1', 9))
        address = probe.getsockname()[0]
        return address if is_nearby(address) and not ipaddress.ip_address(address).is_loopback else ''
    return ''


def lan_stream_port():
    return OPTIONS.lan_stream_port or (OPTIONS.lan_port + 1 if OPTIONS.lan_port else 0)


def lan_play(origin, token, folder):
    """The key a TV reads this stream's folder by, the same one for the same stream."""
    now = time.time()
    with LAN_PLAYS_LOCK:
        for key, (o, t, f, used) in list(LAN_PLAYS.items()):
            if now - used > LAN_PLAY_HOURS * 3600:
                del LAN_PLAYS[key]
            elif (o, t, f) == (origin, token, folder):
                return key
        if len(LAN_PLAYS) >= 500:
            del LAN_PLAYS[min(LAN_PLAYS, key=lambda k: LAN_PLAYS[k][3])]
        key = secrets.token_urlsafe(24)
        LAN_PLAYS[key] = (origin, token, folder, now)
        return key


def stream_hosts():
    """Where the helper's addresses for a device's player point: this server on the tailnet, or itself."""
    return {h for h in (CONFIG.get('streamHost'), '127.0.0.1', 'localhost') if h}


def stream_ports():
    """The ports the helper's addresses for a player name: Jellyfin's and Audiobookshelf's, as the server's settings
    say, and this door's own. None, any, for a stand-in, which has no settings."""
    try:
        settings = json.loads((STATE / 'settings.json').read_text())
    except (OSError, ValueError):
        return None
    ports = {OPTIONS.port, OPTIONS.forwarded_port}
    for part in ('jellyfin', 'audiobookshelf'):
        found = settings.get(part) if isinstance(settings, dict) else None
        if isinstance(found, dict):
            with contextlib.suppress(TypeError, ValueError):
                ports.add(int(found.get('streamPort')))
            with contextlib.suppress(TypeError, ValueError):
                ports.add(urllib.parse.urlsplit(str(found.get('url') or '')).port)
    return {p for p in ports if p}


def lan_url(url, host, base=None):
    """One of the helper's addresses for a player, as a TV on the home network reads it (above), or with `base` as a
    device reads it through the public door, at that origin. Others stay."""
    if not isinstance(url, str) or not url.startswith('http://'):
        return url
    try:
        parts = urllib.parse.urlsplit(url)
        port = parts.port
    except ValueError:
        return url
    # Only where the helper sends a player: never another of this Mac's own services, whatever a title's words say.
    ports = stream_ports()
    if parts.hostname not in stream_hosts() or not port or (ports is not None and port not in ports):
        return url
    where = base or f"http://{f'[{host}]' if ':' in host else host}:{lan_stream_port()}"
    if AWAY_PATH.fullmatch(parts.path) or re.fullmatch(r'/away/[A-Za-z0-9_-]{32}/(sdr/)?', parts.path):
        return where + parts.path
    query = urllib.parse.parse_qsl(parts.query, keep_blank_values=True)
    token = tuple((k, v) for k, v in query if k.lower() in TOKENS)
    if not token and parts.port in {OPTIONS.port, OPTIONS.forwarded_port}:
        return url     # This door's own, which a TV has no use for.
    # Its folder as Jellyfin names a title's (/videos/<id>/), its subtitles and pieces within it: with Jellyfin's sign-in,
    # only a title's. Never all of it. Audiobookshelf's book in one file is one listening session's
    # (/public/session/<id>/track/1), and in several, the session's HLS (/hls/<id>/); never every session's.
    depth = 3 if parts.path.startswith('/public/session/') else 2
    folder = '/' + ''.join(f'{part}/' for part in parts.path.split('/')[1:-1][:depth])
    if (folder == '/' or not within(parts.path, folder)
            or depth == 3 and not re.fullmatch(r'/public/session/[A-Za-z0-9_-]{8,64}/', folder)
            or token and not re.fullmatch(r'/videos/([0-9a-f]{32}|[0-9a-f-]{36})/', folder, re.IGNORECASE)):
        return ''
    key = lan_play(f'http://{parts.netloc}', token, folder)
    rest = urllib.parse.urlencode([(k, v) for k, v in query if k.lower() not in TOKENS])
    return f'{where}/play/{key}{parts.path}' + (f'?{rest}' if rest else '')


def within(path, folder):
    """Whether an address's path is in this folder as Jellyfin reads it too: no '.' or '..' (which Jellyfin's server
    takes out before it looks), no empty part, nothing escaped that could be one."""
    names = path.split('/')[1:]
    return (path.startswith(folder) and all(name not in ('', '.', '..') for name in names[:-1])
            and names[-1] not in ('.', '..') and '%' not in path and '\\' not in path)


def lan_untold():
    """What a TV on the home network isn't told, wherever a reply has it: who owns the server, and where it is on the
    tailnet. For the owner's devices there."""
    return frozenset(str(v) for v in (CONFIG.get('login'), CONFIG.get('streamHost'), CONFIG.get('address')) if v)


def lan_strings(value, host, untold=frozenset(), base=None):
    """A reply with each of its addresses changed by lan_url, and any words with something untold (above) in them left
    out, as a list's item or a dictionary's entry."""
    if isinstance(value, dict):
        kept = ((k, lan_strings(v, host, untold, base)) for k, v in value.items())
        return {k: v for k, v in kept if v is not UNTOLD}
    if isinstance(value, list):
        return [v for v in (lan_strings(v, host, untold, base) for v in value) if v is not UNTOLD]
    changed = lan_url(value, host, base)
    return UNTOLD if isinstance(changed, str) and any(word in changed for word in untold) else changed


UNTOLD = object()     # What lan_strings leaves out.


def lan_playlist(text, host, folder_url=None, base=None):
    """An HLS playlist for a TV: its addresses changed by lan_url, and Jellyfin's sign-in taken out of those it names
    relative to itself, as this door adds it to each it passes on.
    Jellyfin's list of streams offers an HDR title as it is and as SDR copies it makes (HEVC and H.264) at the same
    bitrate, all under one play session, and keeps one encoding a session, under one set of piece names: a player that
    reads two of them, as Media3's starts on one and moves to another once it has measured the network, gets one's
    pieces for the other's, and at another place in the title (they are cut differently). So each version after the
    first plays under a session of its own, which Jellyfin ends a minute after it is last read."""
    def changed(address, version=1):
        if address.startswith('http://'):
            return lan_url(address, host, base)
        if '?' in address:
            path, _, query = address.partition('?')
            kept = [(k, f'{v}-{version}' if version > 1 and v and k.lower() == 'playsessionid' else v)
                    for k, v in urllib.parse.parse_qsl(query, keep_blank_values=True) if k.lower() not in TOKENS]
            return path + (f'?{urllib.parse.urlencode(kept)}' if kept else '')
        return address
    lines, versions, listed = [], 0, False
    for line in text.splitlines():
        if line.startswith('#'):
            line = re.sub(r'URI="([^"]+)"', lambda found: f'URI="{changed(found.group(1))}"', line)
            listed = listed or line.startswith('#EXT-X-STREAM-INF:')
        elif line.strip():
            versions += listed
            line = changed(line.strip(), versions if listed else 1)
            listed = False
        lines.append(line)
    return '\n'.join(lines) + '\n'


# Where a piece of Jellyfin's HLS is, and the most of one read before it is passed on: its moof, which holds its
# times, comes in its first few KB.
HLS_PIECE = re.compile(r'/hls1/[^/]+/\d{1,6}\.mp4\Z')
PIECE_HEAD = 1 << 20


def piece_head(answer):
    """A piece's opening boxes, read from Jellyfin's answer through its first moof, or up to its first mdat."""
    head = b''
    while len(head) < PIECE_HEAD:
        at = 0
        while at + 8 <= len(head):
            size, kind = struct.unpack_from('>I4s', head, at)
            if size == 1:
                if at + 16 > len(head):
                    break
                size = struct.unpack_from('>Q', head, at + 8)[0]
            if size < 8 or kind == b'mdat' or kind == b'moof' and at + size <= len(head):
                return head
            if at + size > len(head):
                break
            at += size
        chunk = answer.read(min(1 << 16, PIECE_HEAD - len(head)))
        if not chunk:
            break
        head += chunk
    return head


def at_zero(head):
    """A piece's opening boxes with any time in them below 0 made 0, the same length. Jellyfin keeps the original's
    times (-copyts), and a sound it converts opens with the encoder's delay: from the start of a title, 256 samples
    before 0 for AC-3 and E-AC-3, 1,024 for AAC. The first piece holds that time as an unsigned number, its top bit
    set, and Google TV's player refuses the stream for it ("io unspecified"). Its sound starts 5 to 21 ms late instead.
    The times are a tfdt's (a track's start in a moof) and a sidx's (the piece's start), in their 64-bit version."""
    data = bytearray(head)

    def walk(start, end, parent):
        at = start
        while at + 8 <= end:
            size, kind = struct.unpack_from('>I4s', data, at)
            header = 8
            if size == 1 and at + 16 <= end:
                size, header = struct.unpack_from('>Q', data, at + 8)[0], 16
            if size < header or at + size > end:
                return
            field = {(b'traf', b'tfdt'): 4, (None, b'sidx'): 12}.get((parent, kind))     # Past version and flags.
            if kind in (b'moof', b'traf'):
                walk(at + header, at + size, kind)
            elif field and data[at + header] == 1 and at + header + field + 8 <= at + size:
                place = at + header + field
                if data[place] & 0x80:
                    data[place:place + 8] = bytes(8)
            at += size
    walk(0, len(data), None)
    return bytes(data)


def lan_host(handler):
    """This server's address as a TV reached it, for the addresses in the replies to it: the address its request
    names, as an emulator reaches the Mac by one of its own, or else the one it connected to."""
    named = urllib.parse.urlsplit('//' + (handler.headers.get('Host') or '')).hostname or ''
    with contextlib.suppress(ValueError):
        return str(ipaddress.ip_address(named))
    return handler.connection.getsockname()[0]


class LanServer(Server):
    """The home network's door, or its streams: an address that isn't nearby is closed at once, unanswered. With a
    context, each connection is HTTPS, its handshake made on its own thread."""
    def __init__(self, address, handler, context=None):
        self.context = context
        super().__init__(address, handler)

    def verify_request(self, request, client_address):
        return is_nearby(client_address[0])

    def finish_request(self, request, client_address):
        if self.context is None:
            return super().finish_request(request, client_address)
        request.settimeout(20)
        try:
            secured = self.context.wrap_socket(request, server_side=True)
        except (ssl.SSLError, OSError):
            return
        try:
            self.RequestHandlerClass(secured, client_address, self)
        finally:
            with contextlib.suppress(OSError):
                secured.close()


class LanDoor(Door):
    """The home network's door (above), for TVs, iPhones and iPads."""
    rewriting = False
    trimming = False

    def login(self):
        return None

    def address(self):
        return self.client_address[0]

    def is_his(self):
        return True     # The server answered a nearby address only.

    def host(self):
        return lan_host(self)

    joining = False

    def reply(self, status, body, kind='application/json'):
        if status == 200 and (self.rewriting or self.trimming or self.joining):
            with contextlib.suppress(ValueError, TypeError, AttributeError):
                reply = json.loads(body)
                data = reply.get('data')
                if self.joining and isinstance(data, dict) and isinstance(data.get('id'), str):
                    with LAN_JOINS_LOCK:
                        if len(LAN_JOINS) >= 200:
                            LAN_JOINS.pop(next(iter(LAN_JOINS)))
                        LAN_JOINS[data['id']] = self.client_address[0]
                if self.trimming and isinstance(data, dict):
                    # Who owns the server and its tailnet address are for the owner's devices on the tailnet.
                    reply['data'] = {**{k: v for k, v in data.items() if k not in ('owner', 'address')}, 'door': 'home',
                                     **({'kinds': [k for k in data['kinds'] if k in HOME_KINDS]}
                                        if isinstance(data.get('kinds'), list) else {})}
                if self.rewriting:
                    # Who else is asking to connect, and their numbers, are not a TV's: in Downloads' reply, also as a
                    # screen's answer. A phone allows them, as on the tailnet.
                    for answer in [data, *(data.get('answers') or [] if isinstance(data, dict) else [])] * (not self.phone()):
                        if isinstance(answer, dict):
                            answer.pop('joining', None)
                            if isinstance(answer.get('data'), dict):
                                answer['data'].pop('joining', None)
                    reply = lan_strings(reply, self.host(), lan_untold())
                body = json.dumps(reply).encode()
        super().reply(status, body, kind)

    def asked_here(self, path):
        """Whether this address asked to connect by this request id at this door (LAN_JOINS)."""
        with LAN_JOINS_LOCK:
            if LAN_JOINS.get(path[6:]) == self.client_address[0]:
                return True
        self.refuse(404, 'Unknown address.')
        return False

    def refuse_kind(self):
        self.refuse(403, 'On the home network only a TV, an iPhone or an iPad connects. Connect this device with Tailscale.')

    def has_key(self):
        """As the tailnet's, but a stand-in's call without a key is refused too, as a server's is, and a Mac's key is."""
        if not self.headers.get('Authorization', '').startswith('Bearer '):
            self.refuse(401, f'This device isn’t connected to {server_name()}. Connect it again.')
            return False
        if not super().has_key():
            return False
        if self.kind() not in HOME_KINDS:
            self.refuse_kind()
            return False
        return True

    def kind(self):
        """What the key's device is. One that names none is a phone's, as caller() takes it (paired before Connect); a
        stand-in's code pairing gives a key that names no device, taken for a TV's there."""
        return (self.device or {}).get('kind') or ('appletv' if STAND_IN and not self.device else 'iphone')

    def phone(self):
        """Whether the key checked is an iPhone's or an iPad's, which does here what it does on the tailnet."""
        return self.kind() in ('iphone', 'ipad')

    def do_HEAD(self):
        self.close_connection = True
        self.send_response(404)
        self.send_header('Content-Length', '0')
        self.end_headers()

    def do_GET(self):
        parts = urllib.parse.urlsplit(self.path)
        path = parts.path
        if path == '/hello':
            self.trimming = True
            return self.run(HELPER + ['--hello'], b'', timeout=60)
        if re.fullmatch('/join/[0-9a-f]{8}', path):
            if self.asked_here(path):
                self.run(HELPER + ['--join-wait', path[6:]], b'', timeout=JOIN_WAIT)
            return
        if path == '/save':     # A phone's download, over HTTPS, as its key goes with it.
            if self.has_key() and self.phone_only() and (given := self.save_request(parts.query)) is not None:
                self.save(given)
            return
        self.refuse(404, 'Unknown address.')

    def do_DELETE(self):
        parts = urllib.parse.urlsplit(self.path)
        path = parts.path
        if path == '/save':
            if self.has_key() and self.phone_only() and (given := self.save_request(parts.query)) is not None:
                self.forget_save(given)
            return
        if not re.fullmatch('/join/[0-9a-f]{8}', path):
            return self.refuse(404, 'Unknown address.')
        if self.asked_here(path):
            self.run(HELPER + ['--join-cancel', path[6:]], b'', timeout=60)

    def join(self, given):
        """As the tailnet's, marked as asked on the home network, which the devices that allow it say."""
        try:
            fields = json.loads(given)
            asked = {'name': fields['name'], 'model': fields.get('model', ''), 'kind': fields['kind']}
        except (ValueError, KeyError, TypeError, AttributeError):
            return self.refuse(400, 'A device asking to connect gives its name and what it is.')
        self.run(HELPER + ['--join'], json.dumps({**asked, 'address': self.address(), 'home': True}).encode(), timeout=60)

    def phone_only(self):
        """Whether an iPhone's or an iPad's key was checked, refusing a TV's."""
        if self.phone():
            return True
        self.refuse(403, 'A TV can’t do that on the home network.')
        return False

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        # Read before any refusal: closing HTTPS with a body unread resets the connection, and the TV gets no answer.
        given = self.body()
        if given is None:
            return
        if path not in ('/call', '/pair', '/join'):
            return self.refuse(404, 'Unknown address.')
        if path == '/call' and not self.has_key():
            return
        try:
            fields = json.loads(given)
        except ValueError:
            fields = None
        if not isinstance(fields, dict):
            return self.refuse(400, 'The request is not one the server reads.')
        if path == '/call':
            action = fields.get('action')
            if not self.phone() and action not in TV_ACTIONS:
                return self.refuse(403, 'A TV can’t do that on the home network.')
            if not self.phone() and action == 'removeDevice' and self.device and fields.get('id') != self.device.get('id'):
                return self.refuse(403, 'A TV can only remove itself.')
            self.rewriting = True
        elif fields.get('kind') not in HOME_KINDS:
            return self.refuse_kind()
        self.joining = path == '/join'
        self.posted(path, given)


class LanStream(Door):
    """Where a TV on the home network reads its streams (above): plain HTTP, each address carrying its stream's key."""
    def may_stream(self):
        return True     # The address is the key: an unknown one is refused for not being found.

    def stream_base(self):
        """The origin the addresses in a playlist are changed to: None for this door's own (lan_url's)."""
        return None

    def asked(self):
        """As the tailnet's, with a stream of Jellyfin's key kept out of the log too."""
        return re.sub('/play/[^/]+', '/play/…', super().asked())

    def send_file(self, path, kind, head, quiet=False):
        if kind != 'application/vnd.apple.mpegurl':
            return super().send_file(path, kind, head, quiet)
        try:
            text = Path(path).read_text()
        except OSError:
            return self.refuse(404, 'This stream has ended. Play it again.')
        body = lan_playlist(text, lan_host(self), base=self.stream_base()).encode()
        if not quiet:
            note(f'{self.asked()} 200')
        if not head:
            return self.reply(200, body, kind)
        self.send_response(200)     # A player asking only what it is: the headers, and no playlist after them.
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()

    def end_headers(self):
        # An LG TV's player reads a stream from its app's own page, which isn't this address, so each reply says any
        # page may read it: the address is the stream's key, told only to the TV that played it.
        self.send_header('Access-Control-Allow-Origin', '*')
        super().end_headers()

    def do_OPTIONS(self):
        """What a page asks before it reads part of a stream (Range): yes, to read."""
        self.send_response(204)
        self.send_header('Access-Control-Allow-Methods', 'GET, HEAD')
        self.send_header('Access-Control-Allow-Headers', 'Range, If-Range')
        self.send_header('Access-Control-Max-Age', '600')
        self.send_header('Content-Length', '0')
        self.end_headers()

    def do_HEAD(self):
        self.do_GET(head=True)

    def do_POST(self):
        self.refuse(404, 'Unknown address.')

    do_DELETE = do_POST

    def do_GET(self, head=False):
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith('/away/'):
            return self.away(head=head)
        if path.startswith('/play/'):
            return self.passed_on(head)
        self.refuse(404, 'Unknown address.')

    def passed_on(self, head):
        """A stream of Jellyfin's, read for the TV with Jellyfin's sign-in added here, within its key's folder."""
        parts = urllib.parse.urlsplit(self.path)
        found = re.fullmatch(r'/play/([A-Za-z0-9_-]{32})(/[^?#]*)', parts.path)
        with LAN_PLAYS_LOCK:
            known = found and LAN_PLAYS.get(found.group(1))
            if known:
                LAN_PLAYS[found.group(1)] = (*known[:3], time.time())
        if not known:
            return self.refuse(404, 'This stream has ended. Play it again.')
        origin, token, folder, _ = known
        wanted = found.group(2)
        if not within(wanted, folder):
            return self.refuse(404, 'Unknown address.')
        query = [(k, v) for k, v in urllib.parse.parse_qsl(parts.query, keep_blank_values=True) if k.lower() not in TOKENS]
        query = urllib.parse.urlencode(query + list(token))
        address = origin + wanted + (f'?{query}' if query else '')
        asked = urllib.request.Request(address, method='HEAD' if head else 'GET',
                                       headers={k: self.headers[k] for k in ('Range', 'If-Range') if self.headers.get(k)})
        try:
            answer = urllib.request.urlopen(asked, timeout=30)
        except urllib.error.HTTPError as error:
            answer = error
        except (OSError, ValueError):
            return self.refuse(502, f'{server_name()} isn’t streaming that now.')
        with answer:
            note(f'{self.asked()} {answer.status}')
            kind = answer.headers.get('Content-Type') or 'application/octet-stream'
            if 'mpegurl' in kind.lower() or wanted.endswith('.m3u8'):
                text = answer.read().decode('utf-8', 'replace')
                body = lan_playlist(text, lan_host(self), base=self.stream_base()).encode()
                self.send_response(answer.status)
                self.send_header('Content-Type', kind)
                self.send_header('Content-Length', str(len(body)))
                self.send_header('Cache-Control', 'no-store')
                self.end_headers()
                if not head:
                    self.wfile.write(body)
                return
            self.send_response(answer.status)
            for name in ('Content-Type', 'Content-Length', 'Content-Range', 'Accept-Ranges', 'ETag', 'Last-Modified'):
                if answer.headers.get(name):
                    self.send_header(name, answer.headers[name])
            if not answer.headers.get('Content-Length'):
                self.close_connection = True
            self.end_headers()
            if head:
                return
            try:
                # A piece from its start: any time in it below 0 made 0 (at_zero).
                if HLS_PIECE.search(wanted) and (answer.status == 200 or answer.status == 206
                        and (answer.headers.get('Content-Range') or '').startswith('bytes 0-')):
                    self.wfile.write(at_zero(piece_head(answer)))
                shutil.copyfileobj(answer, self.wfile, 1 << 20)
            except (BrokenPipeError, ConnectionResetError, TimeoutError):
                self.close_connection = True


# The public door (--public-port), for an iPhone or iPad without Tailscale: the same calls as on the tailnet, over the
# internet. It listens on 127.0.0.1 alone, plain HTTP, behind an HTTPS proxy on this Mac that gives it a public address
# (--public-url): Tailscale Funnel, `tailscale funnel --bg --https=8443 http://127.0.0.1:<port>`, or the owner's own. There
# is no Tailscale login to check, so a device's key is the whole check: /call, /save and DELETE /save need a key of an
# iPhone's or an iPad's (a Mac's or a TV's is refused: a Mac runs the helper as the owner, and the TVs have their own
# door); /hello tells only the server's name and what it has, with no owner, address or pictures from its library;
# /pair and /join are limited for each address that asks (the helper's five tries for a code stand too); an ask to
# connect is marked as coming from the internet for the devices that allow it, and only the device that asked, by the
# ticket it was given with its number, waits on the answer or calls it off. Streams are read through this door at the
# same public address, as the home network's door reads them for TVs: Jellyfin's and Audiobookshelf's under a key of
# their own without Jellyfin's sign-in (/play/<key>/), the server's own encodings by theirs (/away/<key>/). Every address
# in a reply is changed to these, and who owns the server and where it is on the tailnet aren't told.
PUBLIC_KINDS = ('iphone', 'ipad')
PUBLIC_TICKET = 'Prism-Ticket'
# A request to connect asked here, by id: a hash of the ticket its device was given, and until when it counts. Kept in
# a file too, so a device waiting while the front door starts again still collects its answer.
PUBLIC_JOINS = {}
PUBLIC_JOINS_FILE = STATE / 'public-joins.json'
PUBLIC_JOINS_LOCK = threading.Lock()
PUBLIC_WINDOW = 600     # Seconds.
# Asked from one network (an IPv4 address, or an IPv6 /64, which one device can move around in) within PUBLIC_WINDOW,
# and from all of them together: the helper's own limits (two asks to connect waiting from the internet at once, five
# wrong codes) are for the owner's devices, and a code tried here doesn't count toward those.
PUBLIC_MOST = {'/join': 5, '/pair': 10}
PUBLIC_MOST_ALL = {'/join': 30, '/pair': 60}
PUBLIC_ASKED = {}     # (path, network, or '*' for all): the times it was asked.
PUBLIC_ASKED_LOCK = threading.Lock()
PUBLIC_HELLO_SECONDS = 60     # /hello is answered from its last reply this long: anyone can ask it, as often as they like.
PUBLIC_HELLO = []     # [when, body]
PUBLIC_HELLO_LOCK = threading.Lock()


def public_network(address):
    """Who asks, for the limits: an IPv4 address, or an IPv6 address's /64."""
    with contextlib.suppress(ValueError):
        ip = ipaddress.ip_address(address)
        if ip.version == 6 and ip.ipv4_mapped:
            return str(ip.ipv4_mapped)
        return str(ipaddress.ip_network(f'{ip}/64', strict=False)) if ip.version == 6 else str(ip)
    return address


def public_allows(path, address):
    """Whether this network may ask this now, with all of them together, counting it if so. Forgets those that stopped
    asking."""
    now = time.monotonic()
    keys = ((path, public_network(address)), (path, '*'))
    with PUBLIC_ASKED_LOCK:
        for known in [k for k, times in PUBLIC_ASKED.items() if now - times[-1] > PUBLIC_WINDOW]:
            del PUBLIC_ASKED[known]
        counted = {key: [t for t in PUBLIC_ASKED.get(key, []) if now - t <= PUBLIC_WINDOW] for key in keys}
        allowed = len(counted[keys[0]]) < PUBLIC_MOST[path] and len(counted[keys[1]]) < PUBLIC_MOST_ALL[path]
        for key, times in counted.items():
            PUBLIC_ASKED[key] = times + [now] * allowed
        return allowed


def public_joins():
    """PUBLIC_JOINS, once read from its file, without those that ended. Under PUBLIC_JOINS_LOCK."""
    if not PUBLIC_JOINS:
        with contextlib.suppress(OSError, ValueError, TypeError, AttributeError):
            PUBLIC_JOINS.update({str(k): (str(v[0]), float(v[1])) for k, v in json.loads(PUBLIC_JOINS_FILE.read_text()).items()})
    now = time.time()
    for ended in [k for k, (_, until) in PUBLIC_JOINS.items() if until < now]:
        del PUBLIC_JOINS[ended]
    return PUBLIC_JOINS


def keep_public_joins():
    """Writes PUBLIC_JOINS to its file, only this user's to read. Under PUBLIC_JOINS_LOCK."""
    with contextlib.suppress(OSError):
        made = PUBLIC_JOINS_FILE.with_suffix('.new')
        made.write_text(json.dumps({k: list(v) for k, v in PUBLIC_JOINS.items()}))
        os.chmod(made, 0o600)
        os.replace(made, PUBLIC_JOINS_FILE)


def public_untold():
    """What a device at the public door isn't told: who owns the server, and its tailnet address. Not the server's ts.net
    name, which the public address may share: on a tagged server, such as a VPS, Tailscale gives that name as the login
    too, and leaving out every word with it in would leave out every address the door gives."""
    shown = (urllib.parse.urlsplit(PUBLIC_URL or '').hostname or '').lower()
    return frozenset(str(v) for v in (CONFIG.get('login'), CONFIG.get('streamHost')) if v and str(v).lower() not in shown)


class PublicServer(Server):
    """The public door's server: only its HTTPS proxy, on this Mac, connects; any other address is closed at once."""
    def verify_request(self, request, client_address):
        with contextlib.suppress(ValueError):
            return ipaddress.ip_address(client_address[0].split('%')[0]).is_loopback
        return False


class PublicDoor(LanStream):
    """The public door (above)."""
    rewriting = trimming = joining = waiting = False

    def login(self):
        return None

    def is_his(self):
        return True     # The key is the check, where there is one.

    def address(self):
        """The device's own address, as its proxy adds it last to X-Forwarded-For, for the limits, the helper's idea of
        where a stream starts, and the devices that allow an ask. The proxy's own, if it names none."""
        forwarded = self.headers.get('X-Forwarded-For', '').split(',')[-1].strip()
        with contextlib.suppress(ValueError):
            return str(ipaddress.ip_address(forwarded))
        return self.client_address[0]

    def stream_base(self):
        return PUBLIC_URL

    def asked(self):
        return re.sub('/play/[^/]+', '/play/…', Door.asked(self))

    def end_headers(self):
        Door.end_headers(self)     # No page elsewhere reads this door: no Access-Control-Allow-Origin.

    def reply(self, status, body, kind='application/json'):
        if status == 200 and (self.rewriting or self.trimming or self.joining or self.waiting):
            try:
                body = self.changed(body)
            except (ValueError, TypeError, AttributeError, KeyError):
                # Never the reply as it was, with what this door leaves out.
                return self.refuse(502, f'{server_name()} sent a reply this address can’t pass on.')
        Door.reply(self, status, body, kind)

    def changed(self, body):
        """The helper's reply as this door gives it (above)."""
        reply = json.loads(body)
        data = reply.get('data')
        if self.joining and isinstance(data, dict) and isinstance(data.get('id'), str):
            ticket = secrets.token_urlsafe(24)
            with PUBLIC_JOINS_LOCK:
                joins = public_joins()
                if len(joins) >= 200:
                    joins.pop(min(joins, key=lambda k: joins[k][1]))
                joins[data['id']] = (hashlib.sha256(ticket.encode()).hexdigest(), float(data.get('expires') or 0) + 60)
                keep_public_joins()
            # Not how many devices the owner has, which the wait's words name.
            data.update(ticket=ticket, devices={})
        if self.waiting and isinstance(data, dict):
            data.pop('by', None)     # Not the name of the owner's device that said no.
        if self.trimming and isinstance(data, dict):
            reply['data'] = {**{k: v for k, v in data.items() if k not in ('owner', 'address')},
                             'posters': [], 'backdrops': [], 'door': 'public',
                             **({'kinds': [k for k in data['kinds'] if k in PUBLIC_KINDS]}
                                if isinstance(data.get('kinds'), list) else {})}
        if self.rewriting:
            reply = lan_strings(reply, None, public_untold(), PUBLIC_URL)
        body = json.dumps(reply).encode()
        if self.trimming and reply.get('ok') is True:
            PUBLIC_HELLO[:] = [time.monotonic(), body]
        return body

    def has_key(self):
        """A key of an iPhone's or an iPad's. One that names no kind is a phone's, as caller() takes it: paired before
        Connect, or the stand-in's own."""
        if not self.headers.get('Authorization', '').startswith('Bearer '):
            self.refuse(401, f'This device isn’t connected to {server_name()}. Connect it again.')
            return False
        if not Door.has_key(self):
            return False
        if ((self.device or {}).get('kind') or 'iphone') not in PUBLIC_KINDS:
            self.refuse_kind()
            return False
        return True

    def refuse_kind(self):
        self.refuse(403, 'Over the internet only an iPhone or an iPad connects. Connect this device with Tailscale, '
                         'or on the home network.')

    def ticketed(self, path):
        """Whether this request carries the ticket given with this ask to connect, here (PUBLIC_JOINS)."""
        with PUBLIC_JOINS_LOCK:
            kept = public_joins().get(path[6:])
        given = hashlib.sha256(self.headers.get(PUBLIC_TICKET, '').encode()).hexdigest()
        if kept and hmac.compare_digest(given.encode(), kept[0].encode()):
            return True
        self.refuse(404, 'Unknown address.')
        return False

    def join(self, given):
        """As the tailnet's, marked as asked from the internet."""
        try:
            fields = json.loads(given)
            asked = {'name': fields['name'], 'model': fields.get('model', ''), 'kind': fields['kind']}
        except (ValueError, KeyError, TypeError, AttributeError):
            return self.refuse(400, 'A device asking to connect gives its name and what it is.')
        self.run(HELPER + ['--join'], json.dumps({**asked, 'address': self.address(), 'public': True}).encode(), timeout=60)

    def do_HEAD(self):
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith(('/away/', '/play/')):
            return LanStream.do_GET(self, head=True)
        self.close_connection = True
        self.send_response(404)
        self.send_header('Content-Length', '0')
        Door.end_headers(self)

    def do_OPTIONS(self):
        self.refuse(404, 'Unknown address.')

    def do_GET(self):
        parts = urllib.parse.urlsplit(self.path)
        if parts.path.startswith(('/away/', '/play/')):
            return LanStream.do_GET(self)
        if parts.path == '/hello':
            # One at a time while its last reply is too old; the rest then get the new one.
            with PUBLIC_HELLO_LOCK:
                if PUBLIC_HELLO and time.monotonic() - PUBLIC_HELLO[0] < PUBLIC_HELLO_SECONDS:
                    return Door.reply(self, 200, PUBLIC_HELLO[1])
                self.trimming = True
                return self.run(HELPER + ['--hello'], b'', timeout=60)
        if re.fullmatch('/join/[0-9a-f]{8}', parts.path):
            if self.ticketed(parts.path):
                self.waiting = True
                self.run(HELPER + ['--join-wait', parts.path[6:]], b'', timeout=JOIN_WAIT)
            return
        if parts.path != '/save':
            return self.refuse(404, 'Unknown address.')
        if self.has_key() and (given := self.save_request(parts.query)) is not None:
            self.save(given)

    def do_DELETE(self):
        parts = urllib.parse.urlsplit(self.path)
        if parts.path == '/save':
            if self.has_key() and (given := self.save_request(parts.query)) is not None:
                self.forget_save(given)
            return
        if not re.fullmatch('/join/[0-9a-f]{8}', parts.path):
            return self.refuse(404, 'Unknown address.')
        if self.ticketed(parts.path):
            with PUBLIC_JOINS_LOCK:
                public_joins().pop(parts.path[6:], None)
                keep_public_joins()
            self.run(HELPER + ['--join-cancel', parts.path[6:]], b'', timeout=60)

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        # Read before any refusal, as the home network's door does: a connection closed with a body unread is reset, and
        # the proxy may pass on no answer.
        given = self.body()
        if given is None:
            return
        if path not in ('/call', '/pair', '/join'):
            return self.refuse(404, 'Unknown address.')
        if path == '/call' and not self.has_key():
            return
        try:
            fields = json.loads(given)
        except ValueError:
            fields = None
        if not isinstance(fields, dict):
            return self.refuse(400, 'The request is not one the server reads.')
        if path == '/call':
            self.rewriting = True
        elif fields.get('kind') not in PUBLIC_KINDS:
            return self.refuse_kind()
        # What reaches the helper without a key is counted for each network, and for all of them.
        elif not public_allows(path, self.address()):
            return self.refuse(429, 'Too many tries from this network. Try again in a few minutes.')
        if path == '/pair' and not STAND_IN:
            # Its wrong tries don't end the code (helper.py's redeem), where the tailnet's and the TVs' do.
            return self.run(HELPER + ['--redeem-public'], given)
        self.joining = path == '/join'
        self.posted(path, given)


def advertise(port, address, service='_mediamanager._tcp'):
    """Says on the local network where the front door is, while it runs: dns-sd under the server's name, with the
    tailnet address and port a phone connects to (Tailscale is still needed) and the Mac's model for the row that lists it.
    The home network's door for TVs is said the same way as _prism-tv._tcp, with the server's address on that network,
    found again each time (`address` is then how to find it): a Mac can start before its network is up, or move to
    another address. Started again if it ends, or the server is renamed or moves."""
    model = 'MacBook Pro' if STAND_IN else str(CONFIG.get('model') or '')[:60]     # As the stand-in's devices say.
    running, said = None, None
    while True:
        name = os.environ.get('MEDIA_MANAGER_STAND_IN_NAME', 'Media Server') if STAND_IN else server_name()     # As the stand-in names itself.
        where = address() if callable(address) else address
        if running is not None and running.poll() is None and (name, where) != said:
            running.terminate()
            running = None
        if where and (running is None or running.poll() is not None):
            said = (name, where)
            text = [f'ip={where}', f'port={port}', 'v=1'] + ([f'model={model}'] if model else [])
            with contextlib.suppress(OSError):
                running = subprocess.Popen(['/usr/bin/dns-sd', '-R', name, service, 'local', str(port), *text],
                                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                ADVERTISING.append(running)
        time.sleep(30)


ADVERTISING = []
WARM_EVERY, QUICK_EVERY, IN_USE = 600, 60, 300     # Seconds.


def read_ahead():
    """Has the helper read ahead what the screens open with (helper.py --warm): everything every ten minutes, and the
    library, the books and the downloads' pictures every minute while a device has opened a screen in the last five
    (the helper touches ready/asked). One at a time: the helper skips a run while another is going."""
    last = 0
    time.sleep(20)
    while True:
        now = time.time()
        try:
            asked = (STATE / 'ready' / 'asked').stat().st_mtime
        except OSError:
            asked = 0
        kind = [] if now - last >= WARM_EVERY else ['quick'] if now - asked < IN_USE else None
        if kind is not None:
            last = now if not kind else last
            with contextlib.suppress(OSError):
                worker = subprocess.Popen(HELPER + ['--warm', *kind], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                          stderr=subprocess.DEVNULL, env=helper_environment(''), start_new_session=True)
                threading.Thread(target=worker.wait, daemon=True).start()
        time.sleep(QUICK_EVERY)


def watch_python():
    while PYTHON.exists():
        time.sleep(60)
    note('Python was upgraded: starting again on the new one.')
    stop()


def stop(*_):
    """launchd and tests end the front door with SIGTERM, which skips any finally: dns-sd is ended here, or its
    advertisement would outlive the front door."""
    for running in ADVERTISING:
        with contextlib.suppress(OSError):
            running.terminate()
    stop_away()
    KEPT.stop()
    if STAND_IN and not os.environ.get('MEDIA_MANAGER_HOME'):
        shutil.rmtree(STATE, ignore_errors=True)
    os._exit(0)


if __name__ == '__main__':
    if OPTIONS.spool:
        spool(OPTIONS.spool)
        sys.exit()
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    if OPTIONS.forwarded_port and not STAND_IN:
        forwarded = Server(('127.0.0.1', OPTIONS.forwarded_port), ForwardedDoor)
        threading.Thread(target=forwarded.serve_forever, daemon=True).start()
        if CONFIG.get('streamHost'):
            threading.Thread(target=advertise, args=(OPTIONS.forwarded_port, CONFIG['streamHost']), daemon=True).start()
    if STAND_IN and os.environ.get('MEDIA_MANAGER_STAND_IN_NEARBY'):
        threading.Thread(target=advertise, args=(OPTIONS.port, '127.0.0.1'), daemon=True).start()
    if OPTIONS.lan_port:
        # A stand-in's only on this Mac, for its simulators; a server's on every network it is on, answering nearby ones.
        bind = '127.0.0.1' if STAND_IN else '0.0.0.0'
        secure = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        secure.minimum_version = ssl.TLSVersion.TLSv1_2
        secure.load_cert_chain(*lan_certificate())
        for port, handler, context in ((OPTIONS.lan_port, LanDoor, secure), (lan_stream_port(), LanStream, None)):
            threading.Thread(target=LanServer((bind, port), handler, context).serve_forever, daemon=True).start()
        nearby = '127.0.0.1' if STAND_IN else lan_address
        if not STAND_IN or os.environ.get('MEDIA_MANAGER_STAND_IN_NEARBY'):
            threading.Thread(target=advertise, args=(OPTIONS.lan_port, nearby, '_prism-tv._tcp'), daemon=True).start()
    if OPTIONS.public_port:
        # Only its HTTPS proxy, on this Mac, reaches it.
        threading.Thread(target=PublicServer(('127.0.0.1', OPTIONS.public_port), PublicDoor).serve_forever, daemon=True).start()
    if not STAND_IN:
        threading.Thread(target=read_ahead, daemon=True).start()
    open_away(OPTIONS.port, None if STAND_IN else OPTIONS.forwarded_port)
    threading.Thread(target=tend_saves, daemon=True).start()
    threading.Thread(target=watch_python, daemon=True).start()
    KEPT.usable()     # Started now, so it's ready by the first call.
    Server(('127.0.0.1', OPTIONS.port), Door).serve_forever()
