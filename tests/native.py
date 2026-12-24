#!/usr/bin/env python3
"""Checks the helper on a server without Docker, on this Mac, changing nothing real, and saves results/native.json.

    tests/native.py

The helper runs from a temporary home with a settings.json for a native server: Radarr is a throwaway LaunchAgent of
this test's own (a `sleep`), Sonarr a label launchd doesn't have, qBittorrent a small stand-in on a spare port that,
like qBittorrent's bypass for localhost, needs no login, and the VPN the WireGuard tunnel, whose status file this test
writes as the daemon would. There is no `docker` in the settings, so nothing can reach Docker. It checks the services
rows and a restart (a new pid) from a shell and from a LaunchAgent, as the front door runs the helper; the downloads
list and a pause over HTTP; what a qBittorrent that doesn't answer says; and the VPN's state from fresh, stale and
troubled status files, a refused country change, and a reconnect with and without a daemon to take it. It also
checks setup.py's update of a Servarr app against a stand-in for its update list: a 500, as when Servarr's update
service fails, lets setup go on, and a 401 still stops it; and that a settings.json that isn't JSON stops setup and
is left as it is (659). The test's LaunchAgents are booted out at the end. Takes about two minutes, one of them waiting out a reconnect nobody takes.
See failure-modes.md (397 to 404).
"""
import http.server
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parent.parent
SCRATCH = Path(tempfile.mkdtemp(prefix='native-'))
HOME, STATE = SCRATCH / 'home', SCRATCH / 'home/state'
UID = os.getuid()
TAG = f'media-manager-test-{os.getpid()}'
RADARR, MISSING, ASKER = f'{TAG}.radarr', f'{TAG}.nothing', f'{TAG}.asker'
HASH = 'b' * 40
NOWHERE = 'http://127.0.0.1:9'
NOT_ANSWERING = 'A service on Studio did not answer. If you were changing something, check it before trying again.'
results = []


def check(what, ok, detail=''):
    results.append({'check': what, 'ok': bool(ok), **({'detail': str(detail)[:300]} if not ok and detail != '' else {})})
    print(('PASS  ' if ok else 'FAIL  ') + what + (f'  ({detail})' if not ok and detail != '' else ''), flush=True)
    return ok


def free_port():
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        return probe.getsockname()[1]


class Torrents(http.server.BaseHTTPRequestHandler):
    """qBittorrent's Web API, as much of it as these checks ask, with no login."""
    preferences = {'current_network_interface': 'utun4', 'current_interface_address': '', 'listen_port': 51234,
                   'max_active_downloads': 3}
    posted = []

    def log_message(self, *_):
        pass

    def reply(self, value):
        body = b'' if value is None else json.dumps(value).encode()
        self.send_response(200)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        torrent = {'hash': HASH, 'name': 'Test Pattern', 'state': 'downloading', 'progress': 0.5, 'dlspeed': 1000,
                   'upspeed': 0, 'eta': 60, 'size': 2000, 'total_size': 2000, 'completed': 1000, 'amount_left': 1000,
                   'category': 'radarr', 'added_on': 1765000000, 'num_seeds': 3, 'save_path': '/nowhere',
                   'content_path': '/nowhere/Test Pattern'}
        path = self.path.split('?')[0].removeprefix('/api/v2/')
        self.reply({'torrents/info': [torrent],
                    'sync/maindata': {'full_update': True, 'torrents': {HASH: torrent},
                                      'server_state': {'dl_info_speed': 1000, 'up_info_speed': 0, 'dl_rate_limit': 0,
                                                       'up_rate_limit': 0, 'use_alt_speed_limits': False,
                                                       'connection_status': 'connected'}},
                    'app/preferences': self.preferences,
                    'transfer/info': {'dl_rate_limit': 0, 'up_rate_limit': 0}}.get(path))

    def do_POST(self):
        length = int(self.headers.get('Content-Length') or 0)
        Torrents.posted.append((self.path.removeprefix('/api/v2/'), self.rfile.read(length).decode()))
        self.reply(None)


class Servarr(http.server.BaseHTTPRequestHandler):
    """Radarr's update list, answering every request with the status this test sets."""
    status = 500

    def log_message(self, *_):
        pass

    def do_GET(self):
        self.send_response(Servarr.status)
        self.send_header('Content-Length', '0')
        self.end_headers()


