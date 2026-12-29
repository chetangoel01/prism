#!/usr/bin/env python3
"""Photographs the Setup window in each state, from made-up progress events, into results/setup-screens/.

    tests/setup-screens.py          every state, in light and dark
    tests/setup-screens.py b2       states whose name contains "b2"

MEDIA_MANAGER_SETUP_HEIGHT=640 takes them in a window that short, about what a 1024 by 768 screen leaves it with the
menu bar and the Dock, where each page's buttons must still show, Show Details open included.

Each picture replays its events into a temporary state folder, which MEDIA_MANAGER_SETUP_STATE names. In that mode the
app never starts, stops or copies anything: no job, no launchctl, no ~/media-server (see Sources/Setup.swift). The
server is the stand-in, as in tests/screens.py, so B4's pairing code never reaches a real helper. The words the window
reads are in Sources/Preview.swift. The display has to be awake. Look at the pictures: this is the check for the
Setup window.
"""
import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
APP = Path(os.environ.get('MEDIA_MANAGER_APP', ROOT / 'build/Prism.app')) / 'Contents/MacOS/MediaManager'
OUT = Path(os.environ.get('MEDIA_MANAGER_SHOTS', ROOT / 'results/setup-screens'))
DRIVE = '/Volumes/Media Drive/Media'

ANSWERS = {'media': DRIVE, 'name': 'Studio', 'vpn': None}


def e(step, state, detail='', **more):
    return {'step': step, 'state': state, 'detail': detail, **more}


# One click, in setup's order: setup.sh's part, the password step, then setup.py's.
START = [e('run', 'running', mode='app', pid=4242), e('checks', 'done'), e('questions', 'done')]
ROOT_STEP = [e('password', 'done'), e('clt', 'skipped', 'Already installed.'), e('homebrew', 'done', 'Installed.'),
             e('tailscale', 'running', 'Installing Tailscale.'), e('vpn', 'done', 'Installed.'),
             e('python', 'skipped')]
PYTHON = [e('run', 'running', pid=4243, progress=0.2, left=540), e('checks', 'done', progress=0.21),
          e('allow.helper', 'asking', listed='python3.13', pane='Removable Volumes', progress=0.22),
          e('allow.helper', 'done', listed='python3.13', pane='Removable Volumes', progress=0.23)]
SIGNED_IN = [e('tailscale', 'done', 'Signed in. This Mac is studio on your tailnet.', progress=0.28, left=500)]
SERVICES = [e('jellyfin', 'done', 'Movies and Shows libraries, hardware encoding.', progress=0.36),
            e('radarr', 'done', 'Folders and download client set.', progress=0.42),
            e('sonarr', 'done', 'Folders and download client set.', progress=0.48),
            e('prowlarr', 'done', 'Linked to Radarr and Sonarr.', progress=0.54)]
SEERR = e('seerr', 'running', 'Building, about a minute.', progress=0.58, left=360)
REST = [e('seerr', 'done', 'Set up.', progress=0.7), e('audiobookshelf', 'done', 'Set up.', progress=0.74),
        e('shelfmark', 'done', 'Set up.', progress=0.78),
        e('qbittorrent', 'done', 'Set up behind the VPN.', progress=0.82),
        e('bazarr', 'done', 'Set up.', progress=0.86),
        e('frontdoor', 'done', 'Your devices can connect.', progress=0.9)]
ALLOW = [e('allow.jellyfin', 'asking', listed='Jellyfin', pane='Removable Volumes', progress=0.9),
         e('allow.jellyfin', 'done', listed='Jellyfin', pane='Removable Volumes', progress=0.92),
         e('allow.radarr', 'asking', listed='Radarr', pane='Removable Volumes', progress=0.93)]
REFUSED = (f'Radarr can’t use {DRIVE}. In System Settings, open Privacy & Security, then Files & Folders, and turn on '
           'Removable Volumes for Radarr. Then run setup again.')
