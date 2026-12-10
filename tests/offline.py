#!/usr/bin/env python3
"""The apps with the server out of reach, on the stand-in: what each screen shows, when, and what it still asks for.

    tests/offline.py mac              the Mac app: every state below, light and dark, into results/offline/mac/
    tests/offline.py iphone ipad      the iPhone and the iPad app, each on its own simulator
    tests/offline.py mac home         only the states whose names contain "home"

First it uses the app online: it reads the library, opens A Study in Scarlet's page (so its description and ratings are kept) and
downloads two movies, an episode and A Study in Scarlet (its audiobook and its ebook), so there is something to remember and to play. Then the server goes out of reach as it does with Tailscale's tunnel up and the server asleep:
the Mac's ssh fails after its 5 second ConnectTimeout (the stand-in's <state>-unreachable file), and the phone's
connection to the front door is taken and never answered (a black hole on its port, which notes each call). Each
state is photographed 2, 10 and 45 seconds after the app opens, in light, and at 10 seconds in dark, so the pictures
show how long the screen takes to show what it has. MEDIA_MANAGER_SHOTS names another folder.

checks.txt, beside the pictures, says what the app asked the server for while it was out of reach (after the first
few seconds, in which the app learns the server is away, only `ping` should reach it), how long a downloaded movie
took to start playing, and, last, that a download to the device cut off by the server going away waits and finishes
by itself once the server is back.

Run it on a Mac after ./build.sh and ios/build.sh sim. A simulator is booted only while no other is (another
checkout's run is waited for), and shut down after. The Mac app's window is on screen only while it is photographed.
Nothing real changes.
"""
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
import threading
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
spec = importlib.util.spec_from_file_location('phone', HERE / 'phone-screens.py')
phone = importlib.util.module_from_spec(spec)
spec.loader.exec_module(phone)
if os.environ.get('MEDIA_MANAGER_PHONE_APP'):     # Another build of the phone's app, such as one from before a change.
    phone.APP = Path(os.environ['MEDIA_MANAGER_PHONE_APP'])

MAC_APP = ROOT / 'build/Prism.app/Contents/MacOS/MediaManager'
OUT = Path(os.environ.get('MEDIA_MANAGER_SHOTS', ROOT / 'results/offline'))
STAND_IN = ROOT / 'tests/fixture/stand-in.py'
TIMES = (2, 10, 45)     # Seconds after the app opens.

# What the Mac downloads first: two movies, Slow Horses' third episode and A Study in Scarlet's audiobook (the stand-in's
# IDs).
FIRST_BOOK = '6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01'
MAC_DOWNLOADS = ('movie:19:0,movie:992:0,episode:' + __import__('hashlib').md5(b'910011:1:3').hexdigest()
                 + ',book:' + FIRST_BOOK)
# name: (screen, preview words; see Sources/Preview.swift)
MAC_SHOTS = {
    'home': ('Home', ''),
    'movies': ('Movies', ''),
    'shows': ('TV Shows', ''),
    'show': ('TV Shows', 'page:show'),
    'movie': ('Movies', 'page:movie'),     # The newest movie's page: on this Mac.
    'gold-rush': ('Movies', 'page:movie:48'),     # A movie that isn't: The Gold Rush.
    'search': ('Home', 'search:gold'),
    'books': ('Books', ''),
    'book': ('Books', 'page:book:' + FIRST_BOOK),     # On this Mac.
    'book-reviews': ('Books', f'page:book:{FIRST_BOOK} reviews:1'),     # Its Hardcover reviews, which need the server.
    'reader': ('Books', 'read:' + FIRST_BOOK),     # Its ebook, downloaded with it.
    'discover': ('Discover', ''),
    'downloads': ('Downloads', ''),
    'popover': ('Home', 'popover:1'),
}
# name: preview words (see ios/MediaManager/Preview.swift)
PHONE_SHOTS = {
    'home': 'tab:home',
    'movies': 'tab:movies',
    'shows': 'tab:shows',
    'show': 'tab:shows open:1',
    'books': 'tab:books',
    'book': 'tab:books open:1',     # A Study in Scarlet, the one book on the device.
    'book-reviews': 'tab:books open:1 reviews:1',     # Its Hardcover reviews, which need the server.
    'reader': 'tab:books open:1 read:1',     # Its ebook, downloaded with it.
    'discover': 'tab:requests',
    'downloads': 'tab:downloads',
    'settings': 'tab:home settings:root',
}
# The iPad's own: its search tab, which keeps to the library offline, a movie there that isn't on the iPad, and the
# server button's popover.
PAD_SHOTS = {
    'search': 'search:gold',
    'gold-rush': 'search:gold open:1',
    'popover': 'tab:home popover:1',
}
results = []


