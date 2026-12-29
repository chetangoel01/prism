#!/usr/bin/python3
"""The VPN tunnel on a server without Docker. A root LaunchDaemon runs it on Apple's Python in isolated mode, from a
folder only root can change, where install-vpn.sh puts it with wireguard-go, wg and the config:

    /usr/bin/python3 -I vpn.py STATE QBITTORRENT_URL QBITTORRENT_INI

It starts wireguard-go on a new utun with the WireGuard config beside it (wg.conf), gives the utun the config's IPv4
address and one default route scoped to it, and binds qBittorrent to that utun by its name, so qBittorrent's traffic
can only leave through the tunnel: libtorrent binds each socket to the interface itself (IP_BOUND_IF), and a socket
bound to a utun that's gone fails rather than leaving another way. Not by the address: a socket bound only to an
address leaves on whichever interface also holds it, which the VM test caught. The Mac's own default route doesn't
change: nothing else uses the VPN. The bind holds only BitTorrent's sockets, so qBittorrent's own fetches (a torrent
added by URL, RSS, the peer-country database) are sent to a proxy nobody listens on, and fail.

qBittorrent starts with the bind it saved, and at the next boot a utun name saved last time can belong to another
program (another VPN, Tailscale). So whenever qbittorrent-nox isn't running, as at boot before the login that starts
it, the bind in QBITTORRENT_INI is set to 192.0.2.1, once each time it stops. That's written as the person who owns
STATE, since root writing through a path the person can change could be sent anywhere.

Every 5 seconds it checks the tunnel: wireguard-go, the utun, the scoped route and a handshake under 3 minutes old, with
no other interface holding the tunnel's address. While any of that fails, qBittorrent is bound to 192.0.2.1, an address
no network hands out, and the tunnel is started again, at most every 30 seconds. Every 45 seconds it asks the
provider's gateway for a forwarded port by NAT-PMP and has qBittorrent listen on it. After every check it writes
status.json beside it, which the helper reads, and it starts the tunnel again when the helper leaves `vpn-reconnect` in
STATE. Written for Python 3.9, Apple's.

status.json, written in one step and only read by the helper:

    {"updated": 1765180800, "up": true, "handshake": 1765180790, "address": "10.2.0.2", "interface": "utun4",
     "port": 51234, "dns": "10.2.0.1", "problem": null}

- updated, handshake: seconds since 1970. The helper reads a file older than two minutes as down: the daemon stopped.
- up: the utun exists, the handshake is under three minutes old and the scoped route is there.
- address: the tunnel's IPv4 address, for the sentence when another interface holds it.
- interface: the tunnel's utun while it is up, null otherwise. Whether qBittorrent is inside the tunnel is read from
  qBittorrent itself: bound to this interface by name, with no bind address, which would win over the name.
- dns: the first IPv4 DNS server the config names, or null. vpn-proxy.py looks names up there, through the tunnel.
- port: the port NAT-PMP forwards, 0 for none. Proton forwards it on the public address NAT-PMP names (opcode 0),
  which can differ from the one connections leave from.
- problem: a sentence the downloads list shows instead of "The VPN needs attention.", or null. The collision one:
  "Downloads are stopped: this network gave the Mac the VPN's own address, 10.2.0.2."
"""
import json
import os
from pathlib import Path
import signal
import socket
import struct
import subprocess
import sys
import time
import urllib.parse
import urllib.request

HERE = Path(__file__).resolve().parent
CONFIG = HERE / 'wg.conf'
STATUS = HERE / 'status.json'
NAME_FILE = HERE / 'utun.name'     # wireguard-go writes the utun it was given here.
PID_FILE = HERE / 'wireguard-go.pid'
WIREGUARD_GO, WG = HERE / 'wireguard-go', HERE / 'wg'
IFCONFIG, ROUTE, PS, PGREP = '/sbin/ifconfig', '/sbin/route', '/bin/ps', '/usr/bin/pgrep'
ENVIRONMENT = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin'}
NOWHERE = '192.0.2.1'     # Set aside for documentation (RFC 5737): no network gives it out, so nothing can be sent.
# qBittorrent's own fetches don't go through its bind and would leave on the Mac's own connection, so they go to a proxy
# on a port nothing listens on (9, discard's, which macOS doesn't run) and fail. BitTorrent itself doesn't use it.
CLOSED = {'proxy_type': 'SOCKS5', 'proxy_ip': '127.0.0.1', 'proxy_port': 9, 'proxy_bittorrent': False,
          'proxy_peer_connections': False, 'proxy_rss': True, 'proxy_misc': True, 'proxy_hostname_lookup': True,
          'resolve_peer_countries': False}
