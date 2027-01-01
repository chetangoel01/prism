#!/usr/bin/env python3
"""Photographs the LG TV app in each state, on the stand-in for the server, into results/lgtv-screens/.

    tests/lgtv-screens.py           every state
    tests/lgtv-screens.py movie     states whose names contain "movie"
    tests/lgtv-screens.py remote    only the walk-through with the remote's buttons

Run it on a Mac with LG's webOS TV simulator (webos/try.sh says where it goes). It builds the app for testing
(webos/build.sh --test) and opens it in a simulator of its own, in the background, with settings and storage of its
own, so a simulator webos/try.sh opened keeps its Prism and its connection. The app's service runs in it as on a TV.
This reads and drives the page through the simulator's DevTools port, as the remote would: its keys go to the page as
the TV sends them. As tests/googletv-screens.py: the stand-in front door answers on 127.0.0.1:4178 while this runs and
its test pattern streams from 127.0.0.1:4179, and the TV connects to its door for TVs on the home network, HTTPS on
127.0.0.1:4186 with streams on 4187. The TV starts with nothing kept, for Connect, then asks to connect and is allowed
through the stand-in's own `allow`, as an iPhone would allow it. Nothing real changes. Look at the pictures: this is
the check for how the app looks.
"""
import base64
import glob
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / 'webos/build'
OUT = Path(os.environ.get('MEDIA_MANAGER_SHOTS', ROOT / 'results/lgtv-screens'))
DEVTOOLS = 9350     # The simulator's DevTools port while this runs.

spec = importlib.util.spec_from_file_location('phone_screens', ROOT / 'tests/phone-screens.py')
phone = importlib.util.module_from_spec(spec)
spec.loader.exec_module(phone)
SERVER = f'https://127.0.0.1:{phone.HOME_NETWORK}'     # Its door for TVs on the home network.

# Before the TV connects: the address to type, the server found, and the number to allow it by.
UNPAIRED = {
    'address': '',
    'connect': f'connect:{SERVER}',
    'waiting': f'connect:{SERVER} join:1',
}
# Once connected: name -> (preview words, seconds to wait). See webos/app/js/server.js's Preview.
SHOTS = {
    'home': ('tab:home', 6),
    'movies': ('tab:movies', 5),
    'shows': ('tab:shows', 5),
    'movies-filtered': ('tab:movies genre:Comedy', 5),
    'bollywood': ('tab:discover open:bollywood', 8),
    'search': ('tab:search search:the', 5),
    'search-request': ('tab:search search:hanks', 6),
    'settings': ('tab:settings', 4),
    'movie': ('open:movie', 5),
    'show': ('open:show', 6),
    'discover': ('tab:discover', 7),
    'discover-movie': ('tab:discover open:discover-movie', 8),
    'discover-show': ('tab:discover open:discover-show', 8),
    'discover-seasons': ('tab:discover open:discover-show ask:seasons', 9),
    'person': ('tab:discover open:person', 6),
    'list': ('tab:discover open:list', 8),
    'list-service': ('tab:discover open:explore', 8),
    'downloads': ('tab:downloads', 5),
    'books': ('tab:books', 6),
    'book': ('tab:books open:book', 7),
    'now-playing': ('tab:books play:book', 9),
    'player-starting': ('play:movie at:60 ask:starting', 4),
    'player-movie': ('play:movie at:60', 12),
    'player-episode': ('play:episode', 12),
    # The stand-in's episodes have an intro from 10 to 40 seconds and credits from 560: Skip Intro, then Up Next.
    'player-intro': ('play:episode at:12', 12),
    'player-credits': ('play:episode at:562', 12),
    # The player's other states, for their pictures: see webos/app/js/controls.js's PlayerUi.started.
    'player-paused': ('play:movie at:60 ask:paused', 12),
    'player-controls': ('play:movie at:60 ask:controls', 12),
    'player-subtitles': ('play:movie at:60 ask:subtitles', 13),
    'player-audio': ('play:movie at:60 ask:audio', 13),
    'player-quality': ('play:movie at:60 ask:quality', 13),
    'player-chapters': ('play:movie at:60 ask:chapters', 13),
    'player-episodes': ('play:episode ask:episodes', 13),
    'player-scrub': ('play:movie at:60 ask:scrub', 13),
    'player-pointer': ('play:movie at:60 ask:pointer', 13),
    'player-slow': ('play:movie at:60 ask:slow', 12),
    'player-trouble': ('play:movie at:60 ask:trouble', 12),
    'player-rest': ('play:movie at:60 ask:rest', 13),
}
# Home, Movies and TV Shows with nothing to show, and why, the stand-in in another mode while the TV stays connected: a
# server just set up, whose Go to Discover goes to that tab; one whose Radarr and Sonarr never answered; and one that
# doesn't answer at all; then Try Again on Movies: once Radarr and Sonarr answer (the movies, with the highlight on
# Movies' name), once they answer with none (No Movies Yet), while they still don't (the highlight stays on Try Again),
# and once the server answers again. name -> (the stand-in's mode, preview words, seconds to wait, keys pressed then, seconds after); a key
# "mode:<mode>" switches the stand-in's mode there ("mode:" back to how it started).
EMPTY = {
    'empty-home': ('new', 'tab:home', 6, ['down'], 2),
    'empty-movies': ('new', 'tab:movies', 5, [], 0),
    'empty-shows': ('new', 'tab:shows', 5, [], 0),
    'empty-go-to-discover': ('new', 'tab:home', 6, ['down', 'ok'], 5),
    'empty-movies-go-to-discover': ('new', 'tab:movies', 5, ['down', 'ok'], 5),
    'unread-home': ('unread', 'tab:home', 6, ['down'], 2),
    'unread-movies': ('unread', 'tab:movies', 5, [], 0),
    'unread-movies-again': ('unread', 'tab:movies', 5, ['down', 'mode:', 'ok'], 6),
    'unread-movies-again-none': ('unread', 'tab:movies', 5, ['down', 'mode:new', 'ok'], 6),
    'unread-movies-again-still': ('unread', 'tab:movies', 5, ['down', 'ok'], 6),
    'unanswered-home': ('unreachable', 'tab:home', 14, ['down'], 2),
    'unanswered-movies-again': ('unreachable', 'tab:movies', 14, ['down', 'mode:', 'ok'], 10),
}
# The remote's keys, as an LG remote sends them. "hold" presses and holds OK; "hold-right" holds Right for 3 seconds.
KEYS = {'left': (37, 'ArrowLeft'), 'up': (38, 'ArrowUp'), 'right': (39, 'ArrowRight'), 'down': (40, 'ArrowDown'),
        'ok': (13, 'Enter'), 'back': (461, 'GoBack'), 'playPause': (179, 'MediaPlayPause')}