def check(name, passed, detail=''):
    results.append((name, passed, detail))
    print(('PASS ' if passed else 'NOTE ' if passed is None else 'FAIL ') + name + (f' ({detail})' if detail else ''), flush=True)


def wait(test, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if test():
            return True
        time.sleep(1)
    return test()


def asked(calls, since):
    """The actions called after the app opened, counted, from the stand-in's or the black hole's notes: in its first
    6 seconds, while it learns the server is away (the phone's ping waits 4 seconds, the Mac's ssh 5), and after."""
    def counted(start, end):
        counts = {}
        for call in calls:
            if start <= call['time'] < end:
                counts[call['action']] = counts.get(call['action'], 0) + 1
        return ', '.join(f'{action} ×{n}' for action, n in sorted(counts.items())) or 'nothing'
    return f'first 6 s: {counted(since, since + 6)}; after: {counted(since + 6, float("inf"))}'


# MARK: The Mac

def mac(names):
    folder = Path(tempfile.mkdtemp())
    state = folder / 'state.json'
    away, calls_file = folder / 'state-unreachable', folder / 'state-calls.txt'
    kept = folder / 'media-manager-downloaded'
    out = OUT / 'mac'
    out.mkdir(parents=True, exist_ok=True)

    def calls():
        try:
            return [json.loads(line) for line in calls_file.read_text().splitlines()]
        except (OSError, ValueError):
            return []

    def index():
        try:
            return json.loads((kept / 'index.json').read_text())
        except (OSError, ValueError):
            return []

    def launch(screen, words, look):
        environment = {**os.environ, 'MEDIA_MANAGER_SSH': str(STAND_IN), 'MEDIA_MANAGER_FIXTURE': 'busy',
                       'MEDIA_MANAGER_FIXTURE_STATE': str(state), 'MEDIA_MANAGER_SCREEN': screen,
                       'MEDIA_MANAGER_STATE': f'{words} size:1280x800 look:{look}'.strip()}
        return subprocess.Popen([MAC_APP, '-ApplePersistenceIgnoreState', 'YES'], env=environment,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)

    def quit(app):
        app.kill()
        app.wait()

    try:
        # Online: the library is read, and the downloads come one after another.
        app = launch('Home', f'download:{MAC_DOWNLOADS}', 'light')
        try:
            app.stdout.readline()
            done = wait(lambda: len(index()) >= 4, 300)
        finally:
            quit(app)
        check('Online, two movies, an episode and an audiobook download to this Mac', done, f'{len(index())} kept')
        app = launch('Books', f'page:book:{FIRST_BOOK}', 'light')     # Its bookAbout, ratings and all, is kept.
        try:
            app.stdout.readline()
            time.sleep(6)
        finally:
            quit(app)

        away.touch()
        for name, (screen, words) in MAC_SHOTS.items():
            if names and not any(word in name for word in names):
                continue
            for look in ('light', 'dark'):
                since = time.time()
                app = launch(screen, words, look)
                try:
                    window = app.stdout.readline().strip()
                    second = 'popover:' in words or 'read:' in words     # A window of its own, which prints its number.
                    if second:
                        window = app.stdout.readline().strip()
                    for seconds in (TIMES if look == 'light' and not second else (10,)):
                        time.sleep(max(since + seconds - time.time(), 0))
                        path = out / f'{name}-{look}-{seconds}s.png'
                        subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, path])
                        print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path, flush=True)
                finally:
                    quit(app)
                if look == 'light' and name in ('home', 'movies'):
                    check(f'{screen} out of reach asks the server for', None, asked(calls(), since))

        # A downloaded movie plays with the server out of reach: how long until the player has it.
        since = time.time()
        app = launch('Home', 'play:movie:19 stop:20', 'dark')
        try:
            app.stdout.readline()
            app.stdout.readline()
            lines = []
            threading.Thread(target=lambda: lines.extend(line.strip() for line in app.stdout), daemon=True).start()
            stopped = wait(lambda: 'stopped' in lines, 60)
        finally:
            quit(app)
        check('A downloaded movie plays out of reach and stops 20 seconds in', stopped,
              f'{time.time() - since - 20:.0f} s to start, with the window opening')

        # A downloaded audiobook plays out of reach, and where the person got to waits on this Mac for the server.
        app = launch('Home', f'play:book:{FIRST_BOOK} stop:20', 'dark')
        try:
            app.stdout.readline()
            app.stdout.readline()
            lines = []
            threading.Thread(target=lambda: lines.extend(line.strip() for line in app.stdout), daemon=True).start()
            stopped = wait(lambda: 'stopped' in lines, 60)
        finally:
            quit(app)
        book = next((t for t in index() if t['id'] == 'book:' + FIRST_BOOK), {})
        check('A downloaded audiobook plays out of reach, and keeps where the person got to', stopped and 'unsent' in book,
              f"at {book.get('place', 0):.0f} s")

        # Cut off part way: a download to this Mac waits, and finishes once the server is back.
        away.unlink()
        before = len(index())
        saves = folder / 'state-saves.txt'
        asked_before = len(saves.read_text().splitlines()) if saves.exists() else 0
        app = launch('Downloads', 'download:movie:962:0', 'light')
        try:
            window = app.stdout.readline().strip()
            wait(lambda: saves.exists() and len(saves.read_text().splitlines()) > asked_before, 60)
            time.sleep(4)
            away.touch()
            time.sleep(10)
            subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, out / 'download-waiting-light.png'])
            waiting = len(index()) == before
            away.unlink()
            came = wait(lambda: len(index()) > before, 120)
        finally:
            quit(app)
        check('A download cut off by the server waits, then comes whole once it is back', waiting and came,
              'picture in download-waiting-light.png')
        # The app opened with the server there, so it sent where the person got to in the audiobook (bookPlace), and
        # once answered, it is no longer waiting. By the stand-in's note of each call: its state can lose a note to the
        # calls the app makes side by side as it opens.
        sent = [c for c in calls() if c['action'] == 'bookPlace' and c['answered']]
        book = next((t for t in index() if t['id'] == 'book:' + FIRST_BOOK), {})
        check('Where the person got to in the audiobook reaches Audiobookshelf once the server is back', bool(sent) and 'unsent' not in book,
              f"bookPlace answered {len(sent)}×, " + ('still waiting' if 'unsent' in book else f"no longer waiting, at {book.get('place', 0):.0f} s"))
    finally:
        shutil.rmtree(folder, ignore_errors=True)


