#!/usr/bin/env python3
"""Checks the front door for devices on a made-up server, changing nothing real, and saves results/frontdoor.json.

    tests/frontdoor.py

It runs the real helper and front door on a made-up server: a temporary HOME holding them in their state folder,
frontdoor.json for owner@example.com, and settings.json for a server with none of the optional parts, whose services
are all on a port nothing answers, so it lists no downloads. It runs on spare ports, with login headers as serve sends
them. It never reads or writes the real state folder or ~/.ssh. It asks to join as an iPhone and a Mac, allows, denies
and lets requests expire, uses each key and removes it, pairs with a code as before, and checks that a Mac's call made
through the front door's own ssh key still runs as a Mac, through a private sshd on a spare port with the
authorized_keys line install-frontdoor.sh prints. A denied device and a removed key are told which device did it
("by": the calling device, by the front door's MEDIA_MANAGER_DEVICE or device=<id> over its ssh key, or the server
itself), and only requests still waiting count toward the five. Whose device calls over the forward is what a made-up
Tailscale says, also when that gives no answer. Then it does the same through the stand-in (frontdoor.py --stand-in),
which the screen tests use. See failure-modes.md (243 to 255, 280, 733). Last, the home network's door (--lan-port) on
the stand-in: its own certificate, only a TV, an iPhone or an iPad, a TV only for a TV's actions and a phone for a phone's
with its downloads, never a Mac, and streams read through it without Jellyfin's sign-in, each version in a list of
streams under a session of its own, and a piece's times below 0 made 0.
The public door (--public-port), for an iPhone or iPad without Tailscale, on both: no owner, address or library pictures
before a device connects, asks to connect limited for each address and waited on only with their ticket, marked as
from the internet for the devices that allow them, only an iPhone's or iPad's key, and streams at its public address.
"""
import base64
import getpass
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import socket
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

ROOT = Path(__file__).resolve().parent.parent
SCRATCH = Path(tempfile.mkdtemp(prefix='frontdoor-check-'))
os.chmod(SCRATCH, 0o700)
results = []


def check(name, ok, note=''):
    results.append({'check': name, 'ok': bool(ok), **({'note': str(note)} if note else {})})
    print(('PASS  ' if ok else 'FAIL  ') + name + (f'  ({note})' if note else ''), flush=True)
    return ok


def json_of(reply):
    try:
        return json.loads(reply)
    except ValueError:
        return {}


# Joining, on a made-up server on this Mac

PYTHON = '/opt/homebrew/bin/python3'
OWNER = 'owner@example.com'
PUBLIC_URL = 'https://media-server.example.ts.net:8443'     # Where a made-up Funnel puts the public door.
NOWHERE = 'http://127.0.0.1:1'     # Nothing answers here, so each service fails at once.


def free_port():
    with socket.socket() as spare:
        spare.bind(('127.0.0.1', 0))
        return spare.getsockname()[1]


def plain_environment(**more):
    """This process's environment without anything that says who is calling the helper or from where."""
    kept = {k: v for k, v in os.environ.items() if not k.startswith(('MEDIA_MANAGER_', 'SSH_'))}
    return {**kept, **more}


def ask(port, method, path, body=None, login=OWNER, key=None, address=None, timeout=60, headers=None):
    """A request to a front door on 127.0.0.1, with the headers serve would add. The status and the reply's JSON."""
    headers = {**({'Tailscale-User-Login': login} if login else {}), **({'Authorization': f'Bearer {key}'} if key else {}),
               **({'X-Forwarded-For': address} if address else {}), **(headers or {})}
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(f'http://127.0.0.1:{port}{path}', data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.status, json_of(response.read())
    except urllib.error.HTTPError as error:
        return error.code, json_of(error.read())
    except OSError:     # No answer at all.
        return 0, {}


def started(command, port, log=subprocess.DEVNULL, **environment):
    running = subprocess.Popen(command, env=plain_environment(**environment), stdout=subprocess.DEVNULL, stderr=log)
    for _ in range(50):
        with socket.socket() as probe:
            if probe.connect_ex(('127.0.0.1', port)) == 0:
                return running
        time.sleep(0.1)
    running.kill()
    running.wait(10)
    raise RuntimeError(f'{command[1]} did not start')


# Tailscale's CLI for the made-up server: the owner's device, someone else's, one it doesn't know, and no answer.
TAILSCALE = """#!/bin/sh
case "$1 $2 $3" in
  'whois --json 100.64.0.71') echo '{"UserProfile": {"LoginName": "owner@example.com"}}' ;;
  'whois --json 100.64.0.72') echo '{"UserProfile": {"LoginName": "someone@example.com"}}' ;;
  'whois --json 100.64.0.73') echo 'peer not found' >&2; exit 1 ;;
  *) echo 'context deadline exceeded' >&2; exit 1 ;;
esac
"""


class MadeUp:
    """A server in a temporary HOME: the helper and front door installed in its state folder, as install-helper.sh does."""

    def __init__(self):
        self.home = SCRATCH / 'home'
        self.state = self.home / 'media-server/state'
        self.state.mkdir(parents=True)
        (self.home / 'media').mkdir()
        # A docker that only notes that it was called: no check here should reach Docker.
        (self.home / 'docker').write_text(f'#!/bin/sh\necho "$*" >> {self.home / "docker-calls"}\nexit 1\n')
        os.chmod(self.home / 'docker', 0o755)
        (self.home / 'bin').mkdir()
        (self.home / 'bin/tailscale').write_text(TAILSCALE)
        os.chmod(self.home / 'bin/tailscale', 0o755)
        # No VPN, so no qBittorrent and no docker call: the downloads list is empty.
        service = {'url': NOWHERE, 'key': 'made-up'}
        (self.state / 'settings.json').write_text(json.dumps({
            'media': str(self.home / 'media'), 'services': {},
            'docker': {'cli': str(self.home / 'docker'), 'stack': str(self.home), 'compose': []},
            'jellyfin': {**service, 'streamPort': 8096}, 'radarr': service, 'sonarr': service,
            'prowlarr': service, 'seerr': service}))
        os.chmod(self.state / 'settings.json', 0o600)
        for name in ('helper.py', 'frontdoor.py'):
            shutil.copy(ROOT / 'server' / name, self.state / name)
            os.chmod(self.state / name, 0o755)
        # No streamHost, so its forwarded listener isn't advertised on this network while the checks run. Its public
        # door's address as --configure keeps it, where a pairing code finds it.
        (self.state / 'frontdoor.json').write_text(json.dumps({
            'login': OWNER, 'address': 'https://media-server.example.ts.net', 'ipAddress': 'http://127.0.0.1:1',
            'name': 'Media Server', 'model': 'MacBook Pro', 'publicAddress': PUBLIC_URL}))
        self.port, self.forwarded, self.public = free_port(), free_port(), free_port()
        self.log = self.home / 'frontdoor.log'
        self.start()

    def start(self):
        with open(self.log, 'ab') as log:
            self.door = started([PYTHON, str(self.state / 'frontdoor.py'), '--port', str(self.port), '--forwarded-port',
                                 str(self.forwarded), '--public-port', str(self.public)], self.port, log=log,
                                HOME=str(self.home), PATH=f"{self.home / 'bin'}:{os.environ.get('PATH', '')}")
        for _ in range(50):     # Its public door, a moment later.
            with socket.socket() as probe:
                if probe.connect_ex(('127.0.0.1', self.public)) == 0:
                    return
            time.sleep(0.1)

    def helper(self, request, caller=None, *arguments):
        """The helper as a Mac with its own ssh key calls it (no caller), or as the front door runs it."""
        done = subprocess.run([str(self.state / 'helper.py'), *arguments], input=json.dumps(request).encode(),
                              capture_output=True, timeout=60,
                              env=plain_environment(HOME=str(self.home), **({'MEDIA_MANAGER_CALLER': caller} if caller else {})))
        return json_of(done.stdout)

    def ask(self, method, path, body=None, **given):
        return ask(self.port, method, path, body, **given)

    def call(self, key, action, **fields):
        return self.ask('POST', '/call', {'action': action, **fields}, key=key)

    def join(self, name='Test iPhone', kind='iphone', model='iPhone 18 Pro', address='100.64.0.21'):
        return self.ask('POST', '/join', {'name': name, 'model': model, 'kind': kind}, address=address)

    def joined(self, kind='iphone', name='Test iPhone', address='100.64.0.21'):
        """A device asks, a Mac allows it, and it collects its key."""
        asked = self.join(name, kind, address=address)[1]['data']
        self.helper({'action': 'allow', 'id': asked['id']})
        return self.ask('GET', f"/join/{asked['id']}")[1]['data']

    def requests(self):
        return json.loads((self.state / 'joining.json').read_text())['requests']

    def stop(self):
        self.door.terminate()
        self.door.wait(10)


def joining_hello(server):
    status, reply = server.ask('GET', '/hello')
    data = reply.get('data') or {}
    check("/hello answers the person's own login with the name, owner and version",
          status == 200 and data.get('name') == 'Media Server' and data.get('owner') == OWNER and data.get('version') == 1, reply)
    check("/hello says which kinds of device may ask to connect, the Apple TV among them",
          data.get('kinds') == ['iphone', 'ipad', 'mac', 'appletv', 'googletv', 'lgtv'], data.get('kinds'))
    check("/hello's walls are empty when Radarr and Sonarr don't answer",
          data.get('posters') == [] and data.get('backdrops') == [], data)
    status, reply = server.ask('GET', '/hello', login='someone@example.com')
    check('/hello refuses another Tailscale login, saying which',
          status == 403 and reply.get('message') == f'This device is signed in to Tailscale as someone@example.com, not {OWNER}.',
          reply.get('message'))
    check('/hello refuses a request with no login', server.ask('GET', '/hello', login=None)[0] == 403)
    check('A call without a key is still refused', server.ask('POST', '/call', {'action': 'joining'})[0] == 401)
    status, reply = ask(server.forwarded, 'GET', '/hello', address='192.0.2.1')
    check("The forwarded listener answers no request without serve's PROXY line", status == 0 or reply == {}, status)


def from_tailnet(server, address):
    """/hello, asked from this tailnet address over serve's forward, by a device that claims to be the owner's."""
    with socket.create_connection(('127.0.0.1', server.forwarded), timeout=30) as device:
        device.sendall(f'PROXY TCP4 {address} 100.64.0.1 50000 4172\r\nGET /hello HTTP/1.1\r\n'
                       f'Tailscale-User-Login: {OWNER}\r\nConnection: close\r\n\r\n'.encode())
        response = http.client.HTTPResponse(device)
        response.begin()
        return response.status, json_of(response.read())


# login_of() on a clock of its own: each step is the seconds that pass and what Tailscale says then. It answers with the
# login, "nobody's" or "no answer", and how long it let Tailscale take, if it asked. "beside" is what a second connection
# gets while the first one asks, and whether at once; "together" what eight get that come together, and how often
# Tailscale was asked for them.
LOGINS = """
import json, subprocess, sys, threading, time, types
server, stand_in, steps = sys.argv[1:4]
sys.argv = ['frontdoor.py', '--stand-in', stand_in, '--port', '1']
sys.path.insert(0, server)
import frontdoor as f
clock, pause, waits, beside, found, together = 5000.0, 0, [], [], [], {}
def whois(command, capture_output, timeout):
    waits.append(timeout)
    time.sleep(pause)
    if timeout < 10:
        began = time.monotonic()
        beside.append([ask(command[-1]), time.monotonic() - began < 5])
    if says == 'nothing':
        raise subprocess.TimeoutExpired(command, timeout)
    if says == 'unknown':
        return types.SimpleNamespace(returncode=1, stdout=b'', stderr=b'peer not found')
    known = json.dumps({'UserProfile': {'LoginName': says}}).encode()
    return types.SimpleNamespace(returncode=0, stdout=known, stderr=b'Warning: a made-up one')
def ask(address):
    login = f.login_of(address)
    return 'no answer' if login is f.UNSURE else "nobody's" if login is None else login
f.time = types.SimpleNamespace(monotonic=lambda: clock)
f.subprocess = types.SimpleNamespace(run=whois, TimeoutExpired=subprocess.TimeoutExpired)
for seconds, says in json.loads(steps):
    clock, waits = clock + seconds, []
    found.append([ask('100.64.0.71'), *waits])
pause = 0.3
for address, says in ('100.64.0.75', 'nothing'), ('100.64.0.76', 'unknown'), ('100.64.0.77', 'someone@example.com'):
    waits, said = [], []
    threads = [threading.Thread(target=lambda: said.append(ask(address))) for _ in range(8)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    together[says] = [len(said), sorted(set(said)), len(waits)]
print(json.dumps({'found': found, 'beside': beside, 'together': together}))
"""


def tailnet_logins(server):
    """Whose device it is, over the forward, and what counts while Tailscale gives no answer (failure-modes.md, 733)."""
    status, reply = from_tailnet(server, '100.64.0.71')
    check("Over the forward, a device that Tailscale says is the owner's is let in", status == 200, reply)
    status, reply = from_tailnet(server, '100.64.0.72')
    check("Someone else's is refused, saying whose, though it claims to be the owner's", status == 403
          and reply.get('message') == f'This device is signed in to Tailscale as someone@example.com, not {OWNER}.', reply)
    status, reply = from_tailnet(server, '100.64.0.73')
    check("One that Tailscale doesn't know is refused", status == 403
          and reply.get('message') == f'This device isn’t signed in to Tailscale as {OWNER}.', reply)
    status, reply = from_tailnet(server, '100.64.0.74')
    check("One that Tailscale gives no answer for gets a 503 without words, and isn't told that it is someone else's",
          status == 503 and reply == {'ok': False}, (status, reply))
    steps = {'before Tailscale has said anything': (0, 'nothing', ['no answer', 10]), 'a moment later': (4, OWNER, ['no answer']),
             'once it answers': (1, OWNER, [OWNER, 10]), 'for a minute': (59, 'nothing', [OWNER]),
             'after it, with no answer': (2, 'nothing', [OWNER, 2]), 'for 15 seconds': (14, 'nothing', [OWNER]),
             'at the next asking': (2, 'nothing', [OWNER, 2]), 'for most of an hour': (3515, 'nothing', [OWNER, 2]),
             'an hour on': (9, 'nothing', ['no answer']), 'once it answers again': (6, OWNER, [OWNER, 10]),
             "when the address is nobody's any more": (61, 'unknown', ["nobody's", 2]), 'just after that': (4, OWNER, ["nobody's"]),
             'and then': (1, 'nothing', ['no answer', 10])}
    # Its own folder, so that nothing of a stand-in's is left behind.
    done = subprocess.run([PYTHON, '-c', LOGINS, str(ROOT / 'server'), str(ROOT / 'tests/fixture/stand-in.py'),
                           json.dumps([step[:2] for step in steps.values()])], capture_output=True, text=True, timeout=120,
                          env=plain_environment(MEDIA_MANAGER_HOME=str(SCRATCH), PYTHONDONTWRITEBYTECODE='1'))
    said = json_of(done.stdout)
    wrong = [(when, found) for (when, step), found in zip(steps.items(), said.get('found', [])) if found != step[2]]
    check("Tailscale's last answer for an address counts for an hour while it gives no other, and is asked for anew",
          len(said.get('found', [])) == len(steps) and not wrong, wrong or done.stderr[-300:])
    check('While one connection asks, the others go on with what is known', said.get('beside') == [[OWNER, True]] * 4,
          said.get('beside'))
    check('With nothing known they wait for its answer, and Tailscale is asked once', said.get('together') == {
        'nothing': [8, ['no answer'], 1], 'unknown': [8, ["nobody's"], 1],
        'someone@example.com': [8, ['someone@example.com'], 1]}, said.get('together'))


def its_log(server):
    """Each line of its log has the time, and a device that hangs up is one line of it."""
    def after(lines):
        """The log's lines after these, once there are any."""
        for _ in range(100):
            if len(now := server.log.read_text().splitlines()) > len(lines):
                break
            time.sleep(0.1)
        return now[len(lines):]
    timed = r'\d{4}-\d\d-\d\d \d\d:\d\d:\d\d '
    server.ask('GET', '/hello')
    before = server.log.read_text().splitlines()
    check('Each line of its log has the time, and what was asked', before and all(re.match(timed, line) for line in before)
          and re.fullmatch(timed + 'GET /hello 200', before[-1]), before[-1:])
    for name, asked, line in (('before its answer', f'GET /hello?secret=1 HTTP/1.1\r\nTailscale-User-Login: {OWNER}\r\n\r\n',
                               'GET /hello 200, but the device had hung up'),
                              ('while it asks', 'GET /hel', 'A device hung up.')):
        with socket.create_connection(('127.0.0.1', server.port)) as device:
            device.sendall(asked.encode())
            time.sleep(0.05)     # Heard, and not answered yet.
            device.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack('ii', 1, 0))     # Closing it cuts it off.
        said = after(before)
        check(f'A device that hangs up {name} is one line of it', len(said) == 1 and re.fullmatch(timed + re.escape(line), said[0]), said)
        before += said