EVERY = 5     # Seconds between checks. The helper waits 60 for a reconnect to be taken.
HANDSHAKE_AGE = 180     # WireGuard handshakes again every 2 minutes while anything is sent; the keepalive sends.
KEEPALIVE = 25
GRACE = 30     # For a new tunnel's first handshake.
START_GAP = 30     # So a dead key, or a server that's gone, isn't started again at every check.
MAPPING_EVERY, MAPPING_LIFETIME = 45, 60     # Proton's own loop: mappings of 60 seconds, renewed every 45.
IP_BOUND_IF = 25     # From macOS's <netinet/in.h>; Python doesn't name it.
WG_QUICK_KEYS = ('address', 'dns', 'mtu', 'table', 'preup', 'postup', 'predown', 'postdown', 'saveconfig')
COLLISION = 'Downloads are stopped: this network gave the Mac the VPN’s own address, {}.'
NO_CONFIG = 'The VPN’s config is missing. Run setup again with your VPN’s config.'
QBITTORRENT = urllib.request.build_opener(urllib.request.ProxyHandler({}))     # Never through a proxy the Mac has set.
# Run as the file's owner: the [BitTorrent] section's bind set to nowhere, in one step. Prints whether it changed.
RESET = r"""
import os, sys
path, keys = sys.argv[1], ('Session\\Interface', 'Session\\InterfaceAddress', 'Session\\InterfaceName')
try:
    with open(path) as file:
        lines = file.read().splitlines()
except FileNotFoundError:
    sys.exit()
nowhere = ['Session\\Interface=', 'Session\\InterfaceAddress=192.0.2.1', 'Session\\InterfaceName=']
kept, section = [], False
for line in lines:
    if line.startswith('['):
        section = line == '[BitTorrent]'
    if not (section and line.split('=')[0] in keys):
        kept.append(line)
        if line == '[BitTorrent]':
            kept += nowhere
if '[BitTorrent]' not in kept:
    kept += ['', '[BitTorrent]'] + nowhere
if kept != lines:
    with open(os.open(path + '.new', os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'w') as file:
        file.write('\n'.join(kept) + '\n')
    os.replace(path + '.new', path)
    print('reset')
"""


def log(text):
    print(time.strftime('%Y-%m-%d %H:%M:%S'), text, file=sys.stderr, flush=True)


def run(*command, input=None):
    """A command with a time limit, so nothing holds the loop: one that runs out reads as failed."""
    try:
        return subprocess.run([str(part) for part in command], input=input, capture_output=True, text=True,
                              timeout=10, env=ENVIRONMENT)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(command, -1, '', '')


def read_config():
    """The config's IPv4 address, its lines for wg: without wg-quick's own keys, and with a keepalive, since a new
    tunnel sends nothing otherwise and so never handshakes, and its first IPv4 DNS server. The key stays in memory and
    goes to wg on stdin."""
    try:
        text = CONFIG.read_text()
    except OSError:
        return None, '', None
    address, lines, dns, keepalive = None, [], None, 'persistentkeepalive' in text.lower()
    for line in text.splitlines():
        key, _, value = line.partition('=')
        key = key.strip().lower()
        if key == 'address':
            address = next((a.strip().split('/')[0] for a in value.split(',') if '.' in a), address)
        elif key == 'dns':
            dns = dns or next((a.strip() for a in value.split(',') if a.strip().count('.') == 3), None)
        elif key not in WG_QUICK_KEYS:
            lines.append(line)
            if key == '[peer]' and not keepalive:
                lines.append(f'PersistentKeepalive = {KEEPALIVE}')
    return address, '\n'.join(lines) + '\n', dns


