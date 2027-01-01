#!/usr/bin/env python3
"""What a new server's owner meets in Settings, checked on server/helper.py and server/setup.py with Radarr, Sonarr
and qBittorrent made up, changing nothing real:

    tests/new-server.py

Radarr and Sonarr add qBittorrent with Remove Completed on, which takes a finished download out of qBittorrent once it
is imported and stopped. The apps refused every finish choice while it was on and told the owner to turn it off "there",
in apps a new owner never opens. Now a finish choice turns it off first, and setup adds qBittorrent with it off and turns
it off in one already there (a run again, as Repair is). An LG TV that nobody named calls itself "[LG] webOS TV
<model>", which Settings › Devices showed as it was. Runs anywhere Python 3 does, in a second. Each check is printed
with PASS or FAIL, and all of them are saved in results/new-server.json; it exits 1 if any fails.

What is checked:
- A finish choice with Remove Completed on in Radarr and Sonarr: each client goes back whole with it off, by
  forceSave (Radarr and Sonarr otherwise test qBittorrent first), before qBittorrent's rule changes; one already off
  is left alone.
- Radarr keeping it on: the choice is refused and qBittorrent's rule is not changed.
- setup.py's download_client(): a new client goes in with it off; one already there is turned off, and nothing added.
- setup's end asks for an indexer in Prowlarr only when Prowlarr has none (or can't say), in Terminal and in the
  setup window's list, and leaves out "Still yours to do" with nothing under it.
- Device names: LG's own default is "LG 55″ TV" by its model's size, or "LG TV"; any other name stays; Devices lists
  it so, and a TV asking to join is shown so.
- setup.py's public door on Linux (public_door(), with a made-up tailscale): off unless MEDIA_MANAGER_PUBLIC_PORT names
  8443 or 10000; with Funnel allowed, opened on that port in front of 127.0.0.1:4176 and kept by a run that doesn't
  set it; closed, and said so, without the funnel attribute; closed by an empty MEDIA_MANAGER_PUBLIC_PORT; any
  other port refused. The front door's settings get its address, and compose.yml gives the front door its port.
"""
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
CLOSED = 'http://127.0.0.1:9'


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def load(path, name):
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Arr:
    """Radarr's and Sonarr's download clients, as their API has them, and what was sent back."""

    def __init__(self, removing, keeps=False):
        self.clients = {app: [{'id': n, 'name': 'qBittorrent', 'implementation': 'QBittorrent', 'enable': True,
                               'removeCompletedDownloads': removing[app], 'removeFailedDownloads': True,
                               'fields': [{'name': 'host', 'value': '127.0.0.1'}]}]
                        for n, app in enumerate(('radarr', 'sonarr'), 1)}
        self.keeps, self.sent, self.log = keeps, [], []

    def read(self, app, path, timeout=5):
        assert path == 'downloadclient', path
        return json.loads(json.dumps(self.clients[app]))

    def send(self, app, method, path, body=None):
        self.sent.append((app, method, path, body))
        self.log.append(f'{app} {method}')
        if not self.keeps:
            self.clients[app] = [body if c['id'] == body['id'] else c for c in self.clients[app]]


class Qbit:
    def __init__(self, log):
        self.prefs = {'max_ratio_enabled': False, 'max_ratio': -1, 'max_seeding_time_enabled': False,
                      'max_seeding_time': -1, 'max_active_downloads': 3, 'max_ratio_act': 0}
        self.log = log

    def __call__(self, endpoint, data=None, timeout=3):
        if endpoint == 'app/setPreferences':
            self.log.append('qbittorrent rule')
            self.prefs.update(json.loads(data['json']))
            return ''
        if endpoint == 'app/preferences':
            return dict(self.prefs)
        if endpoint == 'transfer/info':
            return {'dl_rate_limit': 0, 'up_rate_limit': 0}
        raise AssertionError(endpoint)