def missing_parts(server):
    """A server with none of the optional parts says so, and refuses their actions before anything runs."""
    data = server.helper({'action': 'serverInfo'}).get('data') or {}
    # Its settings have Radarr and Sonarr, so it is for movies and shows, which parts names first.
    check('serverInfo lists no optional parts, only the kinds it’s for', data.get('parts') == ['movies', 'shows'], data)
    for action, fields, sentence in (('restart', {'service': 'shelfmark'}, 'Media Server doesn’t have Shelfmark.'),
                                     ('restart', {'service': 'audiobookshelf'}, 'Media Server doesn’t have Audiobookshelf.'),
                                     ('restart', {'service': 'radarr'}, 'Media Server doesn’t have radarr.'),
                                     ('pause', {'hashes': ['a' * 40]}, 'Media Server doesn’t have a VPN.'),
                                     ('setLimits', {'download': 0, 'upload': 0}, 'Media Server doesn’t have a VPN.'),
                                     ('reconnect', {}, 'Media Server doesn’t have a VPN.'),
                                     ('bookLibrary', {}, 'Media Server doesn’t have Audiobookshelf.'),
                                     ('bookSearch', {'query': 'dune'}, 'Media Server doesn’t have Shelfmark.')):
        reply = server.helper({'action': action, **fields})
        check(f"{action} {fields.get('service', '')}".rstrip() + ' is refused, naming what is missing',
              reply.get('message') == sentence, reply.get('message'))
    check('None of those reached Docker', not (server.home / 'docker-calls').exists())


def joining_phone(server):
    status, reply = server.join()
    asked = reply.get('data') or {}
    check('A device asks to join with no key and gets an ID, a 4-digit number and when it ends',
          status == 200 and re.fullmatch('[0-9a-f]{8}', asked.get('id', '')) and re.fullmatch('[0-9]{4}', asked.get('number', ''))
          and abs(asked.get('expires', 0) - time.time() - 300) < 5, reply)
    check('Its reply says which devices can answer', set((asked.get('devices') or {}).keys()) == {'iphone', 'ipad', 'mac'}, asked)
    check('A Mac sees it in joining, with its number', [r['number'] for r in server.helper({'action': 'joining'})['data']['joining']]
          == [asked.get('number')])
    check('It rides on the downloads reply', [r['id'] for r in server.helper({'action': 'downloads'})['data'].get('joining', [])]
          == [asked.get('id')])
    started_at = time.monotonic()
    waiting = {}
    poll = threading.Thread(target=lambda: waiting.update(server.ask('GET', f"/join/{asked['id']}")[1]))
    poll.start()
    time.sleep(2)
    allowed = server.helper({'action': 'allow', 'id': asked['id']})
    poll.join(30)
    took = round(time.monotonic() - started_at, 1)
    data = waiting.get('data') or {}
    check('A device waiting on /join/<id> gets its key as soon as a Mac allows it',
          allowed.get('ok') and data.get('state') == 'allowed' and data.get('id') == asked['id'] and len(data.get('key', '')) > 30
          and took < 6, f'{took} s')
    key = data.get('key', '')
    check('Only a hash of its key is kept', key and not any(key in f.read_text(errors='ignore') for f in server.state.glob('*.json')))
    check('The answer is handed out once', server.ask('GET', f"/join/{asked['id']}")[1].get('data') == {'state': 'expired'})
    check('Nothing is left asking', server.helper({'action': 'joining'})['data']['joining'] == []
          and 'joining' not in server.helper({'action': 'downloads'})['data'])
    cancelled = server.join(address='100.64.0.29')[1]['data']
    gone = server.ask('DELETE', f"/join/{cancelled['id']}")[1].get('data')
    check('A device that stops asking takes its request away', gone == {'state': 'cancelled'}
          and server.helper({'action': 'joining'})['data']['joining'] == [], gone)
    reply = server.call(key, 'joining')
    check('Its key works', reply[0] == 200 and reply[1].get('ok') is True, reply)
    return key, asked['id']


def joining_refusals(server, phone):
    for action, fields in (('pairingCode', {}), ('phones', {}), ('unpair', {'id': '00000000'}), ('rename', {'name': 'x'})):
        reply = server.call(phone, action, **fields)[1]
        check(f'A phone cannot call {action}', reply.get('ok') is False and 'Mac' in reply.get('message', ''), reply.get('message'))
    for action in ('joining', 'devices', 'serverInfo'):
        check(f'A phone can call {action}', server.call(phone, action)[1].get('ok') is True)
    status, reply = server.ask('POST', '/join', {'name': 'x', 'kind': 'watch'})
    check('A request to join as something else is refused', reply.get('ok') is False, reply.get('message'))
    status, reply = server.ask('POST', '/join', {'name': 'x', 'kind': 'mac', 'publicKey': 'ssh-ed25519 AAAA'})
    check('A Mac asks with no ssh key: a key in the request is ignored', reply.get('ok') is True, reply.get('message'))
    server.helper({'action': 'deny', 'id': reply['data']['id']})
    status, reply = server.ask('POST', '/join', {'name': 'Living Room', 'model': 'Apple TV', 'kind': 'appletv'})
    check('An Apple TV can ask to connect', reply.get('ok') is True, reply.get('message'))
    server.helper({'action': 'deny', 'id': (reply.get('data') or {}).get('id', '')})
    status, reply = server.ask('POST', '/join', {'name': 'Den', 'model': 'Chromecast', 'kind': 'googletv'})
    check('A Google TV can ask to connect', reply.get('ok') is True, reply.get('message'))
    server.helper({'action': 'deny', 'id': (reply.get('data') or {}).get('id', '')})
    started_at = time.monotonic()
    reply = server.ask('GET', '/join/0badf00d')[1]
    check('An unknown request is answered at once, as expired',
          reply.get('data') == {'state': 'expired'} and time.monotonic() - started_at < 3, reply)
    check('A malformed request address is refused', server.ask('GET', '/join/../hello')[0] == 404)


