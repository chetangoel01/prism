#!/usr/bin/env python3
"""Photographs the Apple TV app in each state, on the stand-in for the server, into results/tv-screens/.

    tests/tv-screens.py           every state
    tests/tv-screens.py movie     states whose names contain "movie"
    tests/tv-screens.py remote    only the tap-through with the remote's buttons (tv/Remote)

Run it on a Mac with the tvOS simulator, after tv/build.sh sim. The simulator is "Prism Apple TV", an Apple TV 4K at
1080p, made the first time. As tests/phone-screens.py: the stand-in front door answers on 127.0.0.1:4178 while this runs
and its test pattern streams as HLS from 127.0.0.1:4179; the TV connects to its door for TVs on the home network, HTTPS
on 127.0.0.1:4186, with streams on 4187. The TV starts with no key, for Connect, then asks to connect and is allowed
through the stand-in's own `allow`, as an iPhone would allow it. Nothing real changes. Look at the
pictures: this is the check for how the app looks. They are in the TV's own look, as simctl can't change a TV's.
MEDIA_MANAGER_FIXTURE=new runs the stand-in as a server just set up, with nothing in its library yet ("home").
MEDIA_MANAGER_STAND_IN_MEDIA=books (or =movies, =shows, or two of them, comma-separated) runs it as a server set up for
those kinds of media only: the sidebar then has only their tabs, and one for books alone opens on Audiobooks.
"""
import importlib.util
import os
import plistlib
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / 'tv/build/DerivedData/Build/Products/Debug-appletvsimulator/Prism.app'
OUT = Path(os.environ.get('MEDIA_MANAGER_SHOTS', ROOT / 'results/tv-screens'))
DEVICE = 'com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-4th-generation-1080p'
NAME = 'Prism Apple TV'

# The phone's script runs the stand-in and talks to it; this one uses the same.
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
# Once connected: name -> (preview words, seconds to wait). See tv/PrismTV/StandIns.swift's Preview.
SHOTS = {
    'home': ('tab:home', 8),
    'movies': ('tab:movies', 6),
    'shows': ('tab:shows', 6),
    'search': ('tab:search search:the', 6),
    'settings': ('tab:settings', 5),
    'movie': ('open:movie', 7),
    'show': ('open:show', 8),
    'player-movie': ('play:movie at:60', 14),
    'player-episode': ('play:episode', 16),
    # The stand-in's episodes have an intro from 10 to 40 seconds and credits from 560: Skip Intro, then Next Episode.
    'player-intro': ('play:episode at:12', 16),
    'player-credits': ('play:episode at:562', 16),
    # Discover, requests and the server's downloads.
    'discover': ('tab:discover', 10),
    'discover-title': ('tab:discover open:discover', 10),
    'person': ('tab:discover open:person', 12),
    'chart': ('tab:discover open:chart', 10),
    'explore': ('tab:discover open:explore', 10),
    'downloads': ('tab:downloads', 8),
    # Audiobooks: the shelf, a book's page and Now Playing.
    'books': ('tab:books', 8),
    'book': ('tab:books open:book', 8),
    'now-playing': ('tab:books play:book', 12),
}


def simulator():
    """The simulator kept for these pictures, made the first time, and booted."""
    for line in phone.simctl('list', 'devices', 'available').splitlines():
        if line.strip().startswith(NAME + ' ('):
            udid = line.split('(')[-2].split(')')[0]
            break
    else:
        udid = phone.simctl('create', NAME, DEVICE).strip()
    phone.simctl('shutdown', udid, check=False)
    phone.simctl('boot', udid, check=False)
    phone.simctl('bootstatus', udid, '-b')
    return udid


def launch(udid, bundle, words):
    """Ends the app, then opens it with these words. Launching over a running app, a TV goes to its Home Screen every
    other time, so it ends first."""
    phone.simctl('terminate', udid, bundle, check=False)
    time.sleep(2)
    phone.simctl('launch', udid, bundle, env=dict(os.environ, SIMCTL_CHILD_MEDIA_MANAGER_STATE=words))


def shoot(udid, bundle, path, words, wait):
    launch(udid, bundle, words)
    time.sleep(wait)
    phone.simctl('io', udid, 'screenshot', '--type=png', str(path))
    print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)


def remote(udid, bundle):
    """tv/Remote's UI test, which presses the remote's buttons through Home, the player and Movies; its pictures are
    remote-NN-<step>.png."""
    phone.simctl('terminate', udid, bundle, check=False)
    env = dict(os.environ, TEST_RUNNER_TV_SHOTS=str(OUT), TEST_RUNNER_TV_BUNDLE=bundle)
    done = subprocess.run(['xcodebuild', '-project', ROOT / 'tv/PrismTV.xcodeproj', '-scheme', 'Remote',
                           '-derivedDataPath', ROOT / 'tv/build/Remote', '-destination', f'id={udid}', 'test', '-quiet'],
                          capture_output=True, text=True, env=env)
    if done.returncode:
        print(done.stdout[-3000:], done.stderr[-3000:], sep='\n')
    for path in sorted(OUT.glob('remote-*.png')):
        print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)


def main():
    if not APP.exists():
        sys.exit('Build the app first: tv/build.sh sim')
    wanted = sys.argv[1:]
    bundle = plistlib.loads((APP / 'Info.plist').read_bytes())['CFBundleIdentifier']
    servers = phone.front_door(home_network=True)
    try:
        udid = simulator()
        phone.simctl('uninstall', udid, bundle, check=False)
        phone.simctl('install', udid, str(APP))
        phone.simctl('keychain', udid, 'reset')
        OUT.mkdir(parents=True, exist_ok=True)
        for name, words in UNPAIRED.items():
            if not wanted or any(w in name for w in wanted):
                shoot(udid, bundle, OUT / f'{name}.png', words, 6)
        # Connect, and the request allowed as an iPhone would: Home follows.
        launch(udid, bundle, f'connect:{SERVER} join:1')
        time.sleep(6)
        phone.answer_all('allow')
        time.sleep(8)
        path = OUT / 'allowed.png'
        phone.simctl('io', udid, 'screenshot', '--type=png', str(path))
        print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)
        for name, (words, wait) in SHOTS.items():
            if not wanted or any(w in name for w in wanted):
                shoot(udid, bundle, OUT / f'{name}.png', words, wait)
        if not wanted or 'remote' in wanted:
            remote(udid, bundle)
        phone.simctl('terminate', udid, bundle, check=False)
    finally:
        for server in servers:
            server.terminate()


if __name__ == '__main__':
    main()
