#!/usr/bin/env python3
"""Onboarding end to end on the stand-in, into results/onboarding/ (MEDIA_MANAGER_SHOTS names another folder).

    tests/onboarding.py

A Mac with no ssh connects with Connect, works through the front door with its own key (calls, a download through
/save), then a phone asks to connect and the Mac allows it, and each is removed again: the phone removes the Mac,
which lands back on Connect saying the phone removed it (mac-removed.png), then removes itself. checks.txt says what passed, frontdoor.log has every request the
front door answered, calls.txt every call the stand-in answered and who made it, and the pictures show the Mac at each
step. The stand-in is named Studio, so every place the Mac
names its server shows whether it took the name from Connect.

Run it after ./build.sh, with the display awake, as for tests/screens.py. The phone is this script asking as the
iPhone app does (tests/phone-screens.py photographs the app itself connecting). Nothing real changes: the Mac's ssh
is /usr/bin/false, so only the front door can answer it, and its key is a file in a temporary folder.
"""
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
APP = Path(os.environ.get('MEDIA_MANAGER_APP', ROOT / 'build/Prism.app')) / 'Contents/MacOS/MediaManager'
OUT = Path(os.environ.get('MEDIA_MANAGER_SHOTS', ROOT / 'results/onboarding'))
NAME = 'Studio'
SCRATCH = Path(tempfile.mkdtemp())
STATE = SCRATCH / 'state.json'
PAIRING = SCRATCH / 'media-manager-pairing.json'     # The Mac's key: the Keychain, under tests.
CALLS = SCRATCH / 'state-calls.txt'
DOWNLOADED = SCRATCH / 'media-manager-downloaded/index.json'
results = []


def check(what, ok, detail=''):
    results.append(('ok     ' if ok else 'FAILED ') + what + (f'  ({detail})' if detail and not ok else ''))
    print(results[-1], flush=True)
    return ok


def until(condition, seconds):
    ends = time.monotonic() + seconds
    while time.monotonic() < ends:
        if value := condition():
            return value
        time.sleep(0.5)
    return condition()


def free_port():
    with socket.socket() as one:
        one.bind(('127.0.0.1', 0))
        return one.getsockname()[1]


def front_door(port, allow=''):
    """The front door on the stand-in, logging to frontdoor.log, once it answers."""
    environment = {**os.environ, 'MEDIA_MANAGER_FIXTURE': 'busy', 'MEDIA_MANAGER_FIXTURE_STATE': str(STATE),
                   'MEDIA_MANAGER_STAND_IN_NAME': NAME, 'MEDIA_MANAGER_STAND_IN_ALLOW': allow}
    with (OUT / 'frontdoor.log').open('a') as log:
        door = subprocess.Popen([sys.executable, ROOT / 'server/frontdoor.py', '--stand-in', ROOT / 'tests/fixture/stand-in.py',
                                 '--port', str(port)], env=environment, stdout=subprocess.DEVNULL, stderr=log)

    def answers():
        try:
            with socket.create_connection(('127.0.0.1', port), timeout=0.2):
                return True
        except OSError:
            return False
    until(answers, 5)
    return door


def ask(port, method, path, body=None, key=None):
    """A request as the iPhone app makes it: its status and JSON reply."""
    request = urllib.request.Request(f'http://127.0.0.1:{port}{path}', method=method,
                                     data=json.dumps(body).encode() if body is not None else None)
    request.add_header('Content-Type', 'application/json')
    if key:
        request.add_header('Authorization', f'Bearer {key}')
    try:
        with urllib.request.urlopen(request, timeout=40) as reply:
            return reply.status, json.loads(reply.read())
    except urllib.error.HTTPError as refused:
        return refused.code, json.loads(refused.read() or b'{}')