def joining_mac(server, phone):
    asked = server.join('Test MacBook', 'mac', 'MacBook Air', '100.64.0.22')[1]['data']
    allowed = server.call(phone, 'allow', id=asked['id'])[1]
    check('A phone can allow a device', allowed.get('ok') is True, allowed.get('message'))
    data = server.ask('GET', f"/join/{asked['id']}")[1].get('data') or {}
    check('An allowed Mac gets a key, as a phone does', data.get('state') == 'allowed' and set(data) == {'state', 'key', 'id', 'name'}, list(data))
    denied = server.join('Test iPad', 'ipad', 'iPad Air', '100.64.0.23')[1]['data']
    server.call(phone, 'deny', id=denied['id'])
    answer = server.ask('GET', f"/join/{denied['id']}")[1].get('data')
    check("A device denied on a phone is told the phone's name", answer == {'state': 'denied', 'by': 'Test iPhone'}, answer)
    mac = data.get('key', '')
    code = server.call(mac, 'pairingCode')[1]
    check("A Mac's key runs as a Mac: it can make a pairing code", code.get('ok') is True, code.get('message'))
    renamed = server.call(mac, 'rename', name='Den')[1]
    check('A Mac can rename the server', renamed.get('ok') and renamed['data']['name'] == 'Den', renamed)
    check('/hello and refusals use the new name', server.ask('GET', '/hello')[1]['data']['name'] == 'Den'
          and server.call(mac, 'removeDevice', id='server')[1].get('message') == 'Den itself can’t be removed.')
    server.call(mac, 'rename', name='Media Server')
    rows = {d['id']: d for d in server.call(mac, 'devices')[1]['data']['devices']}
    check('Devices lists the server first, then each device with its kind and model',
          list(rows)[0] == 'server' and rows['server']['kind'] == 'server' and rows[asked['id']]['kind'] == 'mac'
          and rows[asked['id']]['model'] == 'MacBook Air', list(rows.values())[:1])
    check('Devices says when a device last called', isinstance(rows[asked['id']]['seen'], int))
    return mac, asked['id']


def public_door(server, mac):
    """The public door on the made-up server, as Funnel passes requests on: no login, the device's address last in
    X-Forwarded-For."""
    def out(method, path, body=None, key=None, address='198.51.100.7', headers=None):
        return ask(server.public, method, path, body, login=None, key=key, address=address, headers=headers)

    status, reply = out('GET', '/hello')
    hello = reply.get('data') or {}
    check("The public door's /hello names the server, without its owner, tailnet address or library's pictures",
          status == 200 and hello.get('name') == 'Media Server' and hello.get('version') == 1 and 'owner' not in hello
          and 'address' not in hello and hello.get('posters') == [] and hello.get('backdrops') == []
          and hello.get('door') == 'public' and hello.get('kinds') == ['iphone', 'ipad'] and OWNER not in json.dumps(reply), reply)
    server.helper({'action': 'rename', 'name': 'Den'})
    check("For a minute, /hello there is answered from its last reply, as anyone can ask it",
          out('GET', '/hello')[1].get('data', {}).get('name') == 'Media Server'
          and server.ask('GET', '/hello')[1].get('data', {}).get('name') == 'Den')
    server.helper({'action': 'rename', 'name': 'Media Server'})
    refused = [out('POST', '/join', {'name': 'Den', 'model': 'Mac mini', 'kind': kind})
               for kind in ('mac', 'appletv', 'googletv', 'lgtv', None)]
    check('Only an iPhone or an iPad asks to connect there',
          all(r[0] == 403 and 'only an iPhone or an iPad' in r[1].get('message', '') for r in refused), refused)
    status, reply = out('POST', '/join', {'name': 'Test iPad', 'model': 'iPad Air', 'kind': 'ipad'})
    asked = reply.get('data') or {}
    ticket = asked.get('ticket', '')
    check("An iPad asks to connect there and gets its number with a ticket, but not how many devices the owner has",
          status == 200 and re.fullmatch('[0-9]{4}', asked.get('number', '')) and len(ticket) >= 32
          and asked.get('devices') == {}, reply)
    kept = (server.state / 'public-joins.json').read_text()
    check('The front door keeps a hash of the ticket, in a file only its user reads', asked.get('id', '-') in kept
          and ticket not in kept and (server.state / 'public-joins.json').stat().st_mode & 0o777 == 0o600, kept[:120])
    listed = {r['id']: r for r in server.helper({'action': 'joining'})['data']['joining']}
    check('The devices that allow it see that it asked over the internet', listed.get(asked.get('id'), {}).get('public') is True
          and set(listed.get(asked.get('id'), {})) == {'id', 'number', 'name', 'model', 'kind', 'asked', 'public'}, listed)
    home = (server.helper({'name': 'Kitchen iPad', 'model': 'iPad Air', 'kind': 'ipad', 'address': '192.168.1.30', 'home': True},
                          None, '--join').get('data') or {})
    listed = {r['id']: r for r in server.helper({'action': 'joining'})['data']['joining']}
    check('An ask at the home network\'s door is marked for the devices that allow it, as one from the internet is',
          listed.get(home.get('id'), {}).get('home') is True and 'public' not in listed.get(home.get('id'), {}), listed)
    server.helper({}, None, '--join-cancel', home.get('id', '00000000'))
    check('Without its ticket nobody waits on it or calls it off',
          out('GET', f"/join/{asked.get('id')}")[0] == 404
          and out('GET', f"/join/{asked.get('id')}", headers={'Prism-Ticket': 'x' * 32})[0] == 404
          and out('DELETE', f"/join/{asked.get('id')}")[0] == 404
          and asked.get('id') in [r['id'] for r in server.helper({'action': 'joining'})['data']['joining']])
    server.helper({'action': 'allow', 'id': asked.get('id', '')})
    server.stop()     # Its ticket still counts when the front door has started again.
    server.start()
    answer = out('GET', f"/join/{asked.get('id')}", headers={'Prism-Ticket': ticket})[1].get('data') or {}
    key = answer.get('key', '')
    check('With its ticket it gets its key once allowed, also after the front door started again',
          answer.get('state') == 'allowed' and len(key) > 30, answer)
    status, reply = out('POST', '/call', {'action': 'serverInfo'}, key=key)
    info = (reply.get('data') or {})
    check("Its key calls the helper there, and no reply tells the owner's login", status == 200 and reply.get('ok') is True
          and info.get('name') == 'Media Server' and OWNER not in json.dumps(reply), reply)
    check('Without a key, or with one never given, nothing', out('POST', '/call', {'action': 'serverInfo'})[0] == 401
          and out('POST', '/call', {'action': 'serverInfo'}, key='never-a-key')[0] == 401
          and out('GET', '/save?request=e30')[0] == 401)
    status, reply = out('POST', '/call', {'action': 'serverInfo'}, key=mac)
    check("A Mac's key is refused there, as it runs the helper as the owner",
          status == 403 and 'only an iPhone or an iPad' in reply.get('message', '')
          and out('GET', '/save?request=e30', key=mac)[0] == 403, reply)
    code = re.search(r'Pairing code: ([A-Z0-9-]{9})', subprocess.run(
        [str(server.state / 'helper.py'), '--pair'], capture_output=True, text=True, timeout=30,
        env=plain_environment(HOME=str(server.home))).stdout)
    tv = server.ask('POST', '/pair', {'code': code and code.group(1), 'name': 'Living Room', 'kind': 'appletv'})[1].get('data') or {}
    status, reply = out('POST', '/call', {'action': 'library'}, key=tv.get('key', 'x'))
    check("A TV's key is refused there", status == 403, reply)
    server.helper({'action': 'unpair', 'id': tv.get('id', '')})
    made = server.helper({'action': 'pairingCode'}).get('data') or {}
    link = urllib.parse.parse_qs(urllib.parse.urlsplit(made.get('link', '')).query)
    check("A pairing code gives the public door's address too, for a device without Tailscale",
          made.get('public') == PUBLIC_URL and link.get('public') == [PUBLIC_URL] and link.get('server') == [made.get('server')],
          made)
    check('A code never pairs a Mac there', out('POST', '/pair', {'code': 'XXXX-XXXX', 'name': 'x',
                                                                                   'kind': 'mac'})[0] == 403)
    # Asked over the internet and denied: the device isn't told which of the owner's devices said no.
    denied = (out('POST', '/join', {'name': 'Stranger', 'model': 'iPhone', 'kind': 'iphone'}, address='198.51.100.12')[1]
              .get('data') or {})
    server.call(mac, 'deny', id=denied.get('id', ''))
    answer_denied = out('GET', f"/join/{denied.get('id')}", headers={'Prism-Ticket': denied.get('ticket', '')})[1].get('data')
    check("A device denied there is told so, without the name of the device that said no", answer_denied == {'state': 'denied'},
          answer_denied)
    # Five asks to connect from one network in ten minutes, and ten tries of a code.
    statuses = [out('POST', '/join', {'name': 'Test iPhone', 'model': 'iPhone', 'kind': 'iphone'}, address='198.51.100.8')
                for _ in range(6)]
    other = out('POST', '/join', {'name': 'Other iPhone', 'model': 'iPhone', 'kind': 'iphone'}, address='198.51.100.9')
    check('An address asks to connect at most five times in ten minutes; another still can',
          [s for s, _ in statuses] == [200] * 5 + [429] and other[0] == 200
          and statuses[-1][1].get('message') == 'Too many tries from this network. Try again in a few minutes.',
          [s for s, _ in statuses] + [other[0]])
    # Called off, by the device that asked, with its ticket.
    for status, reply in (statuses[4], other):
        data = reply.get('data') or {}
        out('DELETE', f"/join/{data.get('id')}", headers={'Prism-Ticket': data.get('ticket', '')})
    # Two asks wait from the internet at once, apart from the tailnet's five.
    waiting = [out('POST', '/join', {'name': 'Third iPhone', 'model': 'iPhone', 'kind': 'iphone'}, address=address)[1]
               for address in ('198.51.100.20', '198.51.100.21', '198.51.100.22')]
    tailnet = server.join(address='100.64.0.60')[1]
    check('At most two ask to connect over the internet at once, and a device on the tailnet still can',
          [w.get('ok') for w in waiting] == [True, True, False] and tailnet.get('ok') is True
          and waiting[2].get('message') == 'Too many devices are asking to connect over the internet. Try again in a few minutes.',
          [w.get('message') for w in waiting] + [tailnet.get('message')])
    server.ask('DELETE', f"/join/{(tailnet.get('data') or {}).get('id')}")
    # One IPv6 network is one network, whatever address in its /64 it asks from.
    moving = [out('POST', '/join', {'name': 'Test iPhone', 'model': 'iPhone', 'kind': 'iphone'}, address=f'2001:db8:1::{n}')[0]
              for n in range(1, 7)]
    check('An IPv6 network asks five times in ten minutes, from any of its addresses; another network still can',
          moving == [200] * 5 + [429]
          and out('POST', '/join', {'name': 'x', 'model': 'iPhone', 'kind': 'iphone'}, address='2001:db8:2::1')[0] == 200, moving)
    for data in [w.get('data') or {} for w in waiting]:
        out('DELETE', f"/join/{data.get('id')}", headers={'Prism-Ticket': data.get('ticket', '')})
    joined = json.loads((server.state / 'joining.json').read_text())
    joined['requests'] = [r for r in joined['requests'] if not r.get('public')]
    (server.state / 'joining.json').write_text(json.dumps(joined))
    # A code tried there: ten times from an address, and its wrong tries don't end the owner's code.
    tries = [out('POST', '/pair', {'code': 'XXXX-XXXX', 'name': 'x', 'kind': 'iphone'}, address='198.51.100.10')
             for _ in range(11)]
    check('A code is tried at most ten times from an address in ten minutes', 429 not in [t[0] for t in tries[:10]]
          and tries[10][0] == 429 and tries[9][1].get('message') == 'That code isn’t right. Check it and try again.',
          [t[0] for t in tries])
    paired = out('POST', '/pair', {'code': made.get('code'), 'name': 'Travel iPad', 'kind': 'ipad'}, address='198.51.100.13')
    key_paired = (paired[1].get('data') or {}).get('key', '')
    check("Wrong codes tried there don't end the owner's code: it still pairs, there too",
          paired[0] == 200 and key_paired and out('POST', '/call', {'action': 'serverInfo'}, key=key_paired)[0] == 200, paired)
    server.helper({'action': 'unpair', 'id': (paired[1].get('data') or {}).get('id', '')})
    review_code(server, out)
    check('Called off with its ticket, an ask is gone',
          not any(r['address'].startswith('198.51.100.') for r in server.requests()), server.requests())
    check('It answers nothing else', out('GET', '/devices')[0] == 404 and out('OPTIONS', '/call')[0] == 404
          and out('PUT', '/call')[0] in (404, 501))
    server.helper({'action': 'removeDevice', 'id': answer.get('id', '')})