FAILED = ('Seerr didn’t start. What it said is at the end of ~/Library/Logs/media-server/setup.log. '
          'Run setup again once it’s fixed.')
STOPPED = 'Setup stopped. Run it again to carry on where it left off.'
TODO = [{'id': 'indexer', 'url': 'http://127.0.0.1:9696'}, {'id': 'password', 'new': True}, {'id': 'vpn'},
        {'id': 'autologin'}]
RUNNING = START + ROOT_STEP + PYTHON + SIGNED_IN + SERVICES + [SEERR]
# A server for books alone: what only movies and shows need is skipped, and its rows aren't there.
UNNEEDED = [e(service, 'skipped', 'The kinds of media chosen don’t need it.', unneeded=True)
            for service in ('jellyfin', 'radarr', 'sonarr', 'seerr', 'bazarr')]
BOOKS_ONLY = {**ANSWERS, 'kinds': ['books']}
RUNNING_BOOKS = START + ROOT_STEP + PYTHON + UNNEEDED + SIGNED_IN + [
    e('prowlarr', 'done', 'Set up.', progress=0.5),
    e('audiobookshelf', 'done', 'Set up.', progress=0.6),
    e('shelfmark', 'running', 'Building and setting up Shelfmark, which takes a few minutes.', progress=0.7, left=200)]
# One for movies alone: Radarr's row is its own.
MOVIES_ONLY = {**ANSWERS, 'kinds': ['movies']}
RUNNING_MOVIES = START + ROOT_STEP + PYTHON + [
    e(service, 'skipped', 'The kinds of media chosen don’t need it.', unneeded=True)
    for service in ('sonarr', 'audiobookshelf', 'shelfmark')] + SIGNED_IN + SERVICES[:2] + [
    e('prowlarr', 'done', 'Linked to Radarr.', progress=0.54), SEERR]
# In Terminal: setup.sh's part, then setup.py, which asks for the password itself.
TERMINAL = [e('run', 'running', mode='terminal', pid=5151), e('checks', 'done'),
            e('questions', 'done', 'Media Drive, Studio, a VPN with port forwarding.'), e('clt', 'skipped'),
            e('homebrew', 'skipped'), e('python', 'skipped'), e('run', 'running', pid=5152, progress=0.2, left=540),
            e('allow.helper', 'done', listed='python3.13', pane='Removable Volumes'), e('password', 'done'),
            ] + SIGNED_IN + SERVICES + [SEERR]
LOG = """Setting up a Prism server on this Mac.
Sign in to Tailscale in your browser, with the account your phone will use.
Setup goes on by itself from here.
Setting up Jellyfin.
Setting up Radarr.
Setting up Sonarr.
Setting up Prowlarr.
Setting up Bazarr.
Building and setting up Seerr, which takes a few minutes.

$ /opt/homebrew/opt/node@22/bin/corepack enable --install-directory /Users/admin/media-server/apps/bin pnpm

$ /Users/admin/media-server/apps/bin/pnpm install --frozen-lockfile
Lockfile is up to date, resolution step is skipped
Progress: resolved 1412, reused 0, downloaded 1398, added 1398, done
"""
VPN_GOOD = """[Interface]
# Key for Studio
# Bouncing = 1
# NetShield = 1
# Moderate NAT = off
# NAT-PMP (Port Forwarding) = on
# VPN Accelerator = on
PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
Address = 10.2.0.2/32
DNS = 10.2.0.1

[Peer]
PublicKey = BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
AllowedIPs = 0.0.0.0/0
Endpoint = 192.0.2.10:51820
"""