# MARK: The iPhone and iPad

class BlackHole:
    """Takes each connection to the front door's port and never answers, as Tailscale's tunnel does with the server
    asleep; notes each call's action."""

    def __init__(self, port):
        self.calls, self.held, self.open = [], [], True
        self.server = socket.create_server(('127.0.0.1', port), reuse_port=True)
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while self.open:
            try:
                connection, _ = self.server.accept()
            except OSError:
                return
            self.held.append(connection)
            threading.Thread(target=self.read, args=(connection,), daemon=True).start()

    def read(self, connection):
        data = b''
        try:
            while b'\r\n\r\n' not in data:
                data += connection.recv(65536) or b''
            head, body = data.split(b'\r\n\r\n', 1)
            length = next((int(line.split(b':')[1]) for line in head.split(b'\r\n') if line.lower().startswith(b'content-length:')), 0)
            while len(body) < length:
                body += connection.recv(65536)
            action = json.loads(body).get('action') if body else head.split(b' ')[1].decode()
            self.calls.append({'time': time.time(), 'action': action})
        except (OSError, ValueError, IndexError):
            pass

    def close(self):
        self.open = False
        self.server.close()
        for connection in self.held:
            connection.close()


def booted_elsewhere(udid):
    """Another simulator already running, which this Mac can't take two of."""
    found = phone.simctl('list', 'devices', 'booted')
    return [line.strip() for line in found.splitlines() if '(Booted)' in line and udid not in line]