def review_code(server, out):
    """A code for App Review (helper.py --review-code): several devices, for days, beside the owner's own code."""
    def made(*words):
        return subprocess.run([str(server.state / 'helper.py'), '--review-code', *words], capture_output=True, text=True,
                              timeout=30, env=plain_environment(HOME=str(server.home)))

    shown = made('14')
    found = re.search(r'Code for App Review: ([A-Z0-9-]{9})', shown.stdout)
    check("A code for App Review is made with the public door on, and names the public door's address and its link",
          shown.returncode == 0 and found and f'Server: {PUBLIC_URL}' in shown.stdout
          and 'mediamanager://pair?' + urllib.parse.urlencode({'public': PUBLIC_URL, 'code': found.group(1)}) in shown.stdout,
          shown.stdout + shown.stderr)
    code = found.group(1) if found else 'XXXX-XXXX'
    status, reply = server.ask('POST', '/pair', {'code': code, 'name': 'Tailnet iPhone', 'kind': 'iphone'})
    check('It pairs nothing at the tailnet door, where tries have no limit', reply.get('ok') is False, reply)
    check('It takes a number of days up to 30, or off', made('31').returncode != 0 and made('0').returncode != 0
          and made().returncode != 0)
    owners = server.helper({'action': 'pairingCode'}).get('data') or {}
    paired = [out('POST', '/pair', {'code': code, 'name': f'Review iPhone {n}', 'kind': 'iphone'}, address=f'198.51.100.{40 + n}')
              for n in range(2)]
    keys = [(reply.get('data') or {}).get('key', '') for _, reply in paired]
    check('It pairs more than one device there, each with its own key that calls the helper',
          [status for status, _ in paired] == [200, 200] and all(keys) and keys[0] != keys[1]
          and all(out('POST', '/call', {'action': 'serverInfo'}, key=key)[0] == 200 for key in keys), paired)
    kept = json.loads((server.state / 'phones.json').read_text())
    check('It counts the devices it pairs, and keeps only a hash of itself',
          kept.get('reviewCode', {}).get('left') == 8 and code.replace('-', '') not in json.dumps(kept), kept.get('reviewCode'))
    wrong = [out('POST', '/pair', {'code': 'XXXX-XXXX', 'name': 'x', 'kind': 'iphone'}, address='198.51.100.50')[1]
             .get('message') for _ in range(6)]
    owner = server.ask('POST', '/pair', {'code': owners.get('code'), 'name': 'Owner iPad', 'kind': 'ipad'})
    check("Neither ends the other: wrong tries leave it, and the owner's one-time code still pairs beside it",
          wrong == ['That code isn’t right. Check it and try again.'] * 6 and owner[0] == 200
          and out('POST', '/pair', {'code': code, 'name': 'Review iPad', 'kind': 'ipad'}, address='198.51.100.51')[0] == 200,
          [wrong, owner])
    kept = json.loads((server.state / 'phones.json').read_text())
    kept['reviewCode']['expires'] = time.time() - 1
    (server.state / 'phones.json').write_text(json.dumps(kept))
    status, reply = out('POST', '/pair', {'code': code, 'name': 'Late iPhone', 'kind': 'iphone'}, address='198.51.100.52')
    check('Past its days it pairs nothing', reply.get('ok') is False and 'expired' in reply.get('message', ''), reply)
    made('14')
    ended = made('off')
    check('--review-code off ends it at once', ended.returncode == 0 and 'no longer works' in ended.stdout
          and 'reviewCode' not in json.loads((server.state / 'phones.json').read_text()), ended.stdout + ended.stderr)
    door = json.loads((server.state / 'frontdoor.json').read_text())
    (server.state / 'frontdoor.json').write_text(json.dumps({k: v for k, v in door.items() if k != 'publicAddress'}))
    refused = made('14')
    (server.state / 'frontdoor.json').write_text(json.dumps(door))
    check('Without the public door it makes no code', refused.returncode != 0 and 'needs the public door' in refused.stderr,
          refused.stdout + refused.stderr)
    for device in server.helper({'action': 'devices'})['data']['devices']:
        if device.get('name', '').startswith(('Review ', 'Owner iPad')):
            server.helper({'action': 'removeDevice', 'id': device['id']})


def joining_answers(server):
    asked = server.join(address='100.64.0.30')[1]['data']
    server.helper({'action': 'deny', 'id': asked['id']})
    answer = server.ask('GET', f"/join/{asked['id']}")[1].get('data')
    check('A device denied on the server is told so, once, with the server named', answer == {'state': 'denied', 'by': 'Media Server'}
          and server.ask('GET', f"/join/{asked['id']}")[1].get('data') == {'state': 'expired'}, answer)
    late = server.helper({'action': 'allow', 'id': asked['id']})
    check('An answered request cannot be answered again', late.get('ok') is False, late.get('message'))
    asked = server.join(address='100.64.0.31')[1]['data']
    joining = json.loads((server.state / 'joining.json').read_text())
    for request in joining['requests']:
        request['expires'] = int(time.time()) - 1     # Five minutes on.
    (server.state / 'joining.json').write_text(json.dumps(joining))
    check('A request past its five minutes has expired', server.ask('GET', f"/join/{asked['id']}")[1].get('data') == {'state': 'expired'}
          and server.helper({'action': 'joining'})['data']['joining'] == [])
    first = server.join(address='100.64.0.32')[1]['data']
    second = server.join(address='100.64.0.32')[1]['data']
    check('One request at a time from an address: a new one replaces it',
          server.ask('GET', f"/join/{first['id']}")[1].get('data') == {'state': 'expired'}
          and [r['id'] for r in server.requests()] == [second['id']])
    for number in range(4):
        server.join(address=f'100.64.0.{40 + number}')
    sixth = server.join(address='100.64.0.50')[1]
    check('At most five ask at once', sixth.get('ok') is False and len(server.requests()) == 5, sixth.get('message'))
    started_at = time.monotonic()
    reply = server.ask('GET', f"/join/{second['id']}")[1]
    check('/join/<id> waits 25 seconds, then says it is still waiting',
          reply.get('data') == {'state': 'waiting'} and 24 < time.monotonic() - started_at < 30, round(time.monotonic() - started_at, 1))
    for request in server.requests():
        server.helper({'action': 'deny', 'id': request['id']})
    another = server.join(address='100.64.0.51')[1]
    check('Requests answered but not yet collected leave room for another', another.get('ok') is True, another.get('message'))


def joining_removing(server, phone, phone_id, mac, mac_id):
    removed = server.call(mac, 'removeDevice', id=phone_id)[1]
    check('A Mac removes a phone', removed.get('ok') and phone_id not in [d['id'] for d in removed['data']['devices']])
    status, reply = server.call(phone, 'joining')
    check('A removed phone is refused, with the server named, and the Mac that removed it', status == 401
          and reply.get('message') == 'This device isn’t connected to Media Server. Connect it again.'
          and reply.get('by') == 'Test MacBook', reply)
    server.helper({'action': 'removeDevice', 'id': mac_id})
    status, reply = server.call(mac, 'joining')
    check('A Mac removed on the server is refused, with the server as who removed it', status == 401
          and reply.get('by') == 'Media Server', reply)
    status, reply = server.call('never-a-key', 'joining')
    check('A key never seen is refused without anyone named', status == 401 and 'by' not in reply, reply)
    check('The server itself cannot be removed', server.helper({'action': 'removeDevice', 'id': 'server'}).get('ok') is False)


def joining_code(server):
    found = re.search(r'Pairing code: ([A-Z0-9-]{9})', subprocess.run(
        [str(server.state / 'helper.py'), '--pair'], capture_output=True, text=True, timeout=30,
        env=plain_environment(HOME=str(server.home))).stdout)
    paired = server.ask('POST', '/pair', {'code': found and found.group(1), 'name': 'Old iPhone'})[1].get('data') or {}
    check('A code made with --pair still pairs a phone', server.call(paired.get('key', 'x'), 'joining')[1].get('ok') is True)
    # A device that says what it is is listed as that; never as a Mac, which pairs over ssh.
    kinds = {}
    for name, kind in (('Living Room', 'appletv'), ('Den', 'googletv'), ('Not a Mac', 'mac')):
        code = re.search(r'Pairing code: ([A-Z0-9-]{9})', subprocess.run(
            [str(server.state / 'helper.py'), '--pair'], capture_output=True, text=True, timeout=30,
            env=plain_environment(HOME=str(server.home))).stdout)
        made = server.ask('POST', '/pair', {'code': code and code.group(1), 'name': name, 'kind': kind})[1].get('data') or {}
        kinds[name] = (made.get('id'), made.get('key'))
    rows = {d['id']: d for d in server.call(kinds['Living Room'][1] or 'x', 'devices')[1].get('data', {}).get('devices', [])}
    check('A device paired with a code is listed as the kind it says',
          rows.get(kinds['Living Room'][0], {}).get('kind') == 'appletv', rows.get(kinds['Living Room'][0]))
    check('A Google TV paired with a code is listed as a Google TV',
          rows.get(kinds['Den'][0], {}).get('kind') == 'googletv', rows.get(kinds['Den'][0]))
    check('A code never pairs a Mac: it is listed as a phone',
          rows.get(kinds['Not a Mac'][0], {}).get('kind') == 'iphone', rows.get(kinds['Not a Mac'][0]))
    for id, _ in kinds.values():
        server.helper({'action': 'unpair', 'id': id or ''})
    listed = server.helper({'action': 'phones'})['data']['phones']
    check('phones still lists each as id, name and added', listed and all(set(p) == {'id', 'name', 'added'} for p in listed), listed)
    check('unpair still removes a phone', server.helper({'action': 'unpair', 'id': paired.get('id', '')}).get('ok') is True
          and server.call(paired.get('key', 'x'), 'joining')[0] == 401)
    made = server.helper({'action': 'pairingCode'})
    check('A Mac with its own ssh key can still make a code', made.get('ok') is True, made.get('message'))


def joining_unreadable(server):
    """phones.json or joining.json is there and can't be read: the request is refused and the file left as it is, where
    taking it for empty would save an empty list over every device's key (failure-modes.md, 647)."""
    asks = {'phones.json': lambda: server.ask('POST', '/pair', {'code': 'AAAA-BBBB', 'name': 'Late iPhone'}),
            'joining.json': lambda: server.join(name='Late iPhone', address='100.64.0.29')}
    for name, request in asks.items():
        file = server.state / name
        good = file.read_bytes()
        file.write_bytes(b'not the list')
        try:
            status, reply = request()
            check(f'With {name} unreadable, a request that would change it is refused and it is left as it is',
                  reply.get('ok') is False and 'can’t read' in (reply.get('message') or '') and file.read_bytes() == b'not the list',
                  f"{status} {reply.get('message')}")
        finally:
            file.write_bytes(good)