# name: (words, events, answers, pane, files). "pane" stands in for where the folder is, as Setup.pane would find it.
# Every state is taken in light and dark.
SHOTS = {
    'chooser': ('setup:chooser', [], None, '', {}),
    'b1-this-disk': ('setup:questions', [], {'media': '/Users/admin/Media', 'name': 'Studio', 'vpn': None}, '', {}),
    'b1-other-drive': ('setup:questions', [], ANSWERS, 'Removable Volumes', {}),
    'b1-vpn-good': ('setup:questions', [], {**ANSWERS, 'vpn': '{state}/proton-us.conf'}, 'Removable Volumes',
                    {'proton-us.conf': VPN_GOOD}),
    # The VPN row's Choose… and its panel closing with a file, as fileImporter orders them: the VPN row must show the
    # file, and the media row stay as it was (MACSETUP-01). The real panel is checked by hand: it shows the home folder.
    'b1-vpn-picked': ('setup:questions pick:vpn:{state}/proton-us.conf', [], ANSWERS, 'Removable Volumes',
                      {'proton-us.conf': VPN_GOOD}),
    'b1-vpn-bad': ('setup:questions', [], {**ANSWERS, 'vpn': '{state}/notes.conf'}, 'Removable Volumes',
                   {'notes.conf': 'Proton VPN, account notes\n'}),
    # TVs on this home network said yes to: the toggle comes on from the answers file.
    'b1-tvs': ('setup:questions', [], {**ANSWERS, 'tvs': True}, 'Removable Volumes', {}),
    # Books alone ticked, from the answers file: Movies and TV Shows unticked, Books greyed, as one must stay, and the
    # line under them and the media folder's name only what books need.
    'b1-books-only': ('setup:questions', [], BOOKS_ONLY, 'Removable Volumes', {}),
    'b2-books-only': ('setup:install', RUNNING_BOOKS, BOOKS_ONLY, 'Removable Volumes', {}),
    'b3-books-only': ('setup:install', RUNNING_BOOKS + [
        e('shelfmark', 'done', 'Set up.', progress=0.8), e('qbittorrent', 'done', 'Set up behind the VPN.'),
        e('frontdoor', 'done', 'Your devices can connect.', progress=0.9),
        e('allow.audiobookshelf', 'done', listed='Audiobookshelf', pane='Removable Volumes', progress=0.92),
        e('allow.shelfmark', 'asking', listed='shelfmark', pane='Removable Volumes', progress=0.94)],
        BOOKS_ONLY, 'Removable Volumes', {}),
    'b2-movies-only': ('setup:install', RUNNING_MOVIES, MOVIES_ONLY, 'Removable Volumes', {}),
    'b2-password': ('setup:install', START + [
        e('password', 'asking', 'Prism’s setup needs your Mac’s password once, for Tailscale and the VPN.')], ANSWERS,
        'Removable Volumes', {}),
    # A Mac as it comes: no command line tools or Homebrew, and set to sleep.
    'b2-password-new-mac': ('setup:install', START + [
        e('password', 'asking', 'Prism’s setup needs your Mac’s password once, for Apple’s command line tools, '
          'Homebrew, Tailscale, keeping this Mac awake and the VPN.')], ANSWERS, '', {}),
    # Inside the root step, before setup.sh's python step: Homebrew is done, not waiting on Python, running or stopped.
    'b2-root-step': ('setup:install', START + ROOT_STEP[:4], ANSWERS, 'Removable Volumes', {}),
    'b2-root-step-stopped': ('setup:install', START + ROOT_STEP[:4] + [e('run', 'stopped', STOPPED)], ANSWERS,
                             'Removable Volumes', {}),
    'b2-python': ('setup:install', START + ROOT_STEP[:5] + [e('python', 'running', 'Installing Python.')], ANSWERS,
                  'Removable Volumes', {}),
    'b2-running': ('setup:install', RUNNING, ANSWERS, 'Removable Volumes', {}),
    'b2-details': ('setup:install details:1', RUNNING, ANSWERS, 'Removable Volumes', {'setup.log': LOG}),
    'b2-tailscale-details': ('setup:install details:1', START + ROOT_STEP + PYTHON + [
        e('tailscale', 'asking', 'Sign in to Tailscale in your browser.',
          link='https://login.tailscale.com/a/0123456789ab', progress=0.24, left=560)],
        ANSWERS, 'Removable Volumes', {'setup.log': LOG}),
    'b2-no-vpn': ('setup:install', START + [e('password', 'done'), e('clt', 'skipped'), e('homebrew', 'skipped'),
                                            e('tailscale', 'done'), e('vpn', 'skipped'), e('python', 'skipped')]
                  + PYTHON + SIGNED_IN + SERVICES + [e('qbittorrent', 'skipped', progress=0.6), SEERR],
                  ANSWERS, '', {}),
    'b2-failed': ('setup:install', RUNNING + [e('seerr', 'failed', 'Didn’t start.', error=FAILED, progress=0.58),
                                              e('run', 'failed', error=FAILED)], ANSWERS, 'Removable Volumes', {}),
    'b2-stopped': ('setup:install', RUNNING + [e('run', 'stopped', STOPPED)], ANSWERS, 'Removable Volumes', {}),
    'b2-restarted': ('setup:install going:0', RUNNING, ANSWERS, 'Removable Volumes', {}),
    'b2-tailscale': ('setup:install', START + ROOT_STEP + PYTHON + [
        e('tailscale', 'asking', 'Sign in to Tailscale in your browser.',
          link='https://login.tailscale.com/a/0123456789ab', progress=0.24, left=560)],
        ANSWERS, 'Removable Volumes', {}),
    'b3-asking': ('setup:install', RUNNING + REST + ALLOW, ANSWERS, 'Removable Volumes', {}),
    'b3-refused': ('setup:install', RUNNING + REST + ALLOW + [
        e('allow.radarr', 'failed', listed='Radarr', pane='Removable Volumes', error=REFUSED, progress=0.93),
        e('run', 'failed', error=REFUSED)], ANSWERS, 'Removable Volumes', {}),
    'b4-ready': ('setup:install', RUNNING + REST + ALLOW + [
        e('allow.radarr', 'done', listed='Radarr', pane='Removable Volumes'),
        e('ready', 'done', name='Studio', todo=TODO, progress=1)], ANSWERS, 'Removable Volumes', {}),
    # FileVault on, so no automatic login: its own note in place of that one.
    'b4-ready-filevault': ('setup:install', RUNNING + REST + ALLOW + [
        e('allow.radarr', 'done', listed='Radarr', pane='Removable Volumes'),
        e('ready', 'done', name='Studio', todo=[*TODO[:3], {'id': 'filevault'}], progress=1)], ANSWERS,
        'Removable Volumes', {}),
    # 657: the server doesn't answer for a code, as the stand-in doesn't while this file is beside its state.
    'b4-no-code': ('setup:install', RUNNING + REST + ALLOW + [
        e('allow.radarr', 'done', listed='Radarr', pane='Removable Volumes'),
        e('ready', 'done', name='Studio', todo=TODO, progress=1)], ANSWERS, 'Removable Volumes', {'stand-in-unreachable': ''}),
    'a1': ('setup:commands', [], None, '', {}),
    'a1-no-homebrew': ('setup:commands brew:missing', [], None, '', {}),
    'a2': ('setup:commands', TERMINAL, None, '', {}),
    'a2-closed': ('setup:commands going:0', TERMINAL, None, '', {}),
    'menu': ('menu:open', RUNNING, ANSWERS, 'Removable Volumes', {}),
}


