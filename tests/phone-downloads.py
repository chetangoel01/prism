#!/usr/bin/env python3
"""Downloads on the iPhone, end to end, against the stand-in for the server: the ways in tests/failure-modes.md
(263 to 275) marked E2E.

Run it on a Mac with the simulators, after ios/build.sh sim. It writes results/ios-downloads/: checks.txt and the
pictures it took. It uses tests/phone-screens.py's iPhone simulator, removes the app first, and stops it after.
Nothing real changes.

It downloads two movies, closes the app while the second comes and opens it again, stops the front door while a
third comes, plays the first with the server gone and checks where it got to reaches Jellyfin once the server is back.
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
results = []


def check(name, passed, detail=''):
    results.append((name, passed, detail))
    print(('PASS ' if passed else 'FAIL ') + name + (f' ({detail})' if detail else ''), flush=True)


def launch(udid, words):
    env = dict(os.environ, SIMCTL_CHILD_MEDIA_MANAGER_STATE=words)
    simctl('launch', '--terminate-running-process', udid, BUNDLE, env=env)


def picture(udid, name):
    simctl('io', udid, 'screenshot', '--type=png', str(OUT / name))
    screens.shrink(OUT / name)


def folder(udid):
    return Path(simctl('get_app_container', udid, BUNDLE, 'data').strip()) / 'Library/Application Support/Downloaded'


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
    simctl('terminate', udid, BUNDLE, check=False)
    time.sleep(4)
    launch(udid, 'tab:home')
    second = wait(lambda: len(titles(udid)) >= 2 and whole(udid, titles(udid)[1]), 120)
    check('The second, with the app closed part way, comes whole', started and second)
    check('It carried on rather than starting again', saves() == 2, f"{saves()} downloads asked for")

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
    SERVERS[:] = screens.front_door()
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
    stop(SERVERS)
    time.sleep(12)
    waiting = bool(index(udid)['waiting'])
    picture(udid, 'cut-off.png')
    SERVERS[:] = screens.front_door()
    came = wait(lambda: not index(udid)['waiting'] and len(titles(udid)) > before, 90)
    leftovers = [p.name for p in folder(udid).iterdir() if p.name.startswith('arrived-')]
    every = titles(udid)
    check('A download cut off by the server waits for it, then comes whole once it is back', waiting and came,
          'picture in cut-off.png')
    check('A download cut off by the server is never kept part way',
          not leftovers and all(whole(udid, title) for title in every), f"{len(every)} kept")
    launch(udid, 'tab:home section:downloaded')
    time.sleep(6)
    picture(udid, 'home.png')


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
    SERVERS[:] = screens.front_door()
    udid = screens.simulator(screens.DEVICES['iphone'])
    try:
        run(udid)
    except Exception as error:
        check('The check ran to the end', False, f'{type(error).__name__}: {error}'[:200])
    finally:
        simctl('shutdown', udid, check=False)
        stop(SERVERS)
        passed = sum(1 for _, ok, _ in results if ok)
        lines = [('PASS ' if ok else 'FAIL ') + name + (f' ({detail})' if detail else '') for name, ok, detail in results]
        (OUT / 'checks.txt').write_text('\n'.join(lines + [f'{passed} of {len(results)} passed']) + '\n')
        print(f'{passed} of {len(results)} passed')
        sys.exit(0 if results and passed == len(results) else 1)


if __name__ == '__main__':
    main()