def joining_over_ssh(server):
    """The front door's own key is tied to MEDIA_MANAGER_CALLER=phone; a Mac's call asks for 'caller=mac'."""
    folder = SCRATCH / 'sshd'
    folder.mkdir()
    for name in ('host', 'frontdoor-key'):
        subprocess.run(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', str(folder / name)], check=True)
    public = ' '.join((folder / 'frontdoor-key.pub').read_text().split()[:2])
    # The line install-frontdoor.sh prints, for this made-up server.
    (folder / 'keys').write_text(f'command="env MEDIA_MANAGER_CALLER=phone MEDIA_MANAGER_STREAM_HOST=127.0.0.1 '
                                 f'HOME={server.home} {server.state}/helper.py",from="127.0.0.1",restrict {public}\n')
    port = free_port()
    (folder / 'config').write_text(f'Port {port}\nListenAddress 127.0.0.1\nHostKey {folder}/host\nAuthorizedKeysFile {folder}/keys\n'
                                   f'PidFile {folder}/pid\nUsePAM no\nStrictModes no\nPasswordAuthentication no\n'
                                   'KbdInteractiveAuthentication no\n')
    host = ' '.join((folder / 'host.pub').read_text().split()[:2])
    (folder / 'known').write_text(f'[127.0.0.1]:{port} {host}\n')
    sshd = started(['/usr/sbin/sshd', '-D', '-e', '-f', str(folder / 'config')], port)
    try:
        command = ['/usr/bin/ssh', '-F', 'none', '-T', '-p', str(port), '-i', str(folder / 'frontdoor-key'), '-o', 'BatchMode=yes',
                   '-o', 'IdentitiesOnly=yes', '-o', 'StrictHostKeyChecking=yes', '-o', f'UserKnownHostsFile={folder / "known"}',
                   f'{getpass.getuser()}@127.0.0.1']

        def over(*asked, request=b'{"action": "pairingCode"}'):
            done = subprocess.run(command + list(asked), input=request, capture_output=True, timeout=30)
            return json_of(done.stdout)
        as_phone, as_mac = over(), over('caller=mac')
        check("Over the front door's ssh key, a phone's call is still a phone's", as_phone.get('ok') is False, as_phone.get('message'))
        check("Over the front door's ssh key, a Mac's call (caller=mac) runs as a Mac", as_mac.get('ok') is True, as_mac.get('message'))
        bad = over('caller=mac; echo')
        check('Any other command over that key is a phone', bad.get('ok') is False, bad.get('message'))
        ipad = server.joined('ipad', 'Test iPad', '100.64.0.60')
        named = over('caller=mac', f"device={ipad['id']}")
        check("Over that key, a Mac's call naming its device still runs as a Mac", named.get('ok') is True, named.get('message'))
        asked = server.join(address='100.64.0.61')[1]['data']
        over(f"device={ipad['id']}", request=json.dumps({'action': 'deny', 'id': asked['id']}).encode())
        answer = server.ask('GET', f"/join/{asked['id']}")[1].get('data')
        check('Over that key, the device a call names is who denied', answer == {'state': 'denied', 'by': 'Test iPad'}, answer)
    finally:
        sshd.terminate()
        sshd.wait(10)


def joining_stand_in():
    """The stand-in, as the screen tests run it, allowing every request after 3 seconds."""
    port = free_port()
    door = started([PYTHON, str(ROOT / 'server/frontdoor.py'), '--stand-in', str(ROOT / 'tests/fixture/stand-in.py'),
                    '--port', str(port)], port, MEDIA_MANAGER_FIXTURE_STATE=str(SCRATCH / 'stand-in.json'),
                   MEDIA_MANAGER_STAND_IN_ALLOW='after:3')
    try:
        hello = ask(port, 'GET', '/hello', login=None)[1].get('data') or {}
        # Enough of each for the walls, which wait for 12 posters (iPhone) and 8 backdrops (Mac) before showing.
        check("The stand-in's /hello has its name and owner, and posters and backdrops from the fixture",
              hello.get('name') == 'Media Server' and 12 <= len(hello.get('posters', [])) <= 24
              and 8 <= len(hello.get('backdrops', [])) <= 12 and all(re.fullmatch(r'/\w+\.jpg', p) for p in hello['posters']),
              {k: hello.get(k) for k in ('name', 'owner')} | {k: len(hello.get(k, [])) for k in ('posters', 'backdrops')})
        asked = ask(port, 'POST', '/join', {'name': 'Test iPhone', 'model': 'iPhone 18 Pro', 'kind': 'iphone'}, login=None)[1]['data']
        piggyback = ask(port, 'POST', '/call', {'action': 'downloads'}, login=None)[1]['data'].get('joining', [])
        check("The stand-in's downloads carry the request", [r['id'] for r in piggyback] == [asked['id']])
        started_at = time.monotonic()
        data = ask(port, 'GET', f"/join/{asked['id']}", login=None)[1].get('data') or {}
        took = round(time.monotonic() - started_at, 1)
        check('The stand-in allows it after 3 seconds, with a key', data.get('state') == 'allowed'
              and data.get('key') == f"stand-in-{asked['id']}" and 1 < took < 6, f'{took} s')
        rows = ask(port, 'POST', '/call', {'action': 'devices'}, login=None)[1]['data']['devices']
        check("It is in the stand-in's devices", asked['id'] in [d['id'] for d in rows] and rows[0]['kind'] == 'server')
        cancelled = ask(port, 'POST', '/join', {'name': 'Test iPad', 'model': 'iPad', 'kind': 'ipad'}, login=None,
                        address='100.64.0.30')[1]['data']
        ask(port, 'DELETE', f"/join/{cancelled['id']}", login=None)
        left = ask(port, 'POST', '/call', {'action': 'joining'}, login=None)[1]['data']['joining']
        check("The stand-in takes a cancelled request away", cancelled['id'] not in [r['id'] for r in left], left)
    finally:
        door.terminate()
        door.wait(10)
    port = free_port()
    door = started([PYTHON, str(ROOT / 'server/frontdoor.py'), '--stand-in', str(ROOT / 'tests/fixture/stand-in.py'),
                    '--port', str(port)], port, MEDIA_MANAGER_FIXTURE_STATE=str(SCRATCH / 'stand-in-deny.json'))
    try:
        asked = ask(port, 'POST', '/join', {'name': 'Test iPad', 'model': 'iPad Air', 'kind': 'ipad'}, login=None)[1]['data']
        ask(port, 'POST', '/call', {'action': 'deny', 'id': asked['id']}, login=None, key='stand-in-9d41b2c0')
        answer = ask(port, 'GET', f"/join/{asked['id']}", login=None)[1].get('data')
        check("The stand-in's deny reaches the device, naming the device that denied it",
              answer == {'state': 'denied', 'by': 'Mac mini'}, answer)
        ask(port, 'POST', '/call', {'action': 'removeDevice', 'id': '5e0c9a71'}, login=None, key='stand-in-9d41b2c0')
        status, reply = ask(port, 'POST', '/call', {'action': 'joining'}, login=None, key='stand-in-5e0c9a71')
        check("The stand-in refuses a removed device's key, naming the device that removed it",
              status == 401 and reply.get('by') == 'Mac mini', reply)
    finally:
        door.terminate()
        door.wait(10)


# The home network's door, for TVs without Tailscale

def ask_tv(port, method, path, body=None, key=None, timeout=60):
    """A request to a home-network door on 127.0.0.1, over its HTTPS as a TV makes it: the status, the reply's JSON and
    the SHA-256 of the certificate the door showed, which a TV pins rather than checks against an authority."""
    context = ssl.create_default_context()
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    connection = http.client.HTTPSConnection('127.0.0.1', port, context=context, timeout=timeout)
    try:
        connection.connect()
        seen = hashlib.sha256(connection.sock.getpeercert(binary_form=True)).hexdigest()
        connection.request(method, path, body=json.dumps(body).encode() if body is not None else None,
                           headers={'Content-Type': 'application/json', **({'Authorization': f'Bearer {key}'} if key else {})})
        response = connection.getresponse()
        return response.status, json_of(response.read()), seen
    except OSError:
        return 0, {}, None
    finally:
        connection.close()


def read(url, headers=None):
    """A plain GET, as a TV's player makes it: the status, the body and the headers."""
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers=headers or {}), timeout=60) as response:
            return response.status, response.read(), response.headers
    except urllib.error.HTTPError as error:
        return error.code, error.read(), error.headers
    except OSError:
        return 0, b'', {}


def preflight(url):
    """What a page's player asks before it reads part of a stream: the status, and the headers it may send."""
    parts = urllib.parse.urlsplit(url)
    connection = http.client.HTTPConnection(parts.hostname, parts.port, timeout=30)
    try:
        connection.request('OPTIONS', parts.path, headers={'Origin': 'null', 'Access-Control-Request-Method': 'GET',
                                                          'Access-Control-Request-Headers': 'range'})
        response = connection.getresponse()
        response.read()
        return response.status, response.headers.get('Access-Control-Allow-Headers')
    except OSError:
        return 0, None
    finally:
        connection.close()


RULES = """
import json, sys
server, stand_in = sys.argv[1:3]
sys.argv = ['frontdoor.py', '--stand-in', stand_in, '--port', '1', '--lan-port', '7000', '--lan-stream-port', '7001']
sys.path.insert(0, server)
import frontdoor as f
nearby = {a: f.is_nearby(a) for a in ('192.168.1.20', '10.0.0.5', '172.20.1.2', '127.0.0.1', 'fe80::1', '::ffff:192.168.1.20',
                                       '100.64.0.7', '8.8.8.8', 'fd7a:115c:a1e0::1', '::ffff:8.8.8.8', 'nonsense')}
title = 'http://127.0.0.1:8096/videos/0a1b2c3d4e5f60718293a4b5c6d7e8f9/master.m3u8?MediaSourceId=x&api_key=SECRET'
piece = 'http://127.0.0.1:8096/videos/0a1b2c3d4e5f60718293a4b5c6d7e8f9/hls1/main/0.ts?api_key=SECRET&runtimeTicks=0'
other = 'http://127.0.0.1:8096/videos/ffffffffffffffffffffffffffffffff/master.m3u8?api_key=SECRET'
away = 'http://127.0.0.1:1/away/' + 'a' * 32 + '/master.m3u8'
picture = 'https://image.tmdb.org/t/p/w500/abc.jpg'
elsewhere = 'http://127.0.0.1:5432/some/thing/x?api_key=SECRET'
everything = 'http://127.0.0.1:8096/Items?api_key=SECRET'
climbing = 'http://127.0.0.1:8096/videos/0a1b2c3d4e5f60718293a4b5c6d7e8f9/../Items?api_key=SECRET'
videos = 'http://127.0.0.1:8096/videos/abc?api_key=SECRET'
changed = {u: f.lan_url(u, '192.168.1.5') for u in (title, piece, other, away, picture, elsewhere, everything, climbing, videos)}
# Audiobookshelf's: a book in one file through a listening session, another's, and a book in several files as HLS.
session = 'http://127.0.0.1:13378/public/session/0a1b2c3d-4e5f-6071-8293-a4b5c6d7e8f9/track/1'
# The last two name no one session: every session's, never given.
books = [session, session.replace('0a1b', 'ffff'), 'http://127.0.0.1:13378/hls/0a1b2c3d-4e5f-6071-8293-a4b5c6d7e8f9/output.m3u8',
         'http://127.0.0.1:13378/public/session/track', 'http://127.0.0.1:13378/public/session/a.b/track/1']
f.CONFIG.update(login='someone@github', streamHost='100.64.0.9')
info = {'ok': True, 'data': {'serverInfo': {'data': {'name': 'Media Server', 'owner': 'someone@github', 'address': '100.64.0.9',
                                                     'parts': ['books']}},
                             'links': ['http://100.64.0.9:5432/x', 'kept'], 'note': 'Shared by someone@github'}}
told = f.lan_strings(info, '192.168.1.5', f.lan_untold())
playlist = f.lan_playlist('#EXTM3U\\n#EXT-X-MEDIA:TYPE=SUBTITLES,URI="subs.m3u8?api_key=SECRET&x=1"\\nmain.m3u8?ApiKey=SECRET\\n',
                          '192.168.1.5')
# Jellyfin's list for an HDR title: as it is, then its SDR copies, at one bitrate under one play session.
versions = f.lan_playlist('#EXTM3U\\n#EXT-X-MEDIA:TYPE=SUBTITLES,URI="subs.m3u8?PlaySessionId=abc&api_key=SECRET"\\n'
                          '#EXT-X-STREAM-INF:BANDWIDTH=9,VIDEO-RANGE=PQ\\nmain.m3u8?DeviceId=d&PlaySessionId=abc&api_key=SECRET\\n'
                          '#EXT-X-STREAM-INF:BANDWIDTH=9,VIDEO-RANGE=SDR\\nmain.m3u8?DeviceId=d&PlaySessionId=abc&AllowVideoStreamCopy=false\\n'
                          '#EXT-X-STREAM-INF:BANDWIDTH=9,VIDEO-RANGE=SDR\\nmain.m3u8?PlaySessionId=abc&VideoCodec=h264\\n', '192.168.1.5')
# A version's own list, whose pieces carry its session as it was asked for.
pieces = f.lan_playlist('#EXTM3U\\n#EXT-X-MAP:URI="hls1/main/-1.mp4?PlaySessionId=abc-2"\\n#EXTINF:3,\\nhls1/main/0.mp4?PlaySessionId=abc-2\\n',
                        '192.168.1.5')
print(json.dumps({'nearby': nearby, 'changed': changed, 'playlist': playlist, 'versions': versions, 'pieces': pieces, 'told': told,
                  'books': [f.lan_url(u, '192.168.1.5') for u in books],
                  'urls': [title, piece, other, away, picture, elsewhere, everything, climbing, videos]}))
"""