def finish(helper):
    for name, removing in (('both on', {'radarr': True, 'sonarr': True}), ('Sonarr on', {'radarr': False, 'sonarr': True})):
        arr = Arr(removing)
        qbit = Qbit(arr.log)
        helper.arr, helper.arr_send, helper.qbit = arr.read, arr.send, qbit
        try:
            saved = helper.set_finish(False, None, None)
        except Exception as error:
            check(f'finish choice, {name}: applied', False, repr(error))
            continue
        on = [app for app in ('radarr', 'sonarr') if removing[app]]
        check(f'finish choice, {name}: only the clients with it on are sent back',
              [s[0] for s in arr.sent] == on, str([s[:3] for s in arr.sent]))
        check(f'finish choice, {name}: by PUT, with forceSave',
              all(method == 'PUT' and path.startswith('downloadclient/') and path.endswith('?forceSave=true')
                  for _, method, path, _ in arr.sent), str([s[1:3] for s in arr.sent]))
        whole = all(body['removeCompletedDownloads'] is False and body['removeFailedDownloads'] is True
                    and body['fields'] == [{'name': 'host', 'value': '127.0.0.1'}] and body['name'] == 'qBittorrent'
                    for *_, body in arr.sent)
        check(f'finish choice, {name}: each client goes back whole, with Remove Completed off', whole)
        check(f'finish choice, {name}: turned off before qBittorrent\'s rule changes',
              arr.log[-1] == 'qbittorrent rule' and arr.log.count('qbittorrent rule') == 1, str(arr.log))
        check(f'finish choice, {name}: the reply says it is off', saved['cleanupIsOff'] is True and saved['finishRuleIsSafe'])

    arr = Arr({'radarr': True, 'sonarr': False}, keeps=True)
    qbit = Qbit(arr.log)
    before = dict(qbit.prefs)
    helper.arr, helper.arr_send, helper.qbit = arr.read, arr.send, qbit
    try:
        helper.set_finish(True, 2, None)
        check('Radarr keeping Remove Completed on: refused', False, 'applied')
    except helper.Refused as refused:
        check('Radarr keeping Remove Completed on: refused', 'Nothing else was changed' in str(refused), str(refused))
    check('Radarr keeping Remove Completed on: qBittorrent\'s rule unchanged',
          qbit.prefs == before and 'qbittorrent rule' not in arr.log, str(arr.log))


def setup_client(setup):
    for name, there in (('a new server', []),
                        ('one already there', [{'id': 4, 'implementation': 'QBittorrent', 'name': 'qBittorrent',
                                                'removeCompletedDownloads': True, 'fields': []}])):
        calls = []

        def api(url, body=None, method=None, headers=None, form=False, opener=None):
            calls.append((method or ('POST' if body is not None else 'GET'), url.split('/api/v3/')[1], body))
            if url.endswith('/downloadclient') and body is None:
                return json.loads(json.dumps(there))
            if url.endswith('/downloadclient/schema'):
                return [{'implementation': 'QBittorrent', 'removeCompletedDownloads': True,
                         'fields': [{'name': n, 'value': None} for n in ('host', 'port', 'username', 'password',
                                                                         'movieCategory', 'tvCategory')]}]
            return {}

        setup.api = api
        setup.download_client('radarr', 'made-up', 'made-up-password')
        writes = [c for c in calls if c[0] != 'GET']
        if not there:
            added = [c for c in writes if c[0] == 'POST' and c[1] == 'downloadclient']
            check('setup on a new server: qBittorrent goes in with Remove Completed off',
                  len(added) == 1 and added[0][2]['removeCompletedDownloads'] is False, str([c[:2] for c in writes]))
        else:
            check('setup again: the one there is turned off, by forceSave, and nothing added',
                  [c[:2] for c in writes] == [('PUT', 'downloadclient/4?forceSave=true')]
                  and writes[0][2]['removeCompletedDownloads'] is False, str([c[:2] for c in writes]))