# The remote's walk: (picture, keys pressed before it, seconds to wait after them).
WALK = [
    ('01-launch', [], 6),
    ('02-down', ['down'], 2),
    ('03-continue-watching', ['down'], 2),
    ('04-hold-for-more', ['hold'], 2),
    ('05-hold-closed', ['back'], 2),
    ('06-player', ['ok'], 10),
    ('07-player-controls', ['down'], 2),     # Up with Pause highlighted, or the corner's Skip Intro or Up Next.
    ('08-player-right', ['right'], 2),
    ('09-controls-hidden', ['back'], 2),
    ('10-back-home', ['back'], 3),
    ('11-recently-added', ['down'], 2),
    ('12-back-to-tabs', ['back'], 3),
    ('13-movies-tab', ['right'], 4),
    ('14-movies-down', ['down', 'right'], 2),
    ('15-movies-scrolled', ['down', 'down'], 2),
    ('16-movie-page', ['ok'], 4),
    ('17-movie-information', ['down', 'down'], 2),
    ('18-movies-back', ['back'], 3),
    ('19-shows-tab', ['back', 'right'], 4),
    ('20-show-page', ['down', 'down', 'ok'], 5),     # Past the filters to the first show.
    ('21-show-episodes', ['down', 'down'], 2),
    # TV Shows to Settings, past Audiobooks, Discover, Downloads and Search.
    ('22-settings-tab', ['back', 'back', 'right', 'right', 'right', 'right', 'right'], 3),
    ('23-quality', ['down', 'ok'], 3),
    ('24-quality-back', ['back'], 2),
    ('25-audiobooks-tab', ['back', 'left', 'left', 'left', 'left'], 4),
    ('26-now-playing', ['down', 'ok'], 6),
    ('27-now-playing-skip', ['up', 'right'], 3),
    ('28-speed', ['down', 'down', 'left', 'ok'], 2),
    ('29-speed-chosen', ['down', 'ok'], 2),
    ('30-book-under-tabs', ['back'], 3),
    ('31-paused-from-tabs', ['playPause'], 2),
    ('32-discover-tab', ['up', 'right'], 7),
    ('33-discover-details', ['down'], 2),
    ('34-discover-next', ['right'], 2),
    ('35-discover-title', ['ok'], 5),
    ('36-discover-cast', ['down'], 2),
    ('37-discover-back', ['back'], 2),
    ('38-downloads-tab', ['back', 'right'], 5),
    ('39-download-looking', ['down', 'ok'], 4),     # What the selector is looking for opens its title.
    ('40-download-looking-back', ['back'], 2),
    ('41-download-choices', ['down', 'down', 'ok'], 2),
    ('42-download-closed', ['back'], 2),
    # Movies' filters, left past Discover, Audiobooks and TV Shows: Down goes back to the poster Movies kept (All Quiet,
    # from 18), Up twice to the filters and Left along them to Sort By; then a genre from its choices at the side, the
    # movies narrowed to it, and Clear, which leaves the highlight on the filters.
    ('43-movies-filters', ['back'] + ['left'] * 4 + ['down', 'up', 'up'] + ['left'] * 5, 4),
    ('44-genre-choices', ['right', 'ok'], 2),
    ('45-genre-chosen', ['down', 'down', 'down', 'ok'], 3),
    ('46-filtered-grid', ['down'], 2),
    ('47-cleared', ['up', 'right', 'right', 'right', 'right', 'ok'], 3),
]