def home_network_rules():
    """What the home network's door answers and how it changes a stream's address, from frontdoor.py itself."""
    home = SCRATCH / 'lan-rules'
    home.mkdir(parents=True, exist_ok=True)
    # As a server's settings name its players: Jellyfin's port for devices, and Audiobookshelf's.
    (home / 'settings.json').write_text(json.dumps({'jellyfin': {'url': 'http://127.0.0.1:8096', 'streamPort': 8096},
                                                    'audiobookshelf': {'url': 'http://127.0.0.1:13378', 'streamPort': 13378}}))
    done = subprocess.run([PYTHON, '-c', RULES, str(ROOT / 'server'), str(ROOT / 'tests/fixture/stand-in.py')],
                          capture_output=True, text=True, timeout=60, env=plain_environment(MEDIA_MANAGER_HOME=str(home)))
    found = json_of(done.stdout)
    nearby = found.get('nearby', {})
    check('The home network is private addresses and this Mac, not the tailnet or the internet',
          [k for k, v in nearby.items() if v] == ['192.168.1.20', '10.0.0.5', '172.20.1.2', '127.0.0.1', 'fe80::1',
                                                  '::ffff:192.168.1.20'], nearby or done.stderr[-300:])
    title, piece, other, away, picture, elsewhere, everything, climbing, videos = found.get('urls') or [''] * 9
    changed = found.get('changed', {})

    def key(url):
        played = re.fullmatch(r'http://192\.168\.1\.5:7001/play/([A-Za-z0-9_-]{32})/videos/.*', url or '')
        return played and played.group(1)
    check("Jellyfin's addresses go through the stream port, under a key, without its sign-in",
          all(key(changed.get(u)) for u in (title, piece, other))
          and not any('SECRET' in changed.get(u, '') for u in (title, piece, other))
          and changed.get(piece, '').endswith('/hls1/main/0.ts?runtimeTicks=0'), changed)
    check("One title's addresses share a key, and another title's has its own",
          key(changed.get(title)) == key(changed.get(piece)) != key(changed.get(other)), changed)
    check("The server's own encodings go to the stream port as they are, and other addresses stay",
          changed.get(away) == 'http://192.168.1.5:7001/away/' + 'a' * 32 + '/master.m3u8'
          and changed.get(picture) == picture, changed)
    check("Only the players' ports: another of this Mac's services gets no key", changed.get(elsewhere) == elsewhere, changed)
    check("No key reaches all of Jellyfin, or more than a title's folder, or climbs out of it", changed.get(everything) == ''
          and changed.get(climbing) == '' and changed.get(videos) == '', changed)
    check("Who owns the server and its tailnet address aren't told, in any reply",
          found.get('told') == {'ok': True, 'data': {'serverInfo': {'data': {'name': 'Media Server', 'parts': ['books']}},
                                                     'links': ['kept']}}, found.get('told'))
    told_books = found.get('books') or []
    heard = [re.fullmatch(r'http://192\.168\.1\.5:7001/play/([A-Za-z0-9_-]{32})(/.*)', u or '') for u in told_books[:3]]
    check("An audiobook goes through the stream port under a key that reaches its own listening session alone",
          len(heard) == 3 and all(heard) and heard[0][2] == '/public/session/0a1b2c3d-4e5f-6071-8293-a4b5c6d7e8f9/track/1'
          and heard[0][1] != heard[1][1] and heard[2][2].startswith('/hls/') and told_books[3:] == ['', ''], told_books)
    check("A playlist's own addresses lose Jellyfin's sign-in", found.get('playlist') ==
          '#EXTM3U\n#EXT-X-MEDIA:TYPE=SUBTITLES,URI="subs.m3u8?x=1"\nmain.m3u8\n', found.get('playlist'))
    check("Each version in a list of streams after the first plays under a session of its own; subtitles and pieces keep theirs",
          found.get('versions') == '#EXTM3U\n#EXT-X-MEDIA:TYPE=SUBTITLES,URI="subs.m3u8?PlaySessionId=abc"\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=9,VIDEO-RANGE=PQ\nmain.m3u8?DeviceId=d&PlaySessionId=abc\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=9,VIDEO-RANGE=SDR\nmain.m3u8?DeviceId=d&PlaySessionId=abc-2&AllowVideoStreamCopy=false\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=9,VIDEO-RANGE=SDR\nmain.m3u8?PlaySessionId=abc-3&VideoCodec=h264\n'
          and found.get('pieces') == '#EXTM3U\n#EXT-X-MAP:URI="hls1/main/-1.mp4?PlaySessionId=abc-2"\n#EXTINF:3,\n'
          'hls1/main/0.mp4?PlaySessionId=abc-2\n', (found.get('versions'), found.get('pieces')))


PUBLIC_RULES = """
import json, sys
server, stand_in = sys.argv[1:3]
sys.argv = ['frontdoor.py', '--stand-in', stand_in, '--port', '1', '--forwarded-port', '4172', '--public-port', '7002',
            '--public-url', 'https://Prism.Example.test:8443/']
sys.path.insert(0, server)
import frontdoor as f
addresses = {a: f.public_address(a) for a in ('https://prism.example.test', 'https://prism.example.test:443/',
                                              'https://prism.example.test:8443', 'http://prism.example.test',
                                              'https://prism.example.test/media', 'https://user@prism.example.test',
                                              'https://prism.example.test/?x=1', 'prism.example.test', 'https://')}
title = 'http://127.0.0.1:8096/videos/0a1b2c3d4e5f60718293a4b5c6d7e8f9/master.m3u8?MediaSourceId=x&api_key=SECRET'
away = 'http://100.64.0.9:4172/away/' + 'a' * 32 + '/master.m3u8'
picture = 'https://image.tmdb.org/t/p/w500/abc.jpg'
elsewhere = 'http://127.0.0.1:5432/some/thing/x?api_key=SECRET'
f.CONFIG.update(login='someone@github', streamHost='100.64.0.9', address='https://prism.example.test')
info = {'ok': True, 'data': {'serverInfo': {'data': {'name': 'Media Server', 'owner': 'someone@github', 'address': '100.64.0.9',
                                                     'site': 'https://prism.example.test'}},
                             'play': {'master': title, 'away': away, 'picture': picture, 'elsewhere': elsewhere}}}
told = f.lan_strings(info, None, f.public_untold(), f.PUBLIC_URL)
# A tagged server, such as a VPS: Tailscale gives its own ts.net name, the public address's host, as the login.
f.CONFIG.update(login='prism.example.test')
tagged = f.lan_strings(info, None, f.public_untold(), f.PUBLIC_URL)
f.CONFIG.update(login='someone@github')
playlist = f.lan_playlist('#EXTM3U\\n#EXT-X-STREAM-INF:BANDWIDTH=9\\n' + away.replace('master', 'main') + '\\n', None,
                          base=f.PUBLIC_URL)
answers = {a: f.PublicServer.verify_request(None, None, (a, 50000)) for a in ('127.0.0.1', '::1', '192.168.1.20', '100.64.0.7',
                                                                               '8.8.8.8')}
networks = [f.public_network(a) for a in ('198.51.100.7', '2001:db8:1:2::7', '2001:db8:1:2:aaaa::1', '2001:db8:1:3::7',
                                          '::ffff:198.51.100.7', 'not an address')]
broken = f.lan_url('http://[x', '192.168.1.5')
print(json.dumps({'url': f.PUBLIC_URL, 'addresses': addresses, 'told': told, 'tagged': tagged, 'playlist': playlist,
                  'answers': answers, 'networks': networks, 'broken': broken}))
"""


def public_rules():
    """The public door's address and how a reply's addresses change for it, from frontdoor.py itself."""
    home = SCRATCH / 'public-rules'
    home.mkdir(parents=True, exist_ok=True)
    (home / 'settings.json').write_text(json.dumps({'jellyfin': {'url': 'http://127.0.0.1:8096', 'streamPort': 8096}}))
    done = subprocess.run([PYTHON, '-c', PUBLIC_RULES, str(ROOT / 'server'), str(ROOT / 'tests/fixture/stand-in.py')],
                          capture_output=True, text=True, timeout=60, env=plain_environment(MEDIA_MANAGER_HOME=str(home)))
    found = json_of(done.stdout)
    addresses = found.get('addresses') or {}
    check('A public address is an https origin alone, written one way',
          found.get('url') == 'https://prism.example.test:8443' and addresses == {
              'https://prism.example.test': 'https://prism.example.test',
              'https://prism.example.test:443/': 'https://prism.example.test',
              'https://prism.example.test:8443': 'https://prism.example.test:8443', 'http://prism.example.test': '',
              'https://prism.example.test/media': '', 'https://user@prism.example.test': '',
              'https://prism.example.test/?x=1': '', 'prism.example.test': '', 'https://': ''},
          addresses or done.stderr[-300:])
    told = found.get('told') or {}
    played = (told.get('data') or {}).get('play') or {}
    check("At the public door a title's stream is at its address, under a key, without Jellyfin's sign-in",
          re.fullmatch(r'https://prism\.example\.test:8443/play/[A-Za-z0-9_-]{32}/videos/0a1b2c3d4e5f60718293a4b5c6d7e8f9/'
                       r'master\.m3u8\?MediaSourceId=x', played.get('master') or ''), played)
    check("The server's own encodings are at its address too, and other addresses stay as they are",
          played.get('away') == 'https://prism.example.test:8443/away/' + 'a' * 32 + '/master.m3u8'
          and played.get('picture') == 'https://image.tmdb.org/t/p/w500/abc.jpg'
          and played.get('elsewhere') == 'http://127.0.0.1:5432/some/thing/x?api_key=SECRET', played)
    check("Who owns the server and its tailnet address aren't told there; its ts.net name, which the public address shares, is",
          (told.get('data') or {}).get('serverInfo') == {'data': {'name': 'Media Server', 'site': 'https://prism.example.test'}},
          told)
    tagged = found.get('tagged') or {}
    kept = (tagged.get('data') or {}).get('play') or {}
    check("On a tagged server, whose login is its ts.net name, the streams are still given, and its tailnet address isn't",
          re.fullmatch(r'https://prism\.example\.test:8443/play/[A-Za-z0-9_-]{32}/videos/0a1b2c3d4e5f60718293a4b5c6d7e8f9/'
                       r'master\.m3u8\?MediaSourceId=x', kept.get('master') or '')
          and kept.get('away') == 'https://prism.example.test:8443/away/' + 'a' * 32 + '/master.m3u8'
          and 'address' not in ((tagged.get('data') or {}).get('serverInfo') or {}).get('data', {}), tagged)
    check("A playlist's addresses point at the public door",
          found.get('playlist') == '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=9\nhttps://prism.example.test:8443/away/'
          + 'a' * 32 + '/main.m3u8\n', found.get('playlist'))
    check('The limits count an IPv4 address, or an IPv6 /64, as one network', found.get('networks') == [
        '198.51.100.7', '2001:db8:1:2::/64', '2001:db8:1:2::/64', '2001:db8:1:3::/64', '198.51.100.7', 'not an address'],
          found.get('networks'))
    check("An address that can't be read is passed on as it is", found.get('broken') == 'http://[x', found.get('broken'))
    check('Only its proxy on this Mac reaches the public door',
          found.get('answers') == {'127.0.0.1': True, '::1': True, '192.168.1.20': False, '100.64.0.7': False, '8.8.8.8': False},
          found.get('answers'))


