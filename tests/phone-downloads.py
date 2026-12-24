#!/usr/bin/env python3
"""Downloads on the iPhone, end to end, against the stand-in for the server: the ways in tests/failure-modes.md
(263 to 275) marked E2E.

Run it on a Mac with the simulators, after ios/build.sh sim. It writes results/ios-downloads/: checks.txt and the
pictures it took. It uses tests/phone-screens.py's iPhone simulator, removes the app first, and stops it after.
Nothing real changes.

It downloads two movies, closes the app while the second comes and opens it again, stops the front door while a
third comes, plays the first with the server gone and checks where it got to reaches Jellyfin once the server is back.
Then it checks Finder's view of the downloads (the app's Documents folder) and deletes one there, and last that a
list of downloads that can't be read costs no download (642, 643), nor a note that can't be read an arrived one (650).
The front door keeps what it makes (its saves/, in a folder of this check's that outlives its restarts), so a download
cut off goes on from where it got to: its log (frontdoor.log, with the pictures) shows a 206, never a second 200.
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('screens', HERE / 'phone-screens.py')
screens = importlib.util.module_from_spec(spec)
spec.loader.exec_module(screens)
simctl, BUNDLE = screens.simctl, screens.BUNDLE

OUT = screens.ROOT / 'results/ios-downloads'
STATE = Path(tempfile.gettempdir()) / 'media-manager-phone-screens.json'     # The stand-in's, as phone-screens.py sets it.
SAVES = STATE.with_name(STATE.stem + '-saves.txt')     # Each download the stand-in was asked for.
CALLS = STATE.with_name(STATE.stem + '-calls.txt')     # Each call, a line at a time: the state's log can lose one.
PICTURE = Path(tempfile.gettempdir()) / 'media-manager-fixture-media/picture.mp4'
DOOR = Path(tempfile.mkdtemp(prefix='phone-downloads-door-'))     # The front door's state, kept across its restarts.
DOOR_LOG = OUT / 'frontdoor.log'
results = []


def check(name, passed, detail=''):
    results.append((name, passed, detail))
    print(('PASS ' if passed else 'FAIL ') + name + (f' ({detail})' if detail else ''), flush=True)


def front_door():
    with DOOR_LOG.open('a') as log:
        return screens.front_door(DOOR, log)


def door_log():
    """The front door's /save lines so far, without the time each begins with."""
    try:
        return [line[line.index('GET /save'):] for line in DOOR_LOG.read_text().splitlines() if 'GET /save' in line]
    except OSError:
        return []


def launch(udid, words):
    env = dict(os.environ, SIMCTL_CHILD_MEDIA_MANAGER_STATE=words)
    simctl('launch', '--terminate-running-process', udid, BUNDLE, env=env)


def picture(udid, name):
    simctl('io', udid, 'screenshot', '--type=png', str(OUT / name))
    screens.shrink(OUT / name)


def folder(udid):
    return Path(simctl('get_app_container', udid, BUNDLE, 'data').strip()) / 'Library/Application Support/Downloaded'


def documents(udid):
    """The folder Finder shows over a cable."""
    return Path(simctl('get_app_container', udid, BUNDLE, 'data').strip()) / 'Documents'


def shown(udid):
    """Each download's name in Finder: the file in Documents that is its file (a hard link to it), or None."""
    names = {path.stat().st_ino: path.name for path in documents(udid).iterdir() if path.is_file()}
    return {title['id']: names.get((folder(udid) / title['kept']['id'] / 'video.mp4').stat().st_ino) for title in titles(udid)}


def left_out(path):
    """Marked to be left out of the device's backups, iCloud's and a computer's (isExcludedFromBackup), as the extended
    attribute the simulator keeps it in on the Mac's disk."""
    return subprocess.run(['xattr', '-p', 'com.apple.metadata:com_apple_backup_excludeItem', str(path)],
                          capture_output=True).returncode == 0


def index(udid):
    try:
        return json.loads((folder(udid) / 'index.json').read_text())
    except (OSError, ValueError):
        return {'titles': [], 'waiting': []}


def calls(action):
    """Each call of the action the stand-in answered."""
    try:
        lines = [json.loads(line) for line in CALLS.read_text().splitlines()]
    except (OSError, ValueError):
        return []
    return [call for call in lines if call['action'] == action and call['answered']]


def saves():
    try:
        return len(SAVES.read_text().splitlines())
    except OSError:
        return 0