# The player with the remote, after the walk: (picture, keys pressed before it, seconds to wait after them), each list
# from a start of its own. Pictures remote-player-<step>.png.
PLAYER_WALK = [
    ('play:movie at:60', [
        ('01-playing', [], 0),
        ('02-ok-pauses', ['ok'], 2),
        ('03-subtitles-pill', ['right', 'right', 'right'], 1),
        ('04-subtitles', ['ok'], 2),
        ('05-english', ['down', 'ok'], 3),     # Text subtitles, the pill says English and has the highlight again.
        ('06-audio', ['right', 'ok'], 2),
        ('07-japanese', ['down', 'ok'], 8),     # Another language: the stream starts again from the same spot.
        ('08-hidden', ['back'], 2),
        ('09-two-rights', ['right', 'right'], 3),     # Twenty seconds on, once the presses stop.
        ('10-held-right', ['hold-right'], 3),     # Faster while held; plays from there when let go.
        ('11-timeline', ['up'], 1),
        ('12-timeline-right', ['right'], 1),
        ('13-timeline-ok', ['ok'], 3),
        ('14-closed', ['back', 'back'], 3),
    ]),
    ('play:episode at:12', [
        ('15-skip-intro', [], 0),
        ('16-skipped', ['ok'], 3),
        ('17-episodes-pill', ['down', 'right', 'right', 'right', 'right', 'right', 'right'], 1),
        ('18-episodes', ['ok'], 3),
        ('19-episodes-closed', ['back'], 2),
    ]),
    ('tab:settings', [
        ('20-audio-language', ['down', 'down', 'ok'], 2),
        ('21-audio-language-back', ['back'], 2),
        ('22-subtitles-rule', ['down', 'ok'], 2),
        ('23-subtitles-rule-back', ['back'], 2),
    ]),
]