# setup.py's update() of Radarr, in the test's home, with Radarr at the stand-in: prints what it returned, or the
# status of the refusal it let through.
UPDATE = '''
import importlib.util, json, sys, urllib.error
spec = importlib.util.spec_from_file_location('setup', sys.argv[1])
setup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(setup)
setup.STATE.mkdir(parents=True, exist_ok=True)
setup.SETUP.write_text(json.dumps({'installed': {'radarr': '7.0.0.1'}}))
setup.SERVARR['radarr'] = ('Radarr', int(sys.argv[2]), 'v3', *setup.SERVARR['radarr'][3:])
try:
    print(setup.update('radarr', 'made-up'))
except urllib.error.HTTPError as error:
    print(error.code)
'''


def servarr_update():
    port = free_port()
    server = http.server.ThreadingHTTPServer(('127.0.0.1', port), Servarr)
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def update(status):
        Servarr.status = status
        done = subprocess.run([sys.executable, '-I', '-c', UPDATE, str(ROOT / 'server/setup.py'), str(port)],
                              env={**os.environ, 'HOME': str(HOME)}, capture_output=True, text=True, timeout=60)
        return done.stdout.strip() or done.stderr.strip()[-200:]
    try:
        reply = update(500)
        check('setup goes on when Radarr’s update list answers 500, as when Servarr’s update service fails',
              reply == 'None', reply)
        reply = update(401)
        check('and stops on any other refusal', reply == '401', reply)
    finally:
        server.shutdown()


# setup.py's saved_settings() in a home of its own, with settings.json holding what it is given.
SETTINGS = '''
import importlib.util, sys
spec = importlib.util.spec_from_file_location('setup', sys.argv[1])
setup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(setup)
setup.STATE.mkdir(parents=True, exist_ok=True)
(setup.STATE / 'settings.json').write_text(sys.argv[2])
print(setup.saved_settings())
'''


def settings_unreadable():
    """A settings.json that is there and isn't JSON stops setup and is left as it is (failure-modes.md, 659)."""
    home = SCRATCH / 'unreadable'
    home.mkdir()
    junk = '{"radarr": {"key": "kept"},}'     # A stray comma, as a part added by hand can leave.
    done = subprocess.run([sys.executable, '-I', '-c', SETTINGS, str(ROOT / 'server/setup.py'), junk],
                          env={**os.environ, 'HOME': str(home)}, capture_output=True, text=True, timeout=60)
    kept = [path.read_text() for path in home.rglob('settings.json')]
    check('setup stops at a settings.json that isn’t JSON, and leaves it as it is',
          done.returncode == 1 and kept == [junk], f'exit {done.returncode}, {done.stdout.strip()[-80:]!r}')


def agent(label, arguments, **more):
    """A LaunchAgent of this test's own, loaded from the temporary folder."""
    path = SCRATCH / f'{label}.plist'
    path.write_bytes(plistlib.dumps({'Label': label, 'ProgramArguments': arguments, **more}))
    subprocess.run(['/bin/launchctl', 'bootstrap', f'gui/{UID}', str(path)], check=True, capture_output=True)


def booted_out(label):
    subprocess.run(['/bin/launchctl', 'bootout', f'gui/{UID}/{label}'], capture_output=True)


def pid_of(label):
    printed = subprocess.run(['/bin/launchctl', 'print', f'gui/{UID}/{label}'], capture_output=True, text=True).stdout
    found = re.search(r'^\tpid = (\d+)$', printed, re.M)
    return found and found[1]


def helper(request):
    environment = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'HOME': str(HOME), 'MEDIA_MANAGER_HOME': str(STATE)}
    done = subprocess.run([sys.executable, str(STATE / 'helper.py')], input=json.dumps(request).encode(),
                          capture_output=True, timeout=120, env=environment)
    return json.loads(done.stdout or b'{}')


def tunnel(**status):
    (HOME / 'vpn-status.json').write_text(json.dumps({'updated': time.time(), 'up': True, 'handshake': time.time(),
                                                      'address': '10.2.0.2', 'interface': 'utun4', 'port': 51234,
                                                      'problem': None, **status}))


def row(reply, id):
    return next((r for r in (reply.get('data') or {}).get('services', []) if r['id'] == id), {})


def wait_for_change():
    for _ in range(120):
        change = (helper({'action': 'vpn'}).get('data') or {}).get('change') or {}
        if change.get('state') not in (None, 'running'):
            return change
        time.sleep(1)
    return {}