class Tunnel:
    def __init__(self, state, qbittorrent, ini):
        self.request = Path(state) / 'vpn-reconnect'
        self.qbittorrent = qbittorrent.rstrip('/')
        self.ini, self.owner = ini, os.stat(state)
        self.reset = False     # Whether the saved bind was reset since qbittorrent-nox last ran.
        self.address, self.lines, self.dns = read_config()
        self.process = self.utun = None
        self.started = self.last_start = 0
        self.port = self.mapped_until = self.next_mapping = 0
        self.stop_leftover()

    def qbit(self, method, form=None):
        """qBittorrent's Web API, through its bypass for localhost: no login."""
        data = urllib.parse.urlencode(form).encode() if form is not None else None
        with QBITTORRENT.open(f'{self.qbittorrent}/api/v2/app/{method}', data=data, timeout=5) as reply:
            return reply.read()

    def tell_qbittorrent(self, utun=None, port=0):
        """Binds qBittorrent to the tunnel's utun, or to 192.0.2.1 without one, closes its own fetches, and has it listen
        on port when there is one. By the utun's name alone, so libtorrent binds each socket to the interface itself: a
        socket bound only to the address leaves on whichever interface also holds it. At every check, not only when the
        tunnel changes: qBittorrent starts at login, after the daemon, with whatever it saved, and its Web UI can change
        any of it. Quiet while it's off."""
        try:
            preferences = json.loads(self.qbit('preferences'))
            bind = {'current_network_interface': utun, 'current_interface_address': ''} if utun else \
                {'current_network_interface': '', 'current_interface_address': NOWHERE}
            wanted = {**bind, **CLOSED, **({'listen_port': port} if port else {})}
            changed = {key: value for key, value in wanted.items() if preferences.get(key) != value}
            if changed:
                self.qbit('setPreferences', {'json': json.dumps(changed)})
                log('qBittorrent: ' + ', '.join(f'{key} {value}' for key, value in changed.items()))
        except (OSError, ValueError):
            pass

    def reset_saved_bind(self):
        """While qbittorrent-nox isn't running, its saved bind set to nowhere, once each time it stops. False while it
        isn't running and that hasn't worked: started now, it would start on the bind it saved."""
        if run(PGREP, '-x', 'qbittorrent-nox').returncode == 0:
            self.reset = False
            return True
        if self.reset:
            return True
        try:
            done = subprocess.run(['/usr/bin/python3', '-I', '-c', RESET, self.ini], capture_output=True, text=True,
                                  timeout=10, env=ENVIRONMENT, user=self.owner.st_uid, group=self.owner.st_gid,
                                  extra_groups=[])     # None of root's groups either.
        except subprocess.TimeoutExpired:
            return False
        self.reset = done.returncode == 0
        if 'reset' in done.stdout:
            log('qBittorrent isn’t running: its saved bind is set to nowhere')
        return self.reset

    def stop_leftover(self):
        """The wireguard-go of an earlier run that was killed before it could stop it. Its utun would hold the tunnel's
        address and read as another network's from then on."""
        try:
            pid = int(PID_FILE.read_text())
            if str(WIREGUARD_GO) in run(PS, '-p', pid, '-o', 'command=').stdout:     # Not a pid reused since.
                os.kill(pid, signal.SIGTERM)
                for _ in range(50):
                    os.kill(pid, 0)     # Raises once it has gone.
                    time.sleep(0.1)
        except (OSError, ValueError):
            pass
        PID_FILE.unlink(missing_ok=True)

    def start(self):
        """A new tunnel: wireguard-go on a new utun, the config, the address, and the default route scoped to it."""
        self.stop()
        self.started = self.last_start = time.time()
        if not self.reset_saved_bind():     # wireguard-go makes the folder qBittorrent's LaunchAgent waits for.
            log('qBittorrent’s saved bind couldn’t be set to nowhere: the tunnel waits.')
            return
        self.address, self.lines, self.dns = read_config()
        if not self.address:
            return
        NAME_FILE.unlink(missing_ok=True)
        try:
            self.process = subprocess.Popen([str(WIREGUARD_GO), '-f', 'utun'], stdin=subprocess.DEVNULL,
                                            env={**ENVIRONMENT, 'WG_TUN_NAME_FILE': str(NAME_FILE)})
        except OSError as error:
            log(f'wireguard-go did not start: {error}')
            return
        PID_FILE.write_text(str(self.process.pid))
        for _ in range(50):
            if NAME_FILE.exists() or self.process.poll() is not None:
                break
            time.sleep(0.1)
        try:
            self.utun = NAME_FILE.read_text().strip()
        except OSError:
            log('wireguard-go gave no utun.')
            self.stop()
            return
        # As wg-quick does on macOS, with the route scoped to the utun instead of the Mac's own default. The MTU is
        # wg-quick's for a network of 1500.
        for step in ((WG, 'setconf', self.utun, '/dev/stdin'),
                     (IFCONFIG, self.utun, 'inet', f'{self.address}/32', self.address, 'alias'),
                     (IFCONFIG, self.utun, 'mtu', '1420'), (IFCONFIG, self.utun, 'up'),
                     (ROUTE, '-q', '-n', 'add', '-inet', 'default', '-interface', self.utun, '-ifscope', self.utun)):
            done = run(*step, input=self.lines if step[0] == WG else None)
            if done.returncode:
                # Never wg's own words: a line of the config it can't read would be in them.
                log(f'{Path(str(step[0])).name} {step[1]} failed ({done.returncode})' +
                    ('' if step[0] == WG else f': {done.stderr.strip()[:200]}'))
                self.stop()
                return
        self.next_mapping = 0     # The first request at once: it starts the first handshake too.
        log(f'The tunnel is starting on {self.utun}.')

    def stop(self):
        if self.process:
            self.process.terminate()
            try:
                self.process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
            log('The tunnel is stopped.')
        self.process = self.utun = None     # Its utun, and the route scoped to it, go with wireguard-go.
        self.port = self.mapped_until = 0
        PID_FILE.unlink(missing_ok=True)

    def down(self):
        """qBittorrent bound to nowhere first, then the tunnel stopped."""
        self.tell_qbittorrent()
        self.stop()

    def collision(self):
        """Whether another interface holds the tunnel's address: a network that gave the Mac that address would carry
        qBittorrent's traffic while it's bound to it."""
        name = None
        for line in run(IFCONFIG).stdout.splitlines():
            if line and not line[0].isspace():
                name = line.split(':', 1)[0]
            elif name != self.utun and line.split()[:2] == ['inet', self.address]:
                return True
        return False

    def check(self):
        """Whether the tunnel is up, and its last handshake: wireguard-go running, the utun, the scoped route, and a
        handshake under 3 minutes old."""
        if not (self.process and self.process.poll() is None and self.utun):
            return False, 0
        if run(IFCONFIG, self.utun).returncode or \
                f'interface: {self.utun}' not in run(ROUTE, '-n', 'get', '-ifscope', self.utun, 'default').stdout:
            return False, 0
        words = run(WG, 'show', self.utun, 'latest-handshakes').stdout.split()     # Each peer's key, then a time.
        handshake = max([int(word) for word in words[1::2] if word.isdigit()] or [0])
        return time.time() - handshake < HANDSHAKE_AGE, handshake

    def map_port(self):
        """A port the provider's gateway forwards for 60 seconds, UDP then TCP, asked from a socket bound to the tunnel
        (RFC 6886), with Proton's internal port 0 and any external one. 0 when it gives none."""
        gateway = self.address.rsplit('.', 1)[0] + '.1'     # Proton's: the first address of the tunnel's /24.
        port = 0
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
                udp.setsockopt(socket.IPPROTO_IP, IP_BOUND_IF, socket.if_nametoindex(self.utun))
                udp.bind((self.address, 0))
                for opcode in (1, 2):
                    request, reply = struct.pack('!BBHHHI', 0, opcode, 0, 0, 0, MAPPING_LIFETIME), b''
                    for wait in (0.25, 0.5, 1, 2):     # RFC 6886's doubling, cut short so the loop isn't held.
                        udp.sendto(request, (gateway, 5351))
                        udp.settimeout(wait)
                        try:
                            reply = udp.recv(16)
                            break
                        except socket.timeout:
                            pass
                    if len(reply) < 16:
                        return 0
                    _, answered, result, _, _, external, _ = struct.unpack('!BBHIHHI', reply)
                    if answered != 128 + opcode or result:
                        return 0
                    port = external
        except OSError:
            return 0
        return port

    def once(self):
        up, handshake, problem = False, 0, None
        self.reset_saved_bind()
        if not self.address:
            self.down()
            self.address, self.lines, self.dns = read_config()     # Setup may put one there.
            problem = None if self.address else NO_CONFIG
        elif self.collision():
            self.down()
            problem = COLLISION.format(self.address)
        else:
            if os.path.lexists(self.request):     # The helper's reconnect: only looked for and removed, never read.
                self.down()
                self.write(False, 0, None)     # Down before the request goes, so the helper never reads the old up.
                os.unlink(self.request)
                self.start()
            up, handshake = self.check()
            now = time.time()
            if not up:
                self.tell_qbittorrent()
                if not (self.process and now - self.started < GRACE) and now - self.last_start >= START_GAP:
                    self.start()
            if self.process and self.utun and now >= self.next_mapping:
                port = self.map_port()
                if port:
                    self.port, self.mapped_until = port, now + MAPPING_LIFETIME
                elif now >= self.mapped_until:
                    self.port = 0
                self.next_mapping = now + MAPPING_EVERY
            if up:
                self.tell_qbittorrent(self.utun, self.port)
        self.write(up, handshake, problem)

    def write(self, up, handshake, problem):
        """status.json in one step, readable by everyone: the helper runs as the person."""
        status = {'updated': int(time.time()), 'up': up, 'handshake': handshake, 'address': self.address,
                  'interface': self.utun if up else None, 'port': self.port if up else 0, 'dns': self.dns,
                  'problem': problem}
        temporary = STATUS.with_name('.status.json')
        temporary.write_text(json.dumps(status))
        os.chmod(temporary, 0o644)
        os.replace(temporary, STATUS)


def main():
    tunnel = Tunnel(*sys.argv[1:4])
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    try:
        while True:
            tunnel.once()
            time.sleep(EVERY)
    finally:
        tunnel.down()     # So qBittorrent starts on nowhere at the next boot, if it still answers.
        tunnel.write(False, 0, None)


if __name__ == '__main__':
    main()
