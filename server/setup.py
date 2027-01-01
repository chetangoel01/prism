#!/opt/homebrew/bin/python3
"""Sets up a Prism server on this Mac, or on Linux in Docker (docker_main(), at the end). setup.sh starts it,
from the one line or from a copy of the repository.

It asks what the server is for (movies, TV shows, books) and three more questions, asks for the password once, then
installs and sets up each service those kinds need by itself, and ends with the passwords and the first phone's pairing
code. Everything goes in ~/media-server: apps/ holds the programs, data/
each one's own settings, and state/ the helper's (settings.json, the helper and front door, and setup.json, which lists
what setup installed). Each service is a LaunchAgent, local.media-manager.<service>, so it starts at login. Running it
again installs only what's missing and never touches a service it didn't install. Each program that uses the media is
signed with an identity setup makes on this Mac, so a permission macOS gives it outlasts updates: Radarr, Sonarr,
Prowlarr and qBittorrent themselves, and copies of Homebrew's interpreters for the front door, whose child the helper is,
Audiobookshelf and Bazarr (and Seerr, so it's listed by name). Radarr, Sonarr, Prowlarr and Bazarr don't update
themselves: each run, and a weekly LaunchAgent running `setup.py --update`, moves them to their newest releases within
the version setup pins, and makes the copies again when Homebrew's interpreters change.

Prism's setup window runs it as `setup.py --answers FILE`, through setup.sh, which has already done everything that
needs root (server/as-root.sh): the answers come from FILE, nothing is read from a terminal, and setup never touches the
media folder itself. In both modes, each step goes to setup's progress file as a JSON event (event()), which the app
follows; what setup says stays as it is.
"""
import base64
import functools
import hashlib
import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import secrets
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request

HOME = Path.home()
LINUX = sys.platform == 'linux'     # The Docker install, set up by docker_main(). Everything else is for a Mac.
ROOT = HOME / 'media-server'
APPS, DATA, STATE = ROOT / 'apps', ROOT / 'data', ROOT / 'state'
LOGS = ROOT / 'logs' if LINUX else HOME / 'Library/Logs/media-server'
LOG = LOGS / 'setup.log'
AGENTS = HOME / 'Library/LaunchAgents'
SERVER = Path(__file__).resolve().parent     # This copy of the repository's server/.
BREW = '/opt/homebrew/bin/brew'
TAILSCALE = '/opt/homebrew/bin/tailscale'
TAILSCALE_APP = '/Applications/Tailscale.app/Contents/MacOS/Tailscale'
SETUP = STATE / 'setup.json'
ADDED = STATE / 'setup-added.txt'     # What setup installed outside ROOT, for the uninstall (server/uninstall-root.sh).
# The password's name in Keychain Access, then the one it keeps on a server set up while the app was Media Manager.
KEYCHAIN = ('Prism', 'Media Manager')
DOMAIN = f'gui/{os.getuid()}'
PROGRESS = STATE / 'setup-progress.jsonl'     # setup.sh starts it at each run, and the app follows it.
# Prism's setup window's answers. A LaunchAgent runs setup then, with no terminal, so stdin is nobody's.
ANSWERS = Path(sys.argv[2]) if sys.argv[1:2] == ['--answers'] and len(sys.argv) == 3 else None
APP = ANSWERS is not None
VPN_CONFIG = '/Library/Application Support/Media Manager/vpn/wg.conf'     # The tunnel's own copy, from install-vpn.sh.
QBITTORRENT = 'http://127.0.0.1:8080'
QBITTORRENT_PROFILE = DATA / 'qbittorrent'
QBITTORRENT_INI = QBITTORRENT_PROFILE / 'qBittorrent/config/qBittorrent.ini'
QBT = ('release-5.3.1', 'f3cfbccd42dc07e7aa174b525f6d6dfd2d0595a0')     # qBittorrent's release tag and that tag's commit.
VPN_STATUS = '/Library/Application Support/Media Manager/vpn/status.json'     # Written by install-vpn.sh's daemon.
# wireguard-go makes it for its socket when the VPN's daemon starts the tunnel, which the daemon does only after setting
# qBittorrent's saved bind to nowhere. macOS empties /var/run at each boot.
TUNNEL_STARTED = '/var/run/wireguard'
TV_PORT = 4173     # The front door's door on the home network, for devices without Tailscale (frontdoor.py --lan-port).
SITE_PROXY_PORT = 4175     # vpn-proxy.py's, on 127.0.0.1: Prowlarr's way to a search site through the VPN.
PUBLIC_DOOR = 4176     # The front door's public door, on 127.0.0.1 behind Funnel (frontdoor.py --public-port).
FUNNEL_PORTS = ('8443', '10000')     # The ports Funnel offers besides 443, which serve has for the tailnet.
PORTS = {'jellyfin': 8096, 'radarr': 7878, 'sonarr': 8989, 'prowlarr': 9696, 'seerr': 5055, 'audiobookshelf': 13378,
         'shelfmark': 8084, 'bazarr': 6767, 'front door': 4171}
# What a server can be for, in the order setup asks, by the name its answers and its folder in the media folder have,
# and in words: another kind can come later as one more name. Each kind needs the services in NEEDED, besides what every
# server has: Prowlarr, the front door and, with a VPN, qBittorrent. Movies and shows share Jellyfin, which plays them,
# Seerr, which asks for them, and Bazarr, which finds their subtitles. Books have Audiobookshelf, which plays and lends
# them, and Shelfmark, which finds and gets them.
MEDIA_KINDS = {'movies': 'movies', 'shows': 'TV shows', 'books': 'books'}
NEEDED = {'movies': ('jellyfin', 'radarr', 'seerr', 'bazarr'), 'shows': ('jellyfin', 'sonarr', 'seerr', 'bazarr'),
          'books': ('audiobookshelf', 'shelfmark')}
# Each program a LaunchAgent starts that uses the media, as a copy of its own signed with this Mac's identity (copy()):
# the front door's Python, whose child the helper is, and Audiobookshelf's node. Bazarr's is in its venv (BAZARR_VENV).
# Seerr never uses the media, but runs on a copy too, so macOS's Login Items list it as seerr, not node.
HELPER_PYTHON = APPS / 'runtime/media-manager-helper'
ABS_NODE = APPS / 'runtime/audiobookshelf'
SEERR_NODE = APPS / 'runtime/seerr'


def say(text=''):
    print(text, flush=True)


# Each step's seconds of machine time on a base Mac (8 GB, 4 cores), measured in VMs on macOS 15, 26 and 27 in December
# 2026, for the progress the app shows: about 13 minutes from a Mac without Homebrew, with a VPN. clt, jellyfin (its
# Homebrew installs), qbittorrent and the allow steps vary most: a download, a build, or a person answering macOS.
# python is Homebrew's Python, which setup.sh installs where it's missing.
SECONDS = {'checks': 2, 'questions': 1, 'clt': 150, 'homebrew': 20, 'password': 15, 'tailscale': 15, 'vpn': 25,
           'python': 35, 'jellyfin': 90, 'radarr': 10, 'sonarr': 10, 'prowlarr': 10, 'bazarr': 35, 'seerr': 65,
           'audiobookshelf': 75, 'shelfmark': 90, 'qbittorrent': 215, 'frontdoor': 2,
           **{f'allow.{program}': 2 for program in ('helper', 'jellyfin', 'radarr', 'sonarr', 'qbittorrent',
                                                    'audiobookshelf', 'shelfmark', 'bazarr')}}
current = 'checks'     # The step a failure is about: the last one that started or asked.


def event(step, state, detail='', **more):
    """One line of the progress file, after setup.sh's and as-root.sh's. progress is the share of the steps' seconds
    done, without the steps skipped (all the allow steps when `allow` is), so it never goes down. A run that carries on
    after one that stopped or failed counts the steps that one finished, which setup.json keeps until a run ends done,
    so its bar goes on from there, not from 0. The weekly update writes none: it isn't a run of setup."""
    global current
    if sys.argv[1:] == ['--update']:
        return
    if state in ('running', 'asking'):
        current = step
    seen = [{'step': step, 'state': state}]
    for line in PROGRESS.read_text().splitlines() if PROGRESS.exists() else []:
        try:
            seen.append(json.loads(line))
        except ValueError:
            pass
    carried = set(answers().get('steps done', []))
    skipped = {e.get('step') for e in seen if e.get('state') == 'skipped'}
    done = {e.get('step') for e in seen if e.get('state') == 'done'} | carried
    steps = [s for s in SECONDS if s in done or not (s in skipped or 'allow' in skipped and s.startswith('allow.'))]
    total = sum(SECONDS[s] for s in steps)
    left = total - sum(SECONDS[s] for s in steps if s in done)
    PROGRESS.parent.mkdir(parents=True, exist_ok=True)
    if step == 'run' and state == 'done':
        remember(**{'steps done': []})
    elif not (done & SECONDS.keys()) <= carried:
        remember(**{'steps done': sorted(done & SECONDS.keys())})
    with PROGRESS.open('a') as file:
        file.write(json.dumps({'t': time.time(), 'step': step, 'state': state, 'detail': detail,
                               'progress': round(1 - left / total, 3), 'left': left, **more}) + '\n')


def doing(step, text):
    say(text)
    event(step, 'running', text)


def stop(text, step=None):
    """What went wrong, said, and in the progress file for the step it's about, then for the run. A failure as-root.sh
    already wrote (step '') gets only the run's."""
    say()
    say(text)
    if step != '':
        event(step or current, 'failed', error=text)
    event('run', 'failed', error=text)
    sys.exit(1)


def run(*command, tries=1, **options):
    """A command whose output goes to the log, not the screen. A failure is tried again, up to tries times in all, 15
    seconds apart, as a registry can refuse a pull for a moment; then it stops setup with the end of what it said and
    the log's place."""
    name = Path(command[0]).name
    for attempt in range(tries):
        with LOG.open('a') as log:
            log.write(f'\n$ {" ".join(map(str, command))}\n')
            log.flush()
            start = log.tell()
            done = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, **options)
        if not done.returncode:
            return
        if attempt < tries - 1:
            say(f'{name} failed, so setup tries again in 15 seconds.')
            time.sleep(15)
    with LOG.open('rb') as log:
        log.seek(start)
        said = [line.strip() for line in log.read().decode(errors='replace').splitlines() if line.strip()][-5:]
    stop(f'{name} failed. The end of what it said:\n' + ''.join(f'    {line}\n' for line in said) +
         f'All of it is at the end of {LOG}. Run setup again; if it stops here again, what it said is what to fix.')


def output(*command):
    return subprocess.run(command, capture_output=True, text=True).stdout.strip()


def unpack(url, folder, sha256=None):
    """A release's .tar.gz into folder, its top folder dropped, or its .zip as it is. A pinned release must match its
    SHA-256."""
    archive = folder.with_suffix('.zip' if url.endswith('.zip') else '.tar.gz')
    folder.parent.mkdir(parents=True, exist_ok=True)
    run('/usr/bin/curl', '-fsSL', '--retry', '3', '-o', archive, url)
    if sha256 and hashlib.sha256(archive.read_bytes()).hexdigest() != sha256:
        archive.unlink()
        stop(f'The download from {url} isn’t the release setup expects. Run setup again; if it happens again, the '
             'release may have been replaced, and setup needs updating.')
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir()
    if archive.suffix == '.zip':
        run('/usr/bin/ditto', '-x', '-k', archive, folder)
    else:
        run('/usr/bin/tar', '-xzf', archive, '-C', folder, '--strip-components', '1')
    archive.unlink()


def ask(question, default=''):
    try:
        answer = input(f'{question} ' + (f'[{default}] ' if default else '')).strip()
    except EOFError:
        stop('Setup needs answers from the keyboard. Run it again in Terminal.')
    return answer or default


def answers():
    """Whether setup installed each thing, kept so that running it again only adds what's missing."""
    try:
        return json.loads(SETUP.read_text())
    except (OSError, ValueError):
        return {}


def remember(**found):
    private(SETUP, json.dumps({**answers(), **found}, indent=2).encode())