class Page:
    """Prism's page in the simulator, over the DevTools protocol: a WebSocket, spoken here so nothing else is needed."""

    def __init__(self, port):
        for _ in range(60):
            try:
                targets = json.load(urllib.request.urlopen(f'http://127.0.0.1:{port}/json', timeout=2))
                target = next(t for t in targets if t.get('type') == 'page' and '/webos/build/app/' in t.get('url', ''))
                break
            except (OSError, ValueError, StopIteration):
                time.sleep(0.5)
        else:
            raise SystemExit('The simulator did not open Prism.')
        self.app = target['url'].split('?')[0]
        address = urllib.parse.urlparse(target['webSocketDebuggerUrl'])
        self.socket = socket.create_connection((address.hostname, address.port), timeout=60)
        key = base64.b64encode(os.urandom(16)).decode()
        self.socket.sendall((f'GET {address.path} HTTP/1.1\r\nHost: {address.netloc}\r\nUpgrade: websocket\r\n'
                             f'Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n').encode())
        self.buffer = b''
        while b'\r\n\r\n' not in self.buffer:
            self.buffer += self.chunk()
        head, self.buffer = self.buffer.split(b'\r\n\r\n', 1)
        if b' 101 ' not in head.split(b'\r\n')[0]:
            raise SystemExit('The simulator refused its DevTools connection.')
        self.id = 0

    def chunk(self):
        data = self.socket.recv(1 << 16)
        if not data:
            raise SystemExit('The simulator closed its DevTools connection.')
        return data

    def take(self, count):
        while len(self.buffer) < count:
            self.buffer += self.chunk()
        data, self.buffer = self.buffer[:count], self.buffer[count:]
        return data

    def message(self):
        data = b''
        while True:
            first, second = self.take(2)
            length = second & 0x7F
            if length == 126:
                length = int.from_bytes(self.take(2), 'big')
            elif length == 127:
                length = int.from_bytes(self.take(8), 'big')
            mask = self.take(4) if second & 0x80 else None
            payload = self.take(length)
            if mask:
                payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
            if first & 0x0F == 8:
                raise SystemExit('The simulator closed its DevTools connection.')
            if first & 0x0F >= 8:     # A ping or a pong, between a message's parts: not part of it.
                continue
            data += payload
            if first & 0x80:
                return json.loads(data)

    def send(self, method, **params):
        self.id += 1
        data = json.dumps({'id': self.id, 'method': method, 'params': params}).encode()
        length = len(data)
        head = bytes([0x81]) + (bytes([0x80 | length]) if length < 126 else bytes([0x80 | 126]) + length.to_bytes(2, 'big')
                                if length < 65536 else bytes([0x80 | 127]) + length.to_bytes(8, 'big'))
        mask = os.urandom(4)
        self.socket.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))
        while True:
            reply = self.message()
            if reply.get('id') == self.id:
                if 'error' in reply:
                    raise SystemExit(f'{method}: {reply["error"].get("message")}')
                return reply.get('result', {})

    def evaluate(self, expression):
        result = self.send('Runtime.evaluate', expression=expression, returnByValue=True, awaitPromise=True)
        return result.get('result', {}).get('value')

    def open(self, words):
        """The app started again with a preview's words, as the simulator's launch would start it with them."""
        # The simulator numbers each page's calls to the service from 1, and the reply to a call the page before made
        # would go to the new page's call of the same number: an empty page first takes what's still coming.
        self.send('Page.navigate', url='about:blank')
        time.sleep(2)
        self.send('Page.navigate', url=self.app + ('?' + urllib.parse.urlencode({'state': words}) if words else ''))

    def key(self, name):
        code, key = KEYS['ok' if name == 'hold' else name.replace('hold-', '')]
        press = dict(windowsVirtualKeyCode=code, nativeVirtualKeyCode=code, key=key, code=key)
        self.send('Input.dispatchKeyEvent', type='rawKeyDown', **press)
        if name.startswith('hold-'):
            # As a remote repeats a held button: the same key again, marked as repeated, ten times a second.
            for _ in range(30):
                time.sleep(0.1)
                self.send('Input.dispatchKeyEvent', type='rawKeyDown', autoRepeat=True, **press)
        else:
            time.sleep(0.9 if name == 'hold' else 0.06)
        self.send('Input.dispatchKeyEvent', type='keyUp', **press)

    def picture(self, path):
        """The page as the TV shows it, at 1920 by 1080."""
        data = self.send('Page.captureScreenshot', format='png')['data']
        path.write_bytes(base64.b64decode(data))
        subprocess.run(['sips', '--resampleHeightWidth', '1080', '1920', path], capture_output=True, check=True)
        print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)


def simulator():
    found = os.environ.get('WEBOS_SIMULATOR') or next(iter(sorted(
        glob.glob(str(Path.home() / 'Developer/webos-simulator/*/webOS_TV_*_Simulator*.app'))
        + glob.glob('/Applications/webOS_TV_*_Simulator*.app'))[-1:]), '')
    if not found or not Path(found).is_dir():
        sys.exit('No webOS TV simulator found: webos/try.sh says where it goes.')
    return Path(found)


def open_simulator(app, profile):
    """The simulator, opened in the background with the test build, its service and settings of its own."""
    version = app.name.split('_')[2]
    settings = {'internal': {'appEntries': [], 'jsServices': [{'dirPath': str(BUILD / 'service'), 'isActive': True}]}}
    (profile / f'webos-tv-simulator-{version}.json').write_text(json.dumps(settings, indent='\t'))
    try:
        urllib.request.urlopen(f'http://127.0.0.1:{DEVTOOLS}/json', timeout=2)
        sys.exit(f'Something already answers on 127.0.0.1:{DEVTOOLS}. Stop it first.')
    except OSError:
        pass
    # Its page draws while other windows cover it, and its timers keep time, so the pictures are of what it shows.
    subprocess.run(['open', '-g', '-n', app, '--args', BUILD / 'app', '{}', f'--remote-debugging-port={DEVTOOLS}',
                    f'--user-data-dir={profile}', '--disable-backgrounding-occluded-windows',
                    '--disable-renderer-backgrounding', '--disable-background-timer-throttling'], check=True)
    return Page(DEVTOOLS)