def services():
    reply = helper({'action': 'services'})
    radarr = row(reply, 'radarr')
    check('A running LaunchAgent is Running, with when it started',
          radarr.get('running') is True and radarr.get('started') and radarr.get('canRestart') is True, radarr)
    check('A label launchd doesn’t have is Not installed', row(reply, 'sonarr').get('problem') == 'Not installed', row(reply, 'sonarr'))
    data = reply.get('data') or {}
    check('A server without Docker doesn’t say Docker isn’t answering, or that its stack is off',
          data.get('docker') is True and data.get('stackOff') is False, {k: data.get(k) for k in ('docker', 'stackOff')})
    check('The rows are in the order of services', [r['id'] for r in data.get('services', [])][:3] == ['radarr', 'sonarr', 'qbittorrent'])
    before = pid_of(RADARR)
    restarted = helper({'action': 'restart', 'service': 'radarr'})
    after = pid_of(RADARR)
    check('Restart starts the LaunchAgent again, with a new pid', restarted.get('ok') and before and after and before != after,
          f'{before} then {after}: {restarted.get("message")}')
    missing = helper({'action': 'restart', 'service': 'sonarr'})
    check('Restarting a label launchd doesn’t have changes nothing, and says so',
          missing.get('message') == 'sonarr is not installed. Nothing was changed.', missing.get('message'))
    left_out = helper({'action': 'restart', 'service': 'prowlarr'})
    check('A service the settings leave out is refused before launchd is asked',
          left_out.get('message') == 'Studio doesn’t have prowlarr.', left_out.get('message'))
    # The front door runs the helper from a LaunchAgent: launchd's answers must be the same from there.
    asked = SCRATCH / 'asked.json'
    agent(ASKER, ['/bin/sh', '-c', f'echo \'{{"action": "services"}}\' | {sys.executable} {STATE / "helper.py"} > {asked}'],
          RunAtLoad=True, EnvironmentVariables={'HOME': str(HOME), 'MEDIA_MANAGER_HOME': str(STATE)})
    for _ in range(30):
        if asked.exists() and asked.stat().st_size:
            break
        time.sleep(0.5)
    from_agent = json.loads(asked.read_text() or '{}') if asked.exists() else {}
    check('Run by a LaunchAgent, the helper sees the same LaunchAgent running',
          row(from_agent, 'radarr').get('running') is True and row(from_agent, 'radarr').get('started') == row(helper({'action': 'services'}), 'radarr').get('started'),
          row(from_agent, 'radarr'))
    booted_out(ASKER)
    booted_out(RADARR)
    gone = row(helper({'action': 'services'}), 'radarr')
    check('A LaunchAgent that was removed is Not installed', gone.get('problem') == 'Not installed' and gone.get('running') is False, gone)


def downloads(torrents):
    listed = helper({'action': 'downloads'})
    data = listed.get('data') or {}
    check('The downloads list comes from qBittorrent over HTTP',
          HASH in [d.get('hash') for d in data.get('downloads', [])], listed.get('message') or [d.get('hash') for d in data.get('downloads', [])])
    check('With the tunnel up and qBittorrent bound to it, there is no VPN warning',
          not any('VPN' in w for w in data.get('warnings', [])), data.get('warnings'))
    paused = helper({'action': 'pause', 'hashes': [HASH]})
    check('Pause reaches qBittorrent over HTTP', paused.get('ok') and ('torrents/stop', f'hashes={HASH}') in Torrents.posted,
          paused.get('message') or Torrents.posted)
    torrents.shutdown()
    torrents.server_close()
    down = helper({'action': 'downloads'})
    check('With qBittorrent not answering, the downloads list says so', down.get('message') == 'qBittorrent is not answering.',
          down.get('message'))
    paused = helper({'action': 'pause', 'hashes': [HASH]})
    check('With qBittorrent not answering, an action says what a failed docker exec said', paused.get('message') == NOT_ANSWERING,
          paused.get('message'))


