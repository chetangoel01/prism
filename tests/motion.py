#!/usr/bin/env python3
"""Opens a title's page from each grid and goes back, scrolls each screen and switches between screens, on
the stand-in for the server, and measures it.

    tests/motion.py            every screen
    tests/motion.py books      screens whose name contains "books"
    ROUNDS=6 tests/motion.py   more opens and closes of each, for steadier numbers

For each open and close (scroll: each trip down and back up; switch: each move to the other screen) it reports how long the main thread worked in each of its turns while the page
slid (a turn longer than a frame drops that frame: 8.3 ms at 120 Hz, 16.7 ms at 60 Hz), and saves a strip
of pictures taken through the slide into results/motion/. Look at the strips: the numbers do not see a
poster that jumps. The display has to be awake. Saves results/motion.json.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parent.parent
APP = Path(os.environ.get('MEDIA_MANAGER_APP', ROOT / 'build/Prism.app')) / 'Contents/MacOS/MediaManager'
OUT = Path(os.environ.get('MEDIA_MANAGER_SHOTS', ROOT / 'results/motion'))
FFMPEG = '/opt/homebrew/bin/ffmpeg'

# name: (fixture, screen, where to click to open a page: the first poster's top left, clear of the Play circle the click's
# hover shows in its middle, where to click to go back: the back button)
SCREENS = {
    'movies': ('busy', 'Movies', '80,170', '114,26'),
    'shows': ('busy', 'TV Shows', '80,170', '114,26'),
    'books': ('idle', 'Books', '80,220', '114,26'),
    # The narrowest window, 900 points.
    'narrow': ('busy', 'Movies', '80,170', '114,26'),
    # Starts on TV Shows and opens five other screens, which the window keeps, ending on Movies: what they add to
    # opening a page there, against 'movies'.
    'kept': ('busy', 'TV Shows', '80,170', '114,26'),
    # 1,200 points down and back up in 0.8 s, as a quick trackpad flick does.
    'scroll-downloads': ('busy', 'Downloads', 'scroll', 'scroll'),
    'scroll-movies': ('busy', 'Movies', 'scroll', 'scroll'),
    'scroll-books': ('idle', 'Books', 'scroll', 'scroll'),
    'scroll-requests': ('busy', 'Discover', 'scroll', 'scroll'),
    # From the View menu, as a ⌘-number does; a tab sets the same thing. "open" is the move away.
    'switch-movies-books': ('busy', 'Movies', 'go:Books', 'go:Movies'),
    'switch-movies-downloads': ('busy', 'Movies', 'go:Downloads', 'go:Movies'),
    'switch-downloads-requests': ('busy', 'Downloads', 'go:Discover', 'go:Downloads'),
    # A click on a tab in the toolbar, which also moves the tabs' selection.
    'tab-movies-books': ('busy', 'Movies', 'tab:Books', 'tab:Movies'),
    'tab-home-discover': ('busy', 'Home', 'tab:Discover', 'tab:Home'),
}
SIZES = {'narrow': '900x600'}
FIRST = {'kept': ['go:Downloads', 'go:Discover', 'go:Books', 'go:Home', 'go:Movies']}      # Clicks before the timed ones.
WATCH = {'scroll': 1.0, 'switch': 0.8, 'tab': 0.8}      # Seconds after a click that count, where not SLIDE.
ROUNDS = int(os.environ.get('ROUNDS', 3))          # Opens and closes of each.
SLIDE = 0.6         # Seconds after a click that count as its slide.
FRAMES = 14         # Pictures in a strip, 40 ms apart.


def film(window, name, at):
    """Takes pictures through one slide. Each is its own screencapture, started 40 ms after the last."""
    folder = Path(tempfile.mkdtemp())
    time.sleep(max(0, at - time.time() - 0.15))     # screencapture takes about that long to start.
    shots = []
    for index in range(FRAMES):
        shots.append(subprocess.Popen(['/usr/sbin/screencapture', '-x', '-o', '-l', window, folder / f'{index:02}.png']))
        time.sleep(0.04)
    for shot in shots:
        shot.wait()
    subprocess.run([FFMPEG, '-y', '-loglevel', 'error', '-i', folder / '%02d.png', '-vf', f'scale=590:-1,tile={FRAMES // 2}x2',
                    '-frames:v', '1', OUT / f'{name}.png'])


def measure(name):
    fixture, screen, opens, closes = SCREENS[name]
    first = FIRST.get(name, [])
    clicks = ';'.join(first + [opens, closes] * ROUNDS)
    state = f'size:{SIZES.get(name, "1280x800")} look:dark motion:1 click:{clicks}'
    environment = {**os.environ, 'MEDIA_MANAGER_SSH': str(ROOT / 'tests/fixture/stand-in.py'), 'MEDIA_MANAGER_FIXTURE': fixture,
                   'MEDIA_MANAGER_FIXTURE_STATE': str(Path(tempfile.mkdtemp()) / 'state.json'),
                   'MEDIA_MANAGER_SCREEN': screen, 'MEDIA_MANAGER_STATE': state}
    app = subprocess.Popen([APP, '-ApplePersistenceIgnoreState', 'YES'], env=environment, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, text=True)
    try:
        window = app.stdout.readline().strip()
        started = time.time()
        # The second open and close: by then every picture has loaded. Clicks come 3 s in, a second apart.
        films = [threading.Thread(target=film, args=(window, f'{name}-{word}', started + 3 + len(first) + index))
                 for word, index in (('open', 2), ('close', 3))]
        for thread in films:
            thread.start()
        time.sleep(3 + len(first) + 2 * ROUNDS + 1)
        for thread in films:
            thread.join()
    finally:
        app.terminate()
        lines = app.communicate()[0].splitlines()
    for line in lines:
        if line.startswith('tab'):
            print(name, line)      # Where each tab click landed, or that the tab wasn't found.
    clicked = {int(l.split()[1]): float(l.split()[2]) for l in lines if l.startswith('click ')}
    turns = [(float(l.split()[1]), float(l.split()[2]) * 1000) for l in lines if l.startswith('turn ')]
    result = {}
    for index, at in sorted(clicked.items()):
        index -= len(first)
        if index < 2:
            continue       # The first open loads its pictures; it is not what a second click feels like.
        watch = WATCH.get(name.split('-')[0], SLIDE)
        # The turn the click came in counts: it began just before the click did.
        during = [length for began, length in turns if at < began + length / 1000 and began < at + watch]
        kind = result.setdefault('open' if index % 2 == 0 else 'close',
                                 {'worst': 0, 'busy': 0, 'over8': 0, 'over16': 0, 'slides': 0, 'long': []})
        # Each turn over a frame: how many ms after the click it began, and how long it took.
        kind['long'] += [[round((began - at) * 1000), round(length, 1)] for began, length in turns
                         if at < began + length / 1000 and began < at + watch and length > 8.3]
        kind['worst'] = round(max([kind['worst']] + during), 1)
        kind['busy'] += sum(during)
        kind['over8'] += sum(1 for length in during if length > 8.3)
        kind['over16'] += sum(1 for length in during if length > 16.7)
        kind['slides'] += 1
    for kind in result.values():
        kind['busy'] = round(kind['busy'] / kind['slides'])
    return result


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    subprocess.run(['/usr/bin/caffeinate', '-u', '-t', '2'])
    names = [n for n in SCREENS if not sys.argv[1:] or any(word in n for word in sys.argv[1:])]
    results = {name: measure(name) for name in names}
    print(f"{'':26} {'':6} {'worst turn':>11} {'busy per slide':>15} {'turns over 8.3 ms':>18} {'over 16.7 ms':>13}")
    for name, kinds in results.items():
        for kind, r in kinds.items():
            print(f"{name:26} {kind:6} {r['worst']:>8} ms {r['busy']:>12} ms {r['over8']:>18} {r['over16']:>13}")
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/motion.json').write_text(json.dumps(results, indent=1) + '\n')


if __name__ == '__main__':
    main()
