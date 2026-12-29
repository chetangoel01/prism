#!/usr/bin/env python3
"""The helper kept loaded for the front door (helper.py --serve, frontdoor.py's Kept), and a Mac pairing itself over
ssh (the helper's pairMac), checked on server/helper.py and server/frontdoor.py from this checkout, changing nothing real:

    tests/kept-helper.py

Runs the real helper with a temporary state folder (MEDIA_MANAGER_HOME) and services that aren't there, a made-up
Tailscale (tests/fixture/fake-tailscale.py) first on PATH, and the front door loaded as a module, its HTTP on a spare
port of this machine. Runs anywhere Python 3 does, in a few seconds. Each check is printed with PASS or FAIL, and all
of them are saved in results/kept-helper.json; it exits 1 if any fails.

What is checked:
- The kept helper says "+" for each call it takes and answers it as the helper run anew would, as the device the front
  door names (a phone or a Mac) and from its address; calls at once are answered at once; it ends at the next call
  once helper.py or settings.json changed, or a Hardcover token was added from the apps, without taking that call.
- It ends the same way once the Python it runs on is deleted, as a Homebrew upgrade does to the old version.
- The front door's /call goes to it once it is ready, runs the helper as before when it never took the call, and
  starts it again once it ended. The front door ends itself once its Python is deleted, for launchd to start again.
- A helper that ended without a word is a 504 (not answering), and only one whose file is gone a 502 (not installed).
- A Mac over ssh pairs itself: it gets a key the front door takes, as a Mac; pairing again by the same name replaces
  its key; a call through the front door, or one not over ssh, can't pair.
"""
import base64
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
HELPER = ROOT / 'server/helper.py'
RESULTS = []
STATUS = {'Self': {'TailscaleIPs': ['100.64.0.1']},
          'Peer': {'a': {'TailscaleIPs': ['100.64.0.3'], 'CurAddr': '203.0.113.7:62020'}}}


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def ask(path, request, who):
    """One call to the kept helper: whether it took it, and its reply."""
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.settimeout(30)
        connection.connect(str(path))
        connection.sendall(json.dumps(who).encode() + b'\n' + json.dumps(request).encode())
        connection.shutdown(socket.SHUT_WR)
        try:
            taken = connection.recv(1) == b'+'
        except ConnectionResetError:     # Closed without reading the call.
            return False, None
        reply = b''
        while chunk := connection.recv(65536):
            reply += chunk
    return taken, json.loads(reply) if reply.strip() else None


def direct(request, environment):
    done = subprocess.run([sys.executable, str(HELPER)], input=json.dumps(request).encode(), capture_output=True,
                          env=environment, timeout=60)
    return json.loads(done.stdout)