def box(kind, body, version=None):
    """An MP4 box, with a version and flags of 0 before its body when it has one."""
    body = body if version is None else bytes([version, 0, 0, 0]) + body
    return struct.pack('>I4s', 8 + len(body), kind) + body


def jellyfin_piece(sound):
    """A first piece as Jellyfin's ffmpeg writes one with a converted sound: the picture from 0, the sound from
    `sound` (below 0 by the encoder's delay), in a sidx and a moof's tfdt each, their 64-bit versions."""
    def track(number, start):
        return box(b'traf', box(b'tfhd', struct.pack('>I', number), 0) + box(b'tfdt', struct.pack('>q', start), 1)
                   + box(b'trun', struct.pack('>I', 0), 0))
    return (box(b'styp', b'msdh\0\0\0\0msdhmsix') + box(b'sidx', struct.pack('>IIqqHH', 1, 12288, 0, 0, 0, 0), 1)
            + box(b'sidx', struct.pack('>IIqqHH', 2, 48000, sound, 0, 0, 0), 1)
            + box(b'moof', box(b'mfhd', struct.pack('>I', 1), 0) + track(1, 0) + track(2, sound)) + box(b'mdat', bytes(5000)))


def piece_times(data):
    """A piece's sidx and tfdt times, in the order they come, as signed numbers."""
    times, at = [], 0
    while at + 8 <= len(data):
        size, kind = struct.unpack_from('>I4s', data, at)
        if kind == b'sidx':
            times.append(struct.unpack_from('>q', data, at + 20)[0])
        if kind in (b'moof', b'traf'):
            times += piece_times(data[at + 8:at + size])
        if kind == b'tfdt':
            times.append(struct.unpack_from('>q', data, at + 12)[0])
        at += max(size, 8)
    return times


# The test pattern's HLS as Jellyfin serves a stream: a part of a file when asked for one, as http.server doesn't.
RANGED = """
import functools, http.server, io, os, re, sys
class Ranged(http.server.SimpleHTTPRequestHandler):
    def send_head(self):
        found = re.fullmatch(r'bytes=(\\d+)-(\\d*)', self.headers.get('Range', ''))
        path = self.translate_path(self.path)
        if not found or not os.path.isfile(path):
            return super().send_head()
        size = os.path.getsize(path)
        start, end = int(found[1]), min(int(found[2] or size - 1), size - 1)
        with open(path, 'rb') as file:
            file.seek(start)
            part = file.read(end - start + 1)
        self.send_response(206)
        self.send_header('Content-Type', self.guess_type(path))
        self.send_header('Content-Range', f'bytes {start}-{end}/{size}')
        self.send_header('Content-Length', str(len(part)))
        self.end_headers()
        return io.BytesIO(part)

    def log_message(self, *_):
        pass
port, folder = int(sys.argv[1]), sys.argv[2]
http.server.ThreadingHTTPServer(('127.0.0.1', port), functools.partial(Ranged, directory=folder)).serve_forever()
"""


def home_network():
    """The stand-in with its home network's door, letting a TV in after a second, and its test pattern as HLS."""
    home_network_rules()
    public_rules()
    port, lan, streams, hls_port, public = free_port(), free_port(), free_port(), free_port(), free_port()
    home = SCRATCH / 'lan-home'
    home.mkdir()
    hls = Path(tempfile.gettempdir()) / 'media-manager-fixture-media/hls'     # Where the stand-in makes its HLS.
    hls.mkdir(parents=True, exist_ok=True)
    hls_server = started([PYTHON, '-c', RANGED, str(hls_port), str(hls)], hls_port)
    door = None
    try:
        door = started([PYTHON, str(ROOT / 'server/frontdoor.py'), '--stand-in', str(ROOT / 'tests/fixture/stand-in.py'),
                        '--port', str(port), '--lan-port', str(lan), '--lan-stream-port', str(streams),
                        '--public-port', str(public), '--public-url', 'https://prism.example.test:8443'], port,
                       PATH='/opt/homebrew/bin:' + os.environ.get('PATH', ''),     # The stand-in's ffmpeg.
                       MEDIA_MANAGER_FIXTURE_STATE=str(SCRATCH / 'lan-stand-in.json'), MEDIA_MANAGER_HOME=str(home),
                       MEDIA_MANAGER_STAND_IN_ALLOW='after:1', MEDIA_MANAGER_FIXTURE_HLS=str(hls_port))
        certificate = home / 'lan/cert.pem'
        pin = certificate.exists() and hashlib.sha256(ssl.PEM_cert_to_DER_cert(certificate.read_text())).hexdigest()
        status, reply, seen = ask_tv(lan, 'GET', '/hello')
        hello = reply.get('data') or {}
        check("The home network's door speaks HTTPS with the server's own certificate, made once and kept",
              status == 200 and seen and seen == pin and (home / 'lan/key.pem').stat().st_mode & 0o777 == 0o600, status)
        check('Its /hello names the server but not its owner or tailnet address, and who connects there',
              hello.get('name') == 'Media Server' and 'owner' not in hello and 'address' not in hello
              and hello.get('posters') and hello.get('door') == 'home' and 'mac' not in hello.get('kinds', ['mac'])
              and 'iphone' in hello.get('kinds', []), sorted(hello))
        status, reply, _ = ask_tv(lan, 'POST', '/join', {'name': 'Den', 'model': 'Mac mini', 'kind': 'mac'})
        check('It refuses a Mac, which runs the helper as the owner', status == 403
              and 'only a TV, an iPhone or an iPad' in reply.get('message', ''), reply)
        home_phone(lan, streams, port)
        status, reply, _ = ask_tv(lan, 'POST', '/join', {'name': 'Bedroom', 'model': 'OLED65C4PUA', 'kind': 'lgtv'})
        lg = reply.get('data') or {}
        check('An LG TV asks to connect too', status == 200 and re.fullmatch(r'\d{4}', str(lg.get('number', ''))), reply)
        if lg.get('id'):
            ask_tv(lan, 'DELETE', f"/join/{lg['id']}")
        status, reply, _ = ask_tv(lan, 'POST', '/join', {'name': 'Living Room', 'model': 'Google TV Streamer',
                                                          'kind': 'googletv'})
        asked = reply.get('data') or {}
        check('A Google TV asks to connect and gets a number to match', status == 200
              and re.fullmatch(r'[0-9a-f]{8}', asked.get('id', '')) and re.fullmatch(r'\d{4}', str(asked.get('number', ''))),
              reply)
        answer = (ask_tv(lan, 'GET', f"/join/{asked.get('id')}")[1].get('data') or {}) if asked else {}
        key = answer.get('key')
        check('Once allowed, it gets its key', answer.get('state') == 'allowed' and key, answer)
        # A phone asking on the tailnet: its answer, and its key, are for it alone.
        _, phone = ask(port, 'POST', '/join', {'name': 'Test iPhone', 'model': 'iPhone 18 Pro', 'kind': 'iphone'})
        phone_id = (phone.get('data') or {}).get('id', '')
        status, reply, _ = ask_tv(lan, 'GET', f'/join/{phone_id}')
        check("It can't wait on another device's request to connect, or call one off",
              re.fullmatch(r'[0-9a-f]{8}', phone_id) and status == 404 and not (reply.get('data') or {}).get('key')
              and ask_tv(lan, 'DELETE', f'/join/{phone_id}')[0] == 404, (phone, status, reply))
        # While the phone waits: Downloads names who is asking to connect, for the owner's devices, and not to a TV.
        status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'downloads'}, key=key)
        listed = reply.get('data') or {}
        status_screen, screen_reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'screen', 'names': ['home'], 'fresh': False},
                                                key=key, timeout=60)
        answered = [a.get('data') or {} for a in (screen_reply.get('data') or {}).get('answers') or [] if a.get('action') == 'downloads']
        check("A TV reads Downloads, without who else is asking to connect, there or in Home's answers",
              status == 200 and 'downloads' in listed and 'joining' not in listed and status_screen == 200 and answered
              and not any('joining' in a for a in answered), (status, sorted(listed), status_screen, [sorted(a) for a in answered]))
        if re.fullmatch(r'[0-9a-f]{8}', phone_id):
            ask(port, 'DELETE', f'/join/{phone_id}')
        status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'browse'}, key=key)
        rows = reply.get('data') or {}
        status_request, asked, _ = ask_tv(lan, 'POST', '/call', {'action': 'request', 'type': 'movie',
                                                                  'id': ((rows.get('movies') or [{}])[0]).get('id'), 'seasons': None},
                                          key=key)
        check("It reads Discover and requests a title", status == 200 and rows.get('trending') and status_request == 200
              and (asked.get('data') or {}).get('outcome') == 'requested', (status, status_request, asked))
        downloads = [d for d in listed.get('downloads') or [] if d.get('group') == 'active']
        status_pause = ask_tv(lan, 'POST', '/call', {'action': 'pause', 'hashes': [downloads[0]['hash']]}, key=key)[0] \
            if downloads else 0
        status_delete = ask_tv(lan, 'POST', '/call', {'action': 'delete', 'what': 'download',
                                                       'id': downloads[0]['hash'] if downloads else 'x'}, key=key)[0]
        check("It pauses a download on the server, but can't delete one", status_pause == 200 and status_delete == 403,
              (status_pause, status_delete))
        status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'library'}, key=key)
        library = reply.get('data') or {}
        check('With its key it reads the library', status == 200 and library.get('movies'), status)
        status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'devices'}, key=key)
        check("It can't do what the TV apps don't", status == 403, reply)
        status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'removeDevice', 'id': '5e0c9a71'}, key=key)
        check('It removes only itself', status == 403 and 'itself' in reply.get('message', ''), reply)
        status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'library'})
        check('Without a key, nothing', status == 401, status)
        books = (ask_tv(lan, 'POST', '/call', {'action': 'bookLibrary'}, key=key)[1].get('data') or {}).get('books') or []
        book = next((b for b in books if b.get('audiobook')), {})
        about = ask_tv(lan, 'POST', '/call', {'action': 'bookAbout', 'id': book.get('id')}, key=key)[0]
        cover = ask_tv(lan, 'POST', '/call', {'action': 'bookLibraryCover', 'id': book.get('id')}, key=key)[0]
        status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'play', 'what': 'book', 'id': (book.get('audiobook') or {}).get('item'),
                                                          'device': 'Living Room', 'fromStart': False, 'audio': -1, 'burn': -1,
                                                          'maxBitrate': None}, key=key, timeout=180)
        url = (reply.get('data') or {}).get('url') or ''
        heard = re.fullmatch(rf'http://127\.0\.0\.1:{streams}/play/[A-Za-z0-9_-]{{32}}/book/tone\.m4a', url)
        piece = read(url, {'Range': 'bytes=0-99'}) if heard else (0, b'', {})
        check('It reads the audiobooks and plays one through the stream port, a part of it when asked',
              about == cover == status == 200 and heard and piece[0] == 206 and len(piece[1]) == 100, (about, cover, status, url, piece[0]))
        status = ask_tv(lan, 'POST', '/call', {'action': 'delete', 'what': 'book', 'id': book.get('id'), 'digest': '0' * 64}, key=key)[0]
        check("It can't delete a book", status == 403, status)
        movie = (library.get('movies') or [{}])[0]
        status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'play', 'what': 'movie', 'id': movie.get('tmdbId'),
                                                          'device': 'Living Room', 'fromStart': True, 'audio': -1, 'burn': -1,
                                                          'maxBitrate': None},
                                  key=key, timeout=180)
        master = (reply.get('data') or {}).get('master') or ''
        found = re.fullmatch(rf'http://127\.0\.0\.1:{streams}/play/([A-Za-z0-9_-]{{32}})/[^/]+/master\.m3u8', master)
        check("Play's stream is read through the stream port, under a key", status == 200 and found, master or reply)
        public_streams(public, movie.get('tmdbId'))
        if not found:
            return
        status, body, headers = read(master)
        text = body.decode('utf-8', 'replace')
        check("Any page may read it, as an LG TV's player reads from its app's own page",
              headers.get('Access-Control-Allow-Origin') == '*' and preflight(master) == (204, 'Range, If-Range'), dict(headers))
        named = re.findall(r'URI="([^"]+)"', text) + [line for line in text.splitlines() if line and not line.startswith('#')]
        check('Its playlist comes through, naming its subtitles and video', status == 200 and text.startswith('#EXTM3U')
              and len(named) >= 2, text[:200])
        base = master.rsplit('/', 1)[0] + '/'
        playlists = [(name, read(urllib.parse.urljoin(base, name))) for name in named]
        check('Its subtitles and video playlists come through', playlists and all(r[0] == 200 for _, r in playlists),
              [(name, r[0]) for name, r in playlists])
        video = next((r[1].decode() for name, r in playlists if name.startswith('video')), '')
        segment = urllib.parse.urljoin(base, next((line for line in video.splitlines() if line.endswith('.ts')), 'none.ts'))
        status, body, headers = read(segment, {'Range': 'bytes=0-99'})
        check('Its pieces come through, a part of one when asked', status == 206 and len(body) == 100
              and headers.get('Content-Range', '').startswith('bytes 0-99/'), (status, len(body)))
        # A first piece of Jellyfin's with its converted sound 256 samples before 0, as Google TV's player refuses it.
        made = jellyfin_piece(-256)
        name = urllib.parse.urlsplit(master).path.split('/')[-2]
        (hls / name / 'hls1/main').mkdir(parents=True, exist_ok=True)
        (hls / name / 'hls1/main/0.mp4').write_bytes(made)
        (hls / name / 'hls1/main/1.mkv').write_bytes(made)
        whole, opening, later, other = (read(urllib.parse.urljoin(base, 'hls1/main/0.mp4')),
                                        read(urllib.parse.urljoin(base, 'hls1/main/0.mp4'), {'Range': 'bytes=0-'}),
                                        read(urllib.parse.urljoin(base, 'hls1/main/0.mp4'), {'Range': 'bytes=100-'}),
                                        read(urllib.parse.urljoin(base, 'hls1/main/1.mkv')))
        check("A piece's times below 0 come through as 0, the piece otherwise as it was, from its start alone",
              piece_times(made) == [0, -256, 0, -256] and whole[0] == 200 and piece_times(whole[1]) == [0, 0, 0, 0]
              and len(whole[1]) == len(made) and sum(a != b for a, b in zip(whole[1], made)) == 14
              and opening[0] == 206 and opening[1] == whole[1] and later[0] == 206 and later[1] == made[100:]
              and other[1] == made, [(r[0], piece_times(r[1])[:4]) for r in (whole, opening, other)])
        check('An unknown key reads nothing', read(master.replace(found.group(1), 'x' * 32))[0] == 404)
        check("A key reads only its title's folder", read(base + '../other/master.m3u8')[0] == 404
              and read(f'http://127.0.0.1:{streams}/play/{found.group(1)}/elsewhere/master.m3u8')[0] == 404
              and read(base + '%2e%2e/x')[0] == 404 and read(base + '..')[0] == 404 and read(base + '.')[0] == 404
              and read(base + '/x')[0] == 404)
    finally:
        for running in (door, hls_server):
            if running is not None:
                running.terminate()
                running.wait(10)