def shoot(name, shot, look):
    words, events, answers, pane, files = shot
    if os.environ.get('MEDIA_MANAGER_SETUP_HEIGHT'):     # After the state's own, which wins.
        words += f' setupheight:{os.environ["MEDIA_MANAGER_SETUP_HEIGHT"]}'
    state = Path(tempfile.mkdtemp())
    words = words.replace('{state}', str(state))
    try:
        now = time.time() - 4 * len(events)
        with open(state / 'setup-progress.jsonl', 'w') as progress:
            for index, event in enumerate(events):
                progress.write(json.dumps({'t': now + 4 * index, **event}) + '\n')
        if answers:
            (state / 'setup-answers.json').write_text(json.dumps(answers).replace('{state}', str(state)))
        (state / 'Media').mkdir()
        for file, text in files.items():
            (state / file).write_text(text)
        environment = {**os.environ, 'MEDIA_MANAGER_SCREEN': 'Home', 'MEDIA_MANAGER_STATE': f'{words} look:{look}',
                       'MEDIA_MANAGER_SETUP_STATE': str(state), 'MEDIA_MANAGER_SETUP_PANE': pane,
                       'MEDIA_MANAGER_SSH': str(ROOT / 'tests/fixture/stand-in.py'), 'MEDIA_MANAGER_FIXTURE': 'idle',
                       'MEDIA_MANAGER_FIXTURE_STATE': str(state / 'stand-in.json'), 'MEDIA_MANAGER_MAC_NAME': 'Studio'}
        app = subprocess.Popen([APP, '-ApplePersistenceIgnoreState', 'YES'], env=environment, stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL)
        try:
            wanted = ('status-frame', 'menu-window') if name == 'menu' else ('setup-window',)
            windows = lines(app, wanted, 15)
            # MEDIA_MANAGER_FRONT=1 brings the app in front first, as tests/screens.py does, so the system's controls
            # draw as in an active window. Needs Accessibility for whatever runs this.
            if os.environ.get('MEDIA_MANAGER_FRONT'):
                subprocess.run(['/usr/bin/osascript', '-e', 'tell application "System Events" to set frontmost of '
                                f'(first process whose unix id is {app.pid}) to true'], capture_output=True)
            # A server that doesn't answer takes the app about ten seconds to be sure of.
            time.sleep(float(os.environ.get('MEDIA_MANAGER_WAIT', 16 if name == 'b4-no-code' else 5)))
            saved = True
            for kind, number in windows.items():
                # The menu bar item is a part of the menu bar, taken by where it is.
                where = ['-R', number] if kind == 'status-frame' else ['-o', '-l', number]
                suffix = '-label' if kind == 'status-frame' else ''
                done = subprocess.run(['/usr/sbin/screencapture', '-x', *where, OUT / f'{name}{suffix}-{look}.png'])
                saved = saved and done.returncode == 0
            saved = saved and len(windows) == len(wanted)
            print(('saved  ' if saved else 'FAILED ') + f'{name}-{look}', flush=True)
            return saved
        finally:
            app.kill()
            app.wait()
    finally:
        shutil.rmtree(state, ignore_errors=True)


def lines(app, wanted, seconds):
    """The window numbers the app prints as "<kind> <number>", for each kind wanted, within that many seconds. Read
    from the pipe itself: a buffered reader would hold lines that select can't see."""
    found, text, deadline = {}, '', time.time() + seconds
    while len(found) < len(wanted) and time.time() < deadline:
        ready, _, _ = select.select([app.stdout], [], [], max(0, deadline - time.time()))
        chunk = os.read(app.stdout.fileno(), 4096).decode() if ready else ''
        if not chunk:
            break
        text += chunk
        for line in text.splitlines():
            kind, _, number = line.strip().partition(' ')
            if kind in wanted and number.replace(',', '').isdigit() and number != '0':
                found[kind] = number
    return found


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    subprocess.run(['/usr/bin/caffeinate', '-u', '-t', '2'])
    chosen = [(n, shot) for n, shot in SHOTS.items() if not sys.argv[1:] or any(word in n for word in sys.argv[1:])]
    sys.exit(0 if all([shoot(name, shot, look) for name, shot in chosen for look in ('light', 'dark')]) else 1)


if __name__ == '__main__':
    main()