def mac(screen, words, windows=1):
    """The Mac app on this stand-in, with its window's number (or the second window's, for a popover or Settings)."""
    environment = {**os.environ, 'MEDIA_MANAGER_SCREEN': screen, 'MEDIA_MANAGER_STATE': f'{words} size:1280x800 look:light',
                   'MEDIA_MANAGER_SSH': '/usr/bin/false', 'MEDIA_MANAGER_FIXTURE_STATE': str(STATE)}
    app = subprocess.Popen([APP, '-ApplePersistenceIgnoreState', 'YES'], env=environment, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, text=True)
    window = ''
    for _ in range(windows):
        window = app.stdout.readline().strip()
    return app, window


def shoot(window, name):
    done = subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, OUT / f'{name}.png'])
    check(f'Picture {name}.png', done.returncode == 0)


def stop(process):
    process.kill()
    process.wait()


def calls(caller):
    return [line for line in map(json.loads, CALLS.read_text().splitlines()) if line.get('caller') == caller] if CALLS.exists() else []


def connects(port):
    """Connect on the Mac, allowed by the stand-in after 3 seconds."""
    app, window = mac('Home', f'connect:http://127.0.0.1:{port} join:1')
    try:
        pairing = until(lambda: PAIRING.exists() and json.loads(PAIRING.read_text()), 25)
        if not check('The Mac gets its own key once the stand-in allows it', bool(pairing)):
            return None
        check(f'The key is kept with the server named {NAME}, as /hello said',
              pairing.get('serverName') == NAME and pairing.get('key') == f"stand-in-{pairing.get('id')}", pairing.get('serverName'))
        # Any of its calls: since Home's screen reply carries the downloads, the Mac may make no downloads call of its own
        # for half a minute.
        check('Its calls go through the front door with that key, run as a Mac', until(lambda: calls('mac'), 15),
              [c['action'] for c in calls('mac')][:5])
        time.sleep(5)
        shoot(window, 'mac-connected')
        return pairing
    finally:
        stop(app)


def picture_and_sound(path):
    """The bytes of a file's picture and of its sound, as ffprobe counts its packets. Not the file's size: once the
    download's subtitles have come, the app packs them into its file (Packer), which copies the picture and sound as
    they are into a file of another size."""
    lines = subprocess.run(['/opt/homebrew/bin/ffprobe', '-v', 'error', '-show_entries', 'packet=codec_type,size',
                            '-of', 'csv=p=0', str(path)], capture_output=True, text=True).stdout.split()
    packets = [line.split(',') for line in lines]
    return {kind: sum(int(size) for k, size in packets if k == kind) for kind in ('video', 'audio')}


def downloads():
    """The Mac downloads a movie through /save, and names its server."""
    app, window = mac('Downloads', 'download:movie:19 popover:1', windows=2)
    try:
        kept = until(lambda: DOWNLOADED.exists() and json.loads(DOWNLOADED.read_text()), 60)
        log = (OUT / 'frontdoor.log').read_text()
        check('A download comes through the front door’s /save and is kept', bool(kept) and 'GET /save 200' in log,
              f'{len(kept or [])} kept')
        # The stand-in sends its test pattern: the file kept must have all of it, the last part piece included.
        sent = picture_and_sound(Path(tempfile.gettempdir()) / 'media-manager-fixture-media/picture.mp4')
        files = [picture_and_sound(f) for f in DOWNLOADED.parent.glob('*/video.mp4')]
        check('The file kept has the whole of what was sent', files == [sent], f'{files} kept, {sent} sent')
        time.sleep(2)
        shoot(window, 'mac-popover')
    finally:
        stop(app)
    app, window = mac('Downloads', '')
    try:
        time.sleep(6)
        shoot(window, 'mac-downloads')
    finally:
        stop(app)