def device(key, names):
    name = phone.DEVICES[key]
    udid = next((line.split('(')[-2].split(')')[0] for line in phone.simctl('list', 'devices', 'available').splitlines()
                 if line.strip().startswith(f'Media Manager {name} (')), '')
    while others := booted_elsewhere(udid or 'none'):
        print('Waiting for another simulator to shut down:', others[0], flush=True)
        time.sleep(60)
    udid = phone.simulator(name)
    out = OUT / key
    out.mkdir(parents=True, exist_ok=True)
    servers, hole = phone.front_door(), None

    def launch(words):
        env = dict(os.environ, SIMCTL_CHILD_MEDIA_MANAGER_STATE=words)
        phone.simctl('launch', '--terminate-running-process', udid, phone.BUNDLE, env=env)

    def shot(path):
        phone.simctl('io', udid, 'screenshot', '--type=png', str(path))
        phone.shrink(path)
        print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path, flush=True)

    def index():
        try:
            data = Path(phone.simctl('get_app_container', udid, phone.BUNDLE, 'data').strip())
            return json.loads((data / 'Library/Application Support/Downloaded/index.json').read_text())
        except (OSError, ValueError, subprocess.CalledProcessError):
            return {'titles': [], 'waiting': []}

    def ebooks():
        try:
            data = Path(phone.simctl('get_app_container', udid, phone.BUNDLE, 'data').strip())
            return [p.name for p in (data / 'Library/Application Support/Downloaded/Books').iterdir()]
        except (OSError, subprocess.CalledProcessError):
            return []

    def stop(running):
        for server in running:
            server.terminate()
        for server in running:
            server.wait(10)

    try:
        phone.simctl('uninstall', udid, phone.BUNDLE, check=False)
        for name in ('.json', '-saves.txt', '-calls.txt'):
            (Path(tempfile.gettempdir()) / f'media-manager-phone-screens{name}').unlink(missing_ok=True)
        phone.simctl('install', udid, str(phone.APP))
        phone.simctl('keychain', udid, 'reset')
        phone.simctl('ui', udid, 'appearance', 'light')
        launch(f'pair:http://127.0.0.1:{phone.PORT}')
        time.sleep(5)
        # Online: the library, the books and a show's episodes are read, and two movies, an episode and A Study in Scarlet
        # download.
        launch('tab:home download:2')
        movies = wait(lambda: len(index()['titles']) >= 2, 180)
        launch('tab:shows open:1 download:episode')
        episode = wait(lambda: len(index()['titles']) >= 3, 90)
        launch(f'tab:books download:book:{FIRST_BOOK}')
        book = wait(lambda: len(index()['titles']) >= 4 and ebooks(), 120)
        launch('tab:books open:1')     # A Study in Scarlet's bookAbout, ratings and all, is kept.
        time.sleep(6)
        check(f'Online, two movies, an episode and a book download to the {key}', movies and episode and book,
              f"{len(index()['titles'])} kept, {len(ebooks())} ebook")

        stop(servers)
        hole = BlackHole(phone.PORT)
        for name, words in (PHONE_SHOTS | PAD_SHOTS if key == 'ipad' else PHONE_SHOTS).items():
            if names and not any(word in name for word in names):
                continue
            for look in ('light', 'dark'):
                phone.simctl('ui', udid, 'appearance', look)
                since = time.time()
                launch(words)
                for seconds in (TIMES if look == 'light' else (10,)):
                    time.sleep(max(since + seconds - time.time(), 0))
                    shot(out / f'{name}-{look}-{seconds}s.png')
                if look == 'light' and name in ('home', 'movies'):
                    check(f'{name} out of reach asks the server for', None, asked(hole.calls, since))

        phone.simctl('ui', udid, 'appearance', 'dark')
        since = time.time()
        launch('tab:home play:kept at:60')
        time.sleep(12)
        shot(out / 'player-downloaded-dark.png')
        check('A downloaded movie plays out of reach', None, 'picture 12 s after the app opens, player-downloaded-dark.png')

        # Cut off part way: a download to the device waits, and finishes once the server is back.
        hole.close()
        hole = None
        servers = phone.front_door()
        before = len(index()['titles'])
        phone.simctl('ui', udid, 'appearance', 'light')
        saves = Path(tempfile.gettempdir()) / 'media-manager-phone-screens-saves.txt'
        asked_before = len(saves.read_text().splitlines()) if saves.exists() else 0
        launch('tab:downloads download:962@0 section:device')
        wait(lambda: saves.exists() and len(saves.read_text().splitlines()) > asked_before, 60)
        time.sleep(4)
        stop(servers)
        hole = BlackHole(phone.PORT)
        time.sleep(20)
        shot(out / 'download-waiting-light.png')
        waiting = len(index()['titles']) == before and bool(index()['waiting'])
        hole.close()
        hole = None
        servers = phone.front_door()
        came = wait(lambda: len(index()['titles']) > before, 150)
        check('A download cut off by the server waits, then comes whole once it is back', waiting and came,
              'picture in download-waiting-light.png')
    finally:
        if hole:
            hole.close()
        stop(servers)
        phone.simctl('shutdown', udid, check=False)


def main():
    wanted = sys.argv[1:]
    targets = [w for w in wanted if w == 'mac' or w in phone.DEVICES] or ['mac', 'iphone']
    names = [w for w in wanted if w not in targets]
    for one in (signal.SIGHUP, signal.SIGTERM):
        signal.signal(one, lambda *_: sys.exit(1))
    OUT.mkdir(parents=True, exist_ok=True)
    try:
        for target in targets:
            if target == 'mac':
                mac(names)
            else:
                device(target, names)
    except Exception as error:
        check('The check ran to the end', False, f'{type(error).__name__}: {error}'[:300])
    finally:
        lines = [('PASS ' if ok else 'NOTE ' if ok is None else 'FAIL ') + name + (f' ({detail})' if detail else '')
                 for name, ok, detail in results]
        (OUT / 'checks.txt').write_text('\n'.join(lines) + '\n')
    sys.exit(0 if all(ok is not False for _, ok, _ in results) else 1)


if __name__ == '__main__':
    main()