def main():
    home = Path(tempfile.mkdtemp(prefix='kept-'))
    tools = home / 'bin'
    tools.mkdir()
    (tools / 'tailscale').symlink_to(ROOT / 'tests/fixture/fake-tailscale.py')
    settings = {'media': str(home), 'services': {}, 'audiobookshelf': {'url': 'http://127.0.0.1:9', 'login': {}},
                **{name: {'url': 'http://127.0.0.1:9', 'key': 'made-up'} for name in ('radarr', 'sonarr', 'prowlarr', 'seerr')},
                'jellyfin': {'url': 'http://127.0.0.1:9', 'key': 'made-up', 'streamPort': 8096}}
    (home / 'settings.json').write_text(json.dumps(settings))
    (home / 'frontdoor.json').write_text(json.dumps({'login': 'owner@github', 'address': 'https://server.example.ts.net',
                                                     'ipAddress': 'http://100.64.0.1:4172', 'streamHost': '100.64.0.1',
                                                     'name': 'server', 'model': 'Mac'}))
    environment = {k: v for k, v in os.environ.items() if not k.startswith(('SSH_', 'MEDIA_MANAGER_'))}
    environment.update(MEDIA_MANAGER_HOME=str(home), PATH=f'{tools}:{environment.get("PATH", "/usr/bin:/bin")}',
                       FAKE_TAILSCALE_STATUS=json.dumps(STATUS), PYTHONDONTWRITEBYTECODE='1')
    path = home / 'serve.sock'
    serving = subprocess.Popen([sys.executable, str(HELPER), '--serve', str(path)], stdout=subprocess.PIPE, env=environment)
    try:
        check('it says when it is ready', serving.stdout.readline().strip() == b'ready')
        check('its socket is the owner\'s alone', path.stat().st_mode & 0o077 == 0, oct(path.stat().st_mode))

        # As the device the front door names.
        taken, reply = ask(path, {'action': 'pairingCode'}, {'caller': 'phone', 'peer': '100.64.0.3'})
        check('it takes a call and says so', taken and reply is not None)
        check('as a phone when the front door says phone', reply == {'ok': False, 'message': 'Devices are added with a code from a Mac.'}, str(reply))
        taken, reply = ask(path, {'action': 'pairingCode'}, {'caller': 'mac', 'peer': '100.64.0.3'})
        check('as a Mac when it says Mac, the call before leaving nothing behind', reply['ok'] and reply['data']['server'] == 'http://100.64.0.1:4172', str(reply))
        taken, reply = ask(path, {'action': 'link', 'speed': 9_000_000}, {'caller': 'phone', 'peer': '100.64.0.3'})
        links = json.loads((home / 'links.json').read_text()) if (home / 'links.json').exists() else {}
        check('from the address it names', reply == {'ok': True, 'data': {}} and links.get('203.0.113.7', {}).get('speed') == 9_000_000, str(links))
        taken, reply = ask(path, {'action': 'serverInfo'}, {'caller': 'owner'})
        check('no one but a phone or a Mac', taken and reply == {'ok': False, 'message': 'The request could not be read.'}, str(reply))
        same = direct({'action': 'serverInfo'}, environment)
        taken, reply = ask(path, {'action': 'serverInfo'}, {'caller': 'mac'})
        check('the same reply as the helper run anew', reply == same, f'{reply} vs {same}')

        # At once, and faster.
        answers = []
        threads = [threading.Thread(target=lambda: answers.append(ask(path, {'action': 'serverInfo'}, {'caller': 'mac'})[1]))
                   for _ in range(8)]
        [t.start() for t in threads]
        [t.join(30) for t in threads]
        check('calls at once are answered at once', len(answers) == 8 and all(a == same for a in answers))
        began = time.monotonic()
        for _ in range(5):
            ask(path, {'action': 'serverInfo'}, {'caller': 'mac'})
        kept = (time.monotonic() - began) / 5
        began = time.monotonic()
        for _ in range(5):
            direct({'action': 'serverInfo'}, environment)
        anew = (time.monotonic() - began) / 5
        check('a call answered kept loaded is quicker than one run anew', kept < anew, f'{kept * 1000:.0f} ms against {anew * 1000:.0f} ms')

        # A change to helper.py or settings.json: it ends at the next call, without taking it.
        (home / 'settings.json').write_text(json.dumps(settings) + ' ')
        taken, reply = ask(path, {'action': 'serverInfo'}, {'caller': 'mac'})
        serving.wait(10)
        check('once settings.json changes it ends at the next call, without taking it', not taken and reply is None
              and serving.poll() is not None and not path.exists())

        # A Hardcover token added from the apps (setHardcover), in a file of its own: the same.
        serving = subprocess.Popen([sys.executable, str(HELPER), '--serve', str(path)], stdout=subprocess.PIPE, env=environment)
        serving.stdout.readline()
        taken, reply = ask(path, {'action': 'serverInfo'}, {'caller': 'mac'})
        (home / 'hardcover-token.json').write_text(json.dumps({'token': 'made-up', 'added': 0}))
        taken2, reply2 = ask(path, {'action': 'serverInfo'}, {'caller': 'mac'})
        serving.wait(10)
        check('once a Hardcover token is added it ends at the next call, without taking it',
              taken and not taken2 and reply2 is None and serving.poll() is not None, f'{taken} {taken2}')
        (home / 'hardcover-token.json').unlink()

        # Python upgraded under it: Homebrew deletes the old version's files. Here its json is a copy, then deleted.
        python = home / 'python'
        shutil.copytree(Path(json.__file__).parent, python / 'json')
        serving = subprocess.Popen([sys.executable, str(HELPER), '--serve', str(path)], stdout=subprocess.PIPE,
                                   env=dict(environment, PYTHONPATH=str(python)))
        serving.stdout.readline()
        taken, reply = ask(path, {'action': 'serverInfo'}, {'caller': 'mac'})
        shutil.rmtree(python / 'json')
        taken2, reply2 = ask(path, {'action': 'serverInfo'}, {'caller': 'mac'})
        try:
            serving.wait(10)
        except subprocess.TimeoutExpired:
            pass
        check('once the Python it runs on is deleted it ends at the next call, without taking it',
              taken and reply == same and not taken2 and reply2 is None and serving.poll() is not None, f'{taken} {taken2}')
    finally:
        if serving.poll() is None:
            serving.terminate()

    # A Mac pairing itself over ssh.
    ssh = dict(environment, SSH_CONNECTION='100.64.0.3 50000 100.64.0.1 22')
    first = direct({'action': 'pairMac', 'name': 'Studio', 'model': 'Mac Studio'}, ssh)
    check('a Mac over ssh pairs itself', first['ok'] and first['data']['server'] == 'http://100.64.0.1:4172'
          and first['data']['owner'] == 'owner@github' and first['data']['serverName'] == 'server', str(first)[:200])
    again = direct({'action': 'pairMac', 'name': 'Studio', 'model': 'Mac Studio'}, ssh)
    devices = json.loads((home / 'phones.json').read_text())['phones']
    check('pairing again by the same name gives it a new key in place of the old', again['ok'] and again['data']['id'] == first['data']['id']
          and again['data']['key'] != first['data']['key'] and len(devices) == 1 and devices[0]['kind'] == 'mac'
          and devices[0]['key'] == hashlib.sha256(again['data']['key'].encode()).hexdigest())
    refused = direct({'action': 'pairMac', 'name': 'Other', 'model': ''}, environment)
    check('not over ssh, it can\'t', refused == {'ok': False, 'message': 'Only a Mac connected over ssh pairs itself.'}, str(refused))
    refused = direct({'action': 'pairMac', 'name': 'Other', 'model': ''}, dict(ssh, MEDIA_MANAGER_CALLER='mac'))
    check('nor through the front door', not refused['ok'])

    # The front door: its /call through the kept helper, as that Mac.
    os.environ.update({k: v for k, v in environment.items() if k in ('MEDIA_MANAGER_HOME', 'PATH', 'FAKE_TAILSCALE_STATUS')})
    sys.argv = ['frontdoor.py', '--port', '0']
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('frontdoor_under_test', ROOT / 'server/frontdoor.py')
    fd = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(fd)
    server = fd.Server(('127.0.0.1', 0), fd.Door)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def call(request, key=again['data']['key']):
        asking = urllib.request.Request(f'http://127.0.0.1:{port}/call', json.dumps(request).encode(), method='POST', headers={
            'Tailscale-User-Login': 'owner@github', 'X-Forwarded-For': '100.64.0.3', 'Authorization': f'Bearer {key}',
            'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(asking, timeout=60) as response:
                return response.status, json.loads(response.read())
        except urllib.error.HTTPError as error:
            return error.code, None
    try:
        status, reply = call({'action': 'serverInfo'})
        check('the front door answers a call before the kept helper is ready, as before', status == 200 and reply == same, str(reply))
        for _ in range(100):
            if fd.KEPT.ready:
                break
            time.sleep(0.05)
        check('the kept helper starts with it', fd.KEPT.ready)
        helper = fd.HELPER
        fd.HELPER = ['/nonexistent/helper.py']     # Only the kept helper can answer now.
        status, reply = call({'action': 'pairingCode'})
        check('once ready, calls go to it, as the key\'s Mac', status == 200 and reply['ok'], str(reply)[:200])
        status, reply = call({'action': 'link', 'speed': 4_000_000})
        links = json.loads((home / 'links.json').read_text())
        check('from the address the device asked from', status == 200 and links['203.0.113.7']['speed'] == 4_000_000, str(links))
        status, reply = call({'action': 'pairMac', 'name': 'Studio', 'model': ''})
        check('a call through the front door can\'t pair a Mac', status == 200 and not reply['ok'])
        status, _ = call({'action': 'serverInfo'}, key=first['data']['key'])
        check('the replaced key is refused', status == 401)
        (home / 'settings.json').write_text(json.dumps(settings))
        status, _ = call({'action': 'serverInfo'})
        check('a call it never took runs the helper as before', status == 502)     # Here, the helper that isn't there.
        # The apps say for a 502 that the helper isn't installed, and for a 504 that the server isn't answering.
        (home / 'mute.py').write_text('')
        fd.HELPER = [sys.executable, str(home / 'mute.py')]
        status, _ = call({'action': 'serverInfo'})
        check('a helper that ends without a word is not answering', status == 504, str(status))
        fd.HELPER = [sys.executable, str(home / 'gone.py')]
        status, _ = call({'action': 'serverInfo'})
        check('one whose file is gone is not installed', status == 502, str(status))
        fd.HELPER = helper
        status, reply = call({'action': 'serverInfo'})
        for _ in range(100):
            if fd.KEPT.ready:
                break
            time.sleep(0.05)
        fd.HELPER = ['/nonexistent/helper.py']
        status2, reply2 = call({'action': 'serverInfo'})
        check('and it starts again once it ended', status == 200 and fd.KEPT.ready and status2 == 200 and reply2 == same,
              f'{status} {fd.KEPT.ready} {status2} {fd.KEPT.process.poll() if fd.KEPT.process else None}')

        # The front door ends once the Python it runs on is deleted, so launchd starts it on the new one.
        stopped, stop = [], fd.stop
        fd.PYTHON, fd.stop = home / 'deleted-python/json/__init__.py', lambda *_: stopped.append(True)
        watching = threading.Thread(target=fd.watch_python, daemon=True)
        watching.start()
        watching.join(5)
        fd.stop = stop
        check('the front door ends once the Python it runs on is deleted', stopped == [True])
    finally:
        fd.KEPT.stop()
        server.shutdown()
        shutil.rmtree(home, ignore_errors=True)

    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/kept-helper.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/kept-helper.json')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