def setup_end(setup):
    for name, sites, asks in (('no sites', [], True), ('five sites', [{'id': n} for n in range(5)], False),
                              ('Prowlarr not answering', OSError('refused'), True)):
        said, events = [], []
        setup.say, setup.event = (lambda text='': said.append(text)), (lambda *a, **more: events.append((a, more)))
        setup.answers, setup.remember, setup.filevault = (lambda: {}), (lambda **found: None), (lambda: False)
        setup.in_keychain, setup.vpn_state = (lambda name: True), (lambda port=None: 'The VPN is on.')
        setup.output = lambda *command: 'someone'     # Logs in by itself.
        setup.saved_settings = lambda: {'prowlarr': {'url': 'http://127.0.0.1:9696', 'key': 'made-up'}}

        def api(url, body=None, method=None, headers=None, form=False, opener=None, sites=sites):
            assert url.endswith('/api/v1/indexer'), url
            if isinstance(sites, Exception):
                raise sites
            return sites

        setup.api, setup.APP = api, True
        setup.finish('made-up-password', True, 'Made-Up Server', 51413)
        todo = next((more['todo'] for a, more in events if a[:2] == ('ready', 'done')), [])
        asked = any('indexer in Prowlarr' in line for line in said)
        ask = 'asks' if asks else 'doesn’t ask'
        check(f'setup’s end, {name}: {ask} for an indexer in Terminal', asked == asks, str(said[-4:]))
        check(f'setup’s end, {name}: {"lists" if asks else "leaves out"} the indexer in the window',
              any(t['id'] == 'indexer' for t in todo) == asks, str(todo))
        if not asks:
            check(f'setup’s end, {name}: no "Still yours to do" with nothing under it',
                  not any('Still yours to do' in line for line in said), str(said[-4:]))


def names(helper, home):
    for given, shown in (('[LG] webOS TV OLED55B3PUA', 'LG 55″ TV'), ('[LG] webOS TV 43UR7800PSA', 'LG 43″ TV'),
                         ('[LG] webOS TV', 'LG TV'), ('[LG]webOS TV QNED', 'LG TV'), ('Living Room', 'Living Room'),
                         ('webOS TV', 'webOS TV'), ('Den [LG] webOS TV OLED55B3PUA', 'Den [LG] webOS TV OLED55B3PUA')):
        check(f'name {given!r} shows as {shown!r}', helper.called(given) == shown, helper.called(given))
    Path(home, 'phones.json').write_text(json.dumps({'phones': [
        {'id': 'a1b2c3d4', 'name': '[LG] webOS TV OLED55B3PUA', 'key': 'made-up', 'added': 1, 'kind': 'lgtv', 'model': 'OLED55B3PUA'},
        {'id': 'e5f6a7b8', 'name': 'Made-Up iPad', 'key': 'made-up', 'added': 2, 'kind': 'ipad', 'model': 'iPad'}]}))
    rows = {d['id']: d['name'] for d in helper.devices()['devices']}
    check('Devices lists an unnamed LG TV plainly, and others as they are',
          rows.get('a1b2c3d4') == 'LG 55″ TV' and rows.get('e5f6a7b8') == 'Made-Up iPad', str(rows))
    helper.join('[LG] webOS TV 43UR7800PSA', '43UR7800PSA', 'lgtv', '192.0.2.10')
    asked = helper.joining()['joining']
    check('a TV asking to join is shown plainly', [r['name'] for r in asked] == ['LG 43″ TV'], str(asked))


class Stopped(Exception):
    pass