def close_simulator(profile):
    """The simulator this opened, closed, and gone before its folder is."""
    def running():
        return subprocess.run(['pgrep', '-f', '--', f'--user-data-dir={profile}'], capture_output=True, text=True).stdout.split()
    for pid in running():
        try:
            os.kill(int(pid), signal.SIGTERM)
        except OSError:
            pass
    for _ in range(20):
        if not running():
            break
        time.sleep(0.5)


def shoot(page, path, words, wait):
    page.open(words)
    time.sleep(wait)
    page.picture(path)


def walk(page):
    """The remote's buttons through Home, the player, Movies, a show, Settings, an audiobook's Now Playing, Discover,
    Downloads and Movies' filters; pictures remote-NN-<step>.png."""
    page.open('')
    for name, keys, wait in WALK:
        for key in keys:
            page.key(key)
            time.sleep(0.6)
        time.sleep(wait)
        page.picture(OUT / f'remote-{name}.png')
    kept_place(page)
    player_walk(page)


def player_walk(page):
    """The player with the remote: OK pauses, Subtitles and Audio from their pills, Left and Right with the controls
    down, the timeline, Skip Intro and Episodes; then Settings' Audio and Subtitles."""
    for words, steps in PLAYER_WALK:
        page.open(words)
        time.sleep(12)
        for name, keys, wait in steps:
            for key in keys:
                page.key(key)
                time.sleep(0.6)
            time.sleep(wait)
            page.picture(OUT / f'remote-player-{name}.png')


def kept_place(page):
    """Down Discover, the trending title at its top moves on by itself, and the page stays where the remote took it
    (each move used to draw the tab again from its top)."""
    page.open('tab:discover')
    time.sleep(7)
    for _ in range(4):
        page.key('down')
        time.sleep(0.8)
    time.sleep(2)
    where = "[document.querySelector('.scroller.discover').scrollTop, Discover.featured]"
    before = page.evaluate(where)
    if not before:
        raise SystemExit('Discover: its page didn’t load.')
    for _ in range(12):
        time.sleep(1)
        after = page.evaluate(where)
        if after[1] != before[1]:
            break
    page.picture(OUT / f'remote-{len(WALK) + 1:02d}-discover-kept-place.png')
    if after[1] == before[1]:
        raise SystemExit('Discover: the trending title at the top did not move on by itself.')
    if before[0] < 200 or abs(after[0] - before[0]) > 1:
        raise SystemExit(f'Discover: the page was {before[0]} px down, and {after[0]} after the trending title moved on.')


def main():
    wanted = sys.argv[1:]
    app = simulator()
    subprocess.run([ROOT / 'webos/build.sh', '--test'], check=True, stdout=subprocess.DEVNULL)
    servers = phone.front_door(home_network=True)
    profile = Path(tempfile.mkdtemp(prefix='prism-lgtv-screens-'))
    try:
        page = open_simulator(app, profile)
        if OUT.exists() and not wanted:
            shutil.rmtree(OUT)
        OUT.mkdir(parents=True, exist_ok=True)
        for name, words in UNPAIRED.items():
            if not wanted or any(w in name for w in wanted):
                page.evaluate('localStorage.clear()')
                shoot(page, OUT / f'{name}.png', words, 5)
        # Connect, and the request allowed as an iPhone would: Home follows. The waiting picture's request is answered
        # first, so its page stops waiting for it.
        phone.answer_all('deny')
        time.sleep(2)
        page.evaluate('localStorage.clear()')
        page.open(f'connect:{SERVER} join:1')
        time.sleep(6)
        phone.answer_all('allow')
        time.sleep(8)
        page.picture(OUT / 'allowed.png')
        for name, (words, wait) in SHOTS.items():
            if not wanted or any(w in name for w in wanted):
                shoot(page, OUT / f'{name}.png', words, wait)
        for name, (mode, words, wait, keys, after) in EMPTY.items():
            if not wanted or any(w in name for w in wanted):
                phone.stand_in_mode(mode)
                page.open(words)
                time.sleep(wait)
                for key in keys:
                    if key.startswith('mode:'):
                        phone.stand_in_mode(key.removeprefix('mode:') or None)
                        continue
                    page.key(key)
                    time.sleep(0.6)
                time.sleep(after)
                page.picture(OUT / f'{name}.png')
        phone.stand_in_mode(None)
        if not wanted or 'remote' in wanted:
            walk(page)
    finally:
        phone.stand_in_mode(None)
        close_simulator(profile)
        for server in servers:
            server.terminate()
        shutil.rmtree(profile, ignore_errors=True)


if __name__ == '__main__':
    main()
