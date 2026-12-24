#!/usr/bin/env python3
"""The apps with the server out of reach, on the stand-in: what they show, when, and what they still ask for.

    tests/offline.py mac              the Mac app: every state below, light and dark, into results/offline/mac/
    tests/offline.py iphone ipad      the iPhone and the iPad app, each on its own simulator
    tests/offline.py mac home         only the states whose names contain "home"

First it uses the app online: it reads the library, opens A Study in Scarlet's page (so its description and ratings are kept) and
downloads two movies, an episode and A Study in Scarlet (its audiobook and its ebook), so there is something to remember and to play. Then the server goes out of reach as it does with Tailscale's tunnel up and the server asleep:
the Mac's ssh fails after its 5 second ConnectTimeout (the stand-in's <state>-unreachable file), and the phone's
connection to the front door is taken and never answered (a black hole on its port, which notes each call). Out of
reach, each app shows one Offline screen over its tabs, so the states are that screen, a show's episodes on it,
the reader over it and, on the iPhone and iPad, the mini player (and the iPhone's Settings). Each is photographed 2, 10
and 45 seconds after the app opens, in light, and at 10 seconds in dark. The first of them opens as the online run left
the app, with its tabs until the first ping goes unanswered; the app keeps what the last ping found, so the ones after
open straight on the Offline screen (launch-away-*.png). Opened with the server back after that, the tabs return within
about a second (launch-back-*.png); opened for the first time, the app starts on its tabs (launch-first-*.png).
back-*.png shows the tabs come back by themselves once the server answers. Last, stays-*.png: with a movie's page open,
a short drop leaves the page as it is, and a longer one covers it with the Offline screen and brings it back after.
MEDIA_MANAGER_SHOTS names another folder.

checks.txt, beside the pictures, says what the app asked the server for while it was out of reach (after the first
few seconds, in which the app learns the server is away, only `ping` should reach it), how long a downloaded movie
took to start playing, that a download to the device cut off by the server going away waits and finishes by itself
once the server is back, and, last, on the Mac, that one through the front door (a Mac connected with Connect), cut off
by the front door stopping or by the app quitting, goes on from where it got to (a 206 in the front door's log). On the
Mac, before the server goes, it also says that a list of downloads that can't be read costs no download (642, 643).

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
# name: (screen, preview words; see Sources/Preview.swift). Out of reach the window shows the Offline page (OfflinePage in
# Sources/Offline.swift), whichever tab it opened on.
MAC_SHOTS = {
    'home': ('Home', ''),
    'show': ('Home', 'open:1'),     # The first show's episodes, Slow Horses'.
    'reader': ('Home', 'read:' + FIRST_BOOK),     # A Study in Scarlet's ebook, downloaded with it: a window of its own.
}
# name: preview words (see ios/MediaManager/Preview.swift, and OfflineScreen in ios/MediaManager/Offline.swift)
PHONE_SHOTS = {
    'home': 'tab:home',
    'show': 'tab:home open:1',     # The first show's episodes, Slow Horses'.
    'reader': 'tab:home read:1',     # The first book's ebook, A Study in Scarlet's, downloaded with it.
    'mini-player': 'tab:home play:mini',     # Its audiobook playing, in the bar at the bottom.
}
PHONE_ONLY = {'settings': 'tab:home settings:root'}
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


def difference(one, other):
    """How far apart two pictures of a window are, 0 to 255 on average, each made 48 by 48: a page and itself a little
    later come to 1 or 2, and two pages to 20 and up."""
    def small(path):
        with tempfile.TemporaryDirectory() as folder:
            made = Path(folder) / 'small.bmp'
            subprocess.run(['sips', '-z', '48', '48', '-s', 'format', 'bmp', str(path), '--out', str(made)], capture_output=True, check=True)
            data = made.read_bytes()
        return data[int.from_bytes(data[10:14], 'little'):]     # Its pixels, after the header.
    first, second = small(one), small(other)
    return sum(abs(a - b) for a, b in zip(first, second)) / max(len(first), 1)


def stayed(out, ending):
    """Of the pictures before, in a short drop, in a long one and after it: that the page stayed, went under the Offline
    screen and came back as it was."""
    before, short, away, after = (out / f'stays-{name}{ending}' for name in ('before', 'short-drop', 'away', 'after'))
    apart = [difference(before, other) for other in (short, away, after)]
    detail = 'pictures in ' + ', '.join(path.name for path in (before, short, away, after)) \
        + '; apart by ' + ', '.join(f'{value:.1f}' for value in apart)
    check('A connection that drops for a moment leaves the page on show as it is', apart[0] < 6, detail)
    check('A longer one covers it with the Offline screen, and it is there again once the server answers',
          apart[1] > 12 and apart[2] < 6, detail)


def first_seconds(calls, since, seconds=6):
    return [call for call in calls if since <= call['time'] < since + seconds]


def opened_away(calls, since, where, pictures):
    """Opened away after an offline run: the app keeps what the last ping found, so it starts on the Offline screen and
    sends nothing but `ping` (the tabs would ask for their screens as they open)."""
    actions = sorted({call['action'] for call in first_seconds(calls, since)})
    check(f'Opened away after an offline run, the {where} comes first, with no tabs before it: the app asks only for ping',
          actions == ['ping'], f"first 6 s: {', '.join(actions) or 'nothing'}; {pictures}")


def opened_back(calls, since, pictures, pings=True):
    """Opened with the server answering after an offline run: the first ping is answered at once, and the tabs come and
    read their screens. The phone's front door answers the ping itself, so only the Mac's stand-in notes it."""
    pinged = min((c['time'] for c in calls if c['action'] == 'ping' and c['answered'] and c['time'] >= since), default=None)
    read = min((c['time'] for c in calls if c['action'] != 'ping' and c['answered'] and c['time'] >= since), default=None)
    heard = '' if not pings else f"ping answered {'never' if pinged is None else f'{pinged - since:.1f} s'} after opening, "
    check('Opened with the server back after an offline run, the tabs come within about a second and read their screens',
          (not pings or pinged is not None and pinged - since < 3) and read is not None and read - since < 6,
          f"{heard}the screens read {'never' if read is None else f'{read - since:.1f} s'} after opening; {pictures}")


def opened_first(calls, since, pictures):
    """Opened for the first time, with the server there: the tabs at once, reading their screens as before."""
    read = min((c['time'] for c in calls if c['action'] != 'ping' and c['answered'] and c['time'] >= since), default=None)
    check('Opened for the first time with the server there, the app starts on its tabs as before',
          read is not None and read - since < 6,
          f"screens read {'never' if read is None else f'{read - since:.1f} s'} after opening; {pictures}")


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

    def launch(screen, words, look, first=False):
        environment = {**os.environ, 'MEDIA_MANAGER_SSH': str(STAND_IN), 'MEDIA_MANAGER_FIXTURE': 'busy',
                       'MEDIA_MANAGER_FIXTURE_STATE': str(state), 'MEDIA_MANAGER_SCREEN': screen,
                       'MEDIA_MANAGER_STATE': f'{words} size:1280x800 look:{look}'.strip()}
        # A first launch: as if no ping had ever gone unanswered, whatever this Mac's app keeps.
        unkept = ['-reachAway', 'NO'] if first else []
        return subprocess.Popen([MAC_APP, '-ApplePersistenceIgnoreState', 'YES', *unkept], env=environment,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)

    def opening(screen, words, look, name, first=False):
        """Launches, and photographs the window as soon as it shows and 3 seconds after the launch."""
        since = time.time()
        app = launch(screen, words, look, first)
        window = app.stdout.readline().strip()
        shown = time.time() - since
        subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, out / f'{name}-{look}-first.png'])
        time.sleep(max(since + 3 - time.time(), 0))
        subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, out / f'{name}-{look}-3s.png'])
        return app, since, f'window {shown:.1f} s after opening; pictures in {name}-{look}-first.png and {name}-{look}-3s.png' 

    def quit(app):
        app.kill()
        app.wait()

    try:
        # Online, opened for the first time: the library is read, and the downloads come one after another.
        app, since, pictures = opening('Home', f'download:{MAC_DOWNLOADS}', 'light', 'launch-first', first=True)
        try:
            time.sleep(6)
            opened_first(calls(), since, pictures)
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
        unreadable(kept, index, launch, quit, out)

        away.touch()
        for name, (screen, words) in MAC_SHOTS.items():
            if names and not any(word in name for word in names):
                continue
            for look in ('light', 'dark'):
                since = time.time()
                app = launch(screen, words, look)
                try:
                    window = app.stdout.readline().strip()
                    second = 'read:' in words     # A window of its own, which prints its number.
                    if second:
                        window = app.stdout.readline().strip()
                    for seconds in (TIMES if look == 'light' and not second else (10,)):
                        time.sleep(max(since + seconds - time.time(), 0))
                        path = out / f'{name}-{look}-{seconds}s.png'
                        subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, path])
                        print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path, flush=True)
                finally:
                    quit(app)
                if look == 'light' and name == 'home':
                    check('Out of reach, the Offline page asks the server for', None, asked(calls(), since))

        # Opened again, still away: the Offline page at once.
        for look in ('light', 'dark'):
            app, since, pictures = opening('Home', '', look, 'launch-away')
            try:
                time.sleep(max(since + 7 - time.time(), 0))
            finally:
                quit(app)
            if look == 'light':
                opened_away(calls(), since, 'Offline page', pictures)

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
        # 210: the app opens taking the server to be there, and asks it where the person got to for 3 seconds at most.
        # With the window opening that came to 5 seconds on December 19, and to 8 while it asked for as long as ssh
        # takes to give up.
        start = time.time() - since - 20
        check('A downloaded movie plays out of reach within 7 seconds and stops 20 seconds in', stopped and start < 7,
              f'{start:.0f} s to start, with the window opening')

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

        # The server back, and the app opened after that offline run: the tabs within about a second.
        away.unlink()
        for look in ('light', 'dark'):
            app, since, pictures = opening('Home', '', look, 'launch-back')
            try:
                time.sleep(max(since + 7 - time.time(), 0))
            finally:
                quit(app)
            if look == 'light':
                opened_back(calls(), since, pictures)

        # Cut off part way: a download to this Mac waits, and finishes once the server is back.
        before = len(index())
        saves = folder / 'state-saves.txt'
        asked_before = len(saves.read_text().splitlines()) if saves.exists() else 0
        app = launch('Downloads', 'download:movie:962:0 size:1280x1000', 'light')     # Tall enough for Waiting to Download.
        try:
            window = app.stdout.readline().strip()
            wait(lambda: saves.exists() and len(saves.read_text().splitlines()) > asked_before, 60)
            time.sleep(4)
            away.touch()
            time.sleep(25)     # Two pings, which ssh gives up on after 5 seconds each, with a call's before them.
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
        came_back(calls, launch, quit, away, out)
        stays(calls, launch, quit, away, out)
        removed_with_a_place(kept, index, calls, launch, quit, away)
        through_front_door(folder / 'front-door')
    finally:
        shutil.rmtree(folder, ignore_errors=True)


def came_back(calls, launch, quit, away, out):
    """Out of reach with nothing waiting to download, the Offline page; the server back, the tabs, by themselves."""
    away.touch()
    app = launch('Home', '', 'light')
    try:
        window = app.stdout.readline().strip()
        time.sleep(12)
        subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, out / 'before-back-light.png'])
        since = time.time()
        away.unlink()
        answered = wait(lambda: any(c['answered'] and c['time'] >= since for c in calls()), 40)
        took = min((c['time'] for c in calls() if c['answered'] and c['time'] >= since), default=since) - since
        time.sleep(4)
        subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, out / 'back-light.png'])
    finally:
        quit(app)
    check('The server back, the app asks it again by itself and the tabs return', answered,
          f'answered {took:.0f} s after it was back; pictures in before-back-light.png and back-light.png')


def stays(calls, launch, quit, away, out):
    """The server goes with a movie's page open over Movies. Gone until one ping has failed, the page stays as it is;
    gone for longer, it is under the Offline page, and there again once the server answers."""
    def pinged(since):
        return [c['time'] for c in calls() if c['action'] == 'ping' and c['time'] >= since]

    app = launch('Movies', 'page:movie:68', 'light')
    try:
        window = app.stdout.readline().strip()

        def shot(name):
            subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, out / f'stays-{name}-light.png'])
        time.sleep(10)
        shot('before')
        since = time.time()
        away.touch()
        wait(lambda: pinged(since), 60)
        time.sleep(4)     # ssh's 5 seconds, but for the last one: the ping after this one is answered.
        away.unlink()
        time.sleep(4)
        shot('short-drop')
        away.touch()
        time.sleep(30)     # A read of the downloads within 5 seconds, which ssh gives up on after 5, then two pings.
        shot('away')
        since = time.time()
        away.unlink()
        wait(lambda: any(c['answered'] and c['time'] >= since for c in calls()), 40)
        time.sleep(4)
        shot('after')
    finally:
        quit(app)
    stayed(out, '-light.png')


def removed_with_a_place(kept, index, calls, launch, quit, away):
    """A download watched out of reach and removed there still sends where the person got to, once the server is back
    (failure-modes.md, 651)."""
    def owed():
        try:
            return json.loads((kept / 'owed.json').read_text())
        except (OSError, ValueError):
            return []

    away.touch()
    app = launch('Home', 'play:movie:19 stop:8 forget:movie:19', 'dark')
    try:
        app.stdout.readline()
        app.stdout.readline()
        lines = []
        threading.Thread(target=lambda: lines.extend(line.strip() for line in app.stdout), daemon=True).start()
        wait(lambda: 'forgot' in lines, 60)
        time.sleep(2)
    finally:
        quit(app)
    waiting = next((title for title in owed() if title['id'] == 'movie:19'), None)
    gone = all(title['id'] != 'movie:19' for title in index())
    check('A download watched out of reach, then removed, leaves this Mac and keeps where the person got to',
          gone and waiting is not None and waiting.get('unsent') is not None, f"at {(waiting or {}).get('place', 0):.0f} s")
    since = time.time()
    away.unlink()
    app = launch('Home', '', 'dark')
    try:
        app.stdout.readline()
        id = (waiting or {}).get('kept', {}).get('id')
        sent = wait(lambda: not owed() and any(c['action'] == 'place' and c['answered'] and c['time'] >= since and c.get('id') == id
                                               for c in calls()), 60)
    finally:
        quit(app)
    check('Its place reaches Jellyfin once the server is back, and nothing is left to send', sent,
          f"{len(owed())} still owed")


def unreadable(kept, index, launch, quit, out):
    """The list of downloads can't be read, as one a later build kept can be: it is left as it is, with every download
    and the part of one nothing waits for (failure-modes.md, 642). Once it reads, that part goes, and a download the
    list lost stays (643)."""
    every = index()
    if not every:
        return

    def files():
        return sorted((str(path.relative_to(kept)), path.stat().st_size) for path in kept.rglob('*') if path.is_file())

    def opened(picture=None):
        app = launch('Downloads', '', 'light')
        try:
            window = app.stdout.readline().strip()
            time.sleep(6)
            if picture:
                subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, picture])
        finally:
            quit(app)

    part = kept / 'partial-movie-1-0'
    part.mkdir()
    (part / 'video.mp4').write_bytes(b'part')
    (kept / 'index.json').write_bytes(b'not the list')
    before = files()
    opened(out / 'downloads-unreadable-light.png')
    check('A list of downloads that can’t be read is left as it is, with every download and part of one',
          files() == before and (kept / 'index.json').read_bytes() == b'not the list',
          f'{len(before)} files before, {len(files())} after; picture in downloads-unreadable-light.png')
    (kept / 'index.json').write_text(json.dumps(every[1:]))
    opened()
    lost = kept / every[0]['kept']['id']
    check('Once it reads, a part nothing waits for goes, and a download the list lost stays',
          not part.exists() and lost.is_dir() and len(list(lost.iterdir())) > 0,
          f"{part.name} {'still there' if part.exists() else 'gone'}, {lost.name} {'kept' if lost.is_dir() else 'gone'}")
    (kept / 'index.json').write_text(json.dumps([every[0]] + index()))


def through_front_door(folder):
    """A Mac connected with Connect downloads through the front door, which keeps what it makes: cut off part way, by
    the front door stopping (killed, as a crash would) or the app quitting, a download goes on from where it got to
    (a 206) and comes whole, made once. In a folder of its own, with a stand-in of its own, so nothing an earlier check
    left (a download still waiting, part of one) comes through this front door; and each title is counted by itself."""
    state, home, log, saves = folder / 'state.json', folder / 'door', folder / 'door.log', folder / 'state-saves.txt'
    home.mkdir(parents=True)
    saves.touch()     # The stand-in sends a download slowly once this is there, so each is cut off part way.
    with socket.socket() as spare:
        spare.bind(('127.0.0.1', 0))
        port = spare.getsockname()[1]
    (folder / 'media-manager-pairing.json').write_text(json.dumps(
        {'server': f'http://127.0.0.1:{port}', 'key': 'offline-check', 'id': 'offline-check', 'name': 'Test Mac'}))

    def door():
        environment = {**os.environ, 'MEDIA_MANAGER_FIXTURE': 'busy', 'MEDIA_MANAGER_FIXTURE_STATE': str(state),
                       'MEDIA_MANAGER_HOME': str(home)}
        with log.open('a') as out:
            running = subprocess.Popen([sys.executable, ROOT / 'server/frontdoor.py', '--stand-in', STAND_IN, '--port', str(port)],
                                       env=environment, stdout=subprocess.DEVNULL, stderr=out)

        def answers():
            with socket.socket() as probe:
                return probe.connect_ex(('127.0.0.1', port)) == 0
        wait(answers, 10)
        return running

    def launch(words):
        environment = {**os.environ, 'MEDIA_MANAGER_SSH': '/usr/bin/false', 'MEDIA_MANAGER_FIXTURE': 'busy',
                       'MEDIA_MANAGER_FIXTURE_STATE': str(state), 'MEDIA_MANAGER_SCREEN': 'Downloads',
                       'MEDIA_MANAGER_STATE': f'{words} size:1280x800 look:light'.strip()}
        app = subprocess.Popen([MAC_APP, '-ApplePersistenceIgnoreState', 'YES'], env=environment,
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        app.stdout.readline()
        return app

    def index():
        try:
            return json.loads((folder / 'media-manager-downloaded/index.json').read_text())
        except (OSError, ValueError):
            return []

    def come(id):
        """Bytes of the download on its way: its partial folder's file."""
        part = folder / 'media-manager-downloaded' / f"partial-{id.replace(':', '-')}" / 'video.mp4'
        return part.stat().st_size if part.exists() else 0

    def seconds(path):
        found = subprocess.run(['/opt/homebrew/bin/ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0',
                                str(path)], capture_output=True, text=True).stdout.strip()
        return round(float(found or 0), 1)

    def kept(id):
        title = next((t for t in index() if t['id'] == id), None)
        file = title and folder / 'media-manager-downloaded' / title['kept']['id'] / 'video.mp4'
        return file if file and file.exists() else None

    def made(id):
        """How many times the stand-in was asked to make it."""
        return sum(str(json.loads(line).get('id')) == id.split(':')[1] for line in saves.read_text().splitlines())

    picture = seconds(Path(tempfile.gettempdir()) / 'media-manager-fixture-media/picture.mp4')
    running, app = door(), None
    try:
        for id, how in (('movie:961', 'door'), ('movie:22596', 'app')):
            lines = len(log.read_text().splitlines())
            app = launch(f'download:{id}:0')
            started = wait(lambda: come(id) > 5 << 20, 60)
            if how == 'door':
                running.kill()     # As a crash would: its spooler, in a session of its own, carries on.
                running.wait()
                time.sleep(5)
                running = door()
            else:
                app.kill()
                app.wait()
                time.sleep(3)
                app = launch('')     # Opened again: waiting.json has it.
            # Whole: as long as what the stand-in sends (packing the subtitles into it changes its size, not its length).
            came = wait(lambda: kept(id) and seconds(kept(id)) == picture, 120) and kept(id)
            app.kill()
            app.wait()
            app = None
            after = log.read_text().splitlines()[lines:]
            resumed = [line for line in after if 'GET /save 206' in line]     # Each begins with the time.
            check(f"Through the front door, a download cut off by {'the front door stopping' if how == 'door' else 'the app quitting'} "
                  'goes on from where it got to and comes whole, made once',
                  started and came and bool(resumed) and seconds(came) == picture and made(id) == 1,
                  f"{', '.join(resumed) or 'no 206'}; {seconds(came) if came else 0} of {picture} s; made {made(id)}×")
    finally:
        if app:
            app.kill()
        running.terminate()
        running.wait()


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
    """Another of these tests' simulators already running: another checkout's run, which has the front door's port and
    this app's simulators. Other projects' simulators are theirs."""
    found = phone.simctl('list', 'devices', 'booted')
    return [line.strip() for line in found.splitlines() if '(Booted)' in line and udid not in line and 'Media Manager ' in line]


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
        calls_file = Path(tempfile.gettempdir()) / 'media-manager-phone-screens-calls.txt'

        def calls():
            try:
                return [json.loads(line) for line in calls_file.read_text().splitlines()]
            except (OSError, ValueError):
                return []

        def opening(words, name, look='light'):
            """Launches, and photographs the screen 1.5 and 3 seconds after."""
            since = time.time()
            launch(words)
            for seconds in (1.5, 3):
                time.sleep(max(since + seconds - time.time(), 0))
                shot(out / f'{name}-{look}-{seconds:g}s.png')
            return since, f'pictures in {name}-{look}-1.5s.png and {name}-{look}-3s.png'

        # Opened for the first time since it was installed.
        since, pictures = opening('tab:home download:2', 'launch-first')
        time.sleep(max(since + 7 - time.time(), 0))
        opened_first(calls(), since, pictures)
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
        for name, words in (PHONE_SHOTS if key == 'ipad' else PHONE_SHOTS | PHONE_ONLY).items():
            if names and not any(word in name for word in names):
                continue
            for look in ('light', 'dark'):
                phone.simctl('ui', udid, 'appearance', look)
                since = time.time()
                launch(words)
                for seconds in (TIMES if look == 'light' else (10,)):
                    time.sleep(max(since + seconds - time.time(), 0))
                    shot(out / f'{name}-{look}-{seconds}s.png')
                if look == 'light' and name == 'home':
                    check('Out of reach, the Offline screen asks the server for', None, asked(hole.calls, since))

        # Opened again, still away: the Offline screen at once.
        for look in ('light', 'dark'):
            phone.simctl('ui', udid, 'appearance', look)
            since, pictures = opening('tab:home', 'launch-away', look)
            time.sleep(max(since + 7 - time.time(), 0))
            if look == 'light':
                opened_away(hole.calls, since, 'Offline screen', pictures)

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
        phone.simctl('ui', udid, 'appearance', 'dark')
        time.sleep(2)
        shot(out / 'download-waiting-dark.png')
        phone.simctl('ui', udid, 'appearance', 'light')
        waiting = len(index()['titles']) == before and bool(index()['waiting'])
        hole.close()
        hole = None
        servers = phone.front_door()
        # The server back: the tabs, by themselves, without Try Again.
        since = time.time()

        def answered():
            return [call['time'] for call in calls() if call.get('answered') and call['time'] >= since]
        back = wait(answered, 40)
        took = min(answered(), default=since) - since
        time.sleep(4)
        shot(out / 'back-light.png')
        phone.simctl('ui', udid, 'appearance', 'dark')
        time.sleep(2)
        shot(out / 'back-dark.png')
        phone.simctl('ui', udid, 'appearance', 'light')
        check('The server back, the app asks it again by itself and the tabs return', back,
              f'answered {took:.0f} s after it was back; pictures in back-light.png and back-dark.png')
        came = wait(lambda: len(index()['titles']) > before, 150)
        check('A download cut off by the server waits, then comes whole once it is back', waiting and came,
              'pictures in download-waiting-light.png and download-waiting-dark.png')

        # A movie's page open as the server goes. Gone until one ping has failed, the page stays as it is; gone for
        # longer, it is under the Offline screen, and there again once the server answers.
        def pings():
            return [call for call in hole.calls if call['action'] == 'ping']
        launch('tab:movies open:1')
        time.sleep(10)
        shot(out / 'stays-before-light.png')
        stop(servers)
        hole = BlackHole(phone.PORT)
        wait(pings, 60)     # After the first call that ran out its time, 25 seconds.
        hole.close()     # Which fails that ping. The next goes half a second later, and to a server that is there.
        hole = None
        servers = phone.front_door()
        time.sleep(6)
        shot(out / 'stays-short-drop-light.png')
        stop(servers)
        hole = BlackHole(phone.PORT)
        wait(lambda: len(pings()) > 1, 60)
        time.sleep(7)     # The second ping's 4 seconds.
        shot(out / 'stays-away-light.png')
        hole.close()
        hole = None
        servers = phone.front_door()
        since = time.time()
        wait(answered, 40)
        time.sleep(4)
        shot(out / 'stays-after-light.png')
        stayed(out, '-light.png')

        # Away again until a ping goes unanswered, then the app closed; the server back, and the app opened after that
        # offline run: the tabs within about a second.
        stop(servers)
        hole = BlackHole(phone.PORT)
        since = time.time()
        launch('tab:home')
        wait(lambda: any(call['action'] == 'ping' and call['time'] >= since for call in hole.calls), 30)
        time.sleep(6)     # The ping's 4 seconds. With no answer since launch, the first decides.
        phone.simctl('terminate', udid, phone.BUNDLE, check=False)
        hole.close()
        hole = None
        servers = phone.front_door()
        for look in ('light', 'dark'):
            phone.simctl('ui', udid, 'appearance', look)
            since, pictures = opening('tab:home', 'launch-back', look)
            time.sleep(max(since + 7 - time.time(), 0))
            if look == 'light':
                opened_back(calls(), since, pictures, pings=False)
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
