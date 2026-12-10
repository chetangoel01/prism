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
the helper as a Mac (MEDIA_MANAGER_CALLER=mac), any other key as a phone.

    POST /call                     the helper's JSON request, as the Macs send it; its JSON reply. {"action":"ping"}
                                   is answered here at once, for the app's check that the server can be reached.
    GET  /save?request=<base64url> the helper's `download` (or `save`): its reply in the Media-Manager-Reply header (base64url JSON),
                                   then the file. A refusal is a 409 with the reply as the body. A device that goes away
                                   ends the helper with SIGTERM, which stops Jellyfin's encoding.
    POST /pair                     {"code", "name"}: a code made on a Mac, once, gives the phone its own key.
    GET  /hello                    who the server is and pictures for the Connect screens (no key).
    POST /join                     {"name", "model", "kind"}: a device asks to connect (no key). {"id", "number", ...}
    GET  /join/<id>                waits up to 25 s for the answer; an allowed device gets its key, once (no key).
    DELETE /join/<id>              the device stopped asking (no key).

While --forwarded-port listens, the front door is advertised on the local network (Bonjour, _mediamanager._tcp) with
its tailnet address, which is what a phone connects to.

A reply over 1 KB goes gzipped to a device that accepts it. Tailscale's whois answer for an address is kept a minute,
as a phone opens a connection for each call it makes at once. The front door also has the helper read ahead what the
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
import getpass
import gzip
import hashlib
import hmac
import http.server
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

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
    parser.add_argument('--stand-in', help="the stand-in's path, for previews: no checks, nothing real")
    parser.add_argument('--configure', action='store_true', help="write frontdoor.json from Tailscale's status, then stop")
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
    with open(path.with_suffix('.new'), 'w') as file:
        json.dump({'login': login, 'address': 'https://' + name, 'ipAddress': f'http://{ipv4}:{port}', 'streamHost': ipv4,
                   'name': name.split('.')[0], 'model': model}, file)
    os.chmod(path.with_suffix('.new'), 0o600)
    os.replace(path.with_suffix('.new'), path)
    print(f'Front door for {login} at https://{name} and http://{ipv4}:{port}')


if OPTIONS.configure:
    configure()
    sys.exit()
HELPER = [STAND_IN] if STAND_IN else [sys.executable, str(Path(__file__).resolve().with_name('helper.py'))]
CONFIG = {} if STAND_IN else json.loads((STATE / 'frontdoor.json').read_text())
KEY = STATE / 'frontdoor-key'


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
        sys.stderr.write('Calls run the helper directly: ssh to 127.0.0.1 with frontdoor-key did not answer.\n')
        return None
    sys.stderr.write('Calls go to the helper over ssh to 127.0.0.1.\n')
    return command


CALL = over_ssh()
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


LOGINS, LOGINS_LOCK = {}, threading.Lock()     # Tailscale's answer for each address, for a minute.


def login_of(address):
    """The Tailscale login of the device at this tailnet address, from Tailscale itself, or None. Asked once a minute an
    address at most: a phone opens a connection for each call it makes at once, and each asking takes a tenth of a second."""
    with LOGINS_LOCK:
        known = LOGINS.get(address)
        if known and time.monotonic() - known[1] < 60:
            return known[0]
    try:
        done = subprocess.run([TAILSCALE, 'whois', '--json', address], capture_output=True, timeout=10)
        login = json.loads(done.stdout)['UserProfile']['LoginName']
    except (OSError, subprocess.TimeoutExpired, ValueError, KeyError, TypeError):
        return None
    with LOGINS_LOCK:
        LOGINS[address] = (login, time.monotonic())
    return login


def helper_environment(kind='phone'):
    environment = dict(os.environ, MEDIA_MANAGER_CALLER=kind)
    environment.pop('SSH_CONNECTION', None)
    if CONFIG.get('streamHost'):
        environment['MEDIA_MANAGER_STREAM_HOST'] = CONFIG['streamHost']
    return environment