def wait(test, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if test():
            return True
        time.sleep(1)
    return test()


def tracks(path):
    """A file's length in seconds and the kind of each track, as ffprobe reads them."""
    found = subprocess.run(['/opt/homebrew/bin/ffprobe', '-v', 'error', '-show_entries', 'format=duration:stream=codec_type',
                            '-of', 'json', str(path)], capture_output=True, text=True).stdout
    found = json.loads(found or '{}')
    return found.get('format', {}).get('duration'), [stream['codec_type'] for stream in found.get('streams', [])]


def whole(udid, title):
    """The title's file is as large as what the stand-in sends, with its poster and each subtitle beside it. Once the
    subtitles are packed into it (Downloaded's Packer), which changes its size, it is as long, with a track for each."""
    home = folder(udid) / title['kept']['id']
    video = home / 'video.mp4'
    vtts = list(home.glob('*.vtt'))
    if not video.exists():
        return False
    if title.get('packed'):
        length, kinds = tracks(video)
        sent = length == tracks(PICTURE)[0] and kinds.count('subtitle') == len(title['kept']['subtitles'])
    else:
        sent = video.stat().st_size == PICTURE.stat().st_size
    return (sent and (home / 'poster.png').exists() and not title['unfetched']
            and len(vtts) == len(title['kept']['subtitles']) > 0)


def titles(udid):
    return index(udid)['titles']


def run(udid):
    simctl('terminate', udid, BUNDLE, check=False)
    simctl('uninstall', udid, BUNDLE, check=False)
    simctl('install', udid, str(screens.APP))
    simctl('keychain', udid, 'reset')
    launch(udid, f'pair:http://127.0.0.1:{screens.PORT}')
    time.sleep(5)

    # 263: the first downloads while the app is open, and its subtitles and poster follow.
    launch(udid, 'tab:home download:2')
    kept = wait(lambda: titles(udid) and whole(udid, titles(udid)[0]), 90)
    check('The first movie downloads whole, with its poster and subtitles', kept,
          f"{len(titles(udid))} kept, {len(titles(udid)[0]['kept']['subtitles']) if titles(udid) else 0} subtitles")
    asked = json.loads(SAVES.read_text().splitlines()[0]) if saves() else {}
    # HEVC and AV1 are listed only where the hardware decodes them, which a simulator's doesn't. An iPhone 18 Pro's
    # screen is about 2600 pixels long, nearest 1440p's 2560.
    check('It asks for the copy that suits this phone, 1440p, and lists HDR and Dolby Vision as played',
          asked.get('action') == 'download' and asked.get('height') == 1440 and {'hdr10', 'dolbyVision'} <= set(asked.get('plays') or []),
          json.dumps(asked))
    if not titles(udid):
        return

    # 263, 264: the second comes slowly; the app is closed part way and opened again.
    started = wait(lambda: saves() >= 2, 20)
    time.sleep(6)
    lines = len(door_log())
    simctl('terminate', udid, BUNDLE, check=False)
    time.sleep(4)
    launch(udid, 'tab:home')
    second = wait(lambda: len(titles(udid)) >= 2 and whole(udid, titles(udid)[1]), 120)
    check('The second, with the app closed part way, comes whole', started and second)
    after = door_log()[lines:]
    check('It carried on rather than starting again', saves() == 2 and not any(line.startswith('GET /save 200') for line in after),
          f"{saves()} downloads made; asked after: {', '.join(after) or 'nothing'}")

    # 274: a folder left from a download that never finished goes at the next launch.
    stray = folder(udid) / 'arrived-stray'
    stray.mkdir(exist_ok=True)
    launch(udid, 'tab:home')
    check('A half-finished folder is removed at launch', wait(lambda: not stray.exists(), 10))

    # 263, 268: a third comes while the app is closed, and the app opens with the server gone: it is kept and plays at
    # once, without its subtitles and poster, which come once the server answers.
    launch(udid, 'tab:home download:3')
    wait(lambda: saves() >= 3, 30)
    time.sleep(3)
    simctl('terminate', udid, BUNDLE, check=False)
    time.sleep(40)     # The stand-in sends a second download in about 25 seconds.
    stop(SERVERS)
    launch(udid, 'tab:home section:downloaded')
    third = wait(lambda: len(titles(udid)) >= 3, 20)
    check('One that came with the app closed is kept, with the server gone', third,
          f"{len(titles(udid)[2]['unfetched']) if third else 0} subtitles still to come")
    picture(udid, 'offline-home.png')

    # 268, 269, 270: with the server gone, the first plays from its file, with its subtitles drawn, and where it got
    # to is kept on the phone.
    launch(udid, 'tab:home play:kept at:60 subtitles:eng')
    time.sleep(10)
    picture(udid, 'offline-play.png')
    simctl('launch', udid, 'com.apple.Preferences')     # The app goes to the background, as the Home button sends it.
    noted = wait(lambda: titles(udid)[0].get('unsent') is not None and titles(udid)[0]['place'] >= 60, 10)
    check('Played without the server, from its file; where it got to is kept on the phone', noted,
          f"at {titles(udid)[0]['place']:.0f} s, picture in offline-play.png")

    # 270, 273: the server is back: when the app opens, the place goes to Jellyfin, and the third gets its subtitles
    # and poster.
    SERVERS[:] = front_door()
    first = titles(udid)[0]['kept']['id']
    launch(udid, 'tab:home')
    sent = wait(lambda: any(c.get('id') == first and (c.get('position') or 0) >= 60 for c in calls('place'))
                and titles(udid)[0].get('unsent') is None, 20)
    check('Once the server answers, where it got to reaches Jellyfin', sent)
    if third:
        check('And the one kept without it gets its subtitles and poster', wait(lambda: whole(udid, titles(udid)[2]), 30))

    # 265 and 367: the front door stops while a fourth comes. It waits for the server, says so, and comes whole once
    # the server is back; nothing half-downloaded is ever kept.
    asked, before = saves(), len(titles(udid))
    launch(udid, 'tab:home download:4 section:downloaded')
    wait(lambda: saves() > asked, 30)
    time.sleep(5)
    lines = len(door_log())
    stop(SERVERS)
    time.sleep(12)
    waiting = bool(index(udid)['waiting'])
    picture(udid, 'cut-off.png')
    SERVERS[:] = front_door()
    came = wait(lambda: not index(udid)['waiting'] and len(titles(udid)) > before, 90)
    leftovers = [p.name for p in folder(udid).iterdir() if p.name.startswith('arrived-')]
    every = titles(udid)
    after = door_log()[lines:]
    resumed = [line for line in after if line.startswith('GET /save 206')]
    check('A download cut off by the server waits for it, then goes on from where it got to and comes whole once it is back',
          waiting and came and bool(resumed) and not any(line.startswith('GET /save 200') for line in after) and saves() == asked + 1,
          f"asked after: {', '.join(after) or 'nothing'}; made {saves() - asked}×; picture in cut-off.png")
    # Packing a new download's subtitles into its file can finish between reading the index and reading the file: the
    # index is read again with each look, until all are whole. One kept part way never is.
    settled = wait(lambda: all(whole(udid, title) for title in titles(udid)), 30)
    check('A download cut off by the server is never kept part way', not leftovers and settled, f"{len(titles(udid))} kept")
    launch(udid, 'tab:home section:downloaded')
    time.sleep(6)
    picture(udid, 'home.png')

    # Connected to a Mac by cable, Finder shows the downloads under their names (Documents), each the download's own
    # file, packed subtitles and all, and nothing else; one deleted there comes off the phone when the app opens.
    every, names = titles(udid), shown(udid)
    listed = sorted(path.name for path in documents(udid).iterdir())
    check('Each download shows in Finder under its name, as the same file, and nothing else does',
          bool(every) and all(name and name.endswith('.mp4') for name in names.values()) and len(listed) == len(every),
          ', '.join(listed))
    # Left out of iCloud's and a computer's backups: the downloads folder, each download, each of its files (the one
    # Finder shows is the same file), whatever packing wrote.
    kept = [folder(udid)] + [path for title in every for path in [folder(udid) / title['kept']['id'],
                                                                  *(folder(udid) / title['kept']['id']).iterdir()]]
    unmarked = [f'{path.parent.name}/{path.name}' for path in kept + list(documents(udid).iterdir())
                if not path.name.startswith('packing.') and not left_out(path)]     # packing.*: one being written.
    check('Every download, each of its files and each shown in Finder is left out of backups', bool(every) and not unmarked,
          ', '.join(unmarked[:6]))
    if every and names.get(every[0]['id']):
        (documents(udid) / names[every[0]['id']]).unlink()
        launch(udid, 'tab:home section:downloaded')
        gone = wait(lambda: all(title['id'] != every[0]['id'] for title in titles(udid))
                    and not (folder(udid) / every[0]['kept']['id']).exists(), 15)
        check('One deleted in Finder comes off the phone when the app opens',
              gone and len(titles(udid)) == len(every) - 1 and all(shown(udid).values()), ', '.join(sorted(shown(udid).values(), key=str)))

    # 651: with the server gone, a download is played and then removed. It leaves the phone, and where it got to
    # reaches Jellyfin once the server is back.
    stop(SERVERS)
    removing = titles(udid)[0]
    launch(udid, 'tab:home play:kept at:40')
    time.sleep(10)
    simctl('launch', udid, 'com.apple.Preferences')     # To the background, which notes the place.
    wait(lambda: titles(udid)[0].get('unsent') is not None, 10)
    launch(udid, 'tab:home forget:kept')
    owed = lambda: [title for title in index(udid).get('owed') or [] if title['id'] == removing['id']]
    removed = wait(lambda: all(title['id'] != removing['id'] for title in titles(udid)) and bool(owed())
                   and not (folder(udid) / removing['kept']['id']).exists(), 15)
    check('A download played without the server, then removed, leaves the phone and keeps where it got to', removed,
          f"at {owed()[0]['place']:.0f} s" if owed() else 'nothing kept')
    SERVERS[:] = front_door()
    launch(udid, 'tab:home')
    sent = wait(lambda: any(c.get('id') == removing['kept']['id'] and (c.get('position') or 0) >= 40 for c in calls('place'))
                and not index(udid).get('owed'), 20)
    check('Its place reaches Jellyfin once the server answers, and nothing is left to send', sent)

    # 642: the list of downloads can't be read, as one a later build kept can be. It is left as it is, with every
    # download, what never finished, and what Finder shows.
    simctl('terminate', udid, BUNDLE, check=False)
    home, every = folder(udid), titles(udid)

    def files(root):
        return sorted((str(path.relative_to(root)), path.stat().st_size, path.stat().st_ino) for path in root.rglob('*') if path.is_file())

    (home / 'resume-stray').write_bytes(b'part')
    (home / 'arrived-stray').mkdir(exist_ok=True)
    (home / 'index.json').write_bytes(b'not the list')
    before = files(home), files(documents(udid)), sorted(path.name for path in home.iterdir())
    launch(udid, 'tab:downloads')
    time.sleep(8)
    picture(udid, 'unreadable.png')
    simctl('terminate', udid, BUNDLE, check=False)
    after = files(home), files(documents(udid)), sorted(path.name for path in home.iterdir())
    check('A list of downloads that can’t be read is left as it is, with every download and what Finder shows',
          bool(every) and after == before and (home / 'index.json').read_bytes() == b'not the list',
          f'{len(before[0])} files and {len(before[1])} in Finder before, {len(after[0])} and {len(after[1])} after; picture in unreadable.png')
    # 643: once it reads, what never finished goes, and a download the list lost stays. 650: so does one that arrived
    # whole whose note can't be read.
    if every:
        unread = home / 'arrived-unread'
        unread.mkdir(exist_ok=True)
        (unread / 'video.mp4').write_bytes(b'whole')
        (unread / 'arrival.json').write_bytes(b'not the note')
        (home / 'index.json').write_text(json.dumps({'titles': every[1:], 'waiting': [], 'missed': []}))
        launch(udid, 'tab:downloads')
        swept = wait(lambda: not (home / 'resume-stray').exists() and not (home / 'arrived-stray').exists(), 10)
        lost = home / every[0]['kept']['id'] / 'video.mp4'
        check('Once it reads, what never finished goes, and a download the list lost stays', swept and lost.exists(),
              f"strays {'gone' if swept else 'still there'}, {lost.parent.name} {'kept' if lost.exists() else 'gone'}")
        stays = (unread / 'video.mp4').exists() and (unread / 'arrival.json').exists()
        check('One that arrived whole whose note can’t be read stays, with its note', swept and stays
              and (unread / 'arrival.json').read_bytes() == b'not the note', 'kept' if stays else 'gone')


def stop(servers):
    for server in servers:
        server.terminate()
    for server in servers:
        server.wait(10)


SERVERS = []


def main():
    if not screens.APP.exists():
        sys.exit('Build first: ios/build.sh sim')
    # ssh dropping hangs up on this script: exit through the finally block, so no simulator is left booted.
    for one in (signal.SIGHUP, signal.SIGTERM):
        signal.signal(one, lambda *_: sys.exit(1))
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir(parents=True)
    STATE.unlink(missing_ok=True)     # A fresh stand-in: no downloads asked for, nothing watched.
    SAVES.unlink(missing_ok=True)
    CALLS.unlink(missing_ok=True)
    SERVERS[:] = front_door()
    udid = screens.simulator(screens.DEVICES['iphone'])
    try:
        run(udid)
    except Exception as error:
        check('The check ran to the end', False, f'{type(error).__name__}: {error}'[:200])
    finally:
        simctl('shutdown', udid, check=False)
        stop(SERVERS)
        shutil.rmtree(DOOR, ignore_errors=True)
        passed = sum(1 for _, ok, _ in results if ok)
        lines = [('PASS ' if ok else 'FAIL ') + name + (f' ({detail})' if detail else '') for name, ok, detail in results]
        (OUT / 'checks.txt').write_text('\n'.join(lines + [f'{passed} of {len(results)} passed']) + '\n')
        print(f'{passed} of {len(results)} passed')
        sys.exit(0 if results and passed == len(results) else 1)


if __name__ == '__main__':
    main()