def vpn():
    state = helper({'action': 'vpn'}).get('data') or {}
    check('The VPN is healthy and protected, with the forwarded port, and no countries to pick',
          state.get('healthy') and state.get('protected') and state.get('port') == 51234 and state.get('portMatches')
          and state.get('countries') == [], state)
    tunnel(updated=time.time() - 300)
    stale = helper({'action': 'vpn'}).get('data') or {}
    check('A status file older than two minutes reads as down', stale.get('healthy') is False, stale)
    tunnel(problem='Downloads are stopped: this network gave the Mac the VPN’s own address, 10.2.0.2.')
    Torrents.preferences.update(current_network_interface='', current_interface_address='192.0.2.1')
    warned = helper({'action': 'downloads'})
    check('A problem the daemon names is the downloads list’s warning',
          'Downloads are stopped: this network gave the Mac the VPN’s own address, 10.2.0.2.' in (warned.get('data') or {}).get('warnings', []),
          (warned.get('data') or {}).get('warnings') or warned.get('message'))
    check('Bound to an address that never exists, qBittorrent isn’t protected',
          (helper({'action': 'vpn'}).get('data') or {}).get('protected') is False)
    Torrents.preferences.update(current_network_interface='', current_interface_address='10.2.0.2')
    check('Bound to the tunnel’s address instead of its utun, qBittorrent isn’t protected',
          (helper({'action': 'vpn'}).get('data') or {}).get('protected') is False)
    Torrents.preferences.update(current_network_interface='utun4', current_interface_address='')
    tunnel()
    country = helper({'action': 'setCountry', 'country': 'Canada'})
    check('A country change is refused, in a sentence', country.get('message') ==
          'Studio’s VPN connects to one server, so its country can’t be changed here. Nothing was changed.', country.get('message'))
    # As the daemon does: take the request, start the tunnel again, write a fresh status.
    tunnel(up=False)
    helper({'action': 'reconnect'})
    request = STATE / 'vpn-reconnect'
    for _ in range(20):
        if request.exists():
            break
        time.sleep(0.5)
    taken = request.exists()
    time.sleep(6)     # The helper must not take the old status for the tunnel coming back.
    early = (helper({'action': 'vpn'}).get('data') or {}).get('change') or {}
    request.unlink(missing_ok=True)
    tunnel()
    change = wait_for_change()
    check('Reconnect asks the daemon, waits for it to take the request, then for the tunnel',
          taken and early.get('state') == 'running' and change.get('state') == 'done' and change.get('message') == 'Reconnected',
          (taken, early, change))
    helper({'action': 'reconnect'})
    change = wait_for_change()
    check('With no daemon to take it, reconnect says the tunnel didn’t answer',
          change.get('state') == 'failed' and 'tunnel didn’t answer' in (change.get('message') or ''), change)


def main():
    STATE.mkdir(parents=True)
    (HOME / 'media').mkdir()
    shutil.copy(ROOT / 'server/helper.py', STATE / 'helper.py')
    (STATE / 'server.json').write_text(json.dumps({'name': 'Studio'}))
    port = free_port()
    service = {'url': NOWHERE, 'key': 'made-up'}
    (STATE / 'settings.json').write_text(json.dumps({
        'media': str(HOME / 'media'),
        'services': {'radarr': f'launchd:{RADARR}', 'sonarr': f'launchd:{MISSING}', 'qbittorrent': f'launchd:{TAG}.qbittorrent'},
        'jellyfin': {**service, 'streamPort': 8096}, 'radarr': service, 'sonarr': service, 'prowlarr': service,
        'seerr': service, 'qbittorrent': {'url': f'http://127.0.0.1:{port}'},
        'vpn': {'kind': 'wireguard', 'status': str(HOME / 'vpn-status.json')}}))
    os.chmod(STATE / 'settings.json', 0o600)
    tunnel()
    torrents = http.server.ThreadingHTTPServer(('127.0.0.1', port), Torrents)
    threading.Thread(target=torrents.serve_forever, daemon=True).start()
    agent(RADARR, ['/bin/sleep', '600'], KeepAlive=True)
    try:
        check('parts names the VPN', 'vpn' in (helper({'action': 'serverInfo'}).get('data') or {}).get('parts', []))
        services()
        vpn()
        downloads(torrents)
        servarr_update()
        settings_unreadable()
    finally:
        for label in (RADARR, ASKER):
            booted_out(label)
        subprocess.run(['pkill', '-f', str(STATE / 'helper.py')], capture_output=True)
        shutil.rmtree(SCRATCH, ignore_errors=True)
    out = ROOT / 'results/native.json'
    out.parent.mkdir(exist_ok=True)
    out.write_text(json.dumps(results, indent=1, ensure_ascii=False) + '\n')
    print(f'{sum(r["ok"] for r in results)}/{len(results)} passed. {out}')
    sys.exit(0 if all(r['ok'] for r in results) else 1)


if __name__ == '__main__':
    main()