class Door(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    server_version = 'MediaManager'
    sys_version = ''
    timeout = 120     # A client that stops sending is let go.
    device = None     # The connected device whose key the call carries.

    def log_message(self, form, *arguments):
        pass     # Lines are written in reply() without the query or any header.

    def reply(self, status, body, kind='application/json'):
        sys.stderr.write(f'{self.command} {urllib.parse.urlsplit(self.path).path} {status}\n')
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
        self.end_headers()
        self.wfile.write(body)

    def refuse(self, status, message):
        # The request's body may be unread. serve reuses connections, so it would be read as the next request.
        self.close_connection = True
        self.reply(status, json.dumps({'ok': False, 'message': message}).encode())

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
        if login is None or not hmac.compare_digest(login.encode(), owner.encode()):
            self.refuse(403, f'This device is signed in to Tailscale as {login}, not {owner}.' if login else
                        f'This device isn’t signed in to Tailscale as {owner}.')
            return False
        return True

    def has_key(self):
        given = self.headers.get('Authorization', '')
        if STAND_IN:
            # Only the stand-in's own keys are checked, so a removed device is refused as it would be by a real key.
            if not given.startswith('Bearer stand-in-'):
                return True
            found = subprocess.run(HELPER + ['--key', given[16:].strip()], capture_output=True, timeout=30)
            self.device = json.loads(found.stdout) if found.returncode == 0 else None
        else:
            self.device = device_with(given[7:].strip()) if given.startswith('Bearer ') else None
        if self.device is None:
            self.refuse(401, f'This device isn’t connected to {server_name()}. Connect it again.')
            return False
        note_seen(self.device['id'])
        return True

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

    def run(self, command, given, timeout=LONGEST, kind='phone'):
        try:
            with AT_ONCE if command[0] == '/usr/bin/ssh' else contextlib.nullcontext():
                done = subprocess.run(command, input=given, capture_output=True, timeout=timeout,
                                      env=helper_environment(kind))
        except subprocess.TimeoutExpired:
            return self.refuse(504, f'{server_name()} took too long to answer.')
        except OSError:
            return self.refuse(502, f'The helper is not installed on {server_name()}.')
        if not done.stdout.strip():
            return self.refuse(502, f'The helper on {server_name()} did not answer.')
        self.reply(200, done.stdout)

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
        if path == '/join':
            return self.join(given)
        if path == '/call':
            # The app's check that the server can be reached, answered here at once: not queued behind Home's calls.
            if given.strip() == b'{"action":"ping"}':
                return self.reply(200, b'{"ok": true, "data": {}}')
            kind = self.caller()
            # Over ssh the key's forced command says phone; a Mac's call asks for a command that says mac instead.
            command = (CALL + ['caller=mac'] if kind == 'mac' else CALL) if CALL else HELPER
            return self.run(command, given, kind=kind)
        if STAND_IN:
            try:
                name = str(json.loads(given).get('name') or 'iPhone')[:60]
            except (ValueError, AttributeError):
                name = 'iPhone'
            return self.reply(200, json.dumps({'ok': True, 'data': {'key': 'stand-in', 'id': '00000000', 'name': name}}).encode())
        self.run(HELPER + ['--redeem'], given)     # The helper checks the code under its lock and counts wrong tries.

    def do_DELETE(self):
        path = urllib.parse.urlsplit(self.path).path
        if not re.fullmatch('/join/[0-9a-f]{8}', path):
            return self.refuse(404, 'Unknown address.')
        if self.is_his():
            self.run(HELPER + ['--join-cancel', path[6:]], b'', timeout=60)

    def do_GET(self):
        parts = urllib.parse.urlsplit(self.path)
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
        try:
            encoded = urllib.parse.parse_qs(parts.query)['request'][0]
            given = base64.urlsafe_b64decode(encoded + '=' * (-len(encoded) % 4))
            if json.loads(given).get('action') not in ('save', 'download'):
                raise ValueError
        except (KeyError, ValueError, AttributeError, TypeError):
            return self.refuse(400, 'A download needs a download request.')
        if len(given) > LARGEST:
            return self.refuse(413, 'The request is too large.')
        self.save(given)

    def save(self, given):
        try:
            helper = subprocess.Popen(HELPER, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                      env=helper_environment(self.caller()))
        except OSError:
            return self.refuse(502, f'The helper is not installed on {server_name()}.')
        try:
            helper.stdin.write(given)
            helper.stdin.close()
            line = helper.stdout.readline(2_000_000)
            try:
                answer = json.loads(line)
            except ValueError:
                return self.refuse(502, f'The helper on {server_name()} did not answer.')
            if not answer.get('ok'):
                return self.reply(409, line.strip())
            sys.stderr.write(f'GET /save 200\n')
            self.send_response(200)
            self.send_header('Content-Type', 'video/mp4')
            self.send_header('Media-Manager-Reply', base64.urlsafe_b64encode(line.strip()).decode())
            self.send_header('Transfer-Encoding', 'chunked')
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            # Chunked, so a copy cut short ends without the last chunk. iOS still hands over one cut between two
            # chunks as finished, so the phone also checks the file is whole.
            while chunk := helper.stdout.read1(1 << 20):
                self.wfile.write(b'%x\r\n%s\r\n' % (len(chunk), chunk))
            if helper.wait() == 0:
                self.wfile.write(b'0\r\n\r\n')
            self.close_connection = True
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            self.close_connection = True     # The phone went away.
        finally:
            if helper.poll() is None:
                helper.send_signal(signal.SIGTERM)     # The helper tells Jellyfin to stop encoding.
                try:
                    helper.wait(20)
                except subprocess.TimeoutExpired:
                    helper.kill()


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


def advertise(port, address):
    """Says on the local network where the front door is, while it runs: dns-sd under the server's name, with the
    tailnet address and port a phone connects to (Tailscale is still needed) and the Mac's model for the row that lists it.
    Started again if it ends or the server is renamed."""
    model = 'MacBook Pro' if STAND_IN else str(CONFIG.get('model') or '')[:60]     # As the stand-in's devices say.
    running, name = None, None
    while True:
        wanted = os.environ.get('MEDIA_MANAGER_STAND_IN_NAME', 'Media Server') if STAND_IN else server_name()     # As the stand-in names itself.
        if running is None or running.poll() is not None or wanted != name:
            if running is not None and running.poll() is None:
                running.terminate()
            name = wanted
            text = [f'ip={address}', f'port={port}', 'v=1'] + ([f'model={model}'] if model else [])
            with contextlib.suppress(OSError):
                running = subprocess.Popen(['/usr/bin/dns-sd', '-R', name, '_mediamanager._tcp', 'local', str(port), *text],
                                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                ADVERTISING[:] = [running]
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


def stop(*_):
    """launchd and tests end the front door with SIGTERM, which skips any finally: dns-sd is ended here, or its
    advertisement would outlive the front door."""
    for running in ADVERTISING:
        with contextlib.suppress(OSError):
            running.terminate()
    if STAND_IN and not os.environ.get('MEDIA_MANAGER_HOME'):
        shutil.rmtree(STATE, ignore_errors=True)
    os._exit(0)


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    if OPTIONS.forwarded_port and not STAND_IN:
        forwarded = Server(('127.0.0.1', OPTIONS.forwarded_port), ForwardedDoor)
        threading.Thread(target=forwarded.serve_forever, daemon=True).start()
        if CONFIG.get('streamHost'):
            threading.Thread(target=advertise, args=(OPTIONS.forwarded_port, CONFIG['streamHost']), daemon=True).start()
    if STAND_IN and os.environ.get('MEDIA_MANAGER_STAND_IN_NEARBY'):
        threading.Thread(target=advertise, args=(OPTIONS.port, '127.0.0.1'), daemon=True).start()
    if not STAND_IN:
        threading.Thread(target=read_ahead, daemon=True).start()
    Server(('127.0.0.1', OPTIONS.port), Door).serve_forever()