def setup_public(setup, home):
    """The public door on Linux, with a tailscale that prints a made-up status and notes each funnel it's given."""
    bin_folder, log = Path(home, 'bin'), Path(home, 'tailscale.log')
    bin_folder.mkdir()
    status = Path(home, 'status.json')
    fake = bin_folder / 'tailscale'
    fake.write_text('#!/bin/sh\necho "$*" >> "$FAKE_TAILSCALE_LOG"\n'
                    'case "$1" in status) cat "$FAKE_TAILSCALE_STATUS" ;; esac\n')
    fake.chmod(0o755)
    path, was = os.environ.get('PATH', ''), os.environ.pop('MEDIA_MANAGER_PUBLIC_PORT', None)
    os.environ.update(PATH=f'{bin_folder}{os.pathsep}{path}', FAKE_TAILSCALE_LOG=str(log),
                      FAKE_TAILSCALE_STATUS=str(status))
    setup.STATE.mkdir(parents=True, exist_ok=True)
    said = []
    setup.say = lambda text='': said.append(text)

    def stop(text, step=None):
        raise Stopped(text)

    setup.stop = stop
    name = 'demo.example-tailnet.ts.net'

    def door(port, funnel=True):
        if port is None:
            os.environ.pop('MEDIA_MANAGER_PUBLIC_PORT', None)
        else:
            os.environ['MEDIA_MANAGER_PUBLIC_PORT'] = port
        status.write_text(json.dumps({'Self': {'DNSName': name + '.',
                                               'CapMap': {'https://tailscale.com/cap/funnel': None} if funnel else {}},
                                      'CertDomains': [name]}))
        log.write_text('')
        said.clear()
        try:
            address = setup.public_door()
        except Stopped as stopped:
            address = stopped
        funnels = [line for line in log.read_text().splitlines() if line.startswith('funnel')]
        return address, funnels, setup.answers().get('public')

    try:
        address, funnels, kept = door(None)
        check('setup on Linux: no public door unless asked for', address == '' and funnels == [] and kept == '',
              f'{address!r} {funnels} {kept!r}')
        address, funnels, kept = door('8443')
        check('MEDIA_MANAGER_PUBLIC_PORT=8443: Funnel opens 8443 in front of the public door, and its address is given',
              address == f'https://{name}:8443' and funnels == ['funnel --bg --https=8443 http://127.0.0.1:4176']
              and kept == '8443' and any(address in line for line in said), f'{address!r} {funnels} {kept!r}')
        address, funnels, kept = door(None)
        check('setup again without it keeps the door open', address == f'https://{name}:8443'
              and funnels == ['funnel --bg --https=8443 http://127.0.0.1:4176'] and kept == '8443', f'{address!r} {funnels}')
        address, funnels, kept = door(None, funnel=False)
        check('without the funnel attribute the door stays closed, and setup says how to turn it on',
              address == '' and funnels == ['funnel --https=8443 off'] and kept == ''
              and any('nodeAttrs' in line for line in said),
              f'{address!r} {funnels} {said}')
        door('10000')
        address, funnels, kept = door('')
        check('MEDIA_MANAGER_PUBLIC_PORT= closes the port it had', address == '' and funnels == ['funnel --https=10000 off']
              and kept == '', f'{address!r} {funnels} {kept!r}')
        address, funnels, kept = door('443')
        check('a port Funnel doesn’t offer besides 443 is refused', isinstance(address, Stopped) and funnels == [],
              f'{address!r} {funnels}')

        calls = []
        setup.compose = lambda *arguments, **more: calls.append(arguments)
        setup.newer_installed = lambda: True
        setup.front_door('Prism Demo', f'https://{name}:8443')
        setup.front_door('Prism Demo', '')
        check('the front door’s settings get the public address only while the door is open',
              len(calls) == 2 and calls[0][-2:] == ('--public-url', f'https://{name}:8443') and '--public-url' not in calls[1],
              str(calls))
        compose = (ROOT / 'server/compose.yml').read_text()
        check('compose.yml gives the front door the public door’s port from .env, closed without one',
              '--public-port, "${PUBLIC_PORT:-0}"' in re.sub(r'\s+', ' ', compose)
              and "'PUBLIC_PORT': PUBLIC_DOOR if public else 0" in (ROOT / 'server/setup.py').read_text())
    finally:
        os.environ['PATH'] = path
        if was is not None:
            os.environ['MEDIA_MANAGER_PUBLIC_PORT'] = was


def main():
    home = tempfile.mkdtemp(prefix='new-server-')
    try:
        settings = {'media': home, 'services': {}, 'qbittorrent': {'url': CLOSED},
                    **{name: {'url': CLOSED, 'key': 'made-up'} for name in ('jellyfin', 'radarr', 'sonarr', 'prowlarr', 'seerr')}}
        Path(home, 'settings.json').write_text(json.dumps(settings))
        os.environ['MEDIA_MANAGER_HOME'] = home
        helper = load(ROOT / 'server/helper.py', 'helper_under_test')
        finish(helper)
        names(helper, home)
        os.environ['HOME'] = home
        setup = load(ROOT / 'server/setup.py', 'setup_under_test')
        setup_client(setup)
        setup_end(setup)
        setup_public(load(ROOT / 'server/setup.py', 'setup_public'), home)
    finally:
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/new-server.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'{len(RESULTS) - len(failed)} passed, {len(failed)} failed')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