def phone_joins(port, pairing):
    """A phone asks to connect; the Mac shows it in Settings → Devices and allows it with its own key."""
    status, asked = ask(port, 'POST', '/join', {'name': 'Test iPhone', 'model': 'iPhone 18 Pro', 'kind': 'iphone'})
    asked = asked.get('data') or {}
    check('A phone asks to connect and gets a number', status == 200 and len(asked.get('number', '')) == 4, asked)
    check('The phone hears there are two Macs that can allow it', asked.get('devices', {}).get('mac') == 2, asked.get('devices'))
    app, window = mac('Home', 'window:settings settings:devices', windows=2)
    try:
        time.sleep(8)
        shoot(window, 'mac-devices-asking')
    finally:
        stop(app)
    status, allowed = ask(port, 'POST', '/call', {'action': 'allow', 'id': asked.get('id')}, key=pairing['key'])
    check('The Mac allows it with its own key', status == 200 and allowed.get('ok'), allowed)
    status, answer = ask(port, 'GET', f"/join/{asked.get('id')}")
    answer = answer.get('data') or {}
    check('The phone gets its own key', answer.get('state') == 'allowed' and answer.get('key') == f"stand-in-{asked.get('id')}", answer)
    status, listed = ask(port, 'POST', '/call', {'action': 'devices'}, key=answer.get('key'))
    ids = [d['id'] for d in (listed.get('data') or {}).get('devices', [])]
    check('With it, the phone sees itself and the Mac in the devices', answer.get('id') in ids and pairing['id'] in ids, ids)
    return answer


def removed(port, pairing, phone):
    """The phone removes the Mac, which lands on Connect, then removes itself."""
    app, window = mac('Home', f'connect:http://127.0.0.1:{port}')
    try:
        time.sleep(4)
        remembered = SCRATCH / 'media-manager-remembered/Remembered'     # The replies it keeps for offline.
        had = remembered.is_dir() and any(remembered.iterdir())
        status, left = ask(port, 'POST', '/call', {'action': 'removeDevice', 'id': pairing['id']}, key=phone['key'])
        check('The phone removes the Mac', status == 200 and pairing['id'] not in [d['id'] for d in left['data']['devices']])
        # Its next call comes within 5 seconds while its window is on show, and within 30 while another covers it.
        check('The Mac’s next call is refused and it forgets its key', until(lambda: not PAIRING.exists(), 40))
        # 653: the server it connects to next may be another.
        check('And it forgets the replies it kept from that server', had and until(lambda: not remembered.exists(), 5),
              'had some before' if had else 'had none before')
        time.sleep(4)
        shoot(window, 'mac-removed')
    finally:
        stop(app)
    status, _ = ask(port, 'POST', '/call', {'action': 'removeDevice', 'id': phone['id']}, key=phone['key'])
    check('The phone removes itself, as Disconnect does', status == 200)
    status, refused = ask(port, 'POST', '/call', {'action': 'downloads'}, key=phone['key'])
    check('Its key is refused after that', status == 401, status)
    status, listed = ask(port, 'POST', '/call', {'action': 'devices'})
    ids = [d['id'] for d in (listed.get('data') or {}).get('devices', [])]
    check('Neither is in the devices any more', pairing['id'] not in ids and phone['id'] not in ids, ids)


def main():
    if not APP.exists():
        sys.exit('Build first: ./build.sh')
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir(parents=True)
    subprocess.run(['/usr/bin/caffeinate', '-u', '-t', '2'])
    port = free_port()
    door = front_door(port, allow='after:3')
    try:
        pairing = connects(port)
        if pairing:
            downloads()
            stop(door)
            door = front_door(port)     # From here a request waits for an answer.
            phone = phone_joins(port, pairing)
            if phone.get('key'):
                removed(port, pairing, phone)
    finally:
        stop(door)
        if CALLS.exists():
            shutil.copy(CALLS, OUT / 'calls.txt')
        shutil.rmtree(SCRATCH, ignore_errors=True)
    (OUT / 'checks.txt').write_text('\n'.join(results) + '\n')
    sys.exit(0 if all(line.startswith('ok') for line in results) else 1)


if __name__ == '__main__':
    main()