def private(path, data):
    """A file only this user can read, from its first byte: settings.json and the LaunchAgents hold keys. Written
    beside itself and moved into place, so a run cut off part way leaves the one from before."""
    new = path.with_name(path.name + '.new')
    with os.fdopen(os.open(new, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'wb') as file:
        file.write(data)
    os.replace(new, path)


def answering(port):
    with socket.socket() as probe:
        probe.settimeout(1)
        return probe.connect_ex(('127.0.0.1', port)) == 0


def checks():
    """Before anything is asked: no other program on a port that what every server has wants, and FileVault's notice.
    The ports of what the chosen kinds need are checked once they're known (free()). setup.sh checked the room for
    everything."""
    free(set(PORTS) - ALL_NEEDED)
    if filevault():
        say('FileVault is on, so this Mac can’t log in by itself. After a restart, the services start once someone logs '
            'in.')
        say()


def free(services):
    """No other program on these services' ports, and, with Jellyfin among them, no Jellyfin setup didn't install."""
    mine = answers().get('installed', {})
    for service, port in PORTS.items():
        if service in services and answering(port) and service not in mine:
            stop(f'Another program is using port {port}, which {service.capitalize()} needs. Quit or remove it, then '
                 'run setup again.', 'checks')
    if 'jellyfin' in services and 'jellyfin' not in mine and Path('/Applications/Jellyfin.app').exists():
        stop('Jellyfin is already on this Mac. Setup doesn’t take over a Jellyfin it didn’t install. Remove '
             'Jellyfin.app, then run setup again.', 'checks')


def filevault():
    return 'FileVault is On' in output('fdesetup', 'status')


def chosen_kinds():
    """The kinds of media this server is for, as last answered: all of them on a server set up before setup asked."""
    given = answers().get('kinds')
    chosen = [kind for kind in MEDIA_KINDS if isinstance(given, list) and kind in given]
    return chosen or list(MEDIA_KINDS)


def needed(kinds):
    """The services these kinds need, by their names in PORTS."""
    return {service for kind in kinds for service in NEEDED[kind]}


ALL_NEEDED = needed(MEDIA_KINDS)     # The services some kind brings: the rest every server has.


def in_words(kinds):
    """The kinds in words, as "movies, TV shows and books"."""
    words = [MEDIA_KINDS[kind] for kind in kinds]
    return words[0] if len(words) == 1 else f'{", ".join(words[:-1])} and {words[-1]}'


def ask_kinds(before):
    """Which kinds of media the server is for, one question each, answered as before by Return: at least one."""
    say('What do you want on this server?')
    while True:
        kinds = []
        for kind, words in MEDIA_KINDS.items():
            answer = ask(f'{words[0].upper()}{words[1:]}? [{"Y/n" if kind in before else "y/N"}]').lower()
            if answer in ('y', 'yes') or not answer and kind in before:
                kinds.append(kind)
        if kinds:
            return kinds
        say('Choose at least one.')


def questions():
    """What the server is for, the media folder, the server's name and the VPN's WireGuard config: the only questions
    setup asks. From Prism's setup window, they come from its answers file. A folder macOS asks about is offered back
    before anything is made in it, and a config that isn't one is asked for again."""
    if APP:
        return given_answers()
    event('questions', 'running')
    given = answers()
    kinds = ask_kinds(chosen_kinds())
    remember(kinds=kinds)
    while True:
        media = typed_path(ask(f'Where should your {in_words(kinds)} go?', given.get('media') or str(HOME / 'Media')))
        if LINUX and "'" in str(media):     # It would end the quote it is written in, in .env.
            say(f'Docker can’t be given a folder with an apostrophe in its path, as {media} has. Choose another.')
            continue
        if LINUX or str(media) == given.get('media') or not pane(media):
            break
        say(f'macOS asks before each service can use {media}: once each now, and again after some updates. A folder on '
            'this Mac’s own disk, outside Documents, Desktop and Downloads, is the simplest choice: nothing asks there.')
        if ask('Use it anyway? [Y/n]').lower() not in ('n', 'no'):
            break
    try:
        # Each chosen kind's folder and the downloads'. In Docker, in the layout the helper's Docker branches expect.
        for folder in ([f'media/{kind}' for kind in kinds] + ['torrents'] if LINUX else [*kinds, 'downloads']):
            (media / folder).mkdir(parents=True, exist_ok=True)
    except OSError as error:
        stop(f'Setup couldn’t make folders in {media} ({error.strerror}). Choose a folder you can write to.')
    name = ask('What should your devices call this server?',
               given.get('name') or (socket.gethostname() if LINUX else output('scutil', '--get', 'ComputerName')))
    if 'qbittorrent' in given.get('installed', {}) or tunnel():
        question = 'Where is your VPN’s new WireGuard config file? Press Return to keep the one you gave before.'
    else:
        if LINUX:     # Gluetun, the VPN on Linux, connects to Proton VPN's servers.
            say('Downloads need Proton VPN, with port forwarding. Without it, the server streams and requests but '
                'doesn’t download.')
        else:
            say('Downloads need a VPN with port forwarding, such as Proton VPN. Without one, the server streams and '
                'requests but doesn’t download.')
        question = 'Where is your VPN’s WireGuard config file? Press Return to skip.'
    config = None
    while answer := ask(question):
        config = typed_path(answer)
        if not (problem := not_wireguard(config)):
            break
        say(problem)
        config = None
    if not LINUX:
        before = bool(given.get('tvs'))
        answer = ask('Will TVs, iPhones or iPads on this home network use the server without Tailscale? '
                     f'[{"Y/n" if before else "y/N"}]').lower()
        remember(tvs=before if not answer else answer in ('y', 'yes'))
    event('questions', 'done')
    return media, name, config


def typed_path(answer):
    """A path as typed, or as Terminal types a file or folder dragged into it: its spaces escaped, or all of it quoted."""
    path = Path(os.path.expanduser(answer))
    if not path.exists():
        try:
            words = shlex.split(answer)
        except ValueError:     # An unmatched quote: it's the path as typed.
            words = []
        if len(words) == 1:
            path = Path(os.path.expanduser(words[0]))
    return Path(os.path.abspath(path))


def tunnel():
    """Whether a run before set up the VPN with a config: the tunnel's own copy of it on a Mac, Gluetun's key on
    Linux. A run that carries on after one stopped keeps downloads on, as Return keeps the config."""
    return (ROOT / 'wireguard_private_key' if LINUX else Path(VPN_CONFIG)).exists()


def not_wireguard(config):
    """Why config can't be a WireGuard config, or None."""
    if not config.is_file():
        return f'There’s no file at {config}.'
    if '[Interface]' not in config.read_text(errors='replace'):
        return f'{config} isn’t a WireGuard config: it has no [Interface] section.'
    return None


def wireguard(config):
    if not_wireguard(config):
        stop(f'{config} isn’t a WireGuard config. Download one from your VPN with port forwarding on, then run setup '
             'again.', 'questions')
    return config


def given_answers():
    """Prism's setup window's answers, checked as typed ones are. The app makes the media folders the chosen kinds use,
    so setup never touches the folder, and macOS asks only about the programs that use it. No VPN file keeps the one
    given before, as Return does in Terminal. The app's copy of one goes once the tunnel has its own (main()), so on
    the run after, the file named is gone and the tunnel has it. A Prism from before setup asked what the server is for
    gives no kinds, which keeps the ones given before."""
    try:
        given = json.loads(ANSWERS.read_text())
        media, name, config = Path(given['media']), str(given.get('name') or '').strip(), given.get('vpn')
    except (OSError, ValueError, KeyError, TypeError):
        stop(f'Setup couldn’t read its answers in {ANSWERS}. Set it up again from Prism.', 'questions')
    if isinstance(given.get('tvs'), bool):     # A Prism from before TVs gives none: the front door keeps its own.
        remember(tvs=given['tvs'])
    kinds = given.get('kinds')
    if kinds is not None:
        if not (isinstance(kinds, list) and kinds and all(kind in MEDIA_KINDS for kind in kinds)):
            stop('Setup’s answers don’t say what the server is for. Choose Movies, TV Shows or Books in Prism, then '
                 'set it up again.', 'questions')
        remember(kinds=[kind for kind in MEDIA_KINDS if kind in kinds])
    if not media.is_absolute():
        stop(f'{media} isn’t a folder’s full path. Choose the folder again.', 'questions')
    name = name or output('scutil', '--get', 'ComputerName')
    if config and not Path(config).exists() and Path(VPN_CONFIG).exists():
        return media, name, Path(config)
    return media, name, wireguard(Path(config)) if config else None


NETWORK = ('smbfs', 'nfs', 'afpfs', 'webdav')


def pane(media):
    """The Files & Folders permission macOS asks each program for before it uses media, or None where it asks nothing:
    on this Mac's own disk, outside Documents, Desktop and Downloads. From the path and the mount table, without
    touching the folder; from Prism's setup window, without following its links either, as reading one would."""
    media = Path(os.path.abspath(media) if APP else os.path.realpath(media))
    for name in ('Documents', 'Desktop', 'Downloads'):
        if media == HOME / name or HOME / name in media.parents:
            return f'{name} Folder'
    mounted = [line.split(' on ', 1)[1].rsplit(' (', 1) for line in output('/sbin/mount').splitlines() if ' on ' in line]

    def mount(path):     # The volume a path is on: the longest mount point it's under.
        return max(((at, how) for at, how in mounted if path == Path(at) or Path(at) in path.parents),
                   key=lambda found: len(found[0]), default=('', ''))
    point, kind = mount(media)
    if point == mount(HOME)[0]:
        return None
    return 'Network Volumes' if kind.split(',')[0] in NETWORK else 'Removable Volumes'


# Each program that uses the media: its name, and how System Settings lists it, where that differs.
PROGRAMS = {'helper': ('The helper', HELPER_PYTHON.name), 'jellyfin': ('Jellyfin', 'Jellyfin'),
            'radarr': ('Radarr', 'Radarr'), 'sonarr': ('Sonarr', 'Sonarr'), 'qbittorrent': ('qBittorrent', 'qbittorrent-nox'),
            'audiobookshelf': ('Audiobookshelf', ABS_NODE.name), 'shelfmark': ('Shelfmark', 'shelfmark'),
            'bazarr': ('Bazarr', 'bazarr')}


def media_problem(program, state, media, wait):
    """What to do when a program is refused the media folder, or gets no answer from it within wait."""
    name, listed = PROGRAMS[program]
    where = pane(media)
    if state == 'refused' and where:
        return (f'{name} can’t use {media}. In System Settings, open Privacy & Security, then Files & Folders, and turn on '
                f'{where} for {listed}. Then run setup again.')
    if state == 'refused':
        return f'{name} can’t use {media}. Make sure the folder is yours to read and write, or choose another, then run setup again.'
    if where:
        return (f'{name} got no answer from {media} within {wait}. macOS may be asking on this Mac’s screen whether '
                f'{listed.split(",")[0]} can use it: choose Allow, then run setup again.')
    return (f'{name} got no answer from {media} within {wait}. Run setup again; if it happens again, restart the Mac '
            'first.')


# A file written in the media folder, read back and removed: ok, or why not.
PROBE = '''
import os, sys
path = os.path.join(sys.argv[1], '.media-manager-check')
try:
    with open(path, 'w') as file:
        file.write('ok')
    with open(path) as file:
        result = file.read()
    os.remove(path)
except OSError as error:
    result = error.strerror
print(result)
'''


def once(name, arguments, seconds, environment=None):
    """arguments run once by launchd, as it runs each service, so macOS asks about that program itself, not about
    Terminal, which started setup. What it printed, its one line, or None if it didn't finish within seconds."""
    label, out = f'local.media-manager.{name}', STATE / f'{name}.out'
    path = AGENTS / f'{label}.plist'
    path.parent.mkdir(parents=True, exist_ok=True)
    out.unlink(missing_ok=True)
    path.write_bytes(plistlib.dumps({'Label': label, 'RunAtLoad': True, 'ProgramArguments': [str(a) for a in arguments],
                                     'EnvironmentVariables': {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'LANG': 'en_US.UTF-8',
                                                              **(environment or {})},
                                     'StandardOutPath': str(out), 'StandardErrorPath': str(LOG)}))
    subprocess.run(['launchctl', 'bootout', f'{DOMAIN}/{label}'], capture_output=True)
    subprocess.run(['launchctl', 'bootstrap', DOMAIN, str(path)], capture_output=True)
    found, end = None, time.time() + seconds
    while time.time() < end:
        text = out.read_text() if out.exists() else ''
        if text.endswith('\n'):     # Its line is written in one go.
            found = text.strip()
            break
        time.sleep(1)
    subprocess.run(['launchctl', 'bootout', f'{DOMAIN}/{label}'], capture_output=True)
    path.unlink()
    out.unlink(missing_ok=True)
    return found


def media_check(media):
    """Whether the helper can use the media folder, before any service does, while the person is at the Mac: macOS asks
    each program launchd starts before it uses Documents, Desktop, Downloads or another disk, and holds its reads until
    someone answers. The probe runs on the helper's own Python, made here. Each service is asked about it at the end."""
    helper_python()
    where, listed = pane(media), PROGRAMS['helper'][1]
    if where:
        event('allow.helper', 'asking', f'macOS may ask whether {listed} can use the media folder.', listed=listed,
              pane=where)
    else:     # No program needs a permission: one event stands for them all.
        event('allow', 'skipped', 'The media folder is on this Mac’s own disk, where macOS asks nothing.')
    found = once('media-check', [HELPER_PYTHON, '-I', '-c', PROBE, media], 60)
    if found != 'ok':
        stop(media_problem('helper', 'no answer' if found is None else 'refused', media, 'a minute'),
             'allow.helper' if where else 'allow')
    if where:
        event('allow.helper', 'done', listed=listed, pane=where)


def formulae():
    """Homebrew's formulae, or None where it can't say."""
    listed = subprocess.run([BREW, 'list', '--formula', '-1'], capture_output=True, text=True)
    return None if listed.returncode else set(listed.stdout.split())


def brew(*packages, cask=False):
    """Homebrew's packages that are missing, installed, and in setup-added.txt with the formulae that came with them,
    for the uninstall, which removes only what setup installed: what Homebrew installed, also where it then failed, and
    where it can't list its formulae, then or after, of those asked for, the ones installed."""
    kind = ['--cask'] if cask else []

    def there(name, listed=None):
        return name in listed if listed is not None else not subprocess.run([BREW, 'list', *kind, name],
                                                                            capture_output=True).returncode
    missing = [p for p in packages if not there(p)]
    if missing:
        before = formulae()
        try:
            run(BREW, 'install', '--quiet', *kind, *missing)
        finally:
            after = formulae()
            installed = [name for name in missing if there(name, None if cask else after)]
            added = (after - before if before is not None and after is not None else
                     set() if cask else set(installed))
            with ADDED.open('a') as file:
                file.writelines([f'cask {name}\n' for name in installed if cask]
                                + [f'formula {name}\n' for name in sorted(added)])


def agent(service, arguments, environment=None, folder=None, after=None):
    """A service's LaunchAgent, started, unless it's already running as set up, as it then stays. Mode 600: some carry
    their service's key in their environment. With after, a path, launchd starts it only once that path is there."""
    label = f'local.media-manager.{service}'
    path = AGENTS / f'{label}.plist'
    path.parent.mkdir(parents=True, exist_ok=True)
    log = str(LOGS / f'{service}.log')
    plist = plistlib.dumps({'Label': label, 'ProgramArguments': [str(a) for a in arguments],
                            'EnvironmentVariables': {'PATH': '/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin',
                                                     **(environment or {})},
                            **({'WorkingDirectory': str(folder)} if folder else {}),
                            'RunAtLoad': not after, 'KeepAlive': {'PathState': {after: True}} if after else True,
                            'ThrottleInterval': 10,
                            'StandardOutPath': log, 'StandardErrorPath': log})
    if path.exists() and path.read_bytes() == plist and loaded(service):
        return f'launchd:{label}'
    private(path, plist)
    stop_agent(service)
    for _ in range(10):
        if subprocess.run(['launchctl', 'bootstrap', DOMAIN, str(path)], capture_output=True).returncode == 0:
            return f'launchd:{label}'
        time.sleep(1)
    stop(f'macOS wouldn’t start {service}’s LaunchAgent. Run setup again; if it happens again, restart the Mac first.')


def loaded(service):
    return subprocess.run(['launchctl', 'print', f'{DOMAIN}/local.media-manager.{service}'],
                          capture_output=True).returncode == 0


def stop_agent(service):
    """Before its program is replaced, and before its LaunchAgent changes: once launchd has let it go and its program has
    quit. bootout can return before either, and then the bootstrap that follows fails, or the old program, still
    quitting, is the one that answers ready()."""
    label = f'{DOMAIN}/local.media-manager.{service}'
    pid = re.search(r'^\s*pid = (\d+)$', subprocess.run(['launchctl', 'print', label], capture_output=True,
                                                         text=True).stdout, re.M)
    subprocess.run(['launchctl', 'bootout', label], capture_output=True)
    end = time.time() + 30
    while time.time() < end and (loaded(service) or pid and running(int(pid[1]))):
        time.sleep(1)


def running(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    return True


def api(url, body=None, method=None, headers=None, form=False, opener=None):
    """A service's API, as JSON. Nothing in the reply is printed: some carry keys."""
    data = None
    if body is not None:
        data = urllib.parse.urlencode(body).encode() if form else json.dumps(body).encode()
    request = urllib.request.Request(url, data=data, method=method, headers={
        'Content-Type': 'application/x-www-form-urlencoded' if form else 'application/json', **(headers or {})})
    with (opener or urllib.request.build_opener()).open(request, timeout=120) as reply:
        text = reply.read().decode()
    return json.loads(text) if text.strip()[:1] in ('{', '[') else text


def ready(name, url, seconds=300):
    """Waits for a service to answer, as a new one takes a while to make its database."""
    end = time.time() + seconds
    while time.time() < end:
        try:
            urllib.request.urlopen(url, timeout=5)
            return
        except urllib.error.HTTPError as error:
            if error.code < 500:
                return     # It answers, if only to say no.
            time.sleep(2)     # Still starting.
        except OSError:
            time.sleep(2)
    stop(f'{name} didn’t start within {seconds // 60} minutes. {its_log(name)}')


def its_log(name):
    if LINUX:
        return f'`docker logs {CONTAINERS.get(name.lower().removeprefix("the "), name.lower())}` shows its log.'
    return f'Its log is in {LOGS}.'


def password():
    """The password each service's web page takes, as admin: the one in the login Keychain from last time, or a new
    one, saved there before anything uses it so it's never lost. If the Keychain lost it, the services still have it,
    and Audiobookshelf's login in settings.json holds it, so it goes back. A new or restored one is shown at the end of
    the next run that gets there (finish()). It goes to security on stdin, as a command line can be read by any program
    on the Mac. Linux has no Keychain: it's kept in a file only this user can read."""
    if LINUX and PASSWORD_FILE.exists():
        return PASSWORD_FILE.read_text().strip()
    for name in () if LINUX else KEYCHAIN:
        found = subprocess.run(['security', 'find-generic-password', '-a', 'admin', '-s', name, '-w'], capture_output=True, text=True)
        if found.returncode == 0:
            return found.stdout.strip()
    made = saved_settings().get('audiobookshelf', {}).get('login', {}).get('password')
    while not made or made.startswith('-'):     # security would read it as an option.
        made = secrets.token_urlsafe(15)
    if LINUX:
        private(PASSWORD_FILE, made.encode())
    else:
        saved = subprocess.run(['security', '-i'], input=f'add-generic-password -a admin -s "{KEYCHAIN[0]}" -w "{made}"\n',
                               capture_output=True, text=True)
        if saved.returncode or not in_keychain(KEYCHAIN[0]):
            stop('Setup can’t use your login Keychain, where it keeps the password. Over ssh the Keychain is locked: run '
                 '`security unlock-keychain` first, or run setup in Terminal on this Mac.', 'checks')
    remember(**{'password shown': False})
    return made


def in_keychain(name):
    """Whether the login Keychain has the password under this name."""
    return subprocess.run(['security', 'find-generic-password', '-a', 'admin', '-s', name], capture_output=True).returncode == 0


def tailscale():
    """Tailscale's CLI: Homebrew's, else the app's."""
    return next((path for path in (TAILSCALE, TAILSCALE_APP) if os.access(path, os.X_OK)), None)


def signed_in():
    try:
        return json.loads(output(tailscale(), 'status', '--json')).get('BackendState') == 'Running'
    except (TypeError, ValueError):
        return False


def operator():
    """Whether tailscaled runs with this user as its operator, who can then sign in and serve without root."""
    try:
        prefs = json.loads(output(tailscale(), 'debug', 'prefs'))
        return prefs.get('OperatorUser') == pwd.getpwuid(os.getuid()).pw_name
    except (TypeError, ValueError):
        return False


def sleeps():
    """Whether this Mac sleeps while plugged in, or could start up by itself after a power cut and doesn't, as a Mac
    comes: as-root.sh's power part changes both, as a server asleep can't be reached. setup.sh's sleeps() is the same."""
    ac = found = False
    capable = 'autorestart' in output('pmset', '-g', 'cap').split()
    for line in output('pmset', '-g', 'custom').splitlines():
        if line[:1] not in (' ', '\t'):
            ac = line.startswith('AC Power')
        elif ac and line.split()[:1] == ['sleep'] and line.split()[1:2] != ['0']:
            found = True
        elif ac and capable and line.split()[:2] == ['autorestart', '0']:
            found = True
    return found


def as_root(config):
    """In Terminal, everything that needs the password, together, so it's asked once and nothing later waits on it:
    as-root.sh with the parts this Mac needs. Those are Homebrew's tailscaled as a root service, which starts at boot
    without a login, with this user as its operator, unless Tailscale is signed in or already runs so; keeping the Mac
    awake on power, unless it is; and with a config, the VPN's tunnel. From Prism's setup window, setup.sh runs it
    before setup.py."""
    signed = signed_in()
    needs_tailscale = not (signed or operator())
    needs_power = sleeps()
    if not (needs_tailscale or needs_power or config):
        event('password', 'skipped')
    if signed:     # As setup.sh does from Prism's setup window, in the order the app lists them.
        event('tailscale', 'skipped', 'Tailscale is already signed in.')
    if not config:
        event('vpn', 'skipped')
    if not (needs_tailscale or needs_power or config):
        return
    what = ['Tailscale'] * needs_tailscale + ['keeping this Mac awake'] * needs_power + ['the VPN'] * bool(config)
    sentence = f'Setup needs your Mac’s password once, for {", ".join(what[:-1]) + " and " if what[1:] else ""}{what[-1]}.'
    say(sentence)
    event('password', 'asking', sentence)
    if subprocess.run(['sudo', '-v']).returncode:
        stop('Setup needs your password to go on. Run it again when you have it.')
    # The VPN's arguments follow its part, so it goes last.
    parts = [pwd.getpwuid(os.getuid()).pw_name, PROGRESS, *['tailscale'] * needs_tailscale, *['power'] * needs_power,
             *(['vpn', config, STATE, QBITTORRENT, QBITTORRENT_INI] if config else [])]
    with LOG.open('a') as log:
        log.write(f'\n$ sudo sh as-root.sh {" ".join(map(str, parts))}\n')
        log.flush()
        done = subprocess.run(['sudo', '/bin/sh', SERVER / 'as-root.sh', *parts], stdout=log, stderr=subprocess.STDOUT)
    if done.returncode:     # Its last event says which part failed, and why.
        try:
            failed = json.loads(PROGRESS.read_text().splitlines()[-1])['error']
        except (OSError, ValueError, IndexError, KeyError):
            stop('Setup’s steps as root stopped on something they didn’t expect. What they said is at the end of '
                 f'{LOG}. Run setup again.')
        stop(failed, '')


def sign_in():
    """Tailscale's sign-in, as this user, its link opened in the browser: tailscaled runs as root with them as its
    operator by now. A Mac already signed in skips it, which as_root() or setup.sh said."""
    if signed_in():
        return
    for _ in range(30):     # tailscaled takes a moment to start answering.
        if subprocess.run([tailscale(), 'status', '--json'], capture_output=True).returncode == 0:
            break
        time.sleep(1)
    event('tailscale', 'running', 'Starting Tailscale’s sign-in.')
    up = subprocess.Popen([tailscale(), 'up'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        shown = set()
        for line in up.stdout:
            link = re.search(r'https://login\.tailscale\.com/\S+', line)
            if link and link[0] not in shown:
                shown.add(link[0])
                say(f'Sign in to Tailscale in your browser, with the account your phone will use: {link[0]}')
                event('tailscale', 'asking', 'Sign in to Tailscale in your browser, with the account your phone will '
                      'use.', link=link[0])
                subprocess.run(['open', link[0]])
        failed = up.wait()
    finally:     # Stopped, it doesn't wait on: Stop reaches only setup.py.
        if up.poll() is None:
            up.kill()
    if failed or not signed_in():
        stop('Tailscale isn’t signed in. Run setup again to try once more.')
    event('tailscale', 'done', 'Tailscale is signed in.')


SIGNING = 'media-manager-signing.keychain'     # Setup's own keychain, holding only the signing identity.
SIGNING_NAME = 'Media Manager local signing'
SIGNING_PASSWORD = 'Media Manager signing'     # The keychain's password's name in the login Keychain.


@functools.cache
def identity():
    """A code-signing identity of this Mac's own, made once, and the keychain it's in, unlocked. macOS ties a program's
    permission for an external drive or Documents to the program: for one signed ad hoc, to its exact code, lost at
    each build and update; for one signed with an identity, to its identifier and certificate, kept. Self-signed, in a
    keychain of setup's own whose random password the login Keychain keeps, as codesign waits for a click to use a key
    in the login Keychain, and the weekly update signs with nobody there. Passwords go to security on stdin. Returns
    the identity's SHA-1 for codesign."""
    keychain = HOME / 'Library/Keychains' / f'{SIGNING}-db'
    found = subprocess.run(['security', 'find-generic-password', '-a', 'admin', '-s', SIGNING_PASSWORD, '-w'],
                           capture_output=True, text=True)
    secret = found.stdout.strip()
    if not (keychain.exists() and found.returncode == 0):
        secret, transport = secrets.token_hex(16), secrets.token_hex(16)
        made = Path(subprocess.run(['/usr/bin/mktemp', '-d'], capture_output=True, text=True).stdout.strip())
        try:
            run('/usr/bin/openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '3650',
                '-subj', f'/CN={SIGNING_NAME}', '-keyout', made / 'key.pem', '-out', made / 'cert.pem',
                '-addext', 'keyUsage=critical,digitalSignature', '-addext', 'extendedKeyUsage=critical,codeSigning')
            run('/usr/bin/openssl', 'pkcs12', '-export', '-inkey', made / 'key.pem', '-in', made / 'cert.pem',
                '-out', made / 'identity.p12', '-passout', 'env:TRANSPORT', env={**os.environ, 'TRANSPORT': transport})
            subprocess.run(['security', 'delete-keychain', SIGNING], capture_output=True)
            security(f'create-keychain -p {secret} {SIGNING}', f'set-keychain-settings {SIGNING}',
                     f'unlock-keychain -p {secret} {SIGNING}',
                     f'import {made / "identity.p12"} -k {SIGNING} -P {transport} -T /usr/bin/codesign',
                     f'set-key-partition-list -S apple-tool:,apple: -s -k {secret} {SIGNING}',
                     f'add-generic-password -U -a admin -s "{SIGNING_PASSWORD}" -w {secret}')
        finally:
            shutil.rmtree(made)
    else:
        security(f'unlock-keychain -p {secret} {SIGNING}')
    # codesign finds an identity only in a keychain on the user's search list.
    listed = [line.strip().strip('"') for line in output('security', 'list-keychains', '-d', 'user').splitlines()]
    if str(keychain) not in listed:
        run('security', 'list-keychains', '-d', 'user', '-s', keychain, *listed)
    found = re.search(rf'\b([0-9A-F]{{40}}) "{SIGNING_NAME}"', output('security', 'find-identity', '-p', 'codesigning',
                                                                       keychain))
    if not found:
        stop('Setup couldn’t make its signing identity. What macOS said is at the end of '
             f'{LOG}. Run setup again.')
    return found.group(1)


def security(*commands):
    """security commands with passwords in them, on its stdin, as a command line can be read by any program on the Mac."""
    done = subprocess.run(['security', '-i'], input=''.join(f'{command}\n' for command in commands),
                          capture_output=True, text=True)
    if done.returncode or 'error' in done.stderr.lower():
        with LOG.open('a') as log:
            log.write(f'\n$ security -i ({len(commands)} commands)\n{done.stderr}')
        stop(f'Setup couldn’t use its signing keychain. What macOS said is at the end of {LOG}. Run setup again.')


def codesign(path, identifier=None):
    """One program or library, with this Mac's identity; a program macOS asks about gets its identifier."""
    run('/usr/bin/codesign', '-f', '--keychain', HOME / 'Library/Keychains' / f'{SIGNING}-db', '-s', identity(),
        *(['--identifier', identifier] if identifier else []), path)


def sign(program):
    """Every program and library in program's folder, with this Mac's identity: program as local.media-manager.<its
    name>, so a permission macOS gave it outlasts its next build or update. The rest need only a signature that loads:
    Sonarr ships with none."""
    for path in sorted(program.parent.rglob('*')):
        if path.is_file() and not path.is_symlink():
            with path.open('rb') as file:
                magic = file.read(4)
            if magic in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe'):     # Mach-O, 64-bit or universal.
                codesign(path, f'local.media-manager.{program.name.lower()}' if path == program else None)


def copy(source, path, name, fix):
    """A copy of one of Homebrew's interpreters at path, made to load from Homebrew's lasting folders (fix) and signed
    as local.media-manager.<name>, so macOS asks about it, and a permission it gives outlasts Homebrew's upgrades. Made
    again when Homebrew's changes, as an upgrade can remove a library the old one used. Returns whether it changed, so
    its service is started again."""
    digest = hashlib.sha256(source.read_bytes()).hexdigest()
    copies = answers().get('copies', {})
    if copies.get(name) == digest and path.exists() and signed(path):
        return False
    path.parent.mkdir(parents=True, exist_ok=True)
    made = path.with_name(path.name + '.new')
    shutil.copy(source, made)
    made.chmod(0o755)     # Homebrew's are read-only.
    fix(made)
    codesign(made, f'local.media-manager.{name}')
    made.rename(path)     # In one step, as its service may be running the old one.
    remember(copies={**copies, name: digest})
    return True


def python_copy(formula, path, name):
    """Python's interpreter itself, from the framework of Homebrew's formula: its bin/python3 is only a launcher, which
    starts Homebrew's own Python.app, and both load the framework from a folder named for the version, which an upgrade
    removes. The copy loads it from Homebrew's opt folder, which follows upgrades."""
    framework = Path(output('/opt/homebrew/bin/brew', '--prefix', formula)) / 'Frameworks/Python.framework/Versions' \
        / formula.split('@')[-1]
    interpreter = framework / 'Resources/Python.app/Contents/MacOS/Python'
    linked = [line.split()[0] for line in output('/usr/bin/otool', '-L', interpreter).splitlines()[1:]
              if 'Python.framework' in line][0]
    return copy(interpreter.resolve(), path, name,
                lambda made: run('/usr/bin/install_name_tool', '-change', linked, framework / 'Python', made))


def node_copy(path, name):
    """node@22, which finds its libnode beside it: the copy finds it in Homebrew's opt folder."""
    def fix(made):
        for found in re.findall(r'path (\S+) \(offset', output('/usr/bin/otool', '-l', made)):
            run('/usr/bin/install_name_tool', '-delete_rpath', found, made)
        run('/usr/bin/install_name_tool', '-add_rpath', f'{Path(NODE).parent}/lib', made)
    return copy(Path(NODE, 'node').resolve(), path, name, fix)


def helper_python():
    """The front door's Python, which the helper runs on as its child: a copy of the Homebrew Python setup runs on."""
    return python_copy(f'python@{sys.version_info[0]}.{sys.version_info[1]}', HELPER_PYTHON, 'helper')


def restart(service):
    """A service on its program's new copy: started again, or started if it was stopped for the change."""
    label = f'local.media-manager.{service}'
    if subprocess.run(['launchctl', 'kickstart', '-k', f'{DOMAIN}/{label}'], capture_output=True).returncode:
        subprocess.run(['launchctl', 'bootstrap', DOMAIN, str(AGENTS / f'{label}.plist')], capture_output=True)


def signed(path):
    """Whether this Mac's identity signed path: a program setup installed before it signed, or before a new identity,
    is signed again."""
    shown = subprocess.run(['/usr/bin/codesign', '-dvv', str(path)], capture_output=True, text=True).stderr
    return f'Authority={SIGNING_NAME}' in shown


# Each one's macOS release when setup was last updated, pinned by its SHA-256. Their own updaters are off: setup and the
# weekly update (update()) move each to its newest release within that major; a new major comes when setup is updated.
SERVARR = {
    'radarr': ('Radarr', 7878, 'v3', 'https://github.com/Radarr/Radarr/releases/download/v7.0.3.10918/'
               'Radarr.master.7.0.3.10918.osx-core-arm64.tar.gz',
               'e77f93c2e29a94703c727dca3c1dd98bb26c5f53ba5737d3f89100f96ea08fac'),
    'sonarr': ('Sonarr', 8989, 'v3', 'https://github.com/Sonarr/Sonarr/releases/download/v4.0.20.3014/'
               'Sonarr.main.4.0.20.3014.osx-arm64.tar.gz',
               '68116c7e4dc2acaa57878d2dae3db8eede42479fa0796af276bab0738b310eea'),
    'prowlarr': ('Prowlarr', 9696, 'v1', 'https://github.com/Prowlarr/Prowlarr/releases/download/v3.1.0.5799/'
                 'Prowlarr.master.3.1.0.5799.osx-core-arm64.tar.gz',
                 'f1eadaafe636fc04a8d95ecb1efc2a26ecef06e39efd87862f3f1d99b8c353b3'),
}


def servarr(app, key, password):
    """Radarr, Sonarr or Prowlarr: its release, signed with this Mac's identity, its LaunchAgent with the key in its
    environment, listening on this Mac only and with its own updater off, its web page open on this Mac without the
    login it asks for, and its newest release within the pinned major. Its root folder comes at the end (touches())."""
    binary, port, version, url, sha256 = SERVARR[app]
    pinned = re.search(r'/v([\d.]+)/', url).group(1)
    have = answers().get('installed', {}).get(app)
    if not have or have.split('.')[0] != pinned.split('.')[0]:     # Not installed, or setup now pins another major.
        stop_agent(app)
        unpack(url, APPS / app, sha256)
        remember(installed={**answers().get('installed', {}), app: pinned})
    if not signed(APPS / app / binary):
        stop_agent(app)
        sign(APPS / app / binary)
    service = agent(app, [APPS / app / binary, '-nobrowser', f'-data={DATA / app}'],
                    {f'{app.upper()}__AUTH__APIKEY': key, f'{app.upper()}__SERVER__BINDADDRESS': '127.0.0.1',
                     f'{app.upper()}__UPDATE__MECHANISM': 'External'})
    found = servarr_login(app, key, password)
    update(app, key)
    return service, found


def servarr_login(app, key, password):
    """Radarr's, Sonarr's or Prowlarr's web page open on this computer without the login it asks for elsewhere, the one
    password. Either install."""
    binary, port, version = SERVARR[app][:3]
    base, headers = f'http://127.0.0.1:{port}/api/{version}', {'X-Api-Key': key}
    ready(binary, f'{base}/system/status')
    host = api(f'{base}/config/host', headers=headers)
    if host.get('authenticationMethod') != 'forms':
        # No login on this computer, so it answers only to its own names: a web page can't reach it under a name of
        # its own that points here.
        api(f'{base}/config/host/{host["id"]}', {**host, 'authenticationMethod': 'forms', 'username': 'admin',
                                                 'authenticationRequired': 'disabledForLocalAddresses',
                                                 'allowedHosts': 'localhost,127.0.0.1',
                                                 'password': password, 'passwordConfirmation': password},
            method='PUT', headers=headers)
    return {'url': f'http://127.0.0.1:{port}', 'key': key}


def update(app, key):
    """Its newest release within the major installed, from the app's own list of its releases, when that's newer than the
    one installed: downloaded, checked against the list's SHA-256 and signed while the old one runs, then put in its
    place and started. The list comes from Servarr's update service, the one its own updater would use."""
    binary, port, version = SERVARR[app][:3]
    have = answers()['installed'][app]
    numbers = lambda release: tuple(int(n) for n in release.split('.'))
    try:
        listed = api(f'http://127.0.0.1:{port}/api/{version}/update', headers={'X-Api-Key': key})
    except urllib.error.HTTPError as error:     # 500: the app couldn't reach Servarr's update service.
        if error.code < 500:
            raise
        return     # The weekly run tries again.
    newer = [release for release in listed
             if release['version'].split('.')[0] == have.split('.')[0] and numbers(release['version']) > numbers(have)]
    if not newer:
        return
    newest = max(newer, key=lambda release: numbers(release['version']))
    unpack(newest['url'], APPS / f'{app}.new', newest['hash'].lower())
    sign(APPS / f'{app}.new' / binary)
    stop_agent(app)
    shutil.rmtree(APPS / app)
    (APPS / f'{app}.new').rename(APPS / app)
    remember(installed={**answers().get('installed', {}), app: newest['version']})
    subprocess.run(['launchctl', 'bootstrap', DOMAIN, str(AGENTS / f'local.media-manager.{app}.plist')], capture_output=True)
    ready(binary, f'http://127.0.0.1:{port}/api/{version}/system/status')


UPDATE = 'local.media-manager.update'


def site_proxy():
    """The VPN's proxy for search sites, vpn-proxy.py, on Apple's Python as the person: Prowlarr sends a site there when
    the site is set to use the VPN, and it sends it on only through the tunnel. Started again when its file changes.
    None, with a line saying so, when another program has its port: the server works without it."""
    script, new = STATE / 'vpn-proxy.py', (SERVER / 'vpn-proxy.py').read_bytes()
    if answering(SITE_PROXY_PORT) and not loaded('vpn-proxy'):
        say(f'Another program is using port {SITE_PROXY_PORT}, so Prowlarr can’t reach blocked sites through the VPN. '
            'Quit or remove it, then run setup again to add that.')
        return None
    if not script.exists() or script.read_bytes() != new:
        stop_agent('vpn-proxy')
        script.write_bytes(new)
    return agent('vpn-proxy', ['/usr/bin/python3', '-I', script, VPN_STATUS, SITE_PROXY_PORT])


def weekly_update():
    """A LaunchAgent that runs this file's copy in state/ with --update each Sunday at 4:00: Radarr, Sonarr and Prowlarr
    to their newest releases within their majors, Bazarr within its minor, and the interpreters' copies made again
    where Homebrew's changed. It asks nothing and needs no password."""
    shutil.copy(Path(__file__), STATE / 'setup.py')
    path = AGENTS / f'{UPDATE}.plist'
    log = str(LOGS / 'update.log')
    plist = plistlib.dumps({'Label': UPDATE, 'ProgramArguments': ['/opt/homebrew/bin/python3', '-I',
                                                                  str(STATE / 'setup.py'), '--update'],
                            'StartCalendarInterval': {'Weekday': 0, 'Hour': 4, 'Minute': 0},
                            'StandardOutPath': log, 'StandardErrorPath': log})
    if path.exists() and path.read_bytes() == plist and loaded('update'):
        return
    private(path, plist)
    stop_agent('update')
    subprocess.run(['launchctl', 'bootstrap', DOMAIN, str(path)], capture_output=True)


def update_all():
    """setup.py --update, the weekly run: each app setup installed whose service is running, and each copy of an
    interpreter whose Homebrew original changed, its service started again on the new copy."""
    settings, installed = saved_settings(), answers().get('installed', {})
    for app in SERVARR:
        if app in installed and loaded(app):
            update(app, settings[app]['key'])
    if installed.get('front door') and helper_python():
        restart('frontdoor')
    if 'audiobookshelf' in installed and node_copy(ABS_NODE, 'audiobookshelf'):
        restart('audiobookshelf')
    if 'seerr' in installed and node_copy(SEERR_NODE, 'seerr'):
        restart('seerr')
    if 'bazarr' in installed and loaded('bazarr'):
        if bazarr_venv():
            restart('bazarr')
        update_bazarr()


def prowlarr_apps(key, keys):
    """Radarr and Sonarr in Prowlarr, those in keys, so an indexer added there reaches each. One linked before whose
    kind the server isn't for now is switched off there, as it's stopped, and on again once its kind is back."""
    base, headers = 'http://127.0.0.1:9696/api/v1', {'X-Api-Key': key}
    have = {app['implementation']: app for app in api(f'{base}/applications', headers=headers)}
    for app in ('radarr', 'sonarr'):
        link = have.get(SERVARR[app][0])
        if link and (link.get('syncLevel') == 'disabled') == (app in keys):
            api(f"{base}/applications/{link['id']}?forceSave=true",
                {**link, 'syncLevel': 'fullSync' if app in keys else 'disabled'}, method='PUT', headers=headers)
    for app, app_key in keys.items():
        name = SERVARR[app][0]
        if name in have:
            continue
        template = next(t for t in api(f'{base}/applications/schema', headers=headers) if t['implementation'] == name)
        given = {'prowlarrUrl': 'http://127.0.0.1:9696', 'baseUrl': f'http://127.0.0.1:{SERVARR[app][1]}', 'apiKey': app_key}
        for field in template['fields']:
            field['value'] = given.get(field['name'], field.get('value'))
        api(f'{base}/applications', {**template, 'name': name, 'syncLevel': 'fullSync'}, headers=headers)


JELLYFIN_APP = Path('/Applications/Jellyfin.app/Contents')
JELLYFIN = 'http://127.0.0.1:8096'
# Jellyfin wants each sign-in to name its program and device.
CLIENT = 'MediaBrowser Client="Media Manager setup", Device="Mac", DeviceId="media-manager-setup", Version="1"'
# VideoToolbox, the Mac's own encoder and decoder, for streams and smaller copies, with HDR mapped for other screens on
# it too.
LIBRARIES = (('Movies', 'movies', 'movies'), ('Shows', 'tvshows', 'shows'))     # Jellyfin's, and their folders.
VIDEOTOOLBOX = {'HardwareAccelerationType': 'videotoolbox', 'EnableHardwareEncoding': True, 'AllowHevcEncoding': True,
                'HardwareDecodingCodecs': ['h264', 'hevc'], 'EnableDecodingColorDepth10Hevc': True,
                'EnableDecodingColorDepth10Vp9': True, 'PreferSystemNativeHwDecoder': True, 'EnableTonemapping': True,
                'EnableVideoToolboxTonemapping': True, 'TonemappingAlgorithm': 'bt2390'}


def jellyfin_info():
    """Jellyfin's public info, once the server itself answers. For its first seconds a loading page of its own holds
    the port, and then for a moment nothing does."""
    end = time.time() + 300
    while time.time() < end:
        try:
            info = api(f'{JELLYFIN}/System/Info/Public')
            if isinstance(info, dict) and 'Version' in info:
                return info
        except (OSError, ValueError):
            pass
        time.sleep(2)
    stop(f'Jellyfin didn’t start within 5 minutes. {its_log("Jellyfin")}')


def opened(app, name):
    """An app Homebrew installed, ready to start from a LaunchAgent. Homebrew marks an app as downloaded, and macOS then
    holds its first start at an "Are you sure you want to open it?" prompt, which nobody sees when a LaunchAgent starts
    it: on a new Mac Jellyfin sat at that prompt and never answered. The person asked setup for the app, so setup
    answers for them, but only for an app Gatekeeper accepts, as it would before showing that prompt."""
    marked = subprocess.run(['find', app, '-xattrname', 'com.apple.quarantine', '-print', '-quit'],
                            capture_output=True, text=True).stdout.strip()
    if not marked:
        return
    with LOG.open('a') as log:
        log.write(f'\n$ spctl --assess --verbose --type execute {app}\n')
        log.flush()
        assessed = subprocess.run(['spctl', '--assess', '--verbose', '--type', 'execute', app], stdout=log,
                                  stderr=subprocess.STDOUT)
    # Or the person opened it and said yes themselves, which marks the app's own copy of the mark (0x40).
    mark = output('xattr', '-p', 'com.apple.quarantine', app).split(';')[0]
    approved = re.fullmatch(r'[0-9a-fA-F]{1,4}', mark) and int(mark, 16) & 0x40
    if assessed.returncode and not approved:
        stop(f'macOS doesn’t accept the {name} app Homebrew installed, so setup didn’t start it. Open {name} in '
             'Applications once; if macOS won’t, choose Open Anyway in System Settings, Privacy & Security. Then run '
             'setup again.')
    run('xattr', '-dr', 'com.apple.quarantine', app)


def jellyfin(password, key, kinds):
    """Jellyfin from Homebrew's app, its first-run wizard and admin, the Movies and Shows libraries of the kinds chosen
    (their folders come at the end, in touches()), Media Manager's key, VideoToolbox and Quick Connect."""
    brew('jellyfin', cask=True)
    opened(JELLYFIN_APP.parent, 'Jellyfin')
    version = plistlib.loads((JELLYFIN_APP / 'Info.plist').read_bytes())['CFBundleShortVersionString']
    remember(installed={**answers().get('installed', {}), 'jellyfin': version})
    folder = DATA / 'jellyfin'
    # The server inside the app, not the app, which is a menu bar item someone has to open after each login.
    agent('jellyfin', [JELLYFIN_APP / 'MacOS/jellyfin', *(f'--{name}dir={folder / name}' for name in ('data', 'cache',
                                                                                                      'config', 'log')),
                       f'--webdir={JELLYFIN_APP}/Resources/jellyfin-web', f'--ffmpeg={JELLYFIN_APP}/MacOS/ffmpeg'])
    key = jellyfin_setup(password, key, VIDEOTOOLBOX, kinds)
    return {'url': JELLYFIN, 'key': key, 'streamPort': 8096, 'ffmpeg': str(JELLYFIN_APP / 'MacOS/ffmpeg')}


def jellyfin_setup(password, key, encoding, kinds):
    """Jellyfin's first-run wizard and admin, the Movies and Shows libraries of the kinds chosen (their folders come
    later), Media Manager's key, its encoder and Quick Connect. Either install."""
    if not jellyfin_info().get('StartupWizardCompleted'):
        api(f'{JELLYFIN}/Startup/User')     # Makes the first user, named next.
        api(f'{JELLYFIN}/Startup/User', {'Name': 'admin', 'Password': password})
        api(f'{JELLYFIN}/Startup/Complete', {})
    if not key:
        token = api(f'{JELLYFIN}/Users/AuthenticateByName', {'Username': 'admin', 'Pw': password},
                    headers={'Authorization': CLIENT})['AccessToken']
        signed = {'Authorization': f'{CLIENT}, Token="{token}"'}

        def keys():
            return [k['AccessToken'] for k in api(f'{JELLYFIN}/Auth/Keys', headers=signed)['Items']
                    if k['AppName'] == 'Media Manager']
        if not keys():
            api(f'{JELLYFIN}/Auth/Keys?app=Media%20Manager', {}, headers=signed)
        key = keys()[0]
    headers = {'Authorization': f'{CLIENT}, Token="{key}"'}
    have = {library['Name'] for library in api(f'{JELLYFIN}/Library/VirtualFolders', headers=headers)}
    for name, kind, folder in LIBRARIES:
        if folder in kinds and name not in have:
            query = urllib.parse.urlencode({'name': name, 'collectionType': kind, 'refreshLibrary': 'true'})
            api(f'{JELLYFIN}/Library/VirtualFolders?{query}', {'LibraryOptions': {}}, headers=headers)
    if encoding:
        found = api(f'{JELLYFIN}/System/Configuration/encoding', headers=headers)
        api(f'{JELLYFIN}/System/Configuration/encoding', {**found, **encoding}, headers=headers)
    configuration = api(f'{JELLYFIN}/System/Configuration', headers=headers)
    if not configuration.get('QuickConnectAvailable'):
        api(f'{JELLYFIN}/System/Configuration', {**configuration, 'QuickConnectAvailable': True}, headers=headers)
    return key


NODE = '/opt/homebrew/opt/node@22/bin'     # Seerr and Audiobookshelf ask for Node 22.
ABS = ('v2.38.0', '1430c9fc642d586ff91c8d4cbed20aab2c47e473')     # Audiobookshelf's release tag and that tag's commit.
# The nunicode SQLite library Audiobookshelf v2.38.0 downloads for itself (BinaryManager.js, version 1.2): arm64 and
# Intel in one.
ABS_NUNICODE = ('https://github.com/mikiher/nunicode-sqlite/releases/download/v1.2/libnusqlite3-osx-arm64.zip',
                '46dc4c6dd018027d4d5737314a2ca6b41339e5d2e50dc9bd31036d043a840abe')
ABS_URL = 'http://127.0.0.1:13378'
SEERR = ('v3.5.2', '18a90b4ed962cc56abc9087e305da5c18a3c7275')     # Its release tag and that tag's commit, whose archive can't change.


def node_environment():
    """For building with Node 22. Corepack's pnpm in apps/bin runs the version a project names, whatever pnpm this Mac
    has, and is on PATH for the build's own pnpm calls. HOME is a folder in apps, so what the builds keep in a home
    (npm's, pnpm's and node-gyp's caches, Next.js's settings) stays in ~/media-server, and goes with it."""
    (APPS / 'home').mkdir(parents=True, exist_ok=True)
    return {**os.environ, 'PATH': f'{APPS / "bin"}:{NODE}:/usr/bin:/bin:/usr/sbin:/sbin', 'HOME': str(APPS / 'home'),
            'COREPACK_HOME': str(APPS / 'corepack'), 'COREPACK_ENABLE_DOWNLOAD_PROMPT': '0', 'CYPRESS_INSTALL_BINARY': '0'}


def seerr(jellyfin_password, keys, media):
    """Seerr, built from its release, on a copy of Node 22 of its own (node_copy()), signed in with Jellyfin's admin
    and linked to Radarr and Sonarr."""
    tag, commit = SEERR
    folder = APPS / 'seerr'
    if answers().get('installed', {}).get('seerr') != tag:
        stop_agent('seerr')
        unpack(f'https://github.com/seerr-team/seerr/archive/{commit}.tar.gz', folder)
        (APPS / 'bin').mkdir(exist_ok=True)
        run(f'{NODE}/corepack', 'enable', '--install-directory', APPS / 'bin', 'pnpm', env=node_environment())
        run(APPS / 'bin/pnpm', 'install', '--frozen-lockfile', cwd=folder, env=node_environment())
        run(APPS / 'bin/pnpm', 'build', cwd=folder, env=node_environment())
        remember(installed={**answers().get('installed', {}), 'seerr': tag})
    changed = node_copy(SEERR_NODE, 'seerr')
    service = agent('seerr', [SEERR_NODE, 'dist/index.js'], {'NODE_ENV': 'production', 'PORT': '5055',
                    'HOST': '127.0.0.1', 'CONFIG_DIRECTORY': str(DATA / 'seerr')}, folder=folder)
    if changed:
        restart('seerr')
    return service, seerr_setup(jellyfin_password, keys, {'radarr': media / 'movies', 'sonarr': media / 'shows'})


def seerr_setup(jellyfin_password, keys, folders):
    """Seerr signed in with Jellyfin's admin, and linked to Radarr and Sonarr, those in keys, with the folders they're
    given, as they see them. One whose kind is chosen after Seerr was set up, as on a server for movies that then takes
    shows too, is linked then, and Jellyfin's new library turned on. Either install: its settings are in data/seerr on
    both."""
    base = 'http://127.0.0.1:5055/api/v1'
    ready('Seerr', f'{base}/status')

    def libraries(**how):
        api(f'{base}/settings/jellyfin/library/sync', {}, **how)
        for library in api(f'{base}/settings/jellyfin/library', **how):
            if not library.get('enabled'):
                api(f'{base}/settings/jellyfin/library/{library["id"]}', {'enabled': True}, method='PUT', **how)

    def link(app, **how):
        port = SERVARR[app][1]
        given = {'hostname': '127.0.0.1', 'port': port, 'apiKey': keys[app], 'useSsl': False, 'baseUrl': ''}
        api(f'{base}/settings/{app}/test', given, **how)
        profile = download_profile(app, keys[app])
        # Every field Seerr's own form sends: it reads them later without defaults.
        api(f'{base}/settings/{app}', {**given, 'name': SERVARR[app][0], 'activeProfileId': profile['id'],
                                       'activeProfileName': profile['name'], 'activeDirectory': str(folders[app]),
                                       'tags': [], 'is4k': False, 'isDefault': True, 'externalUrl': '',
                                       'syncEnabled': True, 'preventSearch': False, 'tagRequests': False,
                                       'overrideRule': [], 'minimumAvailability': 'released',
                                       'seriesType': 'standard', 'animeSeriesType': 'anime', 'animeTags': [],
                                       'enableSeasonFolders': True, 'monitorNewItems': 'all'}, **how)
    if not api(f'{base}/settings/public').get('initialized'):
        # Until it's set up, only the admin's session can change its settings.
        session = urllib.request.build_opener(urllib.request.HTTPCookieProcessor())
        api(f'{base}/auth/jellyfin', {'username': 'admin', 'password': jellyfin_password, 'hostname': '127.0.0.1',
                                      'port': 8096, 'urlBase': '', 'useSsl': False, 'serverType': 2}, opener=session)
        libraries(opener=session)
        for app in keys:
            link(app, opener=session)
        api(f'{base}/settings/initialize', {}, opener=session)
    key = json.loads((DATA / 'seerr/settings.json').read_text())['main']['apiKey']
    signed = {'headers': {'X-Api-Key': key}}
    later = [app for app in keys if not api(f'{base}/settings/{app}', **signed)]
    if later:
        libraries(**signed)
        for app in later:
            link(app, **signed)
    return {'url': 'http://127.0.0.1:5055', 'key': key}


# The quality a new server downloads at: 1080p, for movies and for shows, in a quality profile of Radarr's and Sonarr's
# own named Prism, which Seerr requests with. Made from the app's Any profile, with its other settings, and only HDTV,
# WEBRip, WEB-DL and Bluray at 1080p allowed (no remux, disc image or anything lower); the apps' Settings change it later
# (helper.py set_quality(), whose quality_items() this follows). Within it, File Size is Balanced (the size the app
# prefers for each quality) and HDR is Either (Prism's two HDR formats scored alike), as helper.py set_quality_option()
# sets them. A server set up before keeps the profile and sizes it has.
PROFILE_NAME = 'Prism'
PROFILE_1080P = {3, 7, 9, 15}     # The same ids in Radarr and Sonarr.
PROFILE_SIZES = {16: 130, 17: 130, 18: 130, 19: 130, 3: 45, 7: 45, 9: 45, 15: 45, 4: 20, 5: 20, 6: 20, 14: 20}     # MB a minute.
DV = r'\b(dv|dovi|dolby[ .]?vision)\b'
HDR_FORMATS = [('Prism: Dolby Vision', [('Dolby Vision', DV, False)]),
               ('Prism: HDR10', [('HDR', r'\bhdr(10(\+|p|plus)?)?(?![a-z0-9])', False), ('Not Dolby Vision', DV, True)])]
HDR_SCORE = 40


def download_profile(app, key):
    """Radarr's or Sonarr's Prism profile, made the first time."""
    port, version = SERVARR[app][1:3]
    base, headers = f'http://127.0.0.1:{port}/api/{version}', {'X-Api-Key': key}
    profiles = api(f'{base}/qualityprofile', headers=headers)
    made = next((p for p in profiles if p.get('name') == PROFILE_NAME), None)
    if made:
        return made
    every = next((p for p in profiles if p.get('name') == 'Any'), profiles[0])
    items = []
    for item in every['items']:
        inner = item.get('items') or []
        ids = {i['quality']['id'] for i in inner} if inner else {item['quality']['id']}
        if inner and ids & PROFILE_1080P and ids - PROFILE_1080P:     # A group of some of them and others: split.
            items += [{'quality': i['quality'], 'items': [], 'allowed': i['quality']['id'] in PROFILE_1080P} for i in inner]
        else:
            on = bool(ids & PROFILE_1080P)
            items.append({**item, 'allowed': on, 'items': [{**i, 'allowed': on} for i in inner]})
    # The lowest of them: a 1080p copy is upgraded no further.
    cutoff = next((e['id'] if e['items'] else e['quality']['id']) for e in items if e['allowed'])
    made = {key: value for key, value in every.items() if key != 'id'}
    scores = hdr_formats(base, headers)
    formats = [{**i, 'score': HDR_SCORE} if i.get('format') in scores else i for i in made.get('formatItems') or []]
    formats += [{'format': id, 'name': name, 'score': HDR_SCORE} for id, name in scores.items()
                if id not in {i.get('format') for i in formats}]
    made.update(name=PROFILE_NAME, items=items, cutoff=cutoff, upgradeAllowed=True, formatItems=formats)
    balanced_sizes(base, headers)
    return api(f'{base}/qualityprofile', made, headers=headers)


def hdr_formats(base, headers):
    """Prism's two HDR formats in Radarr or Sonarr, made where they aren't there: their ids and names."""
    have = {f['name']: f['id'] for f in api(f'{base}/customformat', headers=headers)}
    for name, rules in HDR_FORMATS:
        if name not in have:
            have[name] = api(f'{base}/customformat', {
                'name': name, 'includeCustomFormatWhenRenaming': False,
                'specifications': [{'name': rule, 'implementation': 'ReleaseTitleSpecification', 'negate': negate,
                                    'required': True, 'fields': [{'name': 'value', 'value': pattern}]}
                                   for rule, pattern, negate in rules]}, headers=headers)['id']
    return {have[name]: name for name, _ in HDR_FORMATS}


def balanced_sizes(base, headers):
    """The size Radarr or Sonarr prefers for each quality from 720p up, kept within its least and most."""
    changed = []
    for d in api(f'{base}/qualitydefinition', headers=headers):
        wanted = PROFILE_SIZES.get(d.get('quality', {}).get('id'))
        if wanted is not None:
            least, most = d.get('minSize') or 0, d.get('maxSize')
            changed.append({**d, 'preferredSize': max(least, min(wanted, most)) if most else max(least, wanted)})
    api(f'{base}/qualitydefinition/update', changed, method='PUT', headers=headers)


def audiobookshelf(password):
    """Audiobookshelf, built from its release, and its admin; its library at books/ comes at the end, in touches(). It
    runs on a copy of Node 22 of its own (node_copy()), so macOS asks about Audiobookshelf, not about Node. It listens
    on every address, as phones play books from it at the server's tailnet address. Its own check of its programs is
    off: it takes only ffmpeg 5.1, and otherwise downloads one that's Intel-only, which a Mac without Rosetta, as each
    new Mac comes, can't run, so it exits at every start. It runs on Homebrew's ffmpeg instead, as its Docker image runs
    on Alpine's, with the nunicode library it would have downloaded (ABS_NUNICODE), for searches that ignore accents."""
    tag, commit = ABS
    folder, data = APPS / 'audiobookshelf', DATA / 'audiobookshelf'
    if answers().get('installed', {}).get('audiobookshelf') != tag:
        stop_agent('audiobookshelf')
        unpack(f'https://github.com/advplyr/audiobookshelf/archive/{commit}.tar.gz', folder)
        run(f'{NODE}/npm', 'ci', cwd=folder / 'client', env=node_environment())
        run(f'{NODE}/npm', 'run', 'generate', cwd=folder / 'client', env=node_environment())
        run(f'{NODE}/npm', 'ci', '--omit=dev', cwd=folder, env=node_environment())
        remember(installed={**answers().get('installed', {}), 'audiobookshelf': tag})
    url, sha256 = ABS_NUNICODE
    nunicode = APPS / 'nunicode'
    if answers().get('installed', {}).get('nunicode') != sha256 or not (nunicode / 'libnusqlite3.dylib').exists():
        unpack(url, nunicode, sha256)
        remember(installed={**answers().get('installed', {}), 'nunicode': sha256})
    data.mkdir(parents=True, exist_ok=True)     # It makes its folders only one level deep.
    changed = node_copy(ABS_NODE, 'audiobookshelf')
    service = agent('audiobookshelf', [ABS_NODE, 'index.js'], {'NODE_ENV': 'production', 'PORT': '13378',
                    'CONFIG_PATH': str(data / 'config'), 'METADATA_PATH': str(data / 'metadata'),
                    'SKIP_BINARIES_CHECK': '1', 'FFMPEG_PATH': '/opt/homebrew/bin/ffmpeg',
                    'FFPROBE_PATH': '/opt/homebrew/bin/ffprobe',
                    'NUSQLITE3_PATH': str(nunicode / 'libnusqlite3.dylib')}, folder=folder)
    if changed:
        restart('audiobookshelf')
    return service, audiobookshelf_admin(password)


def audiobookshelf_admin(password):
    """Audiobookshelf's admin, with the one password. Either install."""
    ready('Audiobookshelf', f'{ABS_URL}/status')
    if not api(f'{ABS_URL}/status').get('isInit'):
        api(f'{ABS_URL}/init', {'newRoot': {'username': 'admin', 'password': password}})
    return {'url': ABS_URL, 'login': {'username': 'admin', 'password': password}, 'streamPort': 13378}


# Shelfmark, which finds books and audiobooks on Prowlarr's sites and has qBittorrent get them, behind the VPN, into
# books/, which Audiobookshelf watches. Its release tag and that tag's commit, whose archive can't change; on Linux, its
# image without the browser it would need for direct downloads, which setup leaves off.
SHELFMARK = ('v1.9.1', '56a553b8eca7df81037214946cfd41bc1eb71eef')
SHELFMARK_URL = 'http://127.0.0.1:8084'
SHELFMARK_APP, SHELFMARK_VENV = APPS / 'shelfmark', APPS / 'runtime/shelfmark-venv'
SHELFMARK_PYTHON = 'python@3.14'     # The release asks for Python 3.14 or newer.
# Where Shelfmark looks for each format's copies (the helper's SOURCES): Prowlarr's sites, which setup's own Prowlarr
# has, for both.
SHELFMARK_SOURCES = {'ebook': 'prowlarr', 'audiobook': 'prowlarr'}


def shelfmark_environment(key, prowlarr_key, password, books, data):
    """Shelfmark's settings, in its environment, which its own settings page then shows but can't change: on
    127.0.0.1, its accounts its own (builtin) with the key letting setup make the admin, finding books on Open Library
    (named and enabled, or it finds none), searching Prowlarr's sites and no direct downloads, qBittorrent getting
    what's chosen, and each book renamed into a folder of its author in books, as Audiobookshelf reads them. Either
    install: data and books as Shelfmark sees them."""
    return {'CONFIG_DIR': str(data), 'TMP_DIR': str(data / 'tmp'), 'ENABLE_LOGGING': 'false', 'INGEST_DIR': str(books),
            'FLASK_HOST': '127.0.0.1', 'FLASK_PORT': '8084', 'AUTH_METHOD': 'builtin', 'SHELFMARK_API_KEY': key,
            'ONBOARDING': 'false', 'SEARCH_MODE': 'universal', 'METADATA_PROVIDER': 'openlibrary',
            'OPENLIBRARY_ENABLED': 'true', 'BOOK_LANGUAGE': 'en',
            'PROWLARR_ENABLED': 'true', 'PROWLARR_URL': 'http://127.0.0.1:9696', 'PROWLARR_API_KEY': prowlarr_key,
            'PROWLARR_TORRENT_CLIENT': 'qbittorrent', 'QBITTORRENT_URL': QBITTORRENT, 'QBITTORRENT_USERNAME': 'admin',
            'QBITTORRENT_PASSWORD': password, 'QBITTORRENT_CATEGORY': 'books', 'DIRECT_DOWNLOAD_ENABLED': 'false',
            'USE_CF_BYPASS': 'false', 'FILE_ORGANIZATION': 'organize', 'FILE_ORGANIZATION_AUDIOBOOK': 'organize'}


def shelfmark(password, key, prowlarr_key, media):
    """Shelfmark, built from its release: its web page with Node 22, its Python packages from its lock file with uv on
    Homebrew's Python 3.14, which runs it as a copy named shelfmark (python_copy()), so macOS asks about Shelfmark."""
    tag, commit = SHELFMARK
    environment = {**os.environ, 'UV_PROJECT_ENVIRONMENT': str(SHELFMARK_VENV), 'UV_CACHE_DIR': str(APPS / 'cache/uv'),
                   'UV_PYTHON_DOWNLOADS': 'never', 'UV_NO_CONFIG': '1'}
    if answers().get('installed', {}).get('shelfmark') != tag or not (SHELFMARK_VENV / 'pyvenv.cfg').exists():
        stop_agent('shelfmark')
        unpack(f'https://github.com/calibrain/shelfmark/archive/{commit}.tar.gz', SHELFMARK_APP)
        page = SHELFMARK_APP / 'src/frontend'
        run(f'{NODE}/npm', 'ci', '--no-audit', '--no-fund', cwd=page, env=node_environment())
        run(f'{NODE}/npm', 'run', 'build', cwd=page, env=node_environment())
        (page / 'dist').rename(SHELFMARK_APP / 'frontend-dist')     # Where it serves its page from.
        shutil.rmtree(page / 'node_modules', ignore_errors=True)
        run('/opt/homebrew/bin/uv', 'sync', '--locked', '--no-default-groups', '--python',
            f'/opt/homebrew/opt/{SHELFMARK_PYTHON}/bin/python{SHELFMARK_PYTHON.split("@")[1]}', cwd=SHELFMARK_APP,
            env=environment)
        remember(installed={**answers().get('installed', {}), 'shelfmark': tag})
    changed = python_copy(SHELFMARK_PYTHON, SHELFMARK_VENV / 'bin/shelfmark', 'shelfmark')
    (DATA / 'shelfmark/tmp').mkdir(parents=True, exist_ok=True)     # It makes its tmp, but not the folder that holds it.
    service = agent('shelfmark', [SHELFMARK_VENV / 'bin/shelfmark', '-m', 'gunicorn', '--worker-class',
                                  'geventwebsocket.gunicorn.workers.GeventWebSocketWorker', '--workers', '1', '-t', '300',
                                  '-b', '127.0.0.1:8084', '--error-logfile', '-', 'shelfmark.main:app'],
                    {'PYTHONPATH': str(SHELFMARK_APP),
                     **shelfmark_environment(key, prowlarr_key, password, media / 'books', DATA / 'shelfmark')},
                    folder=SHELFMARK_APP)
    if changed:
        restart('shelfmark')
    return service, shelfmark_admin(password, key)


def shelfmark_admin(password, key):
    """Shelfmark's admin, with the one password, made with its key the first time, or given the password again where
    the one it has isn't. Either install."""
    ready('Shelfmark', f'{SHELFMARK_URL}/api/health')
    login = {'username': 'admin', 'password': password}
    try:
        signed_in = api(f'{SHELFMARK_URL}/api/auth/login', login).get('success')
    except urllib.error.HTTPError:
        signed_in = False
    if not signed_in:
        signed = {'X-Api-Key': key}
        admin = next((user for user in api(f'{SHELFMARK_URL}/api/admin/users', headers=signed)
                      if user.get('username') == 'admin'), None)
        if admin:
            api(f'{SHELFMARK_URL}/api/admin/users/{admin["id"]}', {'password': password, 'role': 'admin'}, 'PUT',
                headers=signed)
        else:
            api(f'{SHELFMARK_URL}/api/admin/users', {'username': 'admin', 'password': password, 'role': 'admin'},
                headers=signed)
    return {'url': SHELFMARK_URL, 'key': key, 'login': login, 'sources': SHELFMARK_SOURCES}


# Bazarr's release when setup was last updated, pinned by its SHA-256, and the minor within which setup and the weekly
# update move it (update_bazarr()). Its own updater is off.
BAZARR = ('1.6', 'https://github.com/morpheus65535/bazarr/releases/download/v1.6.2/bazarr.zip',
          '82d1c61ea8508b28503d820bd5924360cc503467e7de51fa29205cac34c2627b')
BAZARR_URL = 'http://127.0.0.1:6767'
BAZARR_RELEASES = 'https://api.github.com/repos/morpheus65535/bazarr/releases/latest'
BAZARR_APP, BAZARR_VENV = APPS / 'bazarr/app', APPS / 'bazarr/venv'
BAZARR_PYTHON = 'python@3.13'     # The newest Python Bazarr 1.6 supports.
# The packages Bazarr's requirements.txt asks for, the file's SHA-256 first, as wheels for Python 3.13 on Apple silicon,
# each pinned by its SHA-256 (Bazarr brings the rest in its libs/). A release whose requirements.txt differs waits for
# setup to be updated.
BAZARR_REQUIREMENTS = '8d514af13b85a263da1f430fb8abfeb4b2fa27c553145beccde98a18db2a7911'
BAZARR_WHEELS = '\n'.join((
    'lxml==6.2.1 --hash=sha256:759d057e3e59f5aace82069c7855016f5a0cb86e2fef517db1e64492efcd4bed',
    'numpy==2.3.5 --hash=sha256:ccc933afd4d20aad3c00bcef049cb40049f7f196e0397f1109dba6fed63267b0',
    'pillow==13.0.0 --hash=sha256:f11a3c1358bb3c68012a7b1f41b223c3db9f7bfde90b481df028cfe1c3363313',
    'setuptools==84.2.1 --hash=sha256:ca140b45d5325a9478f880e351484f62fef15f336462e449ca0c03c873d589c2',
    'webrtcvad-wheels==2.0.14.post1 --hash=sha256:082e09967ae59ee8da87ddb10353cd99da97eb113462c6059e55a75c0b57dff1', ''))
# The subtitle sites that need no account. Subf2m answers only a browser's user agent.
BAZARR_PROVIDERS = ['yifysubtitles', 'subtitlecat', 'gestdown', 'subf2m', 'bsplayer']
BROWSER = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15'
# One English profile, the default for every movie and series: not forced, a hearing-impaired one allowed, saved as SRT.
ENGLISH = {'profileId': 1, 'name': 'English', 'cutoff': None, 'mustContain': [], 'mustNotContain': [], 'originalFormat': False,
           'tag': None, 'items': [{'id': 1, 'language': 'en', 'hi': 'False', 'forced': 'False', 'audio_exclude': 'False',
                                   'audio_only_include': 'False'}]}


def bazarr_settings(password, key, keys):
    """Bazarr's settings before its first start, by the names its own settings file uses: this Mac only, the one
    password as its login (Bazarr keeps it as an MD5), Radarr and Sonarr followed over their live feeds, English for
    every movie and series, embedded text subtitles counted and picture ones (PGS, VobSub) not, the sites that need no
    account, each subtitle synced to the audio whatever its score, with frame-rate correction, hearing-impaired ones
    saved as .sdh, a search for what's missing every 6 hours, its own updater and analytics off."""
    return {'general': {'ip': '127.0.0.1', 'port': 6767, 'auto_update': False, 'use_radarr': 'radarr' in keys,
                        'use_sonarr': 'sonarr' in keys,
                        'movie_default_enabled': True, 'movie_default_profile': 1, 'serie_default_enabled': True,
                        'serie_default_profile': 1, 'use_embedded_subs': True, 'ignore_pgs_subs': True,
                        'ignore_vobsub_subs': True, 'ignore_ass_subs': False, 'enabled_providers': BAZARR_PROVIDERS,
                        'hi_extension': 'sdh', 'wanted_search_frequency': 6, 'wanted_search_frequency_movie': 6},
            'auth': {'type': 'form', 'username': 'admin', 'password': hashlib.md5(password.encode()).hexdigest(),
                     'apikey': key},
            **{app: bazarr_app(app, keys[app]) for app in keys},
            'subsync': {'use_subsync': True, 'use_subsync_threshold': False, 'subsync_threshold': 99,
                        'use_subsync_movie_threshold': False, 'subsync_movie_threshold': 99, 'no_fix_framerate': False,
                        'gss': True},
            'subtitlecat': {'include_machine_translated': False}, 'subf2m': {'user_agent': BROWSER},
            'analytics': {'enabled': False}}


def bazarr_app(app, key):
    """Radarr or Sonarr in Bazarr's settings, followed over its live feed."""
    return {'ip': '127.0.0.1', 'port': SERVARR[app][1], 'apikey': key,
            'movies_sync_on_live' if app == 'radarr' else 'series_sync_on_live': True}


def bazarr_apps(key, keys):
    """Bazarr following Radarr and Sonarr, those in keys, through its API once it answers, when its settings say
    otherwise: as when a kind is chosen, or no longer, after its first start. Either install."""
    headers = {'X-API-KEY': key}
    general = api(f'{BAZARR_URL}/api/system/settings', headers=headers).get('general') or {}
    if all(general.get(f'use_{app}') is (app in keys) for app in ('radarr', 'sonarr')):
        return
    form = {f'settings-general-use_{app}': 'true' if app in keys else 'false' for app in ('radarr', 'sonarr')}
    for app in keys:
        form.update({f'settings-{app}-{name}': str(value).lower() if isinstance(value, bool) else value
                     for name, value in bazarr_app(app, keys[app]).items()})
    api(f'{BAZARR_URL}/api/system/settings', form, headers=headers, form=True)


def bazarr_venv():
    """Bazarr's venv on Homebrew's Python 3.13, its interpreter a signed copy named bazarr (python_copy()), so macOS asks
    about Bazarr, with the wheels setup pins: made again when they change. Returns whether the interpreter changed."""
    if answers().get('bazarr wheels') == BAZARR_WHEELS and (BAZARR_VENV / 'pyvenv.cfg').exists():
        return python_copy(BAZARR_PYTHON, BAZARR_VENV / 'bin/bazarr', 'bazarr')
    stop_agent('bazarr')     # Not with its packages gone from under it.
    shutil.rmtree(BAZARR_VENV, ignore_errors=True)
    run(f'/opt/homebrew/opt/{BAZARR_PYTHON}/bin/python{BAZARR_PYTHON.split("@")[1]}', '-m', 'venv', BAZARR_VENV)
    python_copy(BAZARR_PYTHON, BAZARR_VENV / 'bin/bazarr', 'bazarr')
    (BAZARR_VENV / 'wheels.txt').write_text(BAZARR_WHEELS)
    run(BAZARR_VENV / 'bin/bazarr', '-m', 'pip', 'install', '--quiet', '--disable-pip-version-check', '--no-cache-dir',
        '--require-hashes', '--no-deps', '--only-binary', ':all:', '-r', BAZARR_VENV / 'wheels.txt')
    remember(**{'bazarr wheels': BAZARR_WHEELS})
    return True


def bazarr_agent():
    """Bazarr's LaunchAgent, on its main.py: bazarr.py, its launcher, would start Homebrew's own Python.app. That
    launcher started main.py again when it exited, after a Restart or Shutdown on its web page or a setting that needs
    one, as launchd now does."""
    data = DATA / 'bazarr'
    return agent('bazarr', [BAZARR_VENV / 'bin/bazarr', '-u', BAZARR_APP / 'bazarr/main.py', '--no-update', '--config', data],
                 {'STOPFILE': str(data / 'bazarr.stop'), 'RESTARTFILE': str(data / 'bazarr.restart')}, folder=BAZARR_APP)


def bazarr(password, key, keys):
    """Bazarr, from its release, on its venv's signed copy of Python, with its settings written before its first start
    and its English profile through its API. It finds each movie and episode through Radarr and Sonarr, at the paths
    they have, so it's given no folders."""
    minor, url, sha256 = BAZARR
    pinned = re.search(r'/v([\d.]+)/', url).group(1)
    changed = bazarr_venv()
    have = answers().get('installed', {}).get('bazarr')
    if not have or not have.startswith(f'{minor}.'):     # Not installed, or setup now pins another minor.
        stop_agent('bazarr')
        unpack(url, BAZARR_APP, sha256)
        remember(installed={**answers().get('installed', {}), 'bazarr': pinned})
    bazarr_config(password, key, keys)
    service = bazarr_agent()
    if changed:
        restart('bazarr')
    bazarr_profile(key)
    bazarr_apps(key, keys)
    update_bazarr()
    return service


def bazarr_config(password, key, keys):
    """Bazarr's settings file, before its first start. Either install: its data folder is data/bazarr on both."""
    config = DATA / 'bazarr/config/config.yaml'
    if not config.exists():
        config.parent.mkdir(parents=True, exist_ok=True)
        private(config, json.dumps(bazarr_settings(password, key, keys), indent=2).encode())     # JSON is YAML.


def bazarr_profile(key):
    """Bazarr's English profile, through its API once it answers. Either install."""
    ready('Bazarr', f'{BAZARR_URL}/api/system/status')
    headers = {'X-API-KEY': key}
    if not api(f'{BAZARR_URL}/api/system/languages/profiles', headers=headers):
        api(f'{BAZARR_URL}/api/system/settings', {'languages-enabled': 'en', 'languages-profiles': json.dumps([ENGLISH])},
            headers=headers, form=True)


def update_bazarr():
    """Bazarr's latest release, when it's within the pinned minor, newer than the one installed and asks for the
    packages its venv has: downloaded, checked against the SHA-256 GitHub gives for it and unpacked while the old one
    runs, then put in its place and started. One that asks for other packages waits for setup to be updated."""
    numbers = lambda version: tuple(int(n) for n in version.split('.'))
    have = answers()['installed']['bazarr']
    try:
        latest = api(BAZARR_RELEASES)
    except OSError:     # GitHub didn't answer: next time.
        return
    version = str(latest.get('tag_name', '')).removeprefix('v')
    asset = next((a for a in latest.get('assets', []) if a.get('name') == 'bazarr.zip'), {})
    digest = str(asset.get('digest') or '')
    if not (re.fullmatch(r'\d+\.\d+\.\d+', version) and version.startswith(f'{BAZARR[0]}.')
            and numbers(version) > numbers(have) and digest.startswith('sha256:')):
        return
    new = BAZARR_APP.with_name('app.new')
    unpack(asset['browser_download_url'], new, digest.removeprefix('sha256:'))
    if hashlib.sha256((new / 'requirements.txt').read_bytes()).hexdigest() != BAZARR_REQUIREMENTS:
        shutil.rmtree(new)
        say(f'Bazarr {version} asks for other packages than setup pins, so it stays at {have} until setup is updated.')
        return
    stop_agent('bazarr')
    shutil.rmtree(BAZARR_APP)
    new.rename(BAZARR_APP)
    remember(installed={**answers().get('installed', {}), 'bazarr': version})
    subprocess.run(['launchctl', 'bootstrap', DOMAIN, str(AGENTS / 'local.media-manager.bazarr.plist')], capture_output=True)
    ready('Bazarr', f'{BAZARR_URL}/api/system/status')


def touches(settings, media, downloads, kinds):
    """Each service's first use of the media, at the end, so macOS's questions about it come while setup says what they
    are: one program at a time, each listing the folder through its own process (the helper's media answer for that
    program, given two minutes), so the program setup names is the one macOS asks about. Then Radarr and Sonarr get
    their root folders, Jellyfin its libraries' folders and Audiobookshelf its library, each for the kinds chosen
    (Bazarr needs none: it lists the folder, then takes Radarr's and Sonarr's paths). One that's refused or gets no
    answer is named with what to do, and setup stops once the others are done. The helper's answer comes from launchd, on its own Python, as the front door
    runs it; media_check() asked about the helper itself."""
    where = pane(media)
    if where:
        say(f'macOS may now ask whether each service can use {media}. Choose Allow each time.')
    states, needs = {}, needed(kinds)
    for program, (_, listed) in PROGRAMS.items():
        step = f'allow.{program}' if where else 'allow'
        if program in ALL_NEEDED and program not in needs:
            continue
        if program == 'helper' or program == 'qbittorrent' and not downloads:
            if program == 'qbittorrent' and where:
                event(step, 'skipped', listed=listed, pane=where)
            continue
        if where:
            event(step, 'asking', f'macOS may ask whether {listed} can use the media folder.', listed=listed,
                  pane=where)
        found = once('media', [HELPER_PYTHON, STATE / 'helper.py', '--media', '120', program], 150,
                     {'MEDIA_MANAGER_HOME': str(STATE)})
        try:
            states[program] = 'no answer' if found is None else json.loads(found)[program]
        except (ValueError, KeyError, TypeError):
            stop(f'The helper couldn’t check whether the services can use {media}. Run setup again.', step)
        if where and states[program] == 'ok':
            event(step, 'done', listed=listed, pane=where)
        elif where:
            event(step, 'failed', error=media_problem(program, states[program], media, 'two minutes'), listed=listed,
                  pane=where)
    folders(settings, {kind: media / kind for kind in kinds},
            [program for program, state in states.items() if state == 'ok'])
    problems = [media_problem(program, state, media, 'two minutes') for program, state in states.items() if state != 'ok']
    if problems:
        stop('\n'.join(problems), '' if where else 'allow')


def folders(settings, where, programs):
    """Radarr's and Sonarr's root folders, Jellyfin's libraries' folders and Audiobookshelf's library, for each of
    programs, at where's movies, shows and books as the services see them, those of the kinds chosen. Either install."""
    for app, name in (('radarr', 'movies'), ('sonarr', 'shows')):
        if app in programs and name in where:
            port, version = SERVARR[app][1:3]
            base, headers = f'http://127.0.0.1:{port}/api/{version}', {'X-Api-Key': settings[app]['key']}
            root = str(where[name])
            if not any(folder['path'].rstrip('/') == root for folder in api(f'{base}/rootfolder', headers=headers)):
                api(f'{base}/rootfolder', {'path': root}, headers=headers)
    if 'jellyfin' in programs:
        headers = {'Authorization': f'{CLIENT}, Token="{settings["jellyfin"]["key"]}"'}
        found = {library['Name']: library['Locations'] for library in
                 api(f'{JELLYFIN}/Library/VirtualFolders', headers=headers)}
        for name, _, folder_name in LIBRARIES:
            if folder_name in where and str(where[folder_name]) not in found.get(name, []):
                api(f'{JELLYFIN}/Library/VirtualFolders/Paths?refreshLibrary=true',
                    {'Name': name, 'PathInfo': {'Path': str(where[folder_name])}}, headers=headers)
    if 'audiobookshelf' in programs and 'books' in where:
        user = api(f'{ABS_URL}/login', settings['audiobookshelf']['login'], headers={'x-return-tokens': 'true'})['user']
        headers = {'Authorization': f'Bearer {user["accessToken"]}'}
        if not api(f'{ABS_URL}/api/libraries', headers=headers)['libraries']:
            api(f'{ABS_URL}/api/libraries', {'name': 'Books', 'mediaType': 'book',
                                             'folders': [{'fullPath': str(where['books'])}]}, headers=headers)
        api(f'{ABS_URL}/logout', {}, headers={'x-refresh-token': user.get('refreshToken') or ''})


def first_start(password, media):
    """qBittorrent's settings before its first start, in its own layout (MigrationVersion 12, or its migrations reverse
    some of them): downloads to downloads/, bound to nowhere, its own fetches sent to a proxy nobody listens on, peers'
    countries off, and its Web UI on this Mac only, with no login there (the helper and the VPN's daemon call it so)
    and the one password as its login otherwise, which Radarr and Sonarr are given too. It answers only to this Mac's
    own names, so a web page can't reach it under a name of its own that points here. The key names are from files
    qBittorrent saved. On Linux it runs in Gluetun's network, whose firewall lets out only the tunnel: downloads go to
    /data/torrents, it's bound to the tunnel, tun0, its own fetches go through the tunnel with the rest, and its Web UI
    listens there on every address, its own loopback, where nothing needs the login, and the bridge Docker publishes
    127.0.0.1:8080 from, where everything does."""
    salt = os.urandom(16)
    digest = hashlib.pbkdf2_hmac('sha512', password.encode(), salt, 100_000, 64)
    if LINUX:
        bittorrent = 'Session\\DefaultSavePath=/data/torrents\nSession\\Interface=tun0\nSession\\InterfaceName=tun0'
        closed, address = '', '*'
    else:
        bittorrent = f'Session\\DefaultSavePath={media / "downloads"}\nSession\\InterfaceAddress=192.0.2.1'
        address = '127.0.0.1'
        closed = r"""
Proxy\HostnameLookupEnabled=true
Proxy\IP=127.0.0.1
Proxy\Port=@Variant(\0\0\0\x85\0\t)
Proxy\Profiles\BitTorrent=false
Proxy\Profiles\Misc=true
Proxy\Profiles\RSS=true
Proxy\Type=SOCKS5"""
    return rf"""[LegalNotice]
Accepted=true

[Meta]
MigrationVersion=12

[BitTorrent]
{bittorrent}

[Network]
PortForwardingEnabled=false{closed}

[Preferences]
Connection\ResolvePeerCountries=false

[WebUI]
Address={address}
LocalHostAuth=false
Password_PBKDF2="@ByteArray({base64.b64encode(salt).decode()}:{base64.b64encode(digest).decode()})"
Port=8080
ServerDomains="localhost;127.0.0.1"
Username=admin
"""


def qbittorrent(password, media):
    """qbittorrent-nox, built from its release tag and signed with this Mac's identity, its settings written before its
    first start, and its LaunchAgent. It starts bound to nowhere: the VPN's daemon resets the bind it saved whenever
    it isn't running, and binds it to the tunnel once both are up. At a boot, the login can come before the daemon's
    first check, so its LaunchAgent waits for TUNNEL_STARTED."""
    tag, commit = QBT
    folder, profile = APPS / 'qbittorrent', QBITTORRENT_PROFILE
    if answers().get('installed', {}).get('qbittorrent') != tag:
        stop_agent('qbittorrent')
        brew('cmake', 'ninja', 'pkgconf', 'boost', 'libtorrent-rasterbar', 'qtbase', 'qttools')
        source, build = APPS / 'qbittorrent-source', APPS / 'qbittorrent-build'
        unpack(f'https://github.com/qbittorrent/qBittorrent/archive/{commit}.tar.gz', source)
        environment = {**os.environ, 'PATH': f'/opt/homebrew/bin:{os.environ.get("PATH", "/usr/bin:/bin")}'}
        run('/opt/homebrew/bin/cmake', '-S', source, '-B', build, '-G', 'Ninja', '-DGUI=OFF', '-DCMAKE_BUILD_TYPE=Release',
            '-DCMAKE_PREFIX_PATH=/opt/homebrew', env=environment)
        run('/opt/homebrew/bin/cmake', '--build', build, env=environment)
        shutil.rmtree(folder, ignore_errors=True)     # With what an older setup put beside it.
        folder.mkdir(parents=True)
        shutil.copy(build / 'qbittorrent-nox.app/Contents/MacOS/qbittorrent-nox', folder / 'qbittorrent-nox')     # A Mac build is an app.
        shutil.rmtree(source)
        shutil.rmtree(build)
        remember(installed={**answers().get('installed', {}), 'qbittorrent': tag})
    if not signed(folder / 'qbittorrent-nox'):
        stop_agent('qbittorrent')
        sign(folder / 'qbittorrent-nox')
    if not QBITTORRENT_INI.exists():
        QBITTORRENT_INI.parent.mkdir(parents=True, exist_ok=True)
        private(QBITTORRENT_INI, first_start(password, media).encode())
    # Its own program, so macOS asks about the media for qbittorrent-nox itself.
    service = agent('qbittorrent', [folder / 'qbittorrent-nox', f'--profile={profile}'], after=TUNNEL_STARTED)
    ready('qBittorrent', f'{QBITTORRENT}/api/v2/app/version')
    return service, {'url': QBITTORRENT}


def download_client(app, key, password):
    """qBittorrent in Radarr or Sonarr, with the category the helper knows its downloads by, and without Remove
    Completed, which they turn on themselves: it takes a finished download out of qBittorrent and the app's list, and
    with it any choice of what happens when one finishes. A run again turns it off in one already there."""
    port, version = SERVARR[app][1:3]
    base, headers = f'http://127.0.0.1:{port}/api/{version}', {'X-Api-Key': key}
    there = [client for client in api(f'{base}/downloadclient', headers=headers) if client['implementation'] == 'QBittorrent']
    for client in there:
        if client.get('removeCompletedDownloads') is not False:
            api(f"{base}/downloadclient/{client['id']}?forceSave=true", {**client, 'removeCompletedDownloads': False},
                method='PUT', headers=headers)
    if there:
        return
    template = next(t for t in api(f'{base}/downloadclient/schema', headers=headers) if t['implementation'] == 'QBittorrent')
    given = {'host': '127.0.0.1', 'port': 8080, 'username': 'admin', 'password': password, 'movieCategory': 'radarr',
             'tvCategory': 'tv-sonarr'}
    for field in template['fields']:
        field['value'] = given.get(field['name'], field.get('value'))
    api(f'{base}/downloadclient', {**template, 'name': 'qBittorrent', 'enable': True, 'removeCompletedDownloads': False},
        headers=headers)


def newer_installed():
    """Whether the server already has a newer helper or front door than this copy of the repository, by the RELEASE
    line each file has (a file without one counts as 0), so a run of an older copy, such as the public one line after
    Prism's own setup, doesn't take back what a newer one installed. Each file's RELEASE goes up with each change to
    it; a change without one only loses this check. The two go together: both stay if either is newer, and equal ones
    are copied again."""
    def release(path):
        found = re.search(r'^RELEASE = (\d+)', path.read_text(errors='replace'), re.M) if path.exists() else None
        return int(found[1]) if found else 0
    if any(release(STATE / file) > release(SERVER / file) for file in ('helper.py', 'frontdoor.py')):
        say('This server’s helper and front door are newer than the ones this setup brings, so setup kept them.')
        return True
    return False


def install_helper(name):
    """The helper and the phones' front door, from this copy of the repository unless the server's are newer, and the
    server's name. The front door runs on the helper's own Python (helper_python()), and starts the helper on it."""
    for file in () if newer_installed() else ('helper.py', 'frontdoor.py'):
        shutil.copy(SERVER / file, STATE / file)
        (STATE / file).chmod(0o755)
    server = STATE / 'server.json'
    server.write_text(json.dumps({'name': name}))
    # The door for TVs, iPhones and iPads on the home network, as answered; with no answer, as from a Prism from before
    # TVs, the front door keeps the one it had.
    tvs = answers().get('tvs')
    door = {} if tvs is None else {'MEDIA_MANAGER_TV_PORT': str(TV_PORT) if tvs else ''}
    run('/bin/sh', SERVER / 'install-frontdoor.sh',
        env={**os.environ, 'MEDIA_MANAGER_PYTHON': str(HELPER_PYTHON), **door})
    remember(installed={**answers().get('installed', {}), 'front door': True})


def saved_settings():
    """settings.json, or {} before there is one. One that's there and can't be read stops setup: taken for none,
    setup would make keys the services don't have and write over what was added by hand."""
    try:
        return json.loads((STATE / 'settings.json').read_text())
    except FileNotFoundError:
        return {}
    except (OSError, ValueError):
        stop(f'{STATE / "settings.json"} is there but isn’t JSON, so setup left it as it is. Mend it (a line added by '
             'hand is the likely cause), then run setup again.')


def write_settings(settings):
    """After each service, so a key made once is used again if setup stops and runs again."""
    private(STATE / 'settings.json', json.dumps(settings, indent=2).encode())


def pairing():
    """The first phone's code, and the link inside it as a QR code to scan with the iPhone's camera."""
    inside = ['docker', 'exec', 'media-manager'] if LINUX else []     # Where the helper runs, on Linux.
    done = subprocess.run([*inside, *(['python3'] if LINUX else []), str(STATE / 'helper.py'), '--pair'],
                          capture_output=True, text=True, env={**os.environ, 'MEDIA_MANAGER_HOME': str(STATE)})
    if done.returncode:
        stop(f'The pairing code couldn’t be made: {done.stderr.strip()}')
    link = re.search(r'open: (\S+)', done.stdout).group(1)
    say(output(*inside, 'qrencode' if LINUX else '/opt/homebrew/bin/qrencode', '-t', 'ANSIUTF8', link))
    say(done.stdout.strip())


def finish(secret, downloads, name, port=None):
    """The end: the first phone's pairing code, then the password and what's left to do, last, so they're what a
    terminal of 24 lines still shows. The password is shown at the end of the first run that gets here after it was
    made, and after that only where it's kept. From Prism's setup window, what setup says goes to its log, which never
    holds the password, and the app asks the helper for pairing codes itself."""
    new = answers().get('password shown') is False
    if not APP:
        say()
        say('Pair your iPhone: scan this code with its camera, or open the link on it.')
        pairing()
    say()
    say('Your server is set up.')
    if downloads:
        say(vpn_state(port))
    kept = (f'in {PASSWORD_FILE}' if LINUX
            else f'in your login Keychain, as “{next(filter(in_keychain, KEYCHAIN), KEYCHAIN[0])}”')
    if new and not APP:
        say(f'Each service’s web page signs in as admin with this password: {secret}')
        say(f'It’s also {kept}.')
    else:
        say(f'Each service’s web page signs in as admin with the password {kept}.')
    # The services start at login. With FileVault on, macOS can't log in by itself, which checks() said.
    locked = not LINUX and filevault()
    autologin = not (LINUX or locked or output('defaults', 'read', '/Library/Preferences/com.apple.loginwindow',
                                               'autoLoginUser'))
    indexed = has_indexers()
    if not indexed or not downloads or autologin:
        say()
        say('Still yours to do:')
    if not indexed:
        say('- Add an indexer in Prowlarr, so the server can find what you request: http://127.0.0.1:9696')
        say('  If Prowlarr can’t reach a site, Check a Site in Prism’s Server Details says why.')
    if not downloads:
        say(f'- Get a WireGuard config with port forwarding from {"Proton VPN" if LINUX else "your VPN"}, then run setup '
            'again to turn on downloads. Proton VPN’s steps: https://protonvpn.com/support/wireguard-configurations')
    if autologin:
        say('- Turn on “Automatically log in as” in System Settings, Users & Groups, so the server comes back by itself '
            'after a power cut.')
    event('ready', 'done', 'Your server is set up.', name=name,
          todo=[*[{'id': 'indexer', 'url': 'http://127.0.0.1:9696'}] * (not indexed), *[{'id': 'vpn'}] * (not downloads),
                *[{'id': 'autologin'}] * autologin, *[{'id': 'filevault'}] * locked, {'id': 'password', 'new': new}])
    if new:
        remember(**{'password shown': True})
    event('run', 'done')


def has_indexers():
    """Whether Prowlarr has a site already, as on a run again after one was added, so the end doesn't ask for one. Not
    knowing asks."""
    prowlarr = saved_settings().get('prowlarr') or {}
    if not prowlarr.get('key'):
        return False
    try:
        sites = api(f"{prowlarr.get('url') or 'http://127.0.0.1:9696'}/api/v1/indexer",
                    headers={'X-Api-Key': prowlarr['key']})
    except (OSError, ValueError):
        return False
    return isinstance(sites, list) and len(sites) > 0


def vpn_state(port=None):
    """The end's line about downloads: the VPN up, with the port it forwards to qBittorrent, or why not. On Linux
    vpn_ready() found the port; on a Mac the tunnel's daemon writes it to its status, within seconds of qBittorrent
    starting, so this waits up to half a minute for it."""
    status, end = {}, time.time() + 30
    while not (LINUX or port) and time.time() < end:
        try:
            status = json.loads(Path(VPN_STATUS).read_text())
        except (OSError, ValueError):
            status = {}
        port = status.get('up') and status.get('port')
        if not port:
            time.sleep(2)
    if port:
        return f'Downloads are on: the VPN is up, and it forwards port {port} to qBittorrent.'
    if status.get('up'):
        return ('The VPN is up, but it hasn’t forwarded a port, so fewer people can send you what you download. Check '
                'that your VPN’s config has port forwarding on.')
    return status.get('problem') or 'The VPN isn’t up yet, so nothing downloads until it is.'


def unneeded(needs):
    """The services no chosen kind needs: left out of the progress, and marked unneeded for the app, which leaves their
    rows out. Each run says it again, as a kind can be chosen, or no longer, since the last."""
    for service in sorted(ALL_NEEDED - needs):
        SECONDS.pop(service, None)
        SECONDS.pop(f'allow.{service}', None)
        event(service, 'skipped', 'The kinds of media chosen don’t need it.', unneeded=True)


def rest(services):
    """Each of these services that setup set up before, for a kind of media the server is no longer for: stopped, and
    kept from starting at login, with its program, settings and what it keeps left as they are, so choosing its kind
    again starts it as it was."""
    for service in sorted(services):
        path = AGENTS / f'local.media-manager.{service}.plist'
        if path.exists():
            stop_agent(service)
            path.unlink()


def building(service, version, name, how_long):
    """What setup is doing next: a build only when this version isn't built yet."""
    if answers().get('installed', {}).get(service) == version:
        return f'Setting up {name}.'
    return f'Building and setting up {name}, which takes {how_long}.'


# The Docker install, on Linux: each service a container from server/compose.yml, in the host's network so each is at
# 127.0.0.1 as on a Mac, and set up through its API by the same functions. Docker Engine and Tailscale are setup.sh's
# checks, as Homebrew is on a Mac; compose comes with the server's image. Setup itself never needs sudo.
PASSWORD_FILE = ROOT / 'password'
INSIDE = Path('/data')     # The media folder, as the containers see it.
CONTAINERS = {'jellyfin': 'jellyfin', 'radarr': 'radarr', 'sonarr': 'sonarr', 'prowlarr': 'prowlarr', 'seerr': 'seerr',
              'audiobookshelf': 'audiobookshelf', 'shelfmark': 'shelfmark', 'bazarr': 'bazarr',
              'front door': 'media-manager'}
DOWNLOADS = ('gluetun', 'qbittorrent', 'port-sync')     # compose.yml's downloads profile, with a VPN.
QBITTORRENT_CONF = DATA / 'qbittorrent/qBittorrent/qBittorrent.conf'     # Where linuxserver.io's image keeps it.
PROJECT = 'media-server'     # compose.yml's name, which Docker labels each of its containers with.
# Each folder a container is given, made before Docker would make it, as root.
FOLDERS = ('jellyfin/config', 'jellyfin/cache', 'radarr', 'sonarr', 'prowlarr', 'bazarr', 'seerr', 'audiobookshelf/config',
           'audiobookshelf/metadata', 'shelfmark')


def server_image():
    """The server's image, by the tag compose.yml gives it, built when no image has it: the tag changes with the
    Dockerfile. With buildx, which `--load` puts in Docker's own images whatever builder is chosen; without it, with
    Docker's older builder, which setup.sh says. The Dockerfile goes on stdin, with no folder: the older builder would
    send it all, the services' data and any file of theirs this user can't read included."""
    image = re.search(r'image: (media-manager-server:\S+)', (SERVER / 'compose.yml').read_text())[1]
    if subprocess.run(['docker', 'image', 'inspect', image], capture_output=True).returncode:
        buildx = subprocess.run(['docker', 'buildx', 'version'], capture_output=True).returncode == 0
        with (SERVER / 'Dockerfile').open('rb') as dockerfile:
            run('docker', *(('buildx', 'build', '--load') if buildx else ('build',)), '--tag', image, '-',
                stdin=dockerfile)
    return image


def compose(*arguments, tries=1):
    """docker compose from the server's image, as the helper runs it, in a container of its own: one compose for every
    change, as two versions reckon a container's settings differently, and one would make again what the other made.
    It runs as this user, in the docker socket's group, with the stack folder at its own path, so compose.yml's paths
    and .env read the same as in the helper's container, and with no variable from setup's environment, which would win
    over .env."""
    run('docker', 'run', '--rm', '--network', 'none', '--user', f'{os.getuid()}:{os.getgid()}',
        '--group-add', str(os.stat('/var/run/docker.sock').st_gid), '--volume', '/var/run/docker.sock:/var/run/docker.sock',
        '--volume', f'{ROOT}:{ROOT}', '--workdir', str(ROOT), '--env', f'HOME={STATE}', server_image(),
        'docker', 'compose', *arguments, stdin=subprocess.DEVNULL, tries=tries)


def docker_checks(downloads, needs):
    """No container or program setup didn't make holding a name or port that what's needed needs. setup.sh checked the
    room for everything."""
    listed = output('docker', 'ps', '-a', '--format', '{{.Names}}\t{{.Label "com.docker.compose.project"}}')
    projects = dict(line.split('\t', 1) for line in listed.splitlines() if '\t' in line)
    for service, port in PORTS.items():
        if service in ALL_NEEDED and service not in needs:
            continue
        name = CONTAINERS[service]
        if projects.get(name, PROJECT) != PROJECT:
            stop(f'Docker already has a container named {name}, which setup didn’t make. Remove or rename it, then run '
                 'setup again.')
        if answering(port) and name not in projects:
            stop(f'Another program is using port {port}, which {service.capitalize()} needs. Quit or remove it, then '
                 'run setup again.')
    for name in DOWNLOADS if downloads else ():
        if projects.get(name, PROJECT) != PROJECT:
            stop(f'Docker already has a container named {name}, which setup didn’t make. Remove or rename it, then run '
                 'setup again.')
    if downloads and answering(8080) and 'gluetun' not in projects:
        stop('Another program is using port 8080, which qBittorrent needs. Quit or remove it, then run setup again.')
    # Gluetun's proxy for search sites. A Gluetun from before it publishes no 8888, and compose couldn't start it again.
    if downloads and answering(8888) and not output('docker', 'port', 'gluetun', '8888/tcp'):
        stop('Another program is using port 8888, which the VPN’s proxy for search sites needs. Quit or remove it, then '
             'run setup again.')


def time_zone():
    return os.path.realpath('/etc/localtime').partition('/zoneinfo/')[2] or 'UTC'


def stack_files(media, keys, downloads, kinds, public):
    """compose.yml from this copy of the repository, and .env with what's this server's: its profiles start the
    containers the chosen kinds need, and with a VPN the downloads'. PUBLIC_PORT is the front door's public door, 0
    when it's closed; .env keeps it for the helper's compose too."""
    shutil.copy(SERVER / 'compose.yml', ROOT / 'compose.yml')
    for folder in FOLDERS:
        (DATA / folder).mkdir(parents=True, exist_ok=True)
    values = {'UID': os.getuid(), 'GID': os.getgid(), 'DOCKER_GID': os.stat('/var/run/docker.sock').st_gid,
              'TZ': time_zone(), 'STACK': ROOT, 'DATA': DATA, 'MEDIA': media, 'TAILSCALE': shutil.which('tailscale'),
              **{f'{app.upper()}_KEY': keys[app] for app in SERVARR},
              'PUBLIC_PORT': PUBLIC_DOOR if public else 0,
              'COMPOSE_PROFILES': ','.join([*kinds, *(['downloads'] if downloads else [])])}
    private(ROOT / '.env', ''.join(f"{name}='{value}'\n" for name, value in values.items()).encode())


def tailnet():
    """The front door on the tailnet, as install-frontdoor.sh puts it there on a Mac: over HTTPS at the ts.net name
    where the tailnet has its certificates, and as a TCP forward at the tailnet address. Before the services, so a
    Tailscale this user can't change stops setup at once."""
    tailscale = shutil.which('tailscale')
    try:
        status = json.loads(output(tailscale, 'status', '--json'))
    except ValueError:
        status = {}
    user = pwd.getpwuid(os.getuid()).pw_name
    if status.get('BackendState') != 'Running':
        stop(f'Tailscale isn’t signed in on this computer. Sign in with `sudo tailscale up --operator={user}`, using the '
             'account your phone will use, then run setup again.')
    https = status['Self']['DNSName'].rstrip('.') in (status.get('CertDomains') or [])
    for given in ([['--https=443', 'http://127.0.0.1:4171']] if https else []) + \
                 [['--tcp=4172', '--proxy-protocol=1', 'tcp://127.0.0.1:4172']]:
        if subprocess.run([tailscale, 'serve', '--bg', *given], capture_output=True).returncode:
            stop(f'Tailscale won’t let setup share the server on your tailnet. Run `sudo tailscale set --operator={user}` '
                 'once, then run setup again.')


def public_door():
    """The public door, for iPhones and iPads without Tailscale, on the internet with Tailscale Funnel, as
    install-frontdoor.sh opens it on a Mac: MEDIA_MANAGER_PUBLIC_PORT 8443 or 10000 opens it at the ts.net name on that
    port, empty closes it, and unset keeps what the last run chose. Funnel needs the tailnet's HTTPS certificates and
    its policy's funnel attribute for this computer; without them the door stays closed and setup says so. Its address,
    or ''."""
    was = answers().get('public') or ''
    port = os.environ.get('MEDIA_MANAGER_PUBLIC_PORT', was)
    if port and port not in FUNNEL_PORTS:
        stop('MEDIA_MANAGER_PUBLIC_PORT is 8443 or 10000, the ports Funnel offers besides serve’s 443.')
    tailscale = shutil.which('tailscale')

    def funnel(*given):     # Funnel waits for an attribute it doesn't have, so it's given 30 seconds.
        try:
            return not subprocess.run([tailscale, 'funnel', *given], capture_output=True, timeout=30).returncode
        except subprocess.TimeoutExpired:
            return False

    address = ''
    if port:
        status = json.loads(output(tailscale, 'status', '--json'))
        me = status['Self']
        name = me['DNSName'].rstrip('.')
        allowed = set(me.get('Capabilities') or []) | set(me.get('CapMap') or {})
        if name in (status.get('CertDomains') or []) and any(c == 'funnel' or c.endswith('/cap/funnel') for c in allowed) \
                and funnel('--bg', f'--https={port}', f'http://127.0.0.1:{PUBLIC_DOOR}'):
            address = f'https://{name}:{port}'
            say(f'iPhones and iPads without Tailscale reach the server at {address}.')
        else:
            say('Funnel isn’t on for this computer, so iPhones and iPads need Tailscale still. Turn on HTTPS certificates '
                'and Funnel for it in the Tailscale admin console (DNS, and Access controls’ nodeAttrs "funnel"), then run '
                'setup again.')
    if was and (was != port or not address):     # Turned off, moved, or no longer allowed: its old port closes.
        funnel(f'--https={was}', 'off')
    remember(public=port if address else '')
    return address


def front_door(name, public):
    """The helper, front door and port-sync in the state folder, where the server's image runs them, and the front
    door's settings from Tailscale (frontdoor.py --configure, run in that container, whose image Docker builds the first
    time), with the public door's address when it's open. The helper and front door stay where the server's are newer
    (newer_installed())."""
    for file in ('port-sync.py',) if newer_installed() else ('helper.py', 'frontdoor.py', 'port-sync.py'):
        shutil.copy(SERVER / file, STATE / file)
        (STATE / file).chmod(0o755)
    (STATE / 'server.json').write_text(json.dumps({'name': name}))
    compose('run', '--rm', '--no-deps', '-T', 'media-manager', 'python3', str(STATE / 'frontdoor.py'), '--configure',
            '--forwarded-port', '4172', *(['--public-url', public] if public else []))


def proton(config):
    """The config's private key, and the country of its server in Gluetun's list of Proton VPN's servers. Gluetun picks
    a server there with port forwarding, and the helper changes the country later."""
    text = config.read_text(errors='replace')
    key, peer = (re.findall(rf'^\s*{name}\s*=\s*(\S+)', text, re.M) for name in ('PrivateKey', 'PublicKey'))
    image = re.search(r'image: (qmcgaw/gluetun\S+)', (SERVER / 'compose.yml').read_text())[1]
    listed = subprocess.run(['docker', 'run', '--rm', image, 'format-servers', '-protonvpn', '-format', 'json'],
                            capture_output=True, text=True)
    if listed.returncode:
        with LOG.open('a') as log:
            log.write(listed.stderr)
        stop(f'Docker couldn’t run Gluetun, the VPN. What it said is at the end of {LOG}. Run setup again once it’s '
             'fixed.')
    country = next((server['country'] for server in json.loads(listed.stdout) if server.get('vpn') == 'wireguard'
                    and [server.get('wgpubkey')] == peer), None)
    if len(key) != 1 or not country:
        stop(f'{config} isn’t a Proton VPN WireGuard config. Download one from Proton VPN with port forwarding on, then '
             'run setup again.')
    return key[0], country


def vpn_files(key, country):
    """The key in a file of its own, which compose gives Gluetun as a secret, and gluetun.env, whose country the helper
    changes. Written only for a new config, so a country chosen in the apps stays."""
    private(ROOT / 'wireguard_private_key', f'{key}\n'.encode())
    private(ROOT / 'gluetun.env', (f'VPN_SERVICE_PROVIDER=protonvpn\nVPN_TYPE=wireguard\nSERVER_COUNTRIES={country}\n'
                                   'VPN_PORT_FORWARDING=on\nPORT_FORWARD_ONLY=on\n').encode())


# Gluetun's HTTP proxy, for Prowlarr's search sites set to use the VPN: inside Gluetun's network, so its connections and
# its name lookups go through the tunnel and nowhere else, and compose publishes it on 127.0.0.1 only. Stealth, so the
# sites get no proxy headers.
GLUETUN_PROXY = {'HTTPPROXY': 'on', 'HTTPPROXY_LISTENING_ADDRESS': ':8888', 'HTTPPROXY_STEALTH': 'on'}


def gluetun_proxy():
    """gluetun.env with the HTTP proxy's lines, added to one from before them; compose starts Gluetun again when they
    change."""
    path = ROOT / 'gluetun.env'
    if not path.exists():
        return
    lines = path.read_text().splitlines()
    kept = [line for line in lines if line.partition('=')[0] not in GLUETUN_PROXY]
    wanted = kept + [f'{key}={value}' for key, value in GLUETUN_PROXY.items()]
    if wanted != lines:
        private(path, ('\n'.join(wanted) + '\n').encode())


def vpn_ready(seconds=420):
    """Waits for the VPN to connect with a forwarded port, and port-sync to give qBittorrent that port and the tunnel,
    and returns the port. port-sync reconnects Gluetun after two minutes without a port, as one Proton server can refuse
    it and the next give it. Through docker exec, inside Gluetun's network, as port-sync and the helper ask them."""
    end = time.time() + seconds
    while time.time() < end:
        try:
            if output('docker', 'inspect', '-f', '{{.State.Health.Status}}', 'gluetun') == 'healthy':
                port = json.loads(output('docker', 'exec', 'gluetun', 'wget', '-q', '-O-', '-T', '4',
                                         'http://127.0.0.1:8000/v1/portforward'))['port']
                preferences = json.loads(output('docker', 'exec', 'qbittorrent', 'curl', '-fsS', '--max-time', '5',
                                                f'{QBITTORRENT}/api/v2/app/preferences'))
                if port and preferences['listen_port'] == port and preferences['current_network_interface'] == 'tun0':
                    return port
        except (ValueError, KeyError):
            pass     # Nothing answers while they start.
        time.sleep(5)
    stop(f'The VPN didn’t connect with a forwarded port within {seconds // 60} minutes, so the server can’t download yet. '
         '`docker logs gluetun` shows why. Check that the config is Proton VPN’s with port forwarding on, then run setup '
         'again.')


def docker_main():
    for folder in (DATA, STATE, LOGS):
        folder.mkdir(parents=True, exist_ok=True)
    DATA.chmod(0o700)     # Each service's own settings, with their keys, are this user's alone, as on a Mac.
    say('Setting up a Prism server on this computer.')
    media, name, config = questions()
    kinds = chosen_kinds()
    needs = needed(kinds)
    managers = [app for app in ('radarr', 'sonarr') if app in needs]     # Radarr for movies, Sonarr for shows.
    unneeded(needs)
    installed = answers().get('installed', {})
    downloads = bool(config) or 'qbittorrent' in installed or tunnel()     # Asked for now, or set up before.
    docker_checks(downloads, needs)
    remember(media=str(media), name=name)
    secret = password()
    vpn = proton(config) if config else None
    event('tailscale', 'running')     # Each step's events, as on a Mac, so a failure is put on the step it's about.
    tailnet()
    public = public_door()
    event('tailscale', 'done')
    say('Setup goes on by itself from here.')
    settings = {**saved_settings(), 'media': str(media), 'ffmpeg': '/usr/bin/ffmpeg', 'kinds': kinds,
                'docker': {'cli': '/usr/local/bin/docker', 'stack': str(ROOT), 'compose': ['-f', 'compose.yml']},
                'services': {service: f'docker:{CONTAINERS.get(service, service)}' for service in
                             ('jellyfin', *SERVARR, 'bazarr', 'seerr', 'audiobookshelf', 'shelfmark',
                              *(DOWNLOADS if downloads else ())) if service in needs or service not in ALL_NEEDED}}
    if downloads:
        settings.update(qbittorrent={'url': QBITTORRENT}, vpn={'kind': 'gluetun', 'env': str(ROOT / 'gluetun.env'),
                                                               'proxy': {'host': '127.0.0.1', 'port': 8888}})
    keys = {app: settings.get(app, {}).get('key') or secrets.token_hex(16) for app in (*SERVARR, 'bazarr', 'shelfmark')}
    for app in [*managers, 'prowlarr']:
        settings[app] = {'url': f'http://127.0.0.1:{SERVARR[app][1]}', 'key': keys[app]}
    if 'bazarr' in needs:
        settings['bazarr'] = {'url': BAZARR_URL, 'key': keys['bazarr']}
    write_settings(settings)     # Before .env and Bazarr's settings hold the keys, so a run that stops keeps them.
    if 'bazarr' in needs:
        bazarr_config(secret, keys['bazarr'], {app: keys[app] for app in managers})
    if 'shelfmark' in needs:     # Its settings, keys and the one password, for compose to give it.
        private(ROOT / 'shelfmark.env', ''.join(
            f'{name}={value}\n' for name, value in shelfmark_environment(
                keys['shelfmark'], keys['prowlarr'], secret, INSIDE / 'media/books', Path('/config')).items()).encode())
    if vpn:
        vpn_files(*vpn)
    if downloads:
        gluetun_proxy()
    if downloads and not QBITTORRENT_CONF.exists():
        QBITTORRENT_CONF.parent.mkdir(parents=True, exist_ok=True)
        private(QBITTORRENT_CONF, first_start(secret, media).encode())
    stack_files(media, keys, downloads, kinds, public)
    doing('services', 'Starting the services, which takes a few minutes the first time.')
    front_door(name, public)
    compose('up', '--detach', '--remove-orphans', '--quiet-pull', tries=3)     # Its pulls meet registries' refusals.
    # A kind the server is no longer for: its containers stopped, with their settings and what they keep, so choosing
    # it again starts them as they were. Docker doesn't start a container that was stopped when the computer starts.
    running = output('docker', 'ps', '--format', '{{.Names}}').split()
    resting = sorted(CONTAINERS[service] for service in ALL_NEEDED - needs if CONTAINERS[service] in running)
    if resting:
        run('docker', 'stop', *resting)
    if vpn and 'qbittorrent' in installed:     # Gluetun reads its key only as it starts.
        compose('up', '--detach', '--force-recreate', *DOWNLOADS)
    # On a run after the first, so they run the copies just made.
    compose('restart', 'media-manager', *(['port-sync'] if downloads else []))
    event('services', 'done')
    if 'jellyfin' in needs:
        doing('jellyfin', 'Setting up Jellyfin.')
        key = jellyfin_setup(secret, settings.get('jellyfin', {}).get('key'), None, kinds)     # It encodes in software.
        settings['jellyfin'] = {'url': JELLYFIN, 'key': key, 'streamPort': 8096}
        write_settings(settings)
        event('jellyfin', 'done')
    for app in [*managers, 'prowlarr']:
        doing(app, f'Setting up {SERVARR[app][0]}.')
        settings[app] = servarr_login(app, keys[app], secret)
        write_settings(settings)
        if app == 'prowlarr':
            prowlarr_apps(keys['prowlarr'], {app: keys[app] for app in managers})
        event(app, 'done')
    if 'bazarr' in needs:
        doing('bazarr', 'Setting up Bazarr.')
        bazarr_profile(keys['bazarr'])
        bazarr_apps(keys['bazarr'], {app: keys[app] for app in managers})
        event('bazarr', 'done')
    if 'seerr' in needs:
        doing('seerr', 'Setting up Seerr.')
        settings['seerr'] = seerr_setup(secret, {app: keys[app] for app in managers},
                                        {'radarr': INSIDE / 'media/movies', 'sonarr': INSIDE / 'media/shows'})
        write_settings(settings)
        event('seerr', 'done')
    if 'audiobookshelf' in needs:
        doing('audiobookshelf', 'Setting up Audiobookshelf.')
        settings['audiobookshelf'] = audiobookshelf_admin(secret)
        write_settings(settings)
        event('audiobookshelf', 'done')
    if 'shelfmark' in needs:
        doing('shelfmark', 'Setting up Shelfmark.')
        settings['shelfmark'] = shelfmark_admin(secret, keys['shelfmark'])
        write_settings(settings)
        event('shelfmark', 'done')
    folders(settings, {kind: INSIDE / 'media' / kind for kind in kinds}, needs)
    event('frontdoor', 'running')
    ready('The front door', 'http://127.0.0.1:4171/', 120)
    event('frontdoor', 'done')
    port = None
    if downloads:
        doing('qbittorrent', 'Connecting the VPN.')
        port = vpn_ready()
        for app in managers:
            download_client(app, keys[app], secret)
        remember(installed={**answers().get('installed', {}), 'qbittorrent': 'docker'})
        event('qbittorrent', 'done')
    else:
        event('qbittorrent', 'skipped', 'Downloads need a VPN.')
    finish(secret, downloads, name, port)


def main():
    for folder in (APPS, DATA, STATE, LOGS):
        folder.mkdir(parents=True, exist_ok=True)
    # Each service's own settings are this user's alone: Radarr, Sonarr, Prowlarr, Seerr and Bazarr write theirs, with
    # their keys, at the mode any new file gets (644).
    DATA.chmod(0o700)
    say('Setting up a Prism server on this Mac.')
    event('checks', 'running')
    checks()
    event('checks', 'done')
    media, name, config = questions()
    kinds = chosen_kinds()
    needs = needed(kinds)
    free(needs)
    unneeded(needs)
    media_check(media)
    installed = answers().get('installed', {})
    downloads = bool(config) or 'qbittorrent' in installed or tunnel()     # Asked for now, or set up before.
    if not downloads:     # Its build is most of a first run: counted until its skipped event, the bar would leap.
        SECONDS.pop('qbittorrent')
        SECONDS.pop('allow.qbittorrent')
    if downloads and 'qbittorrent' not in installed and answering(8080):
        stop('Another program is using port 8080, which qBittorrent needs. Quit or remove it, then run setup again.',
             'checks')
    remember(media=str(media), name=name)
    secret = password()
    if not APP:
        as_root(config)
    elif config == STATE / 'setup-vpn.conf':     # setup.sh's root step got this far only with the tunnel on it.
        config.unlink(missing_ok=True)
    sign_in()
    say('Setup goes on by itself from here.')
    say('As each service starts, macOS shows a notice and lists it in System Settings, under Login Items.')
    event('jellyfin' if 'jellyfin' in needs else 'prowlarr', 'running', 'Installing what the services run on.')
    # Homebrew's ffmpeg joins a book's files into one for the phones. Bazarr opens .rar subtitles with the first of unar,
    # unrar and 7z it finds, and without one on PATH runs the unrar in its release, which is an Intel program even in its
    # arm64 folder: on a Mac without Rosetta, as each new Mac comes, Bazarr then exits at every start.
    brew('node@22', 'ffmpeg', 'qrencode', *(('unar', BAZARR_PYTHON) if 'bazarr' in needs else ()),
         *(('uv', SHELFMARK_PYTHON) if 'shelfmark' in needs else ()))
    settings = {**saved_settings(), 'media': str(media), 'services': {}, 'ffmpeg': '/opt/homebrew/bin/ffmpeg',
                'kinds': kinds}
    managers = [app for app in ('radarr', 'sonarr') if app in needs]     # Radarr for movies, Sonarr for shows.
    if 'jellyfin' in needs:
        doing('jellyfin', 'Setting up Jellyfin.')
        settings['jellyfin'] = jellyfin(secret, settings.get('jellyfin', {}).get('key'), kinds)
        write_settings(settings)
        event('jellyfin', 'done')
    for app in [*managers, 'prowlarr']:
        doing(app, f'Setting up {SERVARR[app][0]}.')
        key = settings.get(app, {}).get('key') or secrets.token_hex(16)
        settings['services'][app], settings[app] = servarr(app, key, secret)
        write_settings(settings)
        if app == 'prowlarr':
            prowlarr_apps(settings['prowlarr']['key'], {app: settings[app]['key'] for app in managers})
        event(app, 'done')
    if 'bazarr' in needs:
        doing('bazarr', 'Setting up Bazarr.')
        key = settings.get('bazarr', {}).get('key') or secrets.token_hex(16)
        settings['bazarr'] = {'url': BAZARR_URL, 'key': key}
        write_settings(settings)     # Before Bazarr's own settings hold the key.
        settings['services']['bazarr'] = bazarr(secret, key, {app: settings[app]['key'] for app in managers})
        write_settings(settings)
        event('bazarr', 'done')
    if 'seerr' in needs:
        doing('seerr', building('seerr', SEERR[0], 'Seerr', 'a few minutes'))
        keys = {app: settings[app]['key'] for app in managers}
        settings['services']['seerr'], settings['seerr'] = seerr(secret, keys, media)
        write_settings(settings)
        event('seerr', 'done')
    if 'audiobookshelf' in needs:
        doing('audiobookshelf', building('audiobookshelf', ABS[0], 'Audiobookshelf', 'a few minutes'))
        settings['services']['audiobookshelf'], settings['audiobookshelf'] = audiobookshelf(secret)
        write_settings(settings)
        event('audiobookshelf', 'done')
    if 'shelfmark' in needs:
        doing('shelfmark', building('shelfmark', SHELFMARK[0], 'Shelfmark', 'a few minutes'))
        key = settings.get('shelfmark', {}).get('key') or secrets.token_hex(16)
        settings['services']['shelfmark'], settings['shelfmark'] = shelfmark(secret, key, settings['prowlarr']['key'],
                                                                             media)
        write_settings(settings)
        event('shelfmark', 'done')
    if downloads:
        doing('qbittorrent', building('qbittorrent', QBT[0], 'qBittorrent', 'several minutes'))
        settings['services']['qbittorrent'], settings['qbittorrent'] = qbittorrent(secret, media)
        settings['vpn'] = {'kind': 'wireguard', 'status': VPN_STATUS}
        proxy = site_proxy()
        if proxy:
            settings['services']['vpn-proxy'] = proxy
            settings['vpn']['proxy'] = {'host': '127.0.0.1', 'port': SITE_PROXY_PORT}
        write_settings(settings)
        for app in managers:
            download_client(app, settings[app]['key'], secret)
        event('qbittorrent', 'done')
    else:
        event('qbittorrent', 'skipped', 'Downloads need a VPN.')
    rest(ALL_NEEDED - needs)
    event('frontdoor', 'running', 'Setting up the front door, which your devices reach the server through.')
    install_helper(name)
    event('frontdoor', 'done')
    touches(settings, media, downloads, kinds)
    weekly_update()
    finish(secret, downloads, name)


STOPPED = 'Setup stopped. Run it again to carry on where it left off.'

if __name__ == '__main__':
    # Stop sends SIGINT to this process alone. A program started with it ignored would otherwise keep ignoring it.
    signal.signal(signal.SIGINT, signal.default_int_handler)
    try:
        if sys.argv[1:] == ['--update']:
            update_all()
        else:
            event('run', 'running', pid=os.getpid())
            docker_main() if LINUX else main()
    except KeyboardInterrupt:
        say()
        say(STOPPED)
        event(current, 'stopped')
        event('run', 'stopped', STOPPED)
        sys.exit(1)
    except Exception:
        with LOG.open('a') as log:
            traceback.print_exc(file=log)
        stop(f'Setup stopped on something it didn’t expect. The details are at the end of {LOG}. Run setup again to '
             'carry on where it left off.')