def home_phone(lan, streams, tailnet):
    """An iPhone at home without Tailscale, at the home network's door: it asks, is allowed, and does what it does on the
    tailnet, its downloads over HTTPS; a TV's key still can't, nor a Mac's."""
    status, reply, _ = ask_tv(lan, 'POST', '/join', {'name': 'Kitchen iPhone', 'model': 'iPhone 18 Pro', 'kind': 'iphone'})
    asked = reply.get('data') or {}
    # Read from the stand-in's file, where the ask stays until it's collected, as it allows it a second on (after:1).
    listed = {r['id']: r for r in json.loads((SCRATCH / 'lan-stand-in-joining.json').read_text())['requests']}
    check('The devices that allow it see that it asked on the home network', listed.get(asked.get('id'), {}).get('home') is True
          and 'public' not in listed.get(asked.get('id'), {}), listed)
    answer = (ask_tv(lan, 'GET', f"/join/{asked.get('id')}")[1].get('data') or {}) if asked.get('id') else {}
    key = answer.get('key') or ''
    check('An iPhone asks to connect on the home network, and gets its key once allowed',
          status == 200 and re.fullmatch(r'\d{4}', str(asked.get('number', ''))) and answer.get('state') == 'allowed'
          and key.startswith('stand-in-'), (reply, answer))
    status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'devices'}, key=key)
    listed = reply.get('data') or {}
    check('It does what a phone does on the tailnet, as listing the devices', status == 200 and listed.get('devices'),
          (status, reply.get('message')))
    # A TV waiting to be allowed, asked an hour from now so the stand-in doesn't allow it by itself meanwhile (after:1).
    joining = SCRATCH / 'lan-stand-in-joining.json'
    kept = json.loads(joining.read_text())
    now = int(time.time())
    kept['requests'].append({'id': 'feedf00d', 'number': '4242', 'name': 'Den', 'model': 'Google TV Streamer', 'kind': 'googletv',
                             'address': '192.168.1.40', 'asked': now + 3600, 'expires': now + 3600, 'state': 'waiting'})
    joining.write_text(json.dumps(kept))
    status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'downloads'}, key=key)
    check('Its Downloads names who asks to connect, as it can allow them', status == 200
          and 'feedf00d' in [r.get('id') for r in (reply.get('data') or {}).get('joining') or []], sorted(reply.get('data') or {}))
    ask(tailnet, 'DELETE', '/join/feedf00d')
    status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'serverInfo'}, key=key)
    check("No reply to it tells the owner's login or the tailnet address", status == 200
          and 'owner@example.com' not in json.dumps(reply) and '100.64.' not in json.dumps(reply), reply)
    library = ask_tv(lan, 'POST', '/call', {'action': 'library'}, key=key)[1].get('data') or {}
    movie = (library.get('movies') or [{}])[0]
    request = json.dumps({'action': 'save', 'what': 'movie', 'id': movie.get('tmdbId'), 'language': None})
    path = '/save?request=' + base64.urlsafe_b64encode(request.encode()).decode().rstrip('=')
    status, _, _ = ask_tv(lan, 'GET', path, key=key, timeout=180)
    check('It downloads a title through that door, over HTTPS', status == 200, status)
    check('Without a key, or with a TV\'s, no download', ask_tv(lan, 'GET', path)[0] == 401
          and ask_tv(lan, 'GET', path, key='stand-in')[0] == 403 and ask_tv(lan, 'DELETE', path, key='stand-in')[0] == 403)
    status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'serverInfo'}, key='stand-in-9d41b2c0')
    check("A Mac's key is refused there", status == 403 and 'only a TV, an iPhone or an iPad' in reply.get('message', ''), reply)
    status, reply, _ = ask_tv(lan, 'POST', '/call', {'action': 'play', 'what': 'movie', 'id': movie.get('tmdbId'),
                                                      'device': 'Kitchen iPhone', 'fromStart': True, 'audio': -1, 'burn': -1,
                                                      'maxBitrate': None}, key=key, timeout=180)
    master = (reply.get('data') or {}).get('master') or ''
    check("Its stream is read through the stream port, under a key, as a TV's is",
          status == 200 and re.fullmatch(rf'http://127\.0\.0\.1:{streams}/play/[A-Za-z0-9_-]{{32}}/[^/]+/master\.m3u8', master)
          and read(master)[0] == 200, master or reply)
    ask_tv(lan, 'POST', '/call', {'action': 'removeDevice', 'id': answer.get('id', '')}, key=key)


def public_streams(public, movie):
    """A phone plays through the stand-in's public door: its stream is at the public address, read through that door."""
    phone, mac = 'stand-in-5e0c9a71', 'stand-in-9d41b2c0'
    asked = {'action': 'play', 'what': 'movie', 'id': movie, 'device': 'Test iPhone', 'fromStart': True, 'audio': -1, 'burn': -1,
             'maxBitrate': None}
    status, reply = ask(public, 'POST', '/call', asked, login=None, key=phone, address='198.51.100.7', timeout=180)
    master = (reply.get('data') or {}).get('master') or ''
    found = re.fullmatch(r'https://prism\.example\.test:8443(/play/[A-Za-z0-9_-]{32}/[^/?]+/master\.m3u8)', master)
    check("A phone's stream through the public door is at its public address, under a key", status == 200 and found,
          master or reply)
    check("A Mac's key plays nothing there", ask(public, 'POST', '/call', asked, login=None, key=mac)[0] == 403)
    if not found:
        return
    where = f'http://127.0.0.1:{public}'     # As Funnel passes it on.
    status, body, headers = read(where + found.group(1))
    text = body.decode('utf-8', 'replace')
    named = re.findall(r'URI="([^"]+)"', text) + [line for line in text.splitlines() if line and not line.startswith('#')]
    base = (where + found.group(1)).rsplit('/', 1)[0] + '/'
    video = next((read(urllib.parse.urljoin(base, name)) for name in named if name.startswith('video')), (0, b'', {}))
    segment = next((line for line in video[1].decode().splitlines() if line.endswith('.ts')), 'none.ts')
    piece = read(urllib.parse.urljoin(base, segment), {'Range': 'bytes=0-99'})
    check('Its playlists and pieces come through the public door, a part of one when asked',
          status == 200 and text.startswith('#EXTM3U') and named and video[0] == 200 and piece[0] == 206
          and len(piece[1]) == 100, (status, named, video[0], piece[0]))
    check('No page elsewhere may read it, and no sign-in is in it', 'Access-Control-Allow-Origin' not in dict(headers)
          and preflight(where + found.group(1))[0] == 404 and 'api_key' not in text.lower(), dict(headers))
    check('An unknown key reads nothing there', read(where + found.group(1).replace(found.group(1)[6:38], 'x' * 32))[0] == 404)


def slow_lookup(server):
    """A reverse lookup that hangs, as one can on a Mac soon after it starts: a second front door, with Python's
    lookup made to take a minute, still listens and answers within five seconds, as it makes no lookup."""
    slow = SCRATCH / 'slow-lookup'
    slow.mkdir()
    (slow / 'sitecustomize.py').write_text('import socket, time\nsocket.getfqdn = lambda *_: time.sleep(60) or "slow"\n')
    port, forwarded = free_port(), free_port()
    try:
        door = started([PYTHON, str(server.state / 'frontdoor.py'), '--port', str(port), '--forwarded-port', str(forwarded)],
                       port, HOME=str(server.home), PYTHONPATH=str(slow))
    except RuntimeError:     # Not listening after five seconds.
        door = None
    try:
        check('With reverse lookups hanging, the front door answers within five seconds',
              door is not None and ask(port, 'GET', '/hello', timeout=10)[0] == 200)
    finally:
        if door is not None:
            door.terminate()
            door.wait(10)


def joining():
    server = MadeUp()
    try:
        slow_lookup(server)
        joining_hello(server)
        tailnet_logins(server)
        its_log(server)
        missing_parts(server)
        phone, phone_id = joining_phone(server)
        joining_refusals(server, phone)
        mac, mac_id = joining_mac(server, phone)
        public_door(server, mac)
        joining_answers(server)
        joining_removing(server, phone, phone_id, mac, mac_id)
        joining_code(server)
        joining_unreadable(server)
        joining_over_ssh(server)
    finally:
        server.stop()
    joining_stand_in()
    home_network()


if __name__ == '__main__':
    try:
        joining()
    except Exception as error:     # A step that broke is a failure, not the end of the list.
        check('The check ran to the end', False, f'{type(error).__name__}: {error}'[:200])
    finally:
        shutil.rmtree(SCRATCH)     # Keys were in its files.
        (ROOT / 'results').mkdir(exist_ok=True)
        (ROOT / 'results/frontdoor.json').write_text(json.dumps(results, indent=1))
        failed = [r['check'] for r in results if not r['ok']]
        print(f"{len(results) - len(failed)}/{len(results)} passed" + (': ' + '; '.join(failed) if failed else ''))
        sys.exit(1 if failed else 0)
