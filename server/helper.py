#!/opt/homebrew/bin/python3
"""Prism's helper on the server: one JSON request on stdin, one JSON reply on stdout.

Every request must match ACTIONS exactly. Keys, passwords, magnet links, trackers and release links
stay on the server. Where each service is, its key, and which of the optional ones this server has come
from settings.json in the state folder. Only delete() removes files, and only for the plan the app was shown.
"""
import base64
import concurrent.futures
import contextlib
import datetime
import difflib
import fcntl
import gzip
import hashlib
import hmac
import html
import html.entities
import http.client
import http.cookiejar
import ipaddress
import json
import os
from pathlib import Path
import posixpath
import re
import secrets
import shutil
import signal
import socket
import sqlite3
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

RELEASE = 25     # Raise it with each change to this file. Setup keeps a newer installed copy (setup.py newer_installed()).
HOME = Path.home()
# Its own files: in the folder it is in, unless it's told another. It starts its workers by the same path.
STATE = Path(os.environ.get('MEDIA_MANAGER_HOME') or Path(__file__).resolve().parent)
# Every server has these. The rest are optional parts: a server without audiobookshelf has no books, and so on.
REQUIRED = ('media', 'services', 'prowlarr')     # Every server's: the rest are there for the kinds of media it's for.


def read_settings():
    """settings.json, written by setup (or by hand): the media folder, how each service runs, each one's address and
    key, and for a Docker install its CLI, stack folder and compose files. Mode 600, as the other private files here."""
    try:
        found = json.loads((STATE / 'settings.json').read_text())
        if all(key in found for key in REQUIRED):
            return found
    except (OSError, ValueError, TypeError):
        pass
    print(json.dumps({'ok': False, 'message': 'This server’s settings file is missing or incomplete. Run setup again.'}))
    sys.exit(1)


SETTINGS = read_settings()
# The kinds of media this server is for, as setup was last told (settings' kinds), each only while the service it can't
# be without is set up: Radarr for movies, Sonarr for shows, Audiobookshelf for books. A server set up before setup
# asked names none, and is for each kind whose service it has. A kind setup was told to leave out
# keeps its services' settings, as setup keeps them for when it's chosen again, and is left out here all the same.
MEDIA_KINDS = {'movies': 'radarr', 'shows': 'sonarr', 'books': 'audiobookshelf'}
OFFERED = tuple(kind for kind, service in MEDIA_KINDS.items() if service in SETTINGS
                and (not isinstance(SETTINGS.get('kinds'), list) or kind in SETTINGS['kinds']))
VIDEO = 'movies' in OFFERED or 'shows' in OFFERED     # Jellyfin, Seerr and Bazarr are for these.
MANAGED = tuple(MEDIA_KINDS[kind] for kind in ('movies', 'shows') if kind in OFFERED)     # Radarr, Sonarr or both.
TYPE_KINDS = {'movie': 'movies', 'tv': 'shows'}     # Seerr's and TMDB's names for them.
# The services a kind brings, by the kinds that need them. One of a kind the server isn't for is left out, as setup
# stopped it.
SERVICE_KINDS = {'jellyfin': ('movies', 'shows'), 'radarr': ('movies',), 'sonarr': ('shows',),
                 'seerr': ('movies', 'shows'), 'bazarr': ('movies', 'shows'), 'audiobookshelf': ('books',),
                 'shelfmark': ('books',)}
# Each service by the id the apps know, in the order Server Details lists them: "docker:<container>" or
# "launchd:<label>".
SERVICES = {name: how for name, how in SETTINGS['services'].items()
            if name not in SERVICE_KINDS or set(SERVICE_KINDS[name]) & set(OFFERED)}
DOCKER_INSTALL = SETTINGS.get('docker')     # Only a Docker install has these.
STACK = Path(DOCKER_INSTALL['stack']) if DOCKER_INSTALL else None     # The compose files' folder, where `docker compose` runs.
COMPOSE = [DOCKER_INSTALL['cli'], 'compose', *DOCKER_INSTALL['compose']] if DOCKER_INSTALL else []
VPN = SETTINGS.get('vpn')     # Gluetun in Docker, or the WireGuard tunnel's daemon.
# Where Prowlarr reaches the VPN's proxy, {'host', 'port'}: Gluetun's HTTP proxy in Docker, vpn-proxy.py beside the
# WireGuard tunnel. Setup sets it; a server without it can't send search sites through the VPN.
SITE_PROXY = (VPN or {}).get('proxy')
ENV_FILE = Path(VPN['env']) if VPN and VPN['kind'] == 'gluetun' else None     # Gluetun's login and country.
VPN_STATE = STATE / 'vpn-change.json'
MAX_RATE = 1_000_000_000
DATA = Path(SETTINGS['media'])     # /data in the containers
# The book library. Audiobookshelf names its files /data/media/books/... in Docker, and as they are on a Mac.
BOOK_LIBRARY = DATA / ('media/books' if DOCKER_INSTALL else 'books')
AUDIOBOOKSHELF = (SETTINGS.get('audiobookshelf') or {}).get('url') if 'books' in OFFERED else None
BAZARR = SETTINGS.get('bazarr') if VIDEO else None     # Its address and key, where setup installed it.
SELECTOR = SETTINGS.get('selector')     # A media selector's status file and LaunchAgent, where the server has one.


class Refused(Exception):
    """A message the app can show."""


# qBittorrent, Radarr's and Sonarr's queues and the VPN's state, as the Downloads menu reads them (its script keeps its
# own copy; tests/server_checks.py compares the two where it is installed)

DOCKER = [DOCKER_INSTALL['cli']] if DOCKER_INSTALL else []
APPS = {app: name for app, name in (('radarr', 'Movies'), ('sonarr', 'TV')) if app in MANAGED}
BOOKS = {'books': 'book', 'audiobooks': 'headphones'}  # category -> icon
HASH = re.compile(r'(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{64})\Z')
TORRENT_FIELDS = ('name', 'state', 'progress', 'dlspeed', 'upspeed', 'eta',
                  'size', 'total_size', 'completed', 'amount_left', 'category',
                  'completion_on', 'added_on', 'num_seeds', 'content_path')
SERVER_FIELDS = ('dl_info_speed', 'up_info_speed', 'dl_rate_limit',
                 'up_rate_limit', 'use_alt_speed_limits', 'connection_status')


def run(args):
    return subprocess.run(args, check=True, capture_output=True, text=True,
                          timeout=7).stdout


def runs_as(id):
    """How a service runs: ('docker', its container) or ('launchd', its label)."""
    kind, _, name = SERVICES[id].partition(':')
    return kind, name


def stack_off():
    """A Docker install's stack switched off by hand."""
    return bool(STACK and (STACK / '.stack-disabled').exists())


def qbit(endpoint, data=None, timeout=3):
    """qBittorrent's Web API, reached from where its bypass for localhost lets in calls without a login: inside its
    container, or on this Mac. A failed call raises, either way, and the caller says qBittorrent isn't answering."""
    url = SETTINGS['qbittorrent']['url'] + '/api/v2/' + endpoint
    kind, name = runs_as('qbittorrent')
    if kind == 'docker':
        args = DOCKER + ['exec', name, 'curl', '-fsS', '--max-time', str(timeout)]
        if data is not None:
            args += ['-X', 'POST', '--data', urllib.parse.urlencode(data)]
        output = run(args + [url])
    else:
        sent = urllib.parse.urlencode(data).encode() if data is not None else None
        with urllib.request.urlopen(urllib.request.Request(url, data=sent), timeout=timeout) as response:
            output = response.read().decode()
    return json.loads(output) if output.strip() else None


def torrent_list():
    """qBittorrent's downloads. qBittorrent runs only behind the VPN, so a server without one has none."""
    return (qbit('torrents/info') or []) if 'qbittorrent' in SETTINGS else []


def manager(app):
    key = SETTINGS[app]['key']
    if not key:
        raise ValueError('Missing API key')
    def get(path):
        request = urllib.request.Request(f"{SETTINGS[app]['url']}/api/v3/{path}",
                                         headers={'X-Api-Key': key})
        with urllib.request.urlopen(request, timeout=2) as response:
            return json.load(response)['records']
    include = 'includeMovie=true&includeSeries=true&includeEpisode=true'
    queue = get('queue?page=1&pageSize=100&' + include)
    history = get('history?page=1&pageSize=25&sortKey=date&sortDirection=descending&eventType=3&' + include)
    # Never retain history data: grabbed URLs can contain API keys.
    # A queue record's id is what Search Again asks Radarr or Sonarr to drop; its indexer's name is for a download's page.
    keep = ('id', 'downloadId', 'title', 'status', 'trackedDownloadStatus',
            'trackedDownloadState', 'statusMessages', 'quality', 'movie',
            'series', 'episode', 'eventType', 'date', 'indexer')
    def clean(row):
        result = {k: row[k] for k in keep if k in row}
        for kind, fields in [('movie', ('title', 'year', 'titleSlug')),
                             ('series', ('title', 'titleSlug')),
                             ('episode', ('seasonNumber', 'episodeNumber'))]:
            if kind in result:
                item = row[kind]
                result[kind] = {k: item[k] for k in fields if k in item} if isinstance(item, dict) else {}
        return result
    return {'queue': [clean(r) for r in queue],
            'recent': [clean(r) for r in history
                       if r.get('eventType') == 'downloadFolderImported']}


def tunnel():
    """The WireGuard tunnel's daemon writes this every loop (server/vpn.py lists its fields). A file older than
    two minutes means the daemon has stopped, so the tunnel reads as down."""
    try:
        status = json.loads(Path(VPN['status']).read_text())
    except (OSError, ValueError):
        status = {}
    if time.time() - (status.get('updated') or 0) > 120:
        status['up'] = False
    return {'up': bool(status.get('up')), 'address': status.get('address'), 'interface': status.get('interface'),
            'port': status.get('port') or 0, 'problem': status.get('problem')}


def vpn_status():
    """Whether the tunnel is up, and whether qBittorrent is inside it: in Gluetun's network, or bound to the WireGuard
    tunnel's utun by name with no address, which would win over the name (the daemon binds it to an address that never
    exists while the tunnel is down)."""
    if VPN['kind'] == 'wireguard':
        status = tunnel()
        try:
            preferences = qbit('app/preferences')
            bound = preferences['current_network_interface'] == status['interface'] and \
                not preferences['current_interface_address']
        except (OSError, ValueError, KeyError, TypeError):
            bound = False
        return {'healthy': status['up'], 'namespace_ok': bool(status['interface']) and bound, 'problem': status['problem']}
    fmt = ('{"id":"{{.Id}}","running":{{.State.Running}},'
           '"health":"{{if .State.Health}}{{.State.Health.Status}}{{end}}",'
           '"network":"{{.HostConfig.NetworkMode}}"}')
    rows = [json.loads(s) for s in run(DOCKER + ['inspect', '--format', fmt,
                                               'gluetun', 'qbittorrent']).splitlines()]
    vpn, client = rows
    return {'healthy': vpn['running'] and vpn['health'] == 'healthy',
            'namespace_ok': client['network'] == 'container:' + vpn['id']}


def collect():
    result = {'time': time.time(), 'torrents': {}, 'server_state': {},
              'queues': {}, 'recent': {}, 'vpn': {}, 'errors': {}}
    jobs = {**({'downloads': lambda: qbit('sync/maindata?rid=0')} if 'qbittorrent' in SETTINGS else {}),
            **({'vpn': vpn_status} if VPN else {}),
            **{app: lambda a=app: manager(a) for app in APPS}}
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        futures = {name: pool.submit(fn) for name, fn in jobs.items()}
        for name, future in futures.items():
            try:
                value = future.result()
                if name == 'downloads':
                    if not value.get('full_update'):
                        raise ValueError('Expected a complete download snapshot')
                    result['torrents'] = {h: {k: t[k] for k in TORRENT_FIELDS if k in t}
                                          for h, t in value.get('torrents', {}).items()}
                    result['server_state'] = {k: value['server_state'].get(k) for k in SERVER_FIELDS}
                elif name == 'vpn':
                    result['vpn'] = value
                else:
                    result['queues'][name] = value['queue']
                    result['recent'][name] = value['recent']
            except (OSError, ValueError, KeyError, ET.ParseError, subprocess.SubprocessError) as error:
                result['errors'][name] = type(error).__name__
    mounted = DATA.is_dir()
    result['storage'] = {'mounted': mounted, 'free': 0}
    if mounted:
        try:
            stat = os.statvfs(DATA)
            result['storage']['free'] = stat.f_bavail * stat.f_frsize
        except OSError:
            result['storage']['mounted'] = False
    status = Path(SELECTOR['status']) if SELECTOR else None
    if status and status.exists():
        try:
            result['selector'] = json.loads(status.read_text())
        except (OSError, ValueError):
            result['selector'] = {'health': 'blocked', 'reason': 'Selection status unavailable', 'updated': 0, 'jobs': []}
    return result


def safe(value):
    text = re.sub(r'[\x00-\x1f\x7f|]', ' ', str(value))
    return re.sub(r'\s+', ' ', text).strip()


def size(value):
    value = max(0, float(value or 0))
    for unit in ('B', 'KB', 'MB', 'GB', 'TB'):
        if value < 1000 or unit == 'TB':
            return f'{value:.0f} {unit}' if unit in ('B', 'KB') else f'{value:.1f} {unit}'
        value /= 1000


def rate(value):
    return size(value) + '/s'


def eta(seconds):
    seconds = int(seconds or 0)
    if seconds <= 0 or seconds >= 8640000:
        return None
    if seconds < 60:
        return 'less than 1 min left'
    hours, minutes = divmod((seconds + 59) // 60, 60)
    if hours >= 24:
        return 'about 1 day left' if hours == 24 else f'about {(hours + 23) // 24} days left'
    return 'about ' + ' '.join([f'{hours} hr'] * (hours > 0) + [f'{minutes} min'] * (minutes > 0)) + ' left'


def download_title(row, fallback):
    movie = row.get('movie') or {}
    if movie.get('title'):
        return f"{movie['title']} ({movie['year']})" if movie.get('year') else movie['title']
    series, episode = row.get('series') or {}, row.get('episode') or {}
    if series.get('title'):
        suffix = f" · S{episode['seasonNumber']:02d}E{episode['episodeNumber']:02d}" if 'episodeNumber' in episode else ''
        return series['title'] + suffix
    clean = re.sub(r'\.', ' ', fallback)
    match = re.search(r'^(.+?)(?:[ (]((?:19|20)\d{2})[ )]|\b(S\d{2}E\d{2})\b)', clean, re.I)
    if match:
        return match[1].strip() + (f' ({match[2]})' if match[2] else ' · ' + match[3].upper())
    return re.split(r'\s(?:\[|2160p|1080p|720p|WEB|BluRay)', clean, maxsplit=1, flags=re.I)[0].strip()


def paused(t):
    return t.get('state', '').startswith(('stopped', 'paused'))


def needs_import(t):
    return t.get('category') in ('radarr', 'tv-sonarr') and t.get('completion_on', 0) > time.time() - 86400


# Checks on what the app sends

def whole(low, high):
    return lambda value: type(value) is int and low <= value <= high


def number(low, high):
    return lambda value: type(value) in (int, float) and low <= value <= high


def text(longest):
    return lambda value: isinstance(value, str) and 0 < len(value.strip()) and len(value) <= longest


def one_of(*allowed):
    return lambda value: isinstance(value, str) and value in allowed


def a_hash(value):
    return isinstance(value, str) and HASH.fullmatch(value) is not None


def hashes(value):
    return isinstance(value, list) and 0 < len(value) <= 200 and all(map(a_hash, value))


def indexes(value):
    return isinstance(value, list) and 0 < len(value) <= 5000 and all(map(whole(0, 100_000), value))


def optional(check):
    return lambda value: value is None or check(value)


def arr(app, path, timeout=5):
    request = urllib.request.Request(f"{SETTINGS[app]['url']}/api/v3/{path}", headers={'X-Api-Key': SETTINGS[app]['key']})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.load(response)


def prowlarr(path):
    request = urllib.request.Request(f"{SETTINGS['prowlarr']['url']}/api/v1/{path}",
                                     headers={'X-Api-Key': SETTINGS['prowlarr']['key']})
    with urllib.request.urlopen(request, timeout=4) as response:
        return json.load(response)


# Downloads

def describe(h, t, lookup, imported, errors):
    """The same title and state rules as render() in the menu's script; tests/server_checks.py compares them."""
    app, row = lookup.get(h, imported.get(h, (None, {})))
    state, complete = t.get('state', ''), float(t.get('progress', 0)) >= 1
    problem = row.get('trackedDownloadStatus') in ('warning', 'error') and h in lookup
    pending = complete and (h in lookup or (needs_import(t) and h not in imported))
    name = t.get('name', 'Download')
    title = name if t.get('category') in BOOKS else download_title(row, name)
    group = 'active'
    if problem:
        group, detail = 'problem', 'Import needs attention'
    elif state in ('error', 'missingFiles'):
        group, detail = 'problem', 'Files missing' if state == 'missingFiles' else 'Download error'
    elif state.startswith('checking'):
        detail = 'Checking files'
    elif complete and pending:
        manager = 'sonarr' if t.get('category') == 'tv-sonarr' else 'radarr'
        detail = ('Import status unavailable' if manager in errors else
                  'Waiting for library import' if h in lookup else 'Downloaded · import unconfirmed')
    elif complete:
        group = 'finished'
        detail = 'Sharing' if not paused(t) else 'In your library' if h in imported else 'Finished'
    elif paused(t):
        group, detail = 'paused', 'Paused'
    elif state in ('metaDL', 'forcedMetaDL'):
        detail = 'Getting torrent details'
    elif state == 'queuedDL':
        detail = 'Queued'
    elif state == 'stalledDL':
        detail = 'Waiting for peers'
    else:
        detail = rate(t.get('dlspeed'))
        remaining = eta(t.get('eta'))
        if remaining and t.get('dlspeed', 0) > 0:
            detail += ' · ' + remaining
    messages = [m for s in (row.get('statusMessages') or [])[:2] for m in s.get('messages', [])[:2]] if problem else []
    return app, row, title, group, detail, [safe(m)[:300] for m in messages]


def rows(snapshot, extra=None, notes=None):
    """`notes`: by hash, why a download is a lesser copy (lesser_notes())."""
    lookup, imported = {}, {}
    for target, source in ((lookup, snapshot['queues']), (imported, snapshot['recent'])):
        for app, records in source.items():
            for record in records:
                target.setdefault(str(record.get('downloadId', '')).lower(), (app, record))
    result = []
    for h, t in snapshot['torrents'].items():
        if t.get('category') == 'selector-probe':
            continue
        app, row, title, group, detail, messages = describe(h, t, lookup, imported, snapshot['errors'])
        more = (extra or {}).get(h, {})
        # The selector notes a copy by the hash it took, which for a hybrid torrent can be the one qBittorrent doesn't list it by.
        note = next((notes[i] for i in sorted({h} | {str(more.get(k) or '').lower()[:40] for k in ('infohash_v1', 'infohash_v2')})
                     if i and notes and notes.get(i)), '')
        result.append({
            'hash': h, 'title': safe(title), 'name': safe(t.get('name', '')),
            'kind': {'radarr': 'movie', 'tv-sonarr': 'tv', 'books': 'book',
                     'audiobooks': 'audiobook'}.get(t.get('category'), 'other'),
            'group': group, 'detail': detail, 'messages': messages, 'paused': paused(t),
            'progress': float(t.get('progress', 0)), 'size': int(t.get('size') or t.get('total_size') or 0),
            'downloadSpeed': int(t.get('dlspeed') or 0), 'uploadSpeed': int(t.get('upspeed') or 0),
            'added': int(t.get('added_on') or 0), 'seeds': int(t.get('num_seeds') or 0),
            'peers': int(more.get('num_leechs') or 0), 'ratio': float(more.get('ratio') or 0),
            'downloadLimit': max(0, int(more.get('dl_limit') or 0)),
            'uploadLimit': max(0, int(more.get('up_limit') or 0)),
            'queuePosition': max(0, int(more.get('priority') or 0)), 'completed': finished_at(t, more),
            **({'note': note} if note else {})})
    return result


def finished_at(t, more):
    """When qBittorrent finished it, as seconds since 1970, or 0 while it hasn't: it says -1 (once 0 or 2^32 - 1) for none."""
    for stamp in (t.get('completion_on'), more.get('completion_on')):
        if isinstance(stamp, (int, float)) and not isinstance(stamp, bool) and 1_000_000_000 < stamp < 4_000_000_000:
            return int(stamp)
    return 0


def downloads():
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        snapshot, info = pool.submit(collect), pool.submit(torrent_list)
        snapshot = snapshot.result()
        if 'downloads' in snapshot['errors']:
            raise Refused('qBittorrent is not answering.')
        extra = {t['hash']: t for t in info.result()}
    server, vpn, storage = snapshot['server_state'], snapshot['vpn'], snapshot['storage']
    warnings = []
    if not storage['mounted']:
        warnings.append('The media drive is disconnected.')
    elif storage['free'] < 20_000_000_000:
        warnings.append('The media drive is almost full.')
    if VPN and not (vpn.get('healthy') and vpn.get('namespace_ok')):
        warnings.append(vpn.get('problem') or 'The VPN needs attention.')
    warnings += [f'{APPS[app]} import status is unavailable.' for app in APPS if app in snapshot['errors']]
    selector = snapshot.get('selector', {})
    if selector and time.time() - selector.get('updated', 0) > 600:
        warnings.append('The media selector is offline.')
    try:
        found = finding(extra, queues=snapshot['queues'])
    except Exception:     # The list never waits on the selector: without it, the rows are only qBittorrent's.
        found = []
    # Devices asking to join ride on the list every app already polls, so the ones that can allow them see them.
    asking_now = waiting_to_join()
    notes = {}
    with contextlib.suppress(Exception):     # As finding(): the list never waits on the selector.
        notes = lesser_notes(selector_settled())
    reply = {'downloads': clear_finished(rows(snapshot, extra, notes), extra), 'finding': found, 'warnings': warnings, 'freeSpace': storage['free'],
             'downloadSpeed': int(server.get('dl_info_speed') or 0),
             'uploadSpeed': int(server.get('up_info_speed') or 0), **({'joining': asking_now} if asking_now else {})}
    return reply


# Clearing finished downloads. The person chooses how many days after it finishes a download leaves the list: never,
# until they do. It leaves as Remove takes it: qBittorrent stops listing it and its files stay, so the library keeps
# every one. Where its files are is noted first (cleared.json), so deleting its movie or show later still takes them.

CLEAR_FINISHED = STATE / 'clear-finished.json'
CLEAR_DAYS = (0, 7, 30, 90)     # 0 is never.


def clear_finished_days():
    try:
        days = json.loads(CLEAR_FINISHED.read_text()).get('days')
    except (OSError, ValueError, AttributeError):
        return 0
    return days if type(days) is int and days in CLEAR_DAYS else 0


def to_clear(listed, days, now=None):
    """The finished downloads that have stopped and finished more than `days` days ago. Never one still sharing, so a
    tracker's seeding time is kept; never one waiting for its import or with a problem, which are not in the finished group;
    never a book or an audiobook, whose finished downloads stay stopped and kept."""
    if not days:
        return []
    cutoff = (now or time.time()) - days * 86400
    return [r for r in listed if r['group'] == 'finished' and r['paused'] and r['progress'] >= 1
            and r['kind'] not in ('book', 'audiobook') and 0 < (r.get('completed') or r['added']) < cutoff]


def clear_finished(listed, torrents):
    """Runs on each read of the list, which every app makes, so the rule holds without a timer. `torrents` is
    qBittorrent's own list by hash, which says where each one's files are. The list never fails for qBittorrent
    refusing, or for the note of where the files are failing to save: nothing is cleared then, and the next read tries
    again. Any other error is a mistake here, and fails the list, so it shows."""
    # Only one whose files qBittorrent names leaves, so none leaves without its note.
    old = [r for r in to_clear(listed, clear_finished_days()) if (torrents.get(r['hash']) or {}).get('content_path')]
    if not old:
        return listed
    try:
        note_cleared([torrents[r['hash']] for r in old])     # First, so a failed note clears nothing.
        qbit('torrents/delete', {'hashes': '|'.join(r['hash'] for r in old), 'deleteFiles': 'false'})
    except (OSError, ValueError, subprocess.SubprocessError):
        return listed
    gone = {r['hash'] for r in old}
    return [r for r in listed if r['hash'] not in gone]


CLEARED = STATE / 'cleared.json'


def download_on_drive(inside):
    """A path as Radarr, Sonarr or qBittorrent give it (/data/... in Docker), on this Mac's drive."""
    return DATA / str(inside or '').removeprefix('/data/')


def cleared():
    """The downloads taken off the list, by clearing or Remove, with their files still on the drive: by hash, where
    qBittorrent kept their files (content_path) and the folder it saved them in, their name, size and category."""
    try:
        noted = json.loads(CLEARED.read_text())
    except (OSError, ValueError):
        return {}
    return noted if isinstance(noted, dict) else {}


def write_cleared(change):
    """Changes the note under its own lock, as two reads of the list can clear at once. Entries whose files have gone are
    dropped, so the note stays as long as there are files to find."""
    with (STATE / 'cleared.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        noted = change(cleared())
        noted = {h: e for h, e in noted.items() if isinstance(e, dict) and download_on_drive(e.get('path')).exists()}
        with tempfile.NamedTemporaryFile('w', dir=STATE, prefix='.cleared.', delete=False) as file:
            json.dump(noted, file)
        os.replace(file.name, CLEARED)


def note_cleared(torrents):
    """Notes where these downloads' files are, before qBittorrent stops listing them."""
    found = {t['hash']: {'path': t['content_path'], 'save': t.get('save_path') or '', 'name': t.get('name') or '',
                         'category': t.get('category') or '', 'size': int(t.get('size') or t.get('total_size') or 0)}
             for t in torrents if t.get('content_path')}
    if found:
        write_cleared(lambda noted: noted | found)


def set_clear_finished(days):
    with tempfile.NamedTemporaryFile('w', dir=STATE, prefix='.clear-finished.', delete=False) as file:
        json.dump({'days': days}, file)
    os.replace(file.name, CLEAR_FINISHED)
    return settings()


# What the selector does before a title is a download qBittorrent lists. A request is found a copy by the selector:
# it searches, tries up to three copies as test downloads (category selector-probe, which the list leaves out), moves
# the best one and has Radarr or Sonarr grab it. That takes minutes, and a title waits its turn behind the others.

FINDING = ('waiting', 'searching', 'probing', 'moving', 'grabbing', 'cooldown')
STOPPED = ('removed', 'failed', 'attention')     # The selector stopped looking, and won't start again by itself.
WORKING = ('searching', 'probing', 'moving', 'grabbing')     # One job at a time is in one of these.
FIRST = ('probing', 'moving', 'grabbing', 'searching', 'waiting', 'cooldown', 'stopped')     # A season row shows the first.
FINDING_TITLES = STATE / 'finding-titles.json'


def when(stamp):
    """A time the selector wrote, as seconds since 1970, or 0: a number, or an ISO time in UTC or with its offset."""
    if isinstance(stamp, (int, float)) and not isinstance(stamp, bool):
        return float(stamp) if stamp > 1_000_000_000 else 0.0
    try:
        found = datetime.datetime.fromisoformat(str(stamp).replace('Z', '+00:00'))
    except ValueError:
        return 0.0
    return (found if found.tzinfo else found.replace(tzinfo=datetime.timezone.utc)).timestamp()


def finding_titles(keys):
    """For each job's key, what Radarr or Sonarr says of its title: its name, poster and IDs, whether it has a file, and
    an episode's show and place. Kept a minute in the state folder: the list is read every 5 seconds."""
    try:
        kept = json.loads(FINDING_TITLES.read_text())
    except (OSError, ValueError):
        kept = {}
    if time.time() - kept.get('time', 0) < 60 and set(keys) <= kept.get('titles', {}).keys():
        return kept['titles']
    titles = {}
    movies = [k for k in keys if k.startswith('movie:')]
    episodes = [k.removeprefix('tv:') for k in keys if k.startswith('tv:')]

    def movie(key):
        with contextlib.suppress(OSError, ValueError, KeyError, TypeError):
            item = arr('radarr', 'movie/' + key.removeprefix('movie:'))
            titles[key] = {'title': safe(item['title']), 'picture': poster(item), 'hasFile': bool(item.get('hasFile')),
                           'tmdbId': media_id(item.get('tmdbId')), 'tvdbId': None, 'show': None, 'season': None, 'episode': None}

    def shows():
        with contextlib.suppress(OSError, ValueError, KeyError, TypeError):
            found = arr('sonarr', 'episode?' + '&'.join('episodeIds=' + e for e in episodes))
            series = {}
            for show_id in {e['seriesId'] for e in found}:
                with contextlib.suppress(OSError, ValueError, KeyError, TypeError):
                    series[show_id] = arr('sonarr', f'series/{show_id}')
            for e in found:
                show = series.get(e['seriesId'])
                if show:
                    titles[f"tv:{e['id']}"] = {
                        'title': safe(show['title']), 'picture': poster(show), 'hasFile': bool(e.get('hasFile')),
                        'tmdbId': media_id(show.get('tmdbId')), 'tvdbId': media_id(show.get('tvdbId')), 'show': show['id'],
                        'season': int(e.get('seasonNumber') or 0), 'episode': int(e.get('episodeNumber') or 0)}

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        for done in [pool.submit(movie, k) for k in movies] + ([pool.submit(shows)] if episodes else []):
            done.result()
    with contextlib.suppress(OSError):
        FINDING_TITLES.write_text(json.dumps({'time': time.time(), 'titles': titles}))
    return titles


def finding(torrents, jobs=None, queues=None):
    """The titles the selector is finding a copy of that are not yet downloads in the list: a row for each movie, and
    for each season of a show, with what it is doing, how many copies it is trying and how fast they come, and when it
    took none, why (`why`, in the selector's words for a person). A 4K copy of a movie the library has, and a better copy
    of one that came as a lesser copy (`better`), show only while they are being looked for; a title the selector stopped looking for shows
    while it still has no file, for two weeks. `jobs` are the selector's, from its status file unless given; `queues`
    are Radarr's and Sonarr's: a title they are downloading is a download in the list, though the selector may not have
    said so yet."""
    if jobs is None:
        jobs = selector_jobs()
    now = time.time()
    jobs = [j for j in jobs if isinstance(j, dict) and re.fullmatch(r'(movie|tv):\d+', str(j.get('key')))]
    # The one it is busy with, which the others wait behind, until its download has started.
    working = next((j for j in jobs if j.get('state') in WORKING + ('finalizing',)), None)
    # A test download paused in qBittorrent holds the selector up until it is resumed, and the app doesn't list it.
    jobs = [{**j, 'state': 'attention'} if j.get('state') == 'paused' and not j.get('hash') else j for j in jobs]
    jobs = [j for j in jobs if j.get('state') in FINDING or (j.get('state') in STOPPED and now - when(j.get('updated')) < 14 * 86400)]
    if not jobs:
        return []
    # A grab is shown once Radarr or Sonarr is downloading it, or qBittorrent has it under any of its hashes: a hybrid
    # torrent is listed by its v2 hash.
    queued = {f"movie:{r.get('movieId')}" for r in (queues or {}).get('radarr', [])} \
        | {f"tv:{r.get('episodeId')}" for r in (queues or {}).get('sonarr', [])}
    listed = {str(t.get(k) or '').lower()[:40] for t in torrents.values() if t.get('category') != 'selector-probe'
              for k in ('hash', 'infohash_v1', 'infohash_v2')} - {''}
    jobs = [j for j in jobs if not (j['state'] == 'grabbing' and (j['key'] in queued or str(j.get('hash') or '').lower() in listed))]
    # Test downloads are kept in a folder named for their job: selector-probes/movie-67, selector-probes/tv-202.
    trying = {}
    for t in torrents.values():
        place = re.search(r'/selector-probes/(movie|tv)-(\d+)(?:/|$)', f"{t.get('save_path') or ''}/{t.get('content_path') or ''}")
        if t.get('category') == 'selector-probe' and place and not paused(t):
            copies = trying.setdefault(f'{place[1]}:{place[2]}', {'copies': 0, 'speed': 0})
            copies['copies'] += 1
            copies['speed'] += int(t.get('dlspeed') or 0)
    unfinished = sum(1 for t in torrents.values() if t.get('category') in ('radarr', 'tv-sonarr') and float(t.get('progress', 0)) < 1)
    titles = finding_titles(sorted({j['key'] for j in jobs} | ({working['key']} if working else set())))
    busy = titles.get(working['key']) if working else None
    after = (busy['title'] if busy else safe(str(working.get('title') or ''))) if working else ''
    after_upgrade = bool(busy and working['key'].startswith('movie:') and busy['hasFile']) and not working.get('better')
    rows = {}
    for job in jobs:
        key, state = job['key'], job['state']
        known = titles.get(key)
        stopped = state in STOPPED
        if known is None and (stopped or state in ('waiting', 'cooldown')):
            continue     # Radarr or Sonarr didn't say: it may be a 4K copy, or a title that has since come.
        better = job.get('better') is True     # A better copy of a lesser one in the library.
        upgrade = bool(known and key.startswith('movie:') and known['hasFile']) and not better
        if ((upgrade or better) and state in ('waiting', 'cooldown')) or (stopped and (upgrade or better or (known and known['hasFile']))):
            continue
        next_time = when(job.get('next'))
        waits = '' if state != 'waiting' else 'retry' if next_time > now else 'downloads' if unfinished >= 4 else 'turn'
        row = {'id': key, 'kind': 'tv' if key.startswith('tv:') else 'movie', 'state': 'stopped' if stopped else state,
               'title': known['title'] if known else safe(re.sub(r'\s+S\d+E\d+$', '', str(job.get('title') or 'Request'))),
               'picture': known and known['picture'], 'tmdbId': known and known['tmdbId'], 'tvdbId': known and known['tvdbId'],
               'season': known and known['season'], 'episodes': [known['episode']] if known and known['episode'] else [],
               'episode': known and known['episode'], 'upgrade': upgrade, 'better': better,
               'copies': trying.get(key, {}).get('copies', 0), 'speed': trying.get(key, {}).get('speed', 0),
               'next': next_time if next_time > now else 0, 'waits': waits,
               'after': after if state == 'waiting' else '', 'afterUpgrade': after_upgrade and state == 'waiting',
               'reason': safe(str(job.get('reason') or ''))[:300], 'why': safe(str(job.get('why') or ''))[:200],
               'since': when(job.get('updated'))}
        # The episodes of one season are one row, showing the job furthest along.
        group = (known['show'], known['season'], stopped) if known and known['show'] else key
        if group in rows:
            shown = rows[group]
            episodes = sorted(set(shown['episodes'] + row['episodes']))
            if FIRST.index(row['state']) < FIRST.index(shown['state']):
                shown = rows[group] = row
            shown['episodes'] = episodes
        else:
            rows[group] = row
    return sorted(rows.values(), key=lambda r: (FIRST.index(r['state']), -r['since']))


def require_existing(wanted):
    present = {t['hash'] for t in torrent_list()}
    wanted = [h.lower() for h in wanted]
    if not set(wanted) <= present:
        raise Refused('That download is no longer in the list. Nothing was changed.')
    return '|'.join(wanted)


def pause(hashes):
    qbit('torrents/stop', {'hashes': require_existing(hashes)})


def resume(hashes):
    # Never Force Start, which ignores the finish rule.
    qbit('torrents/start', {'hashes': require_existing(hashes)})


def remove(hashes):
    # Files always stay here. Only delete(), further down, removes files: where they are is noted, so it still can.
    joined = require_existing(hashes)
    with contextlib.suppress(OSError, ValueError, subprocess.SubprocessError):     # Remove works without the note, as before.
        note_cleared([t for t in torrent_list() if t['hash'] in joined.split('|')])
    qbit('torrents/delete', {'hashes': joined, 'deleteFiles': 'false'})


def selector_status():
    """The server's media selector's status, or {} where it has none or it can't be read."""
    try:
        status = json.loads(Path(SELECTOR['status']).read_text()) if SELECTOR else {}
        return status if isinstance(status, dict) else {}
    except (OSError, ValueError, TypeError, KeyError):
        return {}


def selector_settled():
    """The titles the server's media selector took a lesser copy of, as nothing better was shared then: its settled.json,
    beside its status, by job key ('movie:<Radarr ID>', 'tv:<Sonarr episode ID>'). Each has the rules it let go
    (`seeders`, `groups` such as YTS, `size`, `quality` for 720p), the copy's `resolution` and `hash`, and once it is in
    the library, its file's ID (`file_id`). {} where there is none."""
    if not SELECTOR:
        return {}
    try:
        titles = json.loads((Path(SELECTOR['status']).parent / 'settled.json').read_text()).get('titles')
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        return {}
    return {k: v for k, v in titles.items() if re.fullmatch(r'(movie|tv):\d+', str(k)) and isinstance(v, dict)} \
        if isinstance(titles, dict) else {}


def lesser_note(entry, file=None, looking=True):
    """Why a title is a lesser copy, as "Only a small 1080p copy was available; still looking for a better one" (`looking`:
    the selector looks again after a day, two, four, then weekly), while the library's file (its Radarr or Sonarr ID,
    `file`) is the one the selector took: '' for any other, and for a copy only fewer people were sharing. The selector
    notes the file within half a minute of its import; until then the library's file may still be an older one, so it
    gets no note."""
    if not isinstance(entry, dict) or (file is not None and entry.get('file_id') != file):
        return ''
    rules, resolution = set(entry.get('rules') or ()), entry.get('resolution')
    label = {2160: '4K', 1080: '1080p'}.get(resolution) if type(resolution) is int else None
    if 'quality' in rules and type(resolution) is int and 0 < resolution <= 720:
        said = 'Only a 720p copy was available'
    elif rules & {'groups', 'size', 'quality'}:
        said = f'Only a small {label} copy was available' if label else 'Only a small copy was available'
    else:
        return ''
    return said + ('; still looking for a better one' if looking else '')


def lesser_notes(settled):
    """By download hash, what a download that is a lesser copy says of it. A v2 hash also by its first 40 characters, as
    rows() matches qBittorrent's."""
    notes = {}
    for entry in settled.values():
        if note := lesser_note(entry, looking=False):
            hash = str(entry.get('hash') or '').lower()
            notes |= {hash: note, hash[:40]: note}
    return notes


def selector_looks(status=None):
    """Whether the server's media selector is looking for better copies of its lesser ones now: it takes them (its status
    says `ladder`) and it is running."""
    status = status if status is not None else selector_status()
    updated = status.get('updated')
    return status.get('ladder') is True and isinstance(updated, (int, float)) and time.time() - updated < 600


def selector_reopens(status=None):
    """Whether the server's media selector takes a title back when asked to: its status says so. Then it, rather than
    Radarr or Sonarr, finds another copy, as it found the first one."""
    return bool(SELECTOR) and (status if status is not None else selector_status()).get('reopens') is True


def search_again(hash):
    """A download that is stuck, or that wouldn't import: Radarr or Sonarr drops it and never takes that copy again, and
    another is looked for. Where the server has a media selector, it does the looking: a file named for the download in its
    reopen folder asks it to take the title back, and Radarr's or Sonarr's own search, which has no indexers there, is
    skipped. A selector that can't take titles back, or isn't working now (it drops a request it hasn't acted on in 15
    minutes), would leave nothing looking, so then nothing is changed."""
    status = selector_status()
    reopens = selector_reopens(status)
    if SELECTOR and not reopens:
        raise Refused('The media selector on this server can’t look for another copy yet, so nothing was changed.')
    if reopens and (status.get('health') != 'ready' or not isinstance(status.get('updated'), (int, float))
                    or time.time() - status['updated'] > 180):
        why = str(status.get('reason') or 'it isn’t answering')[:120]
        raise Refused(f'The media selector isn’t looking for copies right now ({why}), so nothing was changed. '
                      'Try again once it is.')
    for app, records in collect()['queues'].items():
        record = next((r for r in records if str(r.get('downloadId', '')).lower() == hash.lower()), None)
        if record and record.get('id') is not None:
            ask = Path(SELECTOR['status']).parent / 'reopen' / hash.lower() if reopens else None
            if ask:
                ask.parent.mkdir(exist_ok=True)
                ask.touch()
            try:
                arr_send(app, 'DELETE', f"queue/{int(record['id'])}?removeFromClient=true&blocklist=true"
                                        f"&skipRedownload={'true' if reopens else 'false'}")
            except BaseException:
                if ask:
                    ask.unlink(missing_ok=True)
                raise
            return
    raise Refused('Radarr and Sonarr no longer list that download. Nothing was changed.')


QUEUE_MOVES = {'top': 'torrents/topPrio', 'up': 'torrents/increasePrio', 'down': 'torrents/decreasePrio',
               'bottom': 'torrents/bottomPrio'}


def move(hashes, to):
    qbit(QUEUE_MOVES[to], {'hashes': require_existing(hashes)})


def reannounce(hashes):
    """Asks its trackers for more peers now, rather than at their next turn: for one waiting for peers."""
    qbit('torrents/reannounce', {'hashes': require_existing(hashes)})


def limit_download(hash, download, upload):
    one = require_existing([hash])
    qbit('torrents/setDownloadLimit', {'hashes': one, 'limit': download})
    qbit('torrents/setUploadLimit', {'hashes': one, 'limit': upload})


def files(hash):
    return {'files': listed_files(require_existing([hash]))}


def listed_files(one):
    return [{'index': f['index'], 'name': safe(f['name']), 'size': f['size'], 'progress': f['progress'],
             'wanted': f['priority'] > 0} for f in qbit('torrents/files?hash=' + one) or []]


MANAGERS = {app: name for app, name in (('radarr', 'Radarr'), ('sonarr', 'Sonarr')) if app in MANAGED}


def queue_record(one):
    """What Radarr or Sonarr downloaded it as, while their queue lists it: the indexer it came from and its quality."""
    for app in APPS:
        try:
            records = arr(app, 'queue?page=1&pageSize=200').get('records') or []
        except (OSError, ValueError, KeyError, TypeError, AttributeError):     # The other one may still list it.
            continue
        record = next((r for r in records if isinstance(r, dict) and str(r.get('downloadId', '')).lower() == one), None)
        if record:
            quality = ((record.get('quality') or {}).get('quality') or {}).get('name')
            return {'manager': MANAGERS[app], 'indexer': safe(record['indexer'])[:80] if record.get('indexer') else None,
                    'quality': safe(quality)[:80] if quality else None,
                    'formats': [safe(f['name'])[:60] for f in record.get('customFormats') or [] if f.get('name')][:8],
                    'languages': [safe(l['name'])[:40] for l in record.get('languages') or [] if l.get('name')][:8],
                    'canFindAnother': record.get('id') is not None}
    return {}


def download_info(hash):
    """One download's page: qBittorrent's numbers for it, how many of its trackers answer, its files, and what Radarr or
    Sonarr downloaded it as. Never a tracker's link or a peer's address: a private tracker's link holds the account's key."""
    one = require_existing([hash])
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
        asked = {'properties': pool.submit(qbit, 'torrents/properties?hash=' + one),
                 'trackers': pool.submit(qbit, 'torrents/trackers?hash=' + one),
                 'row': pool.submit(qbit, 'torrents/info?hashes=' + one),
                 'files': pool.submit(listed_files, one),
                 'record': pool.submit(queue_record, one)}
        properties, trackers, row, listed = (asked[name].result() for name in ('properties', 'trackers', 'row', 'files'))
        try:
            record = asked['record'].result()
        except (OSError, ValueError, KeyError, TypeError, AttributeError):     # The page shows without it.
            record = {}
    row = next(iter(row or []), {})
    # qBittorrent lists DHT, PeX and LSD as trackers named "** [DHT] **": only real ones count. 2 is working, 3 updating.
    real = [t for t in trackers or [] if not str(t.get('url', '')).startswith('**')]

    def whole_number(value):
        return int(value) if isinstance(value, (int, float)) and not isinstance(value, bool) and value >= 0 else 0

    availability = row.get('availability')
    seen = whole_number(row.get('seen_complete'))
    reopens = selector_reopens()     # Where there's a selector, Find Another Copy works only if it takes titles back.
    return {'files': listed, 'downloaded': whole_number(properties.get('total_downloaded')),
            'uploaded': whole_number(properties.get('total_uploaded')),
            'elapsed': whole_number(properties.get('time_elapsed')),
            'averageSpeed': whole_number(properties.get('dl_speed_avg')),
            'seedsInSwarm': whole_number(properties.get('seeds_total')),
            'peersInSwarm': whole_number(properties.get('peers_total')),
            'connections': whole_number(properties.get('nb_connections')),
            'availability': float(availability) if isinstance(availability, (int, float)) and availability >= 0 else None,
            'lastSeenComplete': seen if 1_000_000_000 < seen < 4_000_000_000 else 0,
            'pieces': whole_number(properties.get('pieces_num')), 'piecesHave': whole_number(properties.get('pieces_have')),
            'trackers': len(real), 'trackersWorking': sum(t.get('status') in (2, 3) for t in real),
            'isPrivate': bool(properties.get('isPrivate') or properties.get('is_private')),
            'manager': record.get('manager'), 'indexer': record.get('indexer'), 'quality': record.get('quality'),
            'formats': record.get('formats') or [], 'languages': record.get('languages') or [],
            'canFindAnother': bool(record.get('canFindAnother')) and (not SELECTOR or reopens), 'selectorFindsAnother': reopens}


def choose_files(hash, indexes, wanted):
    one = require_existing([hash])
    progress = {f['index']: f['progress'] for f in qbit('torrents/files?hash=' + one) or []}
    if not set(indexes) <= progress.keys():
        raise Refused('The file list changed. Nothing was changed.')
    if not wanted and any(progress[index] >= 1 for index in indexes):
        raise Refused('That file has already downloaded. Nothing was changed.')     # qBittorrent may move a skipped file.
    qbit('torrents/filePrio', {'hash': one, 'id': '|'.join(map(str, indexes)), 'priority': 1 if wanted else 0})


# Pictures. The app gets a short ID instead of a link, and loads it only from these sites or from
# bookCover. Each one comes from the title's own record, never from a guess at its name.

PICTURES = {'tmdb': r'https://image\.tmdb\.org/t/p/\w+(/\w+\.(?:jpg|png))',
            'tvdb': r'https://artworks\.thetvdb\.com(/banners/(?:[\w-]+/)*[\w-]+\.(?:jpg|png))',
            'openlibrary': r'https://covers\.openlibrary\.org/b/id/(\d{1,12})-L\.jpg',
            # Hardcover's covers: a folder, a number, and a name that may hold %-escapes ("lf%202.jpeg").
            'hardcover': r'https://assets\.hardcover\.app(/(?:edition|editions|external_data|book_mappings|books?)/\d{1,12}/[\w.%-]{1,200}\.(?:jpg|jpeg|png|webp))'}


def picture(link):
    for source, pattern in PICTURES.items():
        found = re.fullmatch(pattern, link or '', re.A)
        if found:
            return f'{source}:{found[1]}'
    return None


def poster(item, kind='poster'):
    """For a Radarr movie or a Sonarr show: its poster, or its backdrop ('fanart') or a show's logo ('clearlogo')."""
    return picture(next((i.get('remoteUrl') for i in item.get('images', []) if i.get('coverType') == kind), None))


def pictures():
    """Each download's picture, by hash. Radarr and Sonarr record which title each download was for."""
    torrents, found = {t['hash']: t for t in torrent_list()}, {}
    for app, items, field in (('radarr', 'movie', 'movieId'), ('sonarr', 'series', 'seriesId')):
        if app not in MANAGED:
            continue
        try:
            posters = {item['id']: poster(item) for item in arr(app, items)}
            records = arr(app, 'queue?page=1&pageSize=500')['records'] + arr(app, 'history?page=1&pageSize=5000')['records']
        except (OSError, ValueError, KeyError):
            continue
        for record in records:
            h = str(record.get('downloadId', '')).lower()
            if h in torrents and posters.get(record.get(field)):
                found.setdefault(h, posters[record[field]])
    found.update({h: 'download:' + h for h, t in torrents.items() if t['category'] in BOOKS})
    return {'pictures': found}


def inside_data(path):
    path = path.resolve()
    if not path.is_relative_to(DATA.resolve()):
        raise Refused('That file is outside the media folder.')
    return path


def fingerprint(path):
    """Enough to know that a library file is a copy of a downloaded one, without reading all of it."""
    size = path.stat().st_size
    with path.open('rb') as file:
        start = file.read(65536)
        file.seek(max(0, size - 65536))
        return size, hashlib.sha256(start + file.read(65536)).digest()


def library_cover(downloaded):
    """Audiobookshelf's cover for the book whose library file is a copy of one of these."""
    sizes = {path.stat().st_size for path in downloaded}
    wanted = {fingerprint(path) for path in downloaded}
    copy = next((path for path in sorted(BOOK_LIBRARY.rglob('*'))
                 if path.suffix in ('.epub', '.m4b', '.mp3') and path.stat().st_size in sizes
                 and fingerprint(path) in wanted), None)
    if not copy:
        return None

    def call(path, body=None, token=None):
        headers = {'Content-Type': 'application/json', **({'Authorization': 'Bearer ' + token} if token else {})}
        request = urllib.request.Request(AUDIOBOOKSHELF + path, json.dumps(body).encode() if body else None, headers)
        with urllib.request.urlopen(request, timeout=10) as response:
            return response.read(10_000_001)

    user = json.loads(call('/login', SETTINGS['audiobookshelf']['login']))['user']
    token = user.get('accessToken') or user['token']
    for library in json.loads(call('/api/libraries', token=token))['libraries']:
        for item in json.loads(call(f"/api/libraries/{library['id']}/items?limit=0", token=token))['results']:
            if download_on_drive(item['path']) == copy.parent and item['media'].get('coverPath'):
                return call(f"/api/items/{item['id']}/cover?width=500&format=jpeg", token=token)
    return None


def epub_cover(path):
    """The cover an EPUB names in its own contents list."""
    with zipfile.ZipFile(path) as book:
        def read(name):
            if book.getinfo(name).file_size > 10_000_000:
                raise ValueError('too large')
            return book.read(name)

        package = ET.fromstring(read('META-INF/container.xml')).find('.//{*}rootfile').get('full-path')
        contents = ET.fromstring(read(package))
        items = contents.findall('.//{*}manifest/{*}item')
        named = next((m.get('content') for m in contents.findall('.//{*}meta') if m.get('name') == 'cover'), None)
        for item in items:
            if (item.get('media-type') or '').startswith('image/') and (
                    'cover-image' in (item.get('properties') or '').split() or (named and item.get('id') == named)):
                folder = package.rpartition('/')[0]
                return read(os.path.normpath(os.path.join(folder, urllib.parse.unquote(item.get('href')))))
    return None


def book_cover(hash):
    one = require_existing([hash])
    torrent = next(t for t in qbit('torrents/info') if t['hash'] == one)
    folder = download_on_drive(torrent['save_path'])
    if torrent['category'] not in BOOKS or not folder.resolve().is_relative_to(DATA.resolve()):
        return {'image': None}
    paths = [inside_data(folder / f['name']) for f in qbit('torrents/files?hash=' + one) or [] if f['progress'] >= 1]
    paths = [path for path in paths if path.suffix.lower() in ('.epub', '.m4b', '.mp3') and path.is_file()]
    image = None
    for find in (lambda: library_cover(paths),
                 lambda: next(filter(None, (epub_cover(p) for p in paths if p.suffix.lower() == '.epub')), None)):
        try:
            image = image or find()
        except (OSError, ValueError, KeyError, AttributeError, TypeError, zipfile.BadZipFile, ET.ParseError):
            pass     # No cover there. The app draws a stand-in.
    return {'image': base64.b64encode(image).decode() if image and len(image) <= 10_000_000 else None}


# Settings

def preferences(changes):
    qbit('app/setPreferences', {'json': json.dumps(changes)})


def cleanup_is_off():
    """October's cleanup came from Radarr and Sonarr removing finished downloads."""
    return all(client.get('removeCompletedDownloads') is False
               for app in APPS for client in arr(app, 'downloadclient'))


def settings():
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        prefs, transfer, cleanup = (pool.submit(qbit, 'app/preferences'),
                                    pool.submit(qbit, 'transfer/info'), pool.submit(cleanup_is_off))
        prefs, transfer = prefs.result(), transfer.result()
        try:
            cleanup_off = cleanup.result()
        except Exception:
            cleanup_off = False
    sharing = not (prefs['max_ratio_enabled'] and prefs['max_ratio'] == 0)
    return {'downloadLimit': max(0, transfer['dl_rate_limit']), 'uploadLimit': max(0, transfer['up_rate_limit']),
            'activeDownloads': prefs['max_active_downloads'],
            'sharing': sharing, 'ratio': prefs['max_ratio'] if prefs['max_ratio_enabled'] and sharing else None,
            'hours': prefs['max_seeding_time'] / 60 if prefs['max_seeding_time_enabled'] else None,
            'finishRuleIsSafe': prefs['max_ratio_act'] == 0, 'cleanupIsOff': cleanup_off,
            'clearFinishedDays': clear_finished_days()}


def set_limits(download, upload):
    qbit('transfer/setDownloadLimit', {'limit': download})
    qbit('transfer/setUploadLimit', {'limit': upload})
    with contextlib.suppress(OSError):
        HELD.unlink()     # Uploads held back for a stream: the limit just set stays after it.
    return settings()


# While a stream plays away, qBittorrent's uploads are held back, so they don't take the home connection's upload from
# it (seeding isn't wanted anyway, Dec 11). The front door says when (helper.py --hold-uploads on|off, frontdoor.py's
# tend_away); the upload limit from before is kept in HELD, and put back after unless it was changed meanwhile.
HELD = STATE / 'away' / 'held.json'
HELD_LIMIT = 256_000     # Bytes a second: 2 Mbps, of the home connection's 29 up. 250 KiB: qBittorrent keeps limits in
                         # whole KiB (250,000 comes back 249,856), so this one comes back as it was set.


def hold_uploads(on):
    if 'qbittorrent' not in SETTINGS or not VPN:
        return
    if on and not HELD.exists():
        before = int((qbit('transfer/info') or {}).get('up_rate_limit') or 0)
        if 0 < before <= HELD_LIMIT:
            return     # Already as low.
        HELD.parent.mkdir(mode=0o700, exist_ok=True)
        save_private(HELD, {'limit': max(before, 0), 'at': round(time.time())})
        qbit('transfer/setUploadLimit', {'limit': HELD_LIMIT})
    elif not on and HELD.exists():
        try:
            before = int(json.loads(HELD.read_text())['limit'])
        except (OSError, ValueError, KeyError, TypeError):
            before = 0
        now = int((qbit('transfer/info') or {}).get('up_rate_limit') or 0)
        if abs(now - HELD_LIMIT) < 1024:     # Ours, as qBittorrent rounded it; else changed meanwhile.
            qbit('transfer/setUploadLimit', {'limit': before})
        HELD.unlink()


def set_active(count):
    prefs = qbit('app/preferences')
    changes = {'max_active_downloads': count}
    if prefs['max_active_torrents'] >= 0:     # -1 means no limit
        changes['max_active_torrents'] = max(prefs['max_active_torrents'], count)
    preferences(changes)
    return settings()


def finish_rule(sharing, ratio, hours):
    """Always ends in 0, Stop. qBittorrent applies the rule to every finished download, even a
    stopped one, so 1 (Remove) or 3 (Remove with files) would clear them all."""
    if sharing and ratio is None and hours is None:
        raise Refused('Choose a ratio or a number of hours.')
    return {'max_ratio_enabled': not sharing or ratio is not None, 'max_ratio': ratio if sharing and ratio is not None else 0,
            'max_seeding_time_enabled': bool(sharing and hours is not None),
            'max_seeding_time': int(hours * 60) if sharing and hours is not None else -1,
            'max_inactive_seeding_time_enabled': False, 'share_limits_mode': 'MatchAny', 'max_ratio_act': 0}


def turn_off_cleanup():
    """Radarr and Sonarr take a download out of qBittorrent once it's imported and stopped, whatever the rule here says,
    files and all. They add qBittorrent with that on, so a new server has it: a finish choice turns it off first.
    forceSave, as Radarr and Sonarr otherwise test qBittorrent before keeping the change."""
    for app in APPS:
        for client in arr(app, 'downloadclient'):
            if client.get('removeCompletedDownloads') is not False:
                arr_send(app, 'PUT', f"downloadclient/{client['id']}?forceSave=true",
                         {**client, 'removeCompletedDownloads': False})


def set_finish(sharing, ratio, hours):
    rule = finish_rule(sharing, ratio, hours)
    if not cleanup_is_off():
        turn_off_cleanup()
        if not cleanup_is_off():
            raise Refused('Radarr or Sonarr still removes finished downloads. Nothing else was changed.')
    preferences(rule)
    saved = settings()
    if not saved['finishRuleIsSafe']:
        raise Refused('qBittorrent did not keep Stop as its finish rule. Check it now.')
    return saved


# The quality the server downloads at, for movies and for shows, chosen in the apps' Settings. Radarr and Sonarr download
# what a title's quality profile allows, and a choice changes the profile Seerr requests with (its default server's): new
# requests take it, and so do the titles already on that profile, those still being looked for and, with 4K, a 1080p
# copy that a 4K one may replace later. A title given another profile in Radarr or Sonarr keeps that one. Only the
# qualities the profile allows and its cutoff change (and, where no media selector does the upgrading, that it upgrades):
# its custom formats, their scores and the rest stay as they were. Nothing under 720p is ever allowed, nor a disc image;
# a remux (the disc's own picture and sound, 30 to 100 GB a movie) only with Remux on.
# Within a quality (Dec 29, release 19):
# - File Size sets the size Radarr and Sonarr prefer for each quality (its quality definition's preferred MB a minute,
#   which they and the media selector take as the size to come closest to; none takes the largest). Quality definitions
#   are the app's own, so this is for every profile of Radarr's or of Sonarr's. Their least and most sizes stay.
# - HDR scores two custom formats of Prism's own in the profile, Dolby Vision and HDR10 without Dolby Vision: HDR comes
#   before a plain copy either way, and the one preferred before the other.
# - Remux allows the profile's remuxes at the chosen resolutions. Radarr and Sonarr rank a remux above an encode, so one
#   shared is taken first; a copy already had isn't upgraded to one.
# What Prism first changes is kept as it was in quality-before.json, to put back by hand.

QUALITY_APPS = {'movies': 'radarr', 'shows': 'sonarr'}
QUALITY_IDS = {2160: {16, 17, 18, 19}, 1080: {3, 7, 9, 15}, 720: {4, 5, 6, 14}}     # HDTV, WEBRip, WEB-DL, Bluray: the
                                                                                   # same ids in Radarr and Sonarr.
QUALITY_CHOICES = {2160: (2160, 1080), 1080: (1080,), 720: (720,)}     # 4K takes a 1080p copy while no 4K one is shared.
QUALITY_BEFORE = STATE / 'quality-before.json'
# Preferred MB a minute for each resolution (about 1 GB for each 8.5 over a two-hour movie); None prefers the largest.
QUALITY_SIZES = {'smaller': {2160: 50, 1080: 15, 720: 8}, 'balanced': {2160: 130, 1080: 45, 720: 20},
                 'largest': {2160: None, 1080: None, 720: None}}
# Prism's two HDR formats, by release name as Radarr and Sonarr read it (case ignored), and their scores for each choice.
HDR_FORMATS = {'dv': ('Prism: Dolby Vision', [('Dolby Vision', r'\b(dv|dovi|dolby[ .]?vision)\b', False)]),
               'hdr10': ('Prism: HDR10', [('HDR', r'\bhdr(10(\+|p|plus)?)?(?![a-z0-9])', False),
                                          ('Not Dolby Vision', r'\b(dv|dovi|dolby[ .]?vision)\b', True)])}
HDR_SCORES = {'dv': {'dv': 60, 'hdr10': 30}, 'hdr10': {'dv': 30, 'hdr10': 60}, 'either': {'dv': 40, 'hdr10': 40}}


def profile_qualities(profile):
    """The quality ids a profile allows: each item it allows, and every one in a group it allows."""
    allowed = set()
    for item in profile.get('items') or []:
        if item.get('allowed'):
            inner = item.get('items') or []
            allowed |= {i['quality']['id'] for i in inner} if inner else {item['quality']['id']}
    return allowed


def remuxes(items):
    """The remux qualities among a profile's items, by id: their resolution. Radarr and Sonarr number them differently
    (Remux-1080p, or Bluray-1080p Remux), and name them both so."""
    found = {}
    for item in items or []:
        for one in item.get('items') or [item]:
            q = one.get('quality') or {}
            if 'remux' in str(q.get('name', '')).lower() and type(q.get('id')) is int:
                found[q['id']] = q.get('resolution')
    return found


def quality_choice(profile):
    """The choice a profile is: the highest of the resolutions it allows, when it allows those a choice takes and nothing
    a choice never takes (a source left out, such as HDTV, doesn't matter; a remux at the choice's resolutions is Remux).
    0 for any other."""
    allowed, remux = profile_qualities(profile), remuxes(profile.get('items'))
    plain = allowed - set(remux)
    if not plain or plain - set().union(*QUALITY_IDS.values()):
        return 0
    tiers = tuple(sorted((t for t, ids in QUALITY_IDS.items() if plain & ids), reverse=True))
    choice = next((c for c, wanted in QUALITY_CHOICES.items() if wanted == tiers), 0)
    return choice if all(remux[q] in QUALITY_CHOICES.get(choice, ()) for q in allowed & set(remux)) else 0


def quality_remux(profile):
    return bool(profile_qualities(profile) & set(remuxes(profile.get('items'))))


def quality_profile(app):
    """The quality profile Seerr requests with from Radarr or Sonarr: its default server's, not a 4K one's. Where Seerr
    has none, or names a profile that has gone, the one most of the titles have."""
    profiles = arr(app, 'qualityprofile', timeout=20)
    try:
        status, servers = Api().exchange(f'/settings/{app}')
    except ApiError:
        raise Refused('Seerr isn’t answering, so the quality can’t be read or changed now.') from None
    server = next((s for s in servers if isinstance(s, dict) and s.get('isDefault') and not s.get('is4k')), None) \
        if status == 200 and isinstance(servers, list) else None
    found = next((p for p in profiles if server and p.get('id') == server.get('activeProfileId')), None)
    if found is None:
        found = next(p for p in profiles if p['id'] == usual_profile(app, arr(app, 'movie' if app == 'radarr' else 'series', timeout=30)))
    return found


def size_choice(definitions):
    """The File Size the app's quality definitions are: each ranked quality preferring its resolution's size, as far as
    its least and most allow. 'custom' for any other."""
    by_id = {d.get('quality', {}).get('id'): d for d in definitions if isinstance(d, dict)}
    for name, sizes in QUALITY_SIZES.items():
        if all(q in by_id and same_size(by_id[q].get('preferredSize'), preferred_size(by_id[q], sizes[t]))
               for t, ids in QUALITY_IDS.items() for q in ids):
            return name
    return 'custom'


def preferred_size(definition, wanted):
    """A preferred size kept within the definition's least and most. None stays None: Radarr and Sonarr then take the
    largest copy."""
    least, most = definition.get('minSize') or 0, definition.get('maxSize')
    if wanted is None:
        return None
    return max(least, min(wanted, most)) if most else max(least, wanted)


def same_size(a, b):
    return (a is None) == (b is None) and (a is None or abs(a - b) < 0.6)


def hdr_formats(app):
    """Prism's two HDR formats in Radarr or Sonarr, by choice key: their ids, where they are there."""
    names = {name: key for key, (name, _) in HDR_FORMATS.items()}
    return {names[f['name']]: f['id'] for f in arr(app, 'customformat', timeout=20) if isinstance(f, dict) and f.get('name') in names}


def hdr_choice(profile, formats):
    """'dv', 'hdr10' or 'either' by the profile's scores for Prism's formats; 'either' too while they aren't there (any
    HDR scoring is the app's own then), 'custom' for scores set some other way."""
    if len(formats) < len(HDR_FORMATS):
        return 'either'
    scores = {key: next((i.get('score', 0) for i in profile.get('formatItems') or [] if i.get('format') == id), 0)
              for key, id in formats.items()}
    return next((name for name, wanted in HDR_SCORES.items() if wanted == scores), 'custom')


def quality():
    """Each kind's choice (2160, 1080 or 720; 0 for a profile set some other way in Radarr or Sonarr), the profile's name,
    and within it File Size, HDR and Remux; or why it can't be read. None for a kind the server doesn't get, with no
    Radarr or no Sonarr."""
    def one(kind):
        app = QUALITY_APPS[kind]
        name = 'Radarr' if app == 'radarr' else 'Sonarr'
        if app not in SETTINGS:
            return None
        try:
            profile = quality_profile(app)
        except Refused as said:
            return {'choice': None, 'problem': str(said)}
        except (OSError, ValueError, KeyError, StopIteration):
            return {'choice': None, 'problem': f'{name} isn’t answering, so the quality can’t be read now.'}
        found = {'choice': quality_choice(profile), 'profile': safe(profile.get('name') or '')[:80], 'app': name,
                 'remux': quality_remux(profile)}
        with contextlib.suppress(OSError, ValueError, KeyError, TypeError, AttributeError):
            found['size'] = size_choice(arr(app, 'qualitydefinition', timeout=20))
        with contextlib.suppress(OSError, ValueError, KeyError, TypeError, AttributeError):
            found['hdr'] = hdr_choice(profile, hdr_formats(app))
        return found
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        movies, shows = pool.submit(one, 'movies'), pool.submit(one, 'shows')
        return {'movies': movies.result(), 'shows': shows.result()}


def quality_items(items, choice, remux=False):
    """A profile's items allowing the choice's qualities alone (and its remuxes at those resolutions, with remux), in the
    same order, and its cutoff: the first of them (the lowest, as Radarr and Sonarr rank them) at the choice's
    resolution, so a copy at that resolution is upgraded no further. A group holding some of those qualities and some
    others is split into its qualities."""
    tiers = QUALITY_CHOICES[choice]
    wanted = set().union(*(QUALITY_IDS[t] for t in tiers))
    if remux:
        wanted |= {q for q, t in remuxes(items).items() if t in tiers}
    made = []
    for item in items:
        inner = item.get('items') or []
        ids = {i['quality']['id'] for i in inner} if inner else {item['quality']['id']}
        if inner and ids & wanted and ids - wanted:
            made += [{'quality': i['quality'], 'items': [], 'allowed': i['quality']['id'] in wanted} for i in inner]
        else:
            on = bool(ids & wanted)
            made.append({**item, 'allowed': on, 'items': [{**i, 'allowed': on} for i in inner]})
    top = QUALITY_IDS[choice]
    cutoff = next(((e['id'] if e['items'] else e['quality']['id']) for e in made if e['allowed']
                   and ({i['quality']['id'] for i in e['items']} if e['items'] else {e['quality']['id']}) & top), None)
    return made, cutoff


def keep_before(app, key, value):
    """What Prism changes (a profile, by its id, or 'definitions'), as it was the first time it changes it."""
    try:
        kept = json.loads(QUALITY_BEFORE.read_text())
    except (OSError, ValueError):
        kept = {}
    if str(key) not in kept.get(app, {}):
        kept.setdefault(app, {})[str(key)] = {'at': round(time.time()), 'profile' if key != 'definitions' else key: value}
        save_private(QUALITY_BEFORE, kept)


def quality_send(name, method, app, path, body):
    """A change sent to Radarr or Sonarr, refused in their words where they turn it down."""
    try:
        arr_send(app, method, path, body)
    except urllib.error.HTTPError as error:
        try:
            said = json.loads(error.read() or b'[]')
            said = next((safe(e.get('errorMessage')) for e in said if isinstance(e, dict) and e.get('errorMessage')), '') \
                if isinstance(said, list) else safe(said.get('message') or '') if isinstance(said, dict) else ''
        except (ValueError, OSError):
            said = ''
        raise Refused(f'{name} didn’t take the change{": " + said[:200] if said else ""}. Nothing was changed.') from None
    except OSError:
        raise Refused(f'{name} didn’t answer, so the quality may not have changed. Look again in a moment.') from None


def quality_parts(kind):
    """The kind's app, its name and the profile Seerr requests with, or Refused."""
    app = QUALITY_APPS[kind]
    name = 'Radarr' if app == 'radarr' else 'Sonarr'
    if app not in SETTINGS:
        raise Refused(f'This server has no {name}, so it doesn’t download {"movies" if kind == "movies" else "TV shows"}.')
    try:
        return app, name, quality_profile(app)
    except (OSError, ValueError, KeyError, StopIteration):
        raise Refused(f'{name} isn’t answering, so nothing was changed.') from None


def quality_kept(now, kind, key, value, name, profile):
    if now[kind].get(key) != value:
        raise Refused(f'{name} didn’t keep the change. Look at its quality profile “{safe(profile.get("name"))}”.')
    return now


def set_quality(kind, choice):
    app, name, profile = quality_parts(kind)
    was = quality_choice(profile)
    if was == choice:
        return quality()
    # Remux stays as it was, but for 720p, which has none; a profile set up by hand starts without.
    items, cutoff = quality_items(profile.get('items') or [], choice, remux=bool(was) and choice != 720 and quality_remux(profile))
    if cutoff is None:
        raise Refused(f'{name}’s quality profile “{safe(profile.get("name"))}” has none of those qualities, so nothing was changed.')
    changed = {**profile, 'items': items, 'cutoff': cutoff}
    if not SELECTOR:     # Radarr and Sonarr do the upgrading themselves: a 1080p copy, to 4K once one is shared.
        changed['upgradeAllowed'] = True
    keep_before(app, profile['id'], profile)
    quality_send(name, 'PUT', app, f"qualityprofile/{int(profile['id'])}", changed)
    return quality_kept(quality(), kind, 'choice', choice, name, profile)


def set_quality_option(kind, option, value):
    """File Size ('smaller', 'balanced', 'largest'), HDR ('dv', 'hdr10', 'either') or Remux (true or false) for a kind."""
    if option == 'size' and value not in QUALITY_SIZES or option == 'hdr' and value not in HDR_SCORES \
            or option == 'remux' and type(value) is not bool:
        raise Refused('The request has a value that is not allowed. Nothing was changed.')
    app, name, profile = quality_parts(kind)
    try:
        if option == 'size':
            definitions = arr(app, 'qualitydefinition', timeout=20)
            if size_choice(definitions) == value:
                return quality()
            ranked = {q: t for t, ids in QUALITY_IDS.items() for q in ids}
            changed = [{**d, 'preferredSize': preferred_size(d, QUALITY_SIZES[value][ranked[d['quality']['id']]])}
                       for d in definitions if d.get('quality', {}).get('id') in ranked]
            keep_before(app, 'definitions', definitions)
            quality_send(name, 'PUT', app, 'qualitydefinition/update', changed)
        elif option == 'hdr':
            formats = hdr_formats(app)
            if len(formats) == len(HDR_FORMATS) and hdr_choice(profile, formats) == value:
                return quality()
            for key, (format_name, rules) in HDR_FORMATS.items():
                if key not in formats:
                    quality_send(name, 'POST', app, 'customformat', {
                        'name': format_name, 'includeCustomFormatWhenRenaming': False,
                        'specifications': [{'name': rule, 'implementation': 'ReleaseTitleSpecification', 'negate': negate,
                                            'required': True, 'fields': [{'name': 'value', 'value': pattern}]}
                                           for rule, pattern, negate in rules]})
            formats = hdr_formats(app)
            profile = next(p for p in arr(app, 'qualityprofile', timeout=20) if p['id'] == profile['id'])     # With them in.
            scores = {formats[key]: score for key, score in HDR_SCORES[value].items() if key in formats}
            items = [{**i, 'score': scores[i['format']]} if i.get('format') in scores else i for i in profile.get('formatItems') or []]
            items += [{'format': id, 'name': HDR_FORMATS[key][0], 'score': HDR_SCORES[value][key]} for key, id in formats.items()
                      if id not in {i.get('format') for i in items}]
            keep_before(app, profile['id'], profile)
            quality_send(name, 'PUT', app, f"qualityprofile/{int(profile['id'])}", {**profile, 'formatItems': items})
        else:
            choice = quality_choice(profile)
            if choice in (0, 720):
                raise Refused('A remux comes at 1080p or 4K: choose one of those first.' if choice
                              else f'{name}’s quality profile “{safe(profile.get("name"))}” is set up by hand: choose a quality first.')
            if quality_remux(profile) == value:
                return quality()
            items, cutoff = quality_items(profile.get('items') or [], choice, remux=value)
            keep_before(app, profile['id'], profile)
            quality_send(name, 'PUT', app, f"qualityprofile/{int(profile['id'])}", {**profile, 'items': items, 'cutoff': cutoff})
    except (OSError, ValueError, KeyError, TypeError, StopIteration):
        raise Refused(f'{name} isn’t answering, so nothing was changed.') from None
    return quality_kept(quality(), kind, option, value, name, profile)


# VPN. The firewall, post-rules and qBittorrent's tunnel binding are never changed here.

def gluetun(*command):
    return run(DOCKER + ['exec', 'gluetun', *command])


def tunnel_kind(contents):
    """Gluetun's tunnel, from gluetun.env: 'wireguard', or OpenVPN over 'tcp' or 'udp' (Gluetun's defaults when unset)."""
    def setting(name, default):
        found = re.findall(rf'^{name}=(.*)$', contents, re.M)
        return found[-1].strip().strip('"\'').lower() if found else default
    return 'wireguard' if setting('VPN_TYPE', 'openvpn') == 'wireguard' else setting('OPENVPN_PROTOCOL', 'udp')


def countries(servers, kind):
    """Where Proton has a server this setup can use: port forwarding, over the tunnel kind gluetun.env asks for."""
    def usable(server):
        return server.get('vpn') == 'wireguard' if kind == 'wireguard' else \
            server.get('vpn') == 'openvpn' and server.get(kind)
    return sorted({s['country'] for s in servers if usable(s) and s.get('port_forward') and s.get('country')})


def available_countries():
    return countries(json.loads(gluetun('cat', '/gluetun/servers.json'))['protonvpn']['servers'],
                     tunnel_kind(ENV_FILE.read_text()))


def configured_country(contents):
    found = re.findall(r'^SERVER_COUNTRIES=(.*)$', contents, re.M)
    if len(found) != 1:
        raise Refused('gluetun.env does not have exactly one SERVER_COUNTRIES line.')
    return found[0].strip().strip('"\'')


def with_country(contents, country):
    configured_country(contents)
    return re.sub(r'^SERVER_COUNTRIES=.*$', lambda _: 'SERVER_COUNTRIES=' + country, contents, flags=re.M)


def write_country(country, path=ENV_FILE):
    """Replaces one line in one step, keeping the file private."""
    updated = with_country(path.read_text(), country)
    handle, temporary = tempfile.mkstemp(dir=path.parent, prefix='.gluetun-')     # created with mode 600
    try:
        with os.fdopen(handle, 'w') as file:
            file.write(updated)
        os.replace(temporary, path)
    except BaseException:
        os.unlink(temporary)
        raise


def vpn_change():
    try:
        state = json.loads(VPN_STATE.read_text())
    except (OSError, ValueError):
        return None
    if state.get('state') == 'running' and time.time() - state.get('time', 0) > 1200:
        state.update(state='failed', message='The change stopped partway. Check the VPN.')
    return {key: state.get(key) for key in ('state', 'message', 'time')}


def vpn():
    status = vpn_status()
    if VPN['kind'] == 'wireguard':     # One server, so no countries; the port is the one the daemon keeps.
        port = tunnel()['port']
        result = {'healthy': bool(status['healthy']), 'protected': bool(status['namespace_ok']), 'country': '',
                  'location': '', 'port': port, 'portMatches': False, 'countries': [], 'change': vpn_change()}
        try:
            result['portMatches'] = port > 0 and qbit('app/preferences')['listen_port'] == port
        except (OSError, ValueError, KeyError, TypeError):
            pass
        return result
    result = {'healthy': bool(status['healthy']), 'protected': False, 'country': configured_country(ENV_FILE.read_text()),
              'location': '', 'port': 0, 'portMatches': False, 'countries': [], 'change': vpn_change()}
    try:
        prefs = qbit('app/preferences')
        result['protected'] = bool(status['namespace_ok'] and prefs['current_network_interface'] == 'tun0')
        result['countries'] = available_countries()
        place = json.loads(gluetun('wget', '-q', '-O-', '-T', '4', 'http://127.0.0.1:8000/v1/publicip/ip'))
        result['location'] = ', '.join(filter(None, (place.get('city'), place.get('country'))))
        result['port'] = forwarded_port()
        result['portMatches'] = result['port'] > 0 and prefs['listen_port'] == result['port']
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        pass     # While the VPN reconnects, these have no answer.
    return result


def note_vpn(state, message):
    STATE.mkdir(exist_ok=True)
    temporary = VPN_STATE.with_suffix('.tmp')
    temporary.write_text(json.dumps({'state': state, 'message': message, 'time': time.time()}))
    os.replace(temporary, VPN_STATE)


def start_vpn_worker(*arguments):
    if stack_off():
        raise Refused('The media stack is switched off.')
    change = vpn_change()
    if change and change['state'] == 'running':
        raise Refused('The VPN is already changing.')
    note_vpn('running', 'Starting')
    # Its own session, so it finishes even if the app or ssh goes away.
    subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--vpn-worker', *arguments],
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


def set_country(country):
    if VPN['kind'] != 'gluetun':
        raise Refused(f'{server_name()}’s VPN connects to one server, so its country can’t be changed here. Nothing was changed.')
    if country not in available_countries():
        raise Refused('That country has no server this setup can use. Nothing was changed.')
    if country == configured_country(ENV_FILE.read_text()):
        raise Refused(f'The VPN is already set to {country}.')
    start_vpn_worker('country', country)
    return vpn_change()


def reconnect():
    start_vpn_worker('reconnect')
    return vpn_change()


def forwarded_port():
    return json.loads(gluetun('wget', '-q', '-O-', '-T', '4', 'http://127.0.0.1:8000/v1/portforward'))['port']


def running_country():
    settings = json.loads(run(DOCKER + ['inspect', '--format', '{{json .Config.Env}}', 'gluetun']))
    return next((s.partition('=')[2] for s in settings if s.startswith('SERVER_COUNTRIES=')), None)


def wait_for_vpn(seconds, country=None):
    """True once the tunnel is healthy and qBittorrent is inside it, bound to it and, with Gluetun, using its port.
    The stack's own job rejoins qBittorrent if needed; the WireGuard daemon binds it."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        time.sleep(5)
        if VPN['kind'] == 'wireguard':
            status = vpn_status()
            if status['healthy'] and status['namespace_ok']:
                return True
            continue
        try:
            status, prefs, port = vpn_status(), qbit('app/preferences'), forwarded_port()
            if (status['healthy'] and status['namespace_ok'] and prefs['current_network_interface'] == 'tun0'
                    and port > 0 and prefs['listen_port'] == port and country in (None, running_country())):
                return True
        except (OSError, ValueError, KeyError, subprocess.SubprocessError):
            pass     # Nothing answers while the containers start.
    return False


def recreate_vpn(country):
    # The command update-containers.sh uses: all three together, with the low-RAM limits. The stack's
    # own job can be starting the same containers, so what ends up running decides, not the exit code.
    subprocess.run(COMPOSE + ['up', '-d', '--force-recreate', 'gluetun', 'qbittorrent', 'port-sync'],
                   cwd=STACK, capture_output=True, stdin=subprocess.DEVNULL, timeout=420)
    return wait_for_vpn(300, country)


def tunnel_restarted():
    """Asks the WireGuard daemon, which runs as root, to start the tunnel again: it removes the request file when it
    does. True once it has, so the wait that follows isn't answered by the tunnel as it was before."""
    request = STATE / 'vpn-reconnect'
    request.touch()
    for _ in range(60):
        if not request.exists():
            return True
        time.sleep(1)
    request.unlink(missing_ok=True)
    return False


def vpn_worker(kind, country=None):
    with (STATE / 'vpn-change.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        try:
            if kind == 'reconnect':
                note_vpn('running', 'Reconnecting')
                if VPN['kind'] == 'gluetun':
                    subprocess.run(DOCKER + ['restart', 'gluetun'], check=True, capture_output=True, timeout=120)
                elif not tunnel_restarted():
                    note_vpn('failed', 'The VPN’s tunnel didn’t answer. Downloads stay blocked until it does.')
                    return
                done = wait_for_vpn(300)
                note_vpn('done' if done else 'failed', 'Reconnected' if done else 'The VPN did not come back. Downloads stay blocked until it does.')
                return
            old = configured_country(ENV_FILE.read_text())
            note_vpn('running', f'Changing to {country}')
            write_country(country)
            try:
                changed = recreate_vpn(country)
            except subprocess.SubprocessError:
                changed = False
            if changed:
                note_vpn('done', f'Changed to {country}')
                return
            note_vpn('running', f'{country} did not connect. Going back to {old}')
            write_country(old)
            back = recreate_vpn(old)
            note_vpn('failed', f'{country} did not connect, so the VPN is back on {old}.' if back else
                     f'{country} did not connect, and neither did {old}. Downloads stay blocked until the VPN is back.')
        except Exception as error:
            note_vpn('failed', f'The change failed ({type(error).__name__}). Check the VPN.')


# Services: whether each part of the stack is up, and the indexers. Restart reaches only RESTARTABLE.
# The VPN, qBittorrent and port-sync restart together through reconnect; Jellyfin, the selector and
# Immich are never restarted here.

RESTARTABLE = ('radarr', 'sonarr', 'prowlarr', 'byparr', 'seerr', 'shelfmark', 'audiobookshelf')
RESTART_LOCK = STATE / 'restart.lock'


def epoch(stamp):
    """A UTC time such as Docker's 2026-12-01T06:46:55.648693011Z, in seconds, below 0 before 1970 (a 1950s episode's
    air date). None for none, or for a year before 1900 such as Docker's year 1."""
    found = re.fullmatch(r'(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.\d+)?(?:Z|\+00:00)?', str(stamp or ''))
    if not found or found[1] < '1900':
        return None
    return datetime.datetime.strptime(found[1], '%Y-%m-%dT%H:%M:%S').replace(tzinfo=datetime.timezone.utc).timestamp()


def containers(names):
    """Each container's state, by name. A missing container is left out; None means Docker did not answer."""
    done = subprocess.run(DOCKER + ['container', 'inspect', '--format',
                                         '{{.Name}}|{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}|{{.State.StartedAt}}',
                                         *names], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=7)
    found = {}
    for line in done.stdout.splitlines():
        name, status, health, started = line.split('|')
        found[name.lstrip('/')] = {'status': status, 'health': health, 'started': epoch(started)}
    if done.returncode and not found and 'no such' not in done.stderr.lower():
        return None
    return found


def restart_under_way():
    """The container a restart is running on now, if one is."""
    try:
        with RESTART_LOCK.open() as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                return lock.read().strip()
    except OSError:
        pass
    return None


def service(id, running=None, health=None, started=None, restarting=False, problem=None, can_restart=False):
    return {'id': id, 'running': running, 'health': health, 'started': started, 'restarting': restarting,
            'problem': problem, 'canRestart': can_restart}


def agent(label):
    """A LaunchAgent's state, as containers() gives a container's. Always from this person's own launchd domain, since
    the helper is started by sshd, by the front door's LaunchAgent or from a shell. None when launchd doesn't have it."""
    printed = subprocess.run(['/bin/launchctl', 'print', f'gui/{os.getuid()}/{label}'], capture_output=True, text=True,
                             stdin=subprocess.DEVNULL, timeout=3)
    if printed.returncode:
        return None
    pid = re.search(r'^\tpid = (\d+)$', printed.stdout, re.M)
    return {'status': 'running' if pid else 'exited', 'health': '', 'started': started_at(pid[1]) if pid else None}


def states(ids):
    """Each service's state by id, from Docker or launchd. A missing one is left out; None means Docker didn't answer."""
    docker = {id: runs_as(id)[1] for id in ids if runs_as(id)[0] == 'docker'}
    found = {}
    if docker:
        inside = containers(list(docker.values()))
        if inside is None:
            return None
        found = {id: inside[name] for id, name in docker.items() if name in inside}
    for id in ids:
        kind, label = runs_as(id)
        if kind == 'launchd' and (state := agent(label)):
            found[id] = state
    return found


def container_row(name, found, restarting):
    """found is None when Docker did not answer: then nothing is known about the service."""
    if found is None:
        return service(name)
    if name not in found:
        return service(name, running=False, problem='Not in Docker' if runs_as(name)[0] == 'docker' else 'Not installed')
    state = found[name]
    running, busy = state['status'] == 'running', state['status'] == 'restarting' or name == restarting
    health = (state['health'] or None) if running else None
    problem = (None if busy else 'Paused' if state['status'] == 'paused' else 'Stopped' if not running
               else 'Failing its health check' if health == 'unhealthy' else None)
    return service(name, running, health, state['started'] if running else None, busy, problem,
                   name in RESTARTABLE and not busy)


def started_at(pid):
    lines = subprocess.run(['/bin/ps', '-o', 'lstart=', '-p', pid], capture_output=True, text=True, timeout=3,
                           env={'LC_ALL': 'C'}).stdout.split()
    return time.mktime(time.strptime(' '.join(lines), '%a %b %d %H:%M:%S %Y')) if lines else None


def jellyfin_service():
    """The Mac app, checked as stack.sh checks it."""
    pids = subprocess.run(['/usr/bin/pgrep', '-f', 'Jellyfin.app/Contents/MacOS/'], capture_output=True, text=True,
                          timeout=3).stdout.split()
    if not pids:
        return service('jellyfin', running=False, problem='Not running')
    try:
        with urllib.request.urlopen(JELLYFIN + '/health', timeout=3):
            health = 'healthy'
    except (OSError, ValueError):
        health = 'unhealthy'
    return service('jellyfin', True, health, started_at(pids[0]), problem='Not answering' if health == 'unhealthy' else None)


def selector():
    """The launchd job and its status file, with the Downloads menu's rules: offline after 600 seconds, or blocked."""
    listed = subprocess.run(['/bin/launchctl', 'list', SELECTOR['agent']], capture_output=True, text=True, timeout=3)
    pid = re.search(r'"PID" = (\d+);', listed.stdout)
    try:
        status = json.loads(Path(SELECTOR['status']).read_text())
    except (OSError, ValueError):
        status = None
    if not pid:
        problem = 'Not running'
    elif not isinstance(status, dict):
        problem = 'Status unavailable'
    elif time.time() - (status.get('updated') or 0) > 600:
        problem = 'Offline'
    elif status.get('health') == 'blocked':
        problem = safe(status.get('reason') or 'Blocked')[:200]
    else:
        problem = None
    return service('selector', bool(pid), None, started_at(pid[1]) if pid else None, problem=problem)


def indexers():
    """Names, whether they are on, and whether Prowlarr reaches them through the VPN. Never their addresses, keys,
    categories or settings."""
    listed, statuses = prowlarr('indexer'), prowlarr('indexerstatus')
    try:
        tag = vpn_tag()
    except Exception:
        tag = None
    now, until = time.time(), {s.get('indexerId'): epoch(s.get('disabledTill')) for s in statuses}
    rows = [{'name': safe(i.get('name') or 'Indexer')[:80], 'enabled': i.get('enable') is True,
             'disabledUntil': until.get(i.get('id')) if (until.get(i.get('id')) or 0) > now else None,
             'vpn': tag is not None and tag in (i.get('tags') or [])} for i in listed]
    return sorted(rows, key=lambda row: row['name'].lower())


# What's missing: setup's "still yours to do", kept up to date after it, with what puts each right. Each row has the part
# (`name`), its `state` in a few words and a sentence (`words`), as Home's Needs Attention shows a part's. `fix` names
# the app's button: prowlarr opens Prowlarr's page, sync asks Prowlarr to send its sites again, vpn chooses a WireGuard
# file and repair runs setup again with its answers. All but sync are only on the server Mac, where setup runs.

def lack(id, fix, name, state, words):
    return {'id': id, 'fix': fix, 'name': name, 'state': state, 'words': words}


def synced(app, sites, prowlarr_id, name):
    """Whether Radarr or Sonarr has the site Prowlarr sends: Prowlarr names it "<name> (Prowlarr)", at its own address
    for the site, which ends in the site's id in Prowlarr."""
    return any(site.get('name') == f'{name} (Prowlarr)' or str(next(
        (f.get('value') for f in site.get('fields') or [] if f.get('name') == 'baseUrl'), '')).rstrip('/')
        .endswith(f'/{prowlarr_id}') for site in sites)


def categories(site):
    """Each category a Prowlarr site has, with the ones inside them, by number (Movies is 2000, TV 5000)."""
    found = set()
    for category in (site.get('capabilities') or {}).get('categories') or []:
        found.add(category.get('id'))
        found.update(sub.get('id') for sub in category.get('subCategories') or [])
    return found


SITES_TRIED = STATE / 'sites-tried.json'     # Whether a site's newest uploads had any in an app's categories, and when.
TAKES = {'radarr': 'movies', 'sonarr': 'shows'}     # What each app's search sites are for.


def newest_uploads(site, wanted):
    """A site's newest uploads in some categories, through Prowlarr: a search with nothing typed, as Radarr's and
    Sonarr's own test of a site is."""
    query = urllib.parse.urlencode([('query', ''), ('type', 'search'), ('indexerIds', site),
                                    *[('categories', c) for c in wanted]])
    request = urllib.request.Request(f"{SETTINGS['prowlarr']['url']}/api/v1/search?{query}",
                                     headers={'X-Api-Key': SETTINGS['prowlarr']['key']})
    with urllib.request.urlopen(request, timeout=8) as response:
        return json.load(response)


def turned_down_as_empty(app, left, takes):
    """Which of the sites an app lacks it turned down for having nothing it takes. Radarr and Sonarr test a site they're
    sent with an empty search in their categories, and refuse one that finds nothing, a check forceSave doesn't skip:
    a site whose newest uploads are all shows is never in Radarr, so Sync Again can't help. That same search through
    Prowlarr says which it was. Kept a day; one Prowlarr couldn't answer in time counts as not known."""
    try:
        kept = json.loads(SITES_TRIED.read_text())
    except (OSError, ValueError):
        kept = {}
    kept, now = kept if isinstance(kept, dict) else {}, time.time()

    def key(site):
        return f"{app}:{site.get('id')}"
    stale = [site for site in left if not (isinstance(kept.get(key(site)), dict)
                                           and 0 <= now - (kept[key(site)].get('at') or 0) < DAY)]

    def one(site):
        try:
            found = newest_uploads(site.get('id'), sorted(categories(site) & takes))
        except (OSError, ValueError):
            return site, None
        return site, ({'at': now, 'empty': not found} if isinstance(found, list) else None)
    if stale:
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            kept.update({key(site): entry for site, entry in pool.map(one, stale) if entry})
        with contextlib.suppress(OSError):
            with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
                json.dump(kept, file)
            os.replace(file.name, SITES_TRIED)
    return [site for site in left if (kept.get(key(site)) or {}).get('empty') is True]


def unsynced(on, links, theirs):
    """Prowlarr's sites that Radarr or Sonarr should have and doesn't: those with a category the app takes, and a tag
    it has, if it has any, as Prowlarr itself sends them. Radarr turns down a site it can't reach, and Prowlarr then
    leaves it out without a word anywhere Prism shows: Sync Again tries once more. A site turned down for having
    nothing the app takes is left out, as nothing mends it, unless the app then has no site at all. An app Prowlarr
    isn't linked to at all is setup's to put back. `links` is Prowlarr's applications, and `theirs` each app's own
    sites, or the error that came in their place."""
    rows, linked = [], {a.get('implementation'): a for a in links if a.get('syncLevel') != 'disabled'}
    for app, name in MANAGERS.items():
        link = linked.get(name)
        if not link:
            rows.append(lack(f'link-{app}', 'repair', 'Prowlarr', f'Not linked to {name}',
                             f'Prowlarr isn’t linked to {name}, so no search site reaches it. Repair links them.'))
            continue
        fields = {f.get('name'): f.get('value') for f in link.get('fields') or []}
        takes = set(fields.get('syncCategories') or []) | set(fields.get('animeSyncCategories') or [])
        sites = theirs.get(app)
        if not isinstance(sites, list):
            continue     # Left out, not missing.
        tags = set(link.get('tags') or [])
        left = [s for s in on if categories(s) & takes and (not tags or tags & set(s.get('tags') or []))
                and not synced(app, sites, s.get('id'), s.get('name'))]
        empty = turned_down_as_empty(app, left, takes) if left else []
        left = [s['name'] for s in left if s not in empty]
        if empty and not sites and not left:
            names = [safe(s['name'])[:80] for s in sorted(empty, key=lambda s: str(s['name']).lower())]
            one = len(names) == 1
            rows.append({**lack(f'empty-{app}', 'prowlarr', 'Search Sites', f'None in {name}',
                                f'{name} turned down {names[0] if one else f"{len(names)} sites"} from Prowlarr: it tries '
                                f'a site’s newest uploads first, and found no {TAKES[app]} there. Add a site with '
                                f'{TAKES[app]} in Prowlarr.'), 'names': names})
        if left:
            names = [safe(n)[:80] for n in sorted(left, key=str.lower)]
            one = len(names) == 1
            rows.append({**lack(f'sync-{app}', 'sync', 'Search Sites', f'Missing from {name}',
                                f'{name} doesn’t have {names[0] if one else f"{len(names)} sites"} from Prowlarr, so it '
                                f'never searches {"there" if one else "them"}. Usually {name} turned {"it" if one else "them"} '
                                f'down because it couldn’t reach {"it" if one else "them"}.'), 'names': names})
    return rows


def forwarding():
    """Whether the VPN forwards a port to qBittorrent. None when it can't say: the tunnel down, or Gluetun not
    answering."""
    if VPN['kind'] == 'wireguard':
        status = tunnel()
        return bool(status['port']) if status['up'] else None
    return forwarded_port() > 0


def missing():
    """What stops requests from finding or downloading anything, each read on its own: one that can't be read is left
    out, never reported missing. A server with a media selector finds its own copies, so its Radarr and Sonarr have no
    search sites or download client by design. Every read goes at once: Server Details waits on this, and an app that
    hangs then costs one timeout, not one for each read."""
    def read(job):
        try:
            return job.result() if job else None
        except Exception as error:
            return error
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        sites = pool.submit(prowlarr, 'indexer')
        links = None if SELECTOR else pool.submit(prowlarr, 'applications')
        theirs = {} if SELECTOR else {app: pool.submit(arr, app, 'indexer') for app in MANAGERS}
        port = pool.submit(forwarding) if VPN else None
        clients = {} if SELECTOR or not VPN else {app: pool.submit(arr, app, 'downloadclient') for app in MANAGERS}
        tagged = pool.submit(vpn_tag)
        proxy = pool.submit(proxy_answers) if SITE_PROXY else None
    rows, found = [], read(sites)
    try:
        on = [site for site in found if site.get('enable') is True]
    except Exception:
        on = None
    if on == []:
        rows.append(lack('indexer', 'prowlarr', 'Search Sites', 'None yet',
                         'Prowlarr has no search sites, so nothing you request can be found. Add one in Prowlarr.'))
    elif on and not SELECTOR and isinstance(listed := read(links), list):
        with contextlib.suppress(Exception):
            rows += unsynced(on, listed, {app: read(job) for app, job in theirs.items()})
    tag = read(tagged)
    through = [site for site in on or [] if type(tag) is int and tag in (site.get('tags') or [])]
    if through and (not SITE_PROXY or read(proxy) is False):
        one = len(through) == 1
        rows.append(lack('site-vpn', 'repair', 'Search Sites', 'VPN proxy not answering' if SITE_PROXY else 'No VPN proxy',
                         f'{safe(through[0].get("name"))[:80] if one else f"{len(through)} sites"} '
                         f'{"goes" if one else "go"} through the VPN, and its proxy '
                         f'{"isn’t answering" if SITE_PROXY else "isn’t set up here"}, so Prowlarr can’t search '
                         f'{"it" if one else "them"}. Repair puts it back, or Stop Using the VPN in Check a Site takes '
                         f'{"it" if one else "them"} off.'))
    if not VPN:
        rows.append(lack('vpn', 'vpn', 'Downloads', 'Off',
                         'Downloads are off: this server has no VPN. Choose your VPN’s WireGuard file to turn them on.'))
        return rows
    if read(port) is False:
        rows.append(lack('forwarding', 'vpn', 'Port Forwarding', 'Off',
                         'The VPN doesn’t forward a port, so fewer people can send you a download and it can be '
                         'slow. Choose a WireGuard file made with port forwarding (NAT-PMP) on.'))
    for app, name in MANAGERS.items():
        given = read(clients.get(app))
        if isinstance(given, list) and not any(isinstance(c, dict) and c.get('enable') for c in given):
            rows.append(lack(f'client-{app}', 'repair', name, 'No download client',
                             f'{name} has no download client, so it can’t download what it finds. Repair puts '
                             'qBittorrent back.'))
    return rows


def sync_sites():
    """Sync Again: Prowlarr sends its sites to Radarr and Sonarr now, as it does by itself every few hours, then says
    what's still missing. Radarr tests each one it's sent, so this can take a while."""
    request = urllib.request.Request(f"{SETTINGS['prowlarr']['url']}/api/v1/command",
                                     json.dumps({'name': 'ApplicationIndexerSync'}).encode(), method='POST',
                                     headers={'X-Api-Key': SETTINGS['prowlarr']['key'], 'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(request, timeout=10) as response:
            command = json.load(response)
        for _ in range(60):
            time.sleep(1)
            if prowlarr(f"command/{command['id']}").get('status') in ('completed', 'failed', 'aborted', 'cancelled'):
                break
    except (OSError, ValueError, KeyError, TypeError):
        raise Refused('Prowlarr isn’t answering. Nothing was changed.') from None
    return services()


# Check a Site: why Prowlarr can't add or reach a search site, from this server's own network. Prowlarr's own test says
# only "Unable to connect to indexer, check your DNS settings and ensure IPv6 is working or disabled", or an SSL error,
# whatever the cause. On a new server the cause was the network: its router or provider drops a connection that names
# the site (the name rides in the open in TLS's first message), while the same address answers under another name.

A_HOST = re.compile(r'(?=.{1,253}$)([A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}')


def site_address(address, indexer):
    """The host, port and scheme to check: an address as typed, or the one Prowlarr has for a site of its own, by
    name. None for anything that isn't a site on the internet by its name."""
    if indexer:
        try:
            found = site_named(prowlarr('indexer'), indexer)
        except Exception:
            raise Refused('Prowlarr isn’t answering.') from None
        if not found:
            raise Refused(f'Prowlarr has no site named {safe(indexer)[:80]}.')
        fields = {f.get('name'): f.get('value') for f in found.get('fields') or []}
        address = str(fields.get('baseUrl') or next(iter(found.get('indexerUrls') or []), '') or '')
    address = address.strip()
    parts = urllib.parse.urlsplit(address if '://' in address else f'https://{address}')
    try:
        host, port = parts.hostname, parts.port
    except ValueError:
        return None
    if parts.scheme not in ('http', 'https') or not host or not A_HOST.fullmatch(host):
        return None
    return host.lower().rstrip('.'), port or (443 if parts.scheme == 'https' else 80), parts.scheme


def looked_up(host):
    """The addresses this server's own DNS gives, [] for none."""
    try:
        found = socket.getaddrinfo(host, None, type=socket.SOCK_STREAM)
    except (socket.gaierror, UnicodeError):
        return []
    return list(dict.fromkeys(item[4][0] for item in found))


def looked_up_publicly(host):
    """The addresses public DNS gives, asked over HTTPS, which a network's own DNS can't change: None when it can't be
    asked."""
    request = urllib.request.Request(f'https://cloudflare-dns.com/dns-query?name={urllib.parse.quote(host)}&type=A',
                                     headers={'Accept': 'application/dns-json'})
    try:
        with urllib.request.urlopen(request, timeout=5) as response:
            answer = json.load(response)
    except (OSError, ValueError):
        return None
    return [a.get('data') for a in answer.get('Answer') or [] if a.get('type') == 1]


def on_the_internet(address):
    try:
        return ipaddress.ip_address(address).is_global
    except ValueError:
        return False


def handshake(address, port, name, checked=True):
    """TLS to one address naming `name`: 'ok', 'certificate' (it answered, with a certificate that isn't the site's),
    'dropped' (cut off or never answered after the name was sent), 'refused' or 'timeout' (nothing answered at all)."""
    context = ssl.create_default_context()
    if not checked:
        context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
    try:
        plain = socket.create_connection((address, port), timeout=5)
    except ConnectionRefusedError:
        return 'refused'
    except OSError:
        return 'timeout'
    try:
        with context.wrap_socket(plain, server_hostname=name):
            return 'ok'
    except ssl.SSLCertVerificationError:
        return 'certificate'
    except (ssl.SSLError, OSError):
        return 'dropped'
    finally:
        plain.close()


def reaches(address, port):
    """A plain connection to one address, for a site without TLS: 'ok', 'refused' or 'timeout'."""
    try:
        socket.create_connection((address, port), timeout=5).close()
    except ConnectionRefusedError:
        return 'refused'
    except OSError:
        return 'timeout'
    return 'ok'


def first_page(address, port, host, scheme):
    """The status, headers and the start of the page the site sends to a program, as Prowlarr's request is: connected
    to the address found, and named, and checked, by the host."""
    plain = socket.create_connection((address, port), timeout=8)
    try:
        sock = ssl.create_default_context().wrap_socket(plain, server_hostname=host) if scheme == 'https' else plain
        named = host if port == (443 if scheme == 'https' else 80) else f'{host}:{port}'
        sock.sendall(f'GET / HTTP/1.1\r\nHost: {named}\r\nUser-Agent: {SAFARI}\r\nAccept: text/html\r\n'
                     'Connection: close\r\n\r\n'.encode())
        response = http.client.HTTPResponse(sock)
        response.begin()
        return (response.status, {k.lower(): v for k, v in response.getheaders()},
                response.read(65536).decode('utf-8', 'replace'))
    finally:
        plain.close()


def cloudflare_check(status, headers, page):
    return headers.get('cf-mitigated') == 'challenge' or (
        status in (403, 429, 503) and 'cloudflare' in headers.get('server', '').lower()
        and any(sign in page for sign in ('Just a moment', 'challenge-platform', 'cf-chl', 'Attention Required')))


def reach(host, port, scheme):
    """What happens when this server reaches for a site from its own network, step by step: its verdict, what that
    means, and the steps. Never connects to an address that isn't on the internet: a network that blocks a site by name
    often answers with one of those."""
    steps = []

    def step(name, ok, words):
        steps.append({'name': name, 'ok': ok, 'words': words})

    def said(verdict, words):
        return verdict, words, steps
    own, public = looked_up(host), looked_up_publicly(host)
    reachable = [a for a in own if on_the_internet(a)]
    if not reachable:
        sinkhole = ', '.join(own[:2])
        step('Name lookup', False, f'This network’s DNS gives {sinkhole} for it, an address that isn’t on the internet.'
             if own else 'This network’s DNS finds no address for it.')
        if public:
            step('Public DNS', True, f'Public DNS finds it at {public[0]}.')
            return said('dns', f'This network hides {host}: its DNS gives no address on the internet for it, while '
                               'public DNS does. The router or internet provider blocks the site by name. Choose '
                               'another site, or change this server’s DNS to a public one, such as 1.1.1.1.')
        if public is None:     # Not "no such name": a network that hides sites often stops public DNS too.
            step('Public DNS', False, 'Public DNS couldn’t be asked from this network.')
            return said('dns', f'This network’s DNS gives no address on the internet for {host}, and public DNS '
                               'couldn’t be asked from here to compare. The router or internet provider may block '
                               'the site by name, or the name may be wrong. Check the address, choose another site, '
                               'or change this server’s DNS to a public one, such as 1.1.1.1.')
        return said('missing', f'{host} isn’t found anywhere: the name doesn’t exist, or the site has gone. Check the '
                               'address, or choose another site.')
    step('Name lookup', True, f'Found at {reachable[0]}.')
    first = reachable[0]
    shake = handshake(first, port, host) if scheme == 'https' else reaches(first, port)
    if shake in ('refused', 'timeout'):
        step('Connection', False, 'Nothing answers at that address.' if shake == 'timeout'
             else 'The address turns the connection away.')
        return said('down', f'{host} doesn’t answer from this network. The site may be down, or the network blocks '
                            'its address. Try again later, or choose another site.')
    if scheme == 'https':
        if shake == 'dropped':
            step('Secure connection', False, 'Cut off as soon as the connection named the site.')
            other = handshake(first, port, 'example.com', checked=False)
            if other in ('ok', 'certificate'):
                step('Same address, another name', True, 'Answers when the connection names another site.')
                return said('name', f'This network blocks {host} by name: the connection is cut off as soon as it '
                                    'names the site, while the same address answers under another name. That’s the '
                                    'router or internet provider, not Prowlarr, whatever Prowlarr’s error says. Choose '
                                    'another site.')
            step('Same address, another name', False, 'Cut off under another name too.')
            return said('down', f'{host} cuts every secure connection off. The site may be down, or the network blocks '
                                'its address. Try again later, or choose another site.')
        if shake == 'certificate':
            step('Secure connection', False, 'Answered with a certificate that isn’t the site’s.')
            return said('certificate', f'Something answers for {host} with a certificate that isn’t the site’s: a '
                                       'network that blocks it often puts a page of its own there. Prowlarr refuses '
                                       'it, rightly. Choose another site.')
        step('Secure connection', True, 'The site’s own certificate.')
    try:
        status, headers, page = first_page(first, port, host, scheme)
    except (OSError, http.client.HTTPException, ssl.SSLError):
        step('First page', False, 'The site stopped answering before it sent a page.')
        return said('down', f'{host} connects, then stops answering. The site may be overloaded. Try again later.')
    if cloudflare_check(status, headers, page):
        step('First page', False, 'Cloudflare asks for a browser check first.')
        bypass = ' Prowlarr can search it only through a Cloudflare bypass' + (
            ', such as this server’s Byparr, set as a proxy in Prowlarr for this site.' if 'byparr' in SERVICES
            else ', which this server doesn’t have. Choose another site.')
        return said('cloudflare', f'{host} answers, but Cloudflare stops programs with a browser check.{bypass}')
    step('First page', status < 500, f'Answered: HTTP {status}.')
    if status >= 500:
        return said('down', f'{host} answers with an error of its own (HTTP {status}). Try again later.')
    return said('ok', f'This server reaches {host}. If Prowlarr still can’t, its own log says why.')


# Sites through the VPN. Prowlarr sends a site through a proxy when the site has a tag of the proxy's (a proxy with no
# tag is off), so setup gives each server with a VPN the VPN's own proxy (SITE_PROXY), and Use the VPN for This Site adds
# Prowlarr's proxy for it, "Prism VPN", tagged prism-vpn, and gives the site that tag. Every other site, and everything
# else on the server, stays on its own connection. Neither proxy connects while the VPN is down, and Prowlarr never
# skips a proxy that fails (IndexerHttpClient.GetProxies), so a site set to use the VPN is then not searched at all,
# rather than from the server's own network.

VPN_TAG, VPN_PROXY = 'prism-vpn', 'Prism VPN'
VPN_HELPS = ('dns', 'name', 'certificate', 'down')     # Check a Site's verdicts where this network may be what blocks.
PROXY_DOWN = ('The VPN’s proxy for search sites isn’t answering, so Prowlarr can’t reach these sites. Repair, in Server '
              'Details on the server’s Mac, puts it back.')


def prowlarr_send(path, body, method='POST', timeout=10):
    """A change through Prowlarr's API, and its reply."""
    request = urllib.request.Request(f"{SETTINGS['prowlarr']['url']}/api/v1/{path}", json.dumps(body).encode(),
                                     method=method, headers={'X-Api-Key': SETTINGS['prowlarr']['key'],
                                                             'Content-Type': 'application/json'})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        text = response.read()
    return json.loads(text) if text.strip() else None


def vpn_tag(create=False):
    """The id of Prowlarr's prism-vpn tag, made when asked; None without one."""
    found = next((t.get('id') for t in prowlarr('tag') if t.get('label') == VPN_TAG), None)
    if found is None and create:
        found = prowlarr_send('tag', {'label': VPN_TAG})['id']
    return found


def site_proxy(tag):
    """Prowlarr's "Prism VPN" proxy, for the sites with the tag, at the VPN's proxy: added, or put right where it was
    changed. Saved without Prowlarr's test of a proxy, which asks Prowlarr's own server through it, as the site's test
    that follows says more."""
    wanted = {'host': SITE_PROXY['host'], 'port': int(SITE_PROXY['port'])}
    mine = next((p for p in prowlarr('indexerproxy') if p.get('name') == VPN_PROXY), None)
    if mine is None:
        mine = {**next(p for p in prowlarr('indexerproxy/schema') if p.get('implementation') == 'Http'), 'name': VPN_PROXY}
    fields = {f.get('name'): f.get('value') for f in mine.get('fields') or []}
    if mine.get('id') and all(fields.get(k) == v for k, v in wanted.items()) and tag in (mine.get('tags') or []):
        return
    body = {**mine, 'tags': sorted(set(mine.get('tags') or []) | {tag}),
            'fields': [{**f, 'value': wanted[f['name']]} if f.get('name') in wanted else f for f in mine.get('fields') or []]}
    if mine.get('id'):
        prowlarr_send(f"indexerproxy/{mine['id']}?forceSave=true", body, 'PUT')
    else:
        prowlarr_send('indexerproxy?forceSave=true', body)


def mend_site_proxy():
    """The warm run's: "Prism VPN" put back, or right, while any site has its tag, so a proxy deleted or changed in
    Prowlarr doesn't leave those sites on the server's own connection for long."""
    if not SITE_PROXY:
        return
    tag = vpn_tag()
    if tag is not None and any(tag in (site.get('tags') or []) for site in prowlarr('indexer')):
        site_proxy(tag)


def proxy_answers():
    """Whether the VPN's proxy takes a connection, where the helper reaches it as Prowlarr does; None where it can't
    tell (Prowlarr in a container of its own)."""
    if SITE_PROXY.get('host') not in ('127.0.0.1', 'localhost'):
        return None
    try:
        socket.create_connection(('127.0.0.1', int(SITE_PROXY['port'])), timeout=2).close()
    except OSError:
        return False
    return True


def vpn_up():
    try:
        return vpn_status()['healthy']
    except Exception:
        return False


def prowlarr_test(site, timeout=40):
    """Prowlarr's own test of a site, as its Test button runs it, with whatever tags the site is given: None when it
    passes, else what Prowlarr says, without any address in it."""
    request = urllib.request.Request(f"{SETTINGS['prowlarr']['url']}/api/v1/indexer/test", json.dumps(site).encode(),
                                     method='POST', headers={'X-Api-Key': SETTINGS['prowlarr']['key'],
                                                             'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(request, timeout=timeout):
            return None
    except urllib.error.HTTPError as error:
        try:
            failures = json.loads(error.read(65536))
        except ValueError:
            failures = None
        if error.code != 400 or not isinstance(failures, list):
            raise
    said = [str(f.get('errorMessage') or '') for f in failures if isinstance(f, dict) and not f.get('isWarning')]
    if not said and failures:
        return None     # Warnings alone: it passes.
    words = re.sub(r'\s*\b(?:https?|ftp)://\S+', '', said[0] if said else '').strip()
    return safe(words)[:300] or 'It failed without saying why.'


def site_named(listed, name):
    """One of Prowlarr's sites by the name the apps have for it: its own, or as indexers() gives it, made safe and cut
    to 80 characters, where only one site has that. None for none."""
    exact = next((i for i in listed if i.get('name') == name), None)
    if exact or not name:
        return exact
    alike = [i for i in listed if safe(i.get('name') or 'Indexer')[:80] == name]
    return alike[0] if len(alike) == 1 else None


def prowlarr_site(host, indexer):
    """The Prowlarr site checked: by name, or the one whose address has the host typed. None for none."""
    try:
        listed = prowlarr('indexer')
    except Exception:
        return None
    if indexer:
        return site_named(listed, indexer)
    for site in listed:
        fields = {f.get('name'): f.get('value') for f in site.get('fields') or []}
        address = str(fields.get('baseUrl') or next(iter(site.get('indexerUrls') or []), '') or '')
        try:
            if (urllib.parse.urlsplit(address).hostname or '').lower().rstrip('.') == host:
                return site
        except ValueError:
            continue
    return None


def check_site(address, indexer):
    """What happens when this server reaches for a site, step by step, what it means, and Prowlarr's own test of it
    where it's one of Prowlarr's sites, run at the same time: with the VPN, where the site goes through it. `vpn` says
    whether this server can send sites through its VPN (can), whether this one goes that way (on), and whether that's
    worth trying (offer): where this network may be what blocks it, or Prowlarr's test fails, but never for Cloudflare's
    check, which a VPN's addresses meet more often."""
    target = site_address(address, indexer)
    if not target:
        raise Refused('That isn’t a site’s address. Type one like example.org.')
    host, port, scheme = target
    site = prowlarr_site(host, indexer)
    try:
        tag = vpn_tag() if site else None
    except Exception:
        tag = None
    on = tag is not None and tag in (site.get('tags') or [])

    def tested():
        try:
            return prowlarr_test(site), True
        except (OSError, ValueError):
            return None, False
    with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
        test = pool.submit(tested) if site else None
        verdict, words, steps = reach(host, port, scheme)
        failed, asked = test.result() if test else (None, False)
    name = safe(site.get('name') or host)[:80] if site else host
    if asked:
        steps.append({'name': 'Prowlarr’s test, through the VPN' if on else 'Prowlarr’s test', 'ok': failed is None,
                      'words': 'Passed.' if failed is None else failed})
    elif site:
        steps.append({'name': 'Prowlarr’s test', 'ok': False, 'words': 'Prowlarr didn’t answer.'})
    if on and not SITE_PROXY:
        verdict, words = 'vpn-failing', (f'{name} is set to go through the VPN, but this server has no proxy for it '
                                         'now, so Prowlarr can’t search it. Repair puts the proxy back, or Stop Using '
                                         'the VPN takes the site off it.')
    elif on and asked:
        if failed is None:
            verdict, words = 'vpn', (f'This network blocks {host}, so Prowlarr reaches it through the VPN, and its test '
                                     'passes.' if verdict in VPN_HELPS else f'Prowlarr reaches {host} through the VPN, and '
                                     'its test passes.' + (' This network reaches it too, so it could go back to the '
                                                           'server’s own connection.' if verdict == 'ok' else ''))
        else:
            verdict, words = 'vpn-failing', (f'Prowlarr can’t reach {host} even through the VPN.' +
                                             (' The VPN is down.' if not vpn_up() else f' Its test said: {failed}'))
    elif verdict == 'ok' and asked:
        words = (f'This server reaches {host}, and Prowlarr’s own test of {name} passes.' if failed is None else
                 f'This server reaches {host}, but Prowlarr’s own test of {name} fails: {failed}')
    offer = bool(SITE_PROXY) and not on and verdict not in ('cloudflare', 'missing') and \
        (verdict in VPN_HELPS or bool(site and asked and failed))
    if offer:
        words += (' Or use the VPN for this site: Prowlarr then reaches it from the VPN’s network, and every other site '
                  'stays on this one.' if site else
                  ' Or use the VPN for it: add it in Prowlarr with the tag prism-vpn, and Prowlarr reaches it through '
                  'the VPN.')
    elif not SITE_PROXY and VPN and VPN['kind'] == 'wireguard' and verdict in VPN_HELPS:
        words += ' Repair, in Server Details on the server’s Mac, lets Prowlarr reach a site like this through the VPN.'
    return {'host': host, 'verdict': verdict, 'words': words, 'steps': steps,
            'vpn': {'can': bool(SITE_PROXY) or on, 'on': on, 'offer': offer, 'site': name if site else None}}


def site_vpn(indexer, on):
    """Use the VPN for This Site, or Stop Using the VPN, for one of Prowlarr's sites by name. On: the site is given the
    prism-vpn tag only once Prowlarr's own test of it, with the tag, passes, so a site that fails stays as it was. With
    no name, for a site to add in Prowlarr: the tag and the proxy are made, so the site can be given the tag as it's
    added. Off: the tag taken off; the proxy stays, for other sites."""
    if not SITE_PROXY and on:
        raise Refused(f'{server_name()}’s VPN can’t carry Prowlarr’s searches yet.' +
                      (' Repair, in Server Details on the server’s Mac, adds that.' if VPN and VPN['kind'] == 'wireguard'
                       else '' if VPN else ' It has no VPN.'))
    try:
        listed = prowlarr('indexer')
    except Exception:
        raise Refused('Prowlarr isn’t answering. Nothing was changed.') from None
    site = site_named(listed, indexer) if indexer else None
    if indexer and not site:
        raise Refused(f'Prowlarr has no site named {safe(indexer)[:80]}.')
    name = safe(site.get('name'))[:80] if site else ''
    tags = set(site.get('tags') or []) if site else set()
    try:
        if not on:
            tag = vpn_tag()
            if site and tag in tags:
                prowlarr_send(f"indexer/{site['id']}?forceSave=true", {**site, 'tags': sorted(tags - {tag})}, 'PUT')
            return {'on': False, 'words': f'Prowlarr reaches {name or "the site"} on this server’s own connection '
                                          'again.'}
        if not vpn_up():
            raise Refused('The VPN is down, so Prowlarr can’t try the site through it. Nothing was changed.')
        if proxy_answers() is False:
            raise Refused(PROXY_DOWN)
        tag = vpn_tag(create=True)
        site_proxy(tag)
        if not site:
            return {'on': False, 'words': 'Add the site in Prowlarr with the tag prism-vpn: Prowlarr then tests it, and '
                                          'searches it, through the VPN.'}
        other = [p for p in prowlarr('indexerproxy') if p.get('name') != VPN_PROXY
                 and p.get('implementation') != 'FlareSolverr' and tags & set(p.get('tags') or [])]
        if other:
            raise Refused(f'{name} already goes through another proxy in Prowlarr, {safe(other[0].get("name"))[:80]}, '
                          'and Prowlarr uses only one. Nothing was changed.')
        changed = {**site, 'tags': sorted(tags | {tag})}
        failed = prowlarr_test(changed, timeout=60)
        if failed:
            raise Refused(f'Prowlarr couldn’t reach {name} through the VPN either, so it stays as it was. Its test '
                          f'said: {failed}')
        if tag not in tags:
            prowlarr_send(f"indexer/{site['id']}?forceSave=true", changed, 'PUT')
    except urllib.error.HTTPError as error:
        raise Refused(f'Prowlarr turned the change down (HTTP {error.code}).') from None
    except (OSError, ValueError, KeyError, TypeError, StopIteration):
        raise Refused('Prowlarr isn’t answering. Check the site in Prowlarr before trying again.') from None
    return {'on': True, 'words': f'Prowlarr now reaches {name} through the VPN, and its test passes. Every other site '
                                 'stays on this server’s own connection.'}


def services():
    """One failed read leaves only its own part unknown."""
    # Jellyfin is a Mac app, checked on its own, unless it's one of the Docker install's containers, as on Linux.
    app = VIDEO and 'jellyfin' not in SERVICES
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
        jobs = [pool.submit(f, *a) for f, a in ((states, (list(SERVICES),)), (jellyfin_service if app else lambda: None, ()),
                                                (selector if SELECTOR else lambda: None, ()), (indexers, ()), (missing, ()))]

        def result(job, fallback):
            try:
                return job.result()
            except Exception:
                return fallback
        found, restarting = result(jobs[0], None), restart_under_way()
        rows = [container_row(name, found, restarting) for name in SERVICES]
        rows += ([result(jobs[1], service('jellyfin'))] if app else []) + ([result(jobs[2], service('selector'))] if SELECTOR else [])
        return {'docker': found is not None, 'stackOff': stack_off(), 'services': rows,
                'indexers': result(jobs[3], None), 'missing': result(jobs[4], None)}


def restart(service):
    if service not in SERVICES:     # Docker may still run it, but this server's settings leave it out.
        raise Refused(f'{server_name()} doesn’t have {service}.')
    if stack_off():
        raise Refused('The media stack is switched off.')
    STATE.mkdir(exist_ok=True)
    with RESTART_LOCK.open('a+') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Refused('A restart is already under way. Nothing was changed.') from None
        found = states([service])
        kind, name = runs_as(service)
        if found is None:
            raise Refused('Docker is not answering. Nothing was changed.')
        if service not in found:
            raise Refused(f'{service} is not in Docker. Nothing was changed.' if kind == 'docker' else
                          f'{service} is not installed. Nothing was changed.')
        if found[service]['status'] == 'restarting':
            raise Refused(f'{service} is already restarting.')
        lock.truncate(0)
        lock.write(service)
        lock.flush()
        # kickstart -k stops the job and starts it again at once, as docker restart does.
        command = DOCKER + ['restart', name] if kind == 'docker' else ['/bin/launchctl', 'kickstart', '-k',
                                                                         f'gui/{os.getuid()}/{name}']
        subprocess.run(command, check=True, capture_output=True, stdin=subprocess.DEVNULL, timeout=120)
        lock.truncate(0)
    return services()


MEDIA_WAIT = 10     # Seconds each program has to list the media folder.


def media(wait=MEDIA_WAIT, only=None):
    """Whether each program that uses the media can list it now: ok, refused, or no answer within wait seconds. macOS
    ties the permission for an external drive or Documents to the program as it was when allowed, so an update can lose
    it, and macOS asks again only on the server's screen, when that program next tries. Read-only: the helper lists the
    folder itself, and each service lists it through its own API. Setup's last step runs it for one program at a time
    with two minutes (--media 120 PROGRAM), so each program's question comes then, while setup names that program."""
    inside = urllib.parse.quote('/data' if DOCKER_INSTALL else str(DATA))     # Where the containers see it.

    def book_folders():
        with audiobookshelf(wait) as call:
            return json.loads(call(f'/api/filesystem?path={inside}'))['directories']

    def book_destination():     # Shelfmark's own check that it can write in the books folder it puts books in.
        return shelfmark()('/api/settings/downloads/action/test_destination', {}).get('success')

    def subtitle_folders():     # Bazarr lists a folder it can't read as empty.
        request = urllib.request.Request(f"{BAZARR['url']}/api/files?path={inside}", headers={'X-API-KEY': BAZARR['key']})
        with urllib.request.urlopen(request, timeout=wait) as response:
            return json.load(response)
    probes = {'helper': lambda: os.listdir(DATA),
              # Jellyfin sees it as the containers do where it's one of them, as on Linux, and as it is on a Mac.
              **({'jellyfin': lambda: jellyfin('/Environment/DirectoryContents?includeDirectories=true'
                                               '&includeFiles=true&path='
                                               + (inside if 'jellyfin' in SERVICES else urllib.parse.quote(str(DATA))),
                                               token=jellyfin_key(), timeout=wait)} if VIDEO else {}),
              # The slash at the end makes them list the folder, not its parent.
              **{app: lambda app=app: arr(app, f'filesystem?includeFiles=true&path={inside}%2F', wait)['directories']
                 for app in APPS},
              **({'qbittorrent': lambda: qbit(f'app/getDirectoryContent?dirPath={inside}', timeout=wait)}
                 if 'qbittorrent' in SETTINGS else {}),
              **({'audiobookshelf': book_folders} if AUDIOBOOKSHELF else {}),
              **({'shelfmark': book_destination} if 'books' in OFFERED and 'shelfmark' in SETTINGS else {}),
              **({'bazarr': subtitle_folders} if BAZARR else {})}
    probes = {name: listing for name, listing in probes.items() if only is None or name in only}
    found = {}

    def probe(name, listing):     # The folder always holds the ones setup made, so an empty listing is a refusal.
        try:
            found[name] = 'ok' if listing() else 'refused'
        except urllib.error.HTTPError:     # It answered, with an error.
            found[name] = 'refused'
        except (urllib.error.URLError, ConnectionError, TimeoutError):
            found[name] = 'no answer'
        except OSError:     # The helper's own listing: macOS's refusal, or the folder gone.
            found[name] = 'refused'
        except Exception:
            found[name] = 'no answer'
    threads = [threading.Thread(target=probe, args=item, daemon=True) for item in probes.items()]
    for thread in threads:
        thread.start()
    end = time.time() + wait
    for thread in threads:
        thread.join(max(0, end - time.time()))
    return {'media': [{'service': name, 'state': found.get(name, 'no answer')} for name in probes]}


# The library: what Radarr and Sonarr have files for. Never a path, a key or a link.

VIDEO_CODECS = {'x265': 'HEVC', 'h265': 'HEVC', 'hevc': 'HEVC', 'x264': 'H.264', 'h264': 'H.264', 'av1': 'AV1'}
AUDIO_CODECS = {'EAC3': 'Dolby Digital Plus', 'AC3': 'Dolby Digital', 'TrueHD': 'Dolby TrueHD', 'AAC': 'AAC',
                'HE-AAC': 'AAC', 'DTS': 'DTS', 'DTS-HD MA': 'DTS-HD MA', 'DTS-X': 'DTS:X', 'FLAC': 'FLAC', 'Opus': 'Opus'}


def languages(codes):
    """Radarr's 'eng/eng/chi' as ['eng', 'chi']: three-letter codes the app names."""
    return list(dict.fromkeys(c for c in str(codes or '').split('/') if re.fullmatch('[a-z]{3}', c)))[:30]


def file_facts(file):
    """A Radarr movie file's or a Sonarr episode file's size, quality ('Bluray-2160p', and '4K' to say), picture, sound and
    subtitle languages, as a title's page shows them. Its mediaInfo is the same in both."""
    quality, info = (file.get('quality') or {}).get('quality') or {}, file.get('mediaInfo') or {}
    resolution = quality.get('resolution') or 0
    kind = str(info.get('videoDynamicRangeType') or info.get('videoDynamicRange') or '')
    codec = str(info.get('audioCodec') or '')
    channels = info.get('audioChannels') or 0
    return {
        'size': file.get('size') or 0,
        'quality': safe(quality.get('name') or ''),
        'label': {2160: '4K', 1080: '1080p', 720: '720p'}.get(resolution, 'SD' if resolution else ''),
        'video': {'resolution': safe(info.get('resolution') or '').replace('x', '×'),
                  'range': 'Dolby Vision' if 'DV' in kind else 'HDR10+' if 'HDR10Plus' in kind
                  else 'HDR10' if 'HDR10' in kind else 'HDR' if 'HDR' in kind or 'HLG' in kind else '',
                  'codec': VIDEO_CODECS.get(str(info.get('videoCodec')).lower(), safe(info.get('videoCodec') or ''))}
        if info else None,
        'audio': {'codec': AUDIO_CODECS.get(codec.removesuffix(' Atmos'), safe(codec)) + (' Atmos' if 'Atmos' in codec else ''),
                  'channels': {1: 'Mono', 2: 'Stereo'}.get(channels, f'{channels:g}' if channels else ''),
                  'languages': languages(info.get('audioLanguages'))} if info else None,
        'subtitles': languages(info.get('subtitles')),
    }


def library_movie(movie, settled=None, looking=True):
    """`note`, only for a movie that came as a lesser copy: why (lesser_note()). `settled` is selector_settled()'s, and
    `looking` selector_looks()'s."""
    file = movie.get('movieFile') or {}
    note = lesser_note((settled or {}).get(f"movie:{movie['id']}"), file.get('id'), looking)
    return {
        'id': movie['id'], 'tmdbId': movie.get('tmdbId') or 0, 'title': safe(movie.get('title') or 'Movie')[:200],
        'year': movie.get('year') or 0, 'picture': poster(movie), 'backdrop': poster(movie, 'fanart'),
        **file_facts(file),
        'runtime': movie.get('runtime') or 0, 'certification': safe(movie.get('certification') or '')[:10],
        'genres': [safe(g) for g in movie.get('genres') or []][:6], 'language': original_name(movie),
        'overview': safe(movie.get('overview') or '')[:1000], **({'note': note} if note else {})}


def original_name(title):
    """The language a movie or show was made in, as Radarr and Sonarr name it ("Hindi"), for the TVs' language filter and
    their Bollywood tab; '' when they don't know it."""
    name = (title.get('originalLanguage') or {}).get('name') if isinstance(title.get('originalLanguage'), dict) else None
    return safe(name)[:40] if isinstance(name, str) and name not in ('Unknown', 'Any', 'Original') else ''


def library_show(show, settled=None, looking=True):
    """Seasons count only episodes that have aired or have a file, so unaired ones never look missing. A season some of
    whose episodes came as lesser copies has a `note` saying so (lesser_note()); `settled` is selector_settled()'s, and
    `looking` selector_looks()'s."""
    now, seasons, lesser = time.time(), {}, {}
    sizes = {s.get('seasonNumber'): (s.get('statistics') or {}).get('sizeOnDisk') or 0 for s in show.get('seasons') or []}
    for episode in arr('sonarr', f"episode?seriesId={int(show['id'])}"):
        aired = (epoch(episode.get('airDateUtc')) or now + 1) <= now
        if aired or episode.get('hasFile'):
            number = episode.get('seasonNumber') or 0
            season = seasons.setdefault(number, {'owned': 0, 'total': 0, 'size': sizes.get(number, 0)})
            season['total'] += 1
            season['owned'] += bool(episode.get('hasFile'))
            note = episode.get('hasFile') and lesser_note((settled or {}).get(f"tv:{episode.get('id')}"), episode.get('episodeFileId'), looking)
            if note:
                lesser.setdefault(number, []).append(note)
    for number, notes in lesser.items():
        alike = len(set(notes)) == 1
        seasons[number]['note'] = notes[0] if alike and len(notes) == seasons[number]['owned'] else \
            f"{len(notes)} episode{'s' * (len(notes) > 1)}: " + (notes[0][0].lower() + notes[0][1:] if alike
                                                             else 'only a lesser copy was available' + '; still looking for a better one' * looking)
    # Specials are listed only when one is in the library, as what is there: they are never incomplete.
    specials = seasons.pop(0, None)
    rows = [{'number': n, **s} for n, s in sorted(seasons.items())]
    if specials and specials['owned']:
        rows.insert(0, {'number': 0, **specials, 'total': specials['owned']})
    return {
        'id': show['id'], 'tvdbId': show.get('tvdbId') or 0, 'tmdbId': media_id(show.get('tmdbId')),
        'title': safe(show.get('title') or 'Show')[:200],
        'year': show.get('year') or 0, 'picture': poster(show), 'backdrop': poster(show, 'fanart'), 'logo': poster(show, 'clearlogo'),
        'status': safe(show.get('status') or ''),
        'genres': [safe(g) for g in show.get('genres') or []][:6], 'language': original_name(show),
        'overview': safe(show.get('overview') or '')[:1000], 'size': sum(s['size'] for s in rows),
        'owned': sum(s['owned'] for s in rows if s['number']), 'total': sum(s['total'] for s in rows if s['number']),
        'seasons': rows}


SHOW_BACKDROPS = STATE / 'show-backdrops.json'


def show_backdrops(ids):
    """TMDB's backdrop for each show, by TMDB ID, as Seerr has it. Sonarr's fanart comes from TVDB, where it often has
    the title printed on it, which then shows twice under the logo. Kept a week, so a read asks Seerr only about shows
    new to the library; one Seerr didn't answer for is asked again next time."""
    try:
        kept = json.loads(SHOW_BACKDROPS.read_text())
    except (OSError, ValueError):
        kept = {}
    kept, now = kept if isinstance(kept, dict) else {}, time.time()
    stale = [i for i in ids if not (isinstance(kept.get(str(i)), dict) and 0 <= now - (kept[str(i)].get('at') or 0) < 7 * DAY)]
    if stale:
        app = seerr()

        def one(tmdb):
            try:
                item = app.api.get(f'/tv/{int(tmdb)}')
            except (ApiError, OSError, ValueError):
                return tmdb, None
            backdrop = item.get('backdropPath') if isinstance(item, dict) else None
            return tmdb, {'at': now, 'backdrop': picture('https://image.tmdb.org/t/p/w1280' + str(backdrop or ''))}
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            kept.update({str(tmdb): entry for tmdb, entry in pool.map(one, stale) if entry})
        with contextlib.suppress(OSError):
            with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
                json.dump(kept, file)
            os.replace(file.name, SHOW_BACKDROPS)
    return {i: kept[str(i)].get('backdrop') for i in ids if isinstance(kept.get(str(i)), dict)}


LAST_LIBRARY = STATE / 'last-library.json'     # The library as last sent, for while a service doesn't answer.
JUST_ADDED = 3600     # How long a movie Jellyfin hasn't added is only getting ready. After that, something is wrong with it.


def last_library():
    """None for a list that was never read, and for one another release of this kept: its titles can lack something the
    apps count on by now."""
    def titles(kind, number):
        return None if kept[kind] is None else [t for t in kept[kind] if isinstance(t, dict) and {'id', number} <= t.keys()]
    try:
        kept = json.loads(LAST_LIBRARY.read_text())
        if kept['release'] != RELEASE:
            raise ValueError
        return {'movies': titles('movies', 'tmdbId'), 'shows': titles('shows', 'tvdbId'),
                'videos': titles('videos', 'id') if kept.get('videos') is not None else None}
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return {'movies': None, 'shows': None, 'videos': None}


def keep_library(found, last):
    """Written only when it changed: every screen reads the library as it opens."""
    if found == last:
        return
    with contextlib.suppress(OSError):
        with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
            json.dump({'release': RELEASE, **found}, file, ensure_ascii=False)
        os.replace(file.name, LAST_LIBRARY)


def owned_movies():
    return [m for m in arr('radarr', 'movie') if m.get('hasFile') and m.get('movieFile')]


def owned_shows():
    return [s for s in arr('sonarr', 'series') if (s.get('statistics') or {}).get('episodeFileCount')]


def file_name(path):
    return unicodedata.normalize('NFC', str(path or '').rsplit('/', 1)[-1])     # A Mac's disk can hold é as two letters.


def movie_files(owned):
    """Each movie's file: its ID in Radarr and its name."""
    return {m['id']: [m['movieFile'].get('id'), file_name(m['movieFile'].get('relativePath') or m['movieFile'].get('path'))] for m in owned}


def show_files(owned):
    """How many episodes each show has, and their size: Sonarr's list doesn't name them."""
    return {s['id']: [s['statistics']['episodeFileCount'], s['statistics'].get('sizeOnDisk')] for s in owned}


def library():
    """Movies with a file and shows with at least one episode file. `errors` names Radarr, Sonarr or Jellyfin when it did
    not answer, and its part is then as last read: the files are still there, and still play. A list is None only when
    it was never read. A movie is `ready` once it can play: not in the first hour while Jellyfin hasn't added it yet."""
    files, taken = {}, taken_titles()     # What each app has files for, to tell Jellyfin when it changed.
    settled, looking = {}, False
    with contextlib.suppress(Exception):     # Titles that came as lesser copies, to say why.
        settled, looking = selector_settled(), selector_looks()

    def movies():
        owned = owned_movies()
        files['movies'] = movie_files(owned)
        return [{**library_movie(m, settled, looking), 'added': came('radarr', m, taken)} for m in owned]

    def shows():
        owned = owned_shows()
        files['tvshows'] = show_files(owned)
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            found = list(pool.map(lambda s: {**library_show(s, settled, looking), 'added': came('sonarr', s, taken)}, owned))
        with contextlib.suppress(Exception):     # Without Seerr, Sonarr's own fanart.
            backdrops = show_backdrops([s['tmdbId'] for s in found if s['tmdbId']])
            for show in found:
                show['backdrop'] = backdrops.get(show['tmdbId']) or show['backdrop']
        return found
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        # Jellyfin briefly: one that hangs mustn't hold up the library. A kind the server isn't for is empty.
        nothing = lambda empty: pool.submit(lambda: empty)
        jobs = {'radarr': pool.submit(movies) if 'movies' in OFFERED else nothing([]),
                'sonarr': pool.submit(shows) if 'shows' in OFFERED else nothing([]),
                'jellyfin': pool.submit(jellyfin_movies, 4) if VIDEO else nothing({}),
                'videos': pool.submit(jellyfin_videos, 4) if VIDEO else nothing([])}
        found, errors = {}, []
        for service, job in jobs.items():
            try:
                found[service] = job.result()
            except Exception:
                found[service] = None
                errors.append(service)
    errors = list(dict.fromkeys('jellyfin' if e == 'videos' else e for e in errors))
    last = last_library()
    before = {m.get('tmdbId'): m for m in last['movies'] or []}
    if found['radarr'] is None and last['movies'] is not None:
        found['radarr'] = [dict(m) for m in last['movies']]
    reply = {'movies': found['radarr'], 'shows': last['shows'] if found['sonarr'] is None else found['sonarr']}
    # Radarr's own, as last read when it didn't answer: never a movie of its as a video.
    reply['videos'] = last['videos'] if found['videos'] is None or 'radarr' in errors else \
        home_videos(found['videos'], found['radarr'], {name for _, name in files.get('movies', {}).values()})
    left, waiting = times(LEFT_WATCHING), False
    for movie in reply['movies'] or []:
        new = 0 <= time.time() - (movie['added'] or 0) < JUST_ADDED
        if found['jellyfin'] is None:
            seen = before.get(movie['tmdbId']) or {}
            had = seen.get('ready') is True and seen.get('added') == movie['added']     # This very file, when it last answered.
            movie.update(viewing=seen.get('viewing'), choices=seen.get('choices') or [], ready=not new or had)
        else:
            item = found['jellyfin'].get(movie['tmdbId'])
            name = files.get('movies', {}).get(movie['id'], (None, ''))[1]
            movie.update(viewing=item and viewing(item), choices=choices(item), ready=not new or has_file(item, name))
            waiting = waiting or not movie['ready']
        movie['left'] = is_left(left, f"movie:{movie['tmdbId']}", (movie['viewing'] or {}).get('last'))
    keep_library(reply, last)
    if found['jellyfin'] is not None:
        have_jellyfin_look(files, waiting)
    return {**reply, 'errors': errors}


def has_file(item, name):
    """Whether Jellyfin has this very file. After an upgrade it has the old one, which is gone, until it looks again."""
    names = [file_name(s.get('Path')) for s in (item or {}).get('MediaSources') or []]
    return bool(item) and (not name or not any(names) or name in names)


JELLYFIN_LOOKED = STATE / 'jellyfin-looked.json'     # What Radarr and Sonarr had files for when Jellyfin last looked, and when.
LOOK_AGAIN = 120     # Seconds before it's asked again for a movie it still hasn't added.
LOOK_ANSWER = 3     # Seconds it gets to answer: a read of the library waits for it.


def tell_jellyfin():
    """For --warm: Jellyfin hears of a finished download within a minute while the apps are in use, or else within ten.
    Opening a screen with the library tells it at once."""
    if not VIDEO:
        return
    files = {}
    if 'movies' in OFFERED:
        with contextlib.suppress(Exception):
            files['movies'] = movie_files(owned_movies())
    if 'shows' in OFFERED:
        with contextlib.suppress(Exception):
            files['tvshows'] = show_files(owned_shows())
    have_jellyfin_look(files, False)


def have_jellyfin_look(files, waiting):
    """Has Jellyfin look through its movies or its shows when what Radarr or Sonarr has files for changed, and again
    while a new movie is `waiting`. Nothing else tells it, and by itself it can take half an hour to notice. It isn't
    asked twice for the same thing within two minutes, not even when it ran out of time: it can have heard and be busy,
    and it looks once for each time it is asked."""
    try:
        looked = json.loads(JELLYFIN_LOOKED.read_text())
    except (OSError, ValueError):
        looked = {}
    looked, now, due = looked if isinstance(looked, dict) else {}, time.time(), {}
    for kind, had in files.items():
        mark = hashlib.sha256(json.dumps(had, sort_keys=True).encode()).hexdigest()
        before = looked.get(kind) if isinstance(looked.get(kind), dict) else {}
        just_asked = before.get('asked') == mark and 0 <= now - (before.get('at') or 0) < LOOK_AGAIN
        if not just_asked and (before.get('files') != mark or (kind == 'movies' and waiting)):
            due[kind] = {'files': before.get('files'), 'asked': mark, 'at': now}
    if not due:
        return

    def note():
        with contextlib.suppress(OSError):
            with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
                json.dump({**looked, **due}, file)
            os.replace(file.name, JELLYFIN_LOOKED)
    note()     # First, so that another read of the library meanwhile doesn't ask too.
    ran_out = lambda error: isinstance(error, TimeoutError) or isinstance(getattr(error, 'reason', None), TimeoutError)
    missed, busy, libraries = set(), False, []
    try:
        key = jellyfin_key()
        libraries = jellyfin('/Library/VirtualFolders', token=key, timeout=LOOK_ANSWER) or []
    except Exception as error:
        missed, busy = set(due), ran_out(error)
    for one in libraries:
        # A library of mixed titles has no type, or "mixed".
        holds = set(due) if one.get('CollectionType') in ('mixed', None) else {one['CollectionType']} & set(due)
        if holds and AN_ID.fullmatch(one.get('ItemId') or ''):
            try:
                jellyfin(f"/Items/{one['ItemId']}/Refresh?metadataRefreshMode=Default&imageRefreshMode=Default", {}, token=key, timeout=LOOK_ANSWER)
            except urllib.error.HTTPError:
                pass     # It heard, and won't: asking again changes nothing.
            except Exception as error:
                missed, busy = missed | holds, busy or ran_out(error)
    for kind, one in due.items():
        if kind not in missed:
            one['files'] = one['asked']
        elif not busy:
            one['asked'] = None     # It isn't running. It's asked as soon as it is.
    note()


# Titles that came some other way, like a movie copied into the folder by hand. Jellyfin plays it, but the library here
# is what Radarr and Sonarr have files for, and neither looks for a title it wasn't asked for.

# For each of the two: its list, the titles it was told never to add, the number it knows a title by, and Jellyfin's words.
HOLDS = {'radarr': {'kind': 'movie', 'list': 'movie', 'never': 'exclusions', 'number': 'tmdbId', 'type': 'Movie', 'source': 'Tmdb'},
         'sonarr': {'kind': 'show', 'list': 'series', 'never': 'importlistexclusion', 'number': 'tvdbId', 'type': 'Series', 'source': 'Tvdb'}}
TAKEN_ON = STATE / 'taken-on.json'     # The folders of the titles added like this, and of those that couldn't be (taken_on).
TAKE_ON = 180     # Seconds a run may spend on it. It has more to do, and no other starts until it's done.
SETTLED = 3600     # Seconds since anything in a title's folder changed, so that nothing is still being copied there.
VIDEOS = ('.mkv', '.mk3d', '.mp4', '.m4v', '.mov', '.qt', '.avi', '.divx', '.xvid', '.ts', '.m2ts', '.mts', '.wmv', '.asf', '.mpg',
          '.mpeg', '.m2v', '.vob', '.webm', '.flv', '.f4v', '.rm', '.rmvb', '.ogm', '.ogv', '.3gp', '.wtv', '.strm', '.iso', '.img')
LARGE = 100_000_000     # Bytes. The other files can be a movie too when they are this large together: an archive in parts.
# What a title's folder can hold besides: the folders Jellyfin looks in for its extras, and a sample or a trailer.
EXTRAS = {'extras', 'featurettes', 'behind the scenes', 'deleted scenes', 'interviews', 'scenes', 'shorts', 'clips', 'trailers', 'sample', 'samples'}
AN_EXTRA = re.compile(r'(?:^|[-._ ])sample(?:[-._ ]|$)|[-._ ]trailer$', re.I)


def take_on():
    """For --warm: adds to Radarr and Sonarr the titles in their folders that they don't know and Jellyfin does. The
    files stay as they are: a title is added with the folder it is in, without a search and not monitored, so nothing is
    downloaded in its place. Removed from Radarr or Sonarr after that, with its files left on the drive, it stays out."""
    until = time.time() + TAKE_ON
    for app in HOLDS:
        if time.time() < until and app in MANAGED:
            with contextlib.suppress(Exception):     # The next run tries again.
                take_on_for(app, until)


def take_on_for(app, until):
    words = HOLDS[app]
    kind, number = words['kind'], words['number']
    folders = [f['path'] for root in arr(app, 'rootfolder', timeout=30) for f in root.get('unmappedFolders') or []]
    titles = arr(app, words['list'], timeout=30)
    there = {t.get(number) for t in titles}
    with no_delete():
        noted = taken_on()
        for path, note in list(noted.items()):
            if note['kind'] == kind and note['id'] in there:
                note.pop('error', None)     # It was added after all, though the answer never came.
            elif note['kind'] == kind and gone(path):
                del noted[path]     # Copied there again, it is a new one.
        if noted != taken_on():
            save_private(TAKEN_ON, noted)
    if not folders:
        return
    given = {path: note['id'] for path, note in noted.items() if note['kind'] == kind and not note.get('error')}
    if not titles and len(given) > 1:     # A new Radarr or Sonarr: those were given to the one before it.
        with no_delete():
            save_private(TAKEN_ON, {path: note for path, note in taken_on().items() if path not in given})
        given = {}
    known = there | set(given.values()) | {t.get(number) for t in arr(app, words['never'])}
    key = jellyfin_key()
    user = jellyfin_user(key)
    # The titles Jellyfin has recognized, a movie it shows in a collection too. It can have the drive under another path
    # than they do, so its titles are found by the names of the folders they are in, each with the rest of its path from
    # there.
    within = {}
    for item in jellyfin(f"/Items?userId={user}&Recursive=true&IncludeItemTypes={words['type']}&CollapseBoxSetItems=false"
                         '&Fields=ProviderIds,Path,DateCreated,MediaSources&EnableImages=false', token=key)['Items']:
        id = str((item.get('ProviderIds') or {}).get(words['source']) or '')
        for parts in {Path(path).parts for path in paths_of(item) if id.isdigit()}:
            for at, part in enumerate(parts):
                within.setdefault(file_name(part), []).append((int(id), item, parts[at + 1:]))
    profile = usual_profile(app, titles)
    for path in folders:
        note, folder = noted.get(path) or {}, download_on_drive(path)
        if time.time() > until:
            return
        if note.get('error') and 0 <= time.time() - note['at'] < DAY:
            continue
        with no_delete():
            try:
                # A movie by its files, which are still there; a show by its own folder.
                here = [(id, item, rest) for id, item, rest in within.get(file_name(folder), ())
                        if (folder.joinpath(*rest).is_file() if kind == 'movie' else not rest)]
                if len({id for id, item, rest in here}) != 1:     # Jellyfin doesn't know it either, or there are several in there.
                    continue
                id, item, _ = here[0]
                found = films(folder) if id not in known else set()
                # Radarr and Sonarr take the whole folder for the one title, and Delete takes it away with it. Two movies in
                # one can come as versions of the same, which go by their names, so a movie has to be the only one.
                if not found or kind == 'movie' and len(found) > 1:
                    continue
                files = {tuple(map(file_name, rest)) for id, item, rest in here} if kind == 'movie' else episode_files(item, user, key)
                if found - files:
                    continue
            except OSError:     # Not to be read, or gone meanwhile.
                continue
            # Noted before it is added, as the library goes by it as soon as the title is there. Until it is, and when that
            # goes wrong, it is tried again in a day.
            names = sorted(rest[-1] for rest in files) if kind == 'movie' else []
            noted = taken_on()     # Without one that was deleted since.
            noted[path] = note = {'at': time.time(), 'kind': kind, 'id': id, 'files': names,
                                  'added': epoch(item.get('DateCreated')), 'error': 'Not finished'}
            save_private(TAKEN_ON, noted)
            answers = True
            try:
                add_title(app, id, path, names, profile)
                del note['error']
                known.add(id)
            except urllib.error.HTTPError as error:
                note['error'], answers = f'{error.code} {error.reason}', error.code < 500
                with contextlib.suppress(Exception):
                    note['error'] = f'{error.code} {safe(error.read(2000).decode(errors="replace"))[:300]}'
            except Exception as error:
                note['error'], answers = safe(error)[:300] or type(error).__name__, isinstance(error, Refused)
            save_private(TAKEN_ON, noted)
        if not answers:     # The others don't wait a day for it: they're next time.
            return


def paths_of(item):
    """Where Jellyfin has a title's files, each version of a movie's, or a show's folder."""
    return {path for path in (item.get('Path'), *(source.get('Path') for source in item.get('MediaSources') or [])) if path}


def episode_files(show, user, key):
    """The files of a show's episodes, by their paths from its folder. Jellyfin takes every video in there for one, a movie
    too, but knows the date of those that are. None at all when there are two for one episode, and none more than a folder
    down: it takes several shows in one folder for one."""
    episodes = [e for e in jellyfin(f"/Shows/{show['Id']}/Episodes?userId={user}&IsMissing=false&EnableImages=false&Fields=Path,MediaSources",
                                    token=key)['Items'] if e.get('PremiereDate')]
    numbers = [(e.get('ParentIndexNumber'), e['IndexNumber']) for e in episodes if e.get('IndexNumber') is not None]
    if len(set(numbers)) < len(numbers):
        return set()
    files = {Path(path).relative_to(show['Path']).parts for episode in episodes for path in paths_of(episode)
             if Path(path).is_relative_to(show['Path'])}
    return {tuple(map(file_name, parts)) for parts in files if len(parts) < 3}


def films(folder):
    """What there is in a title's folder that can be a movie or an episode, by its path from there: every video, and all of
    it when the rest is large, but for extras and samples. Nothing while something in there changed within the hour. That
    goes by when each file itself last changed (ctime): a copy often keeps the date of what it was made from."""
    def stop(error):
        raise error
    files = {}
    for place, _, names in os.walk(folder, onerror=stop):     # Path.rglob passes over a folder in there it can't read.
        for name in names:
            if not name.startswith('._'):     # A Mac's own, beside each file on a drive that isn't made for Macs.
                files[Path(place, name).relative_to(folder).parts] = Path(place, name).stat()
    if any(time.time() - file.st_ctime < SETTLED for file in files.values()):
        return set()
    files = {parts: file.st_size for parts, file in files.items()
             if not AN_EXTRA.search(Path(parts[-1]).stem) and not EXTRAS & {part.lower() for part in parts[:-1]}}
    videos = {parts for parts in files if parts[-1].lower().endswith(VIDEOS)}
    large = sum(size for parts, size in files.items() if parts not in videos) >= LARGE
    return {tuple(map(file_name, parts)) for parts in (files if large else videos)}


def gone(path):
    """Whether the folder of a title that was taken on isn't there any more. Not while the drive is away, when the folder
    around it isn't there either, or is empty."""
    folder = download_on_drive(path)
    try:
        folder.stat()
    except FileNotFoundError:
        return folder.parent.is_dir() and any(folder.parent.iterdir())
    except OSError:
        pass
    return False


def forget_taken(kind, id):
    """Once a title is deleted with its files: copied there again, it is a new one, also before the next run."""
    noted = taken_on()
    kept = {path: note for path, note in noted.items() if (note['kind'], note['id']) != (kind, id)}
    if kept != noted:
        save_private(TAKEN_ON, kept)


@contextlib.contextmanager
def no_delete():
    """Not while something is being deleted (delete): Radarr and Sonarr take a title off their lists before its folder is
    gone."""
    with (STATE / 'delete.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)     # Taken: the next run tries again.
        yield


def usual_profile(app, titles):
    """The quality profile most of its titles have, or its first one."""
    used = [t['qualityProfileId'] for t in titles if t.get('qualityProfileId')]
    return max(used, key=used.count) if used else arr(app, 'qualityprofile')[0]['id']


def add_title(app, id, path, files, profile):
    """Adds one title to Radarr or Sonarr with the folder it is in. It reads the files there by itself."""
    if app == 'radarr':
        found = [arr(app, f'movie/lookup/tmdb?tmdbId={id}', timeout=30)]
        options = {'minimumAvailability': 'released', 'addOptions': {'searchForMovie': False}}
    else:
        found = arr(app, f'series/lookup?term=tvdb%3A{id}', timeout=30)
        options = {'seasonFolder': True, 'monitorNewItems': 'none',
                   'addOptions': {'monitor': 'none', 'searchForMissingEpisodes': False, 'searchForCutoffUnmetEpisodes': False}}
    title = next((t for t in found if t.get(HOLDS[app]['number']) == id), None)     # Not another, as for a number that was merged.
    if not title:
        raise Refused('It found no title by that number.')
    if app == 'sonarr':
        options['seasons'] = [{**s, 'monitored': False} for s in title.get('seasons') or []]
    # Jellyfin goes by the name, and can take one title for another: the year in it has to fit, where there is one.
    own = years(title.get('title'))     # 1917, Blade Runner 2049
    named = next(filter(None, (years(name) - own for name in (path.rsplit('/', 1)[-1], *files))), set())
    if named and title.get('year') and all(abs(year - title['year']) > 1 for year in named):
        raise Refused(f"The name says {' or '.join(map(str, sorted(named)))}, and this title is from {title['year']}.")
    arr_send(app, 'POST', HOLDS[app]['list'], {**title, 'path': path, 'qualityProfileId': profile, 'monitored': False, **options})


def years(name):
    return {int(year) for year in re.findall(r'(?<!\d)(?:19|20)\d\d(?![\dpx])', str(name or ''))}     # Not 1920x1080.


def taken_on():
    """The folders of titles that were taken on, by their paths as Radarr and Sonarr have them. Each with the title's
    `kind` and number (`id`), when it was added (`at`), the names of a movie's `files`, when it came there (`added`), and
    the `error` of one that couldn't be."""
    try:
        kept = json.loads(TAKEN_ON.read_text())
    except (OSError, ValueError, RecursionError):
        kept = {}
    a_time = number(0, 10**11)
    fits = {'kind': one_of('movie', 'show'), 'id': whole(1, 2**31), 'at': a_time, 'files': lambda value: isinstance(value, list),
            'added': lambda value: value is None or a_time(value)}
    sound = lambda note: isinstance(note, dict) and all(fit(note.get(name)) for name, fit in fits.items())
    return {path: note for path, note in kept.items() if sound(note)} if isinstance(kept, dict) else {}


def taken_titles():
    """The same by the title, for came: the last note about each. One that is only being added counts already."""
    return {(note['kind'], note['id']): note for note in sorted(taken_on().values(), key=lambda note: note['at'])}


def came(app, title, taken):
    """When a title came into the library: a movie's file, or a show. One taken on (taken_titles) keeps the date Jellyfin
    has for it, as Radarr and Sonarr date it from the day they were given it."""
    file, given = title.get('movieFile') or {}, epoch(title.get('added')) or 0
    note = taken.get((HOLDS[app]['kind'], title.get(HOLDS[app]['number']))) or {}
    same = app == 'sonarr' or file_name(file.get('relativePath') or file.get('path')) in note.get('files', ())
    if note.get('added') and same and -60 <= given - note['at'] < 3600:     # Not one asked for since, or replaced by a better copy.
        return note['added']
    return epoch(file.get('dateAdded')) or epoch(title.get('added'))


# Playback. Movies and episodes stream from Jellyfin, audiobooks from Audiobookshelf; the app plays the address
# it is given. The server's Jellyfin key stays here. Each Mac signs in to Jellyfin as its own device, and only
# that sign-in reaches it, inside the stream address. Audiobookshelf's stream addresses need no sign-in.

JELLYFIN = (SETTINGS.get('jellyfin') or {}).get('url') if VIDEO else None     # Only for movies and shows.
JELLYFIN_DEVICES = STATE / 'jellyfin-devices.json'     # Each Mac's own Jellyfin sign-in, by device ID.
JELLYFIN_MOVIE_IDS = STATE / 'jellyfin-movie-ids.json'     # Jellyfin's ID for each movie, by TMDB number (video).
PLAY_TIMES = STATE / 'play-times.log'     # How long each play's steps took (play_video), the last few hundred.
# The name the Mac's player asks Jellyfin under (Player.agent), which the server asks under too (warm_stream).
PLAYER_AGENT = 'Prism'
TICKS = 10_000_000     # Jellyfin counts time in ticks of 100 ns.
AN_ID = re.compile('[0-9a-f]{32}')
# What Apple's player can play. Jellyfin repackages the file as HLS in MP4 segments, copying any stream on these lists
# and converting the rest, to the first on its list. Picture-based subtitles are left out, so Jellyfin burns one in only
# when it is chosen: that re-encodes the whole picture. H.264 comes first: a stream's re-encoded picture stays H.264,
# now that Jellyfin may encode HEVC for downloads.
VIDEO_PROFILE = {
    'Name': 'Media Manager', 'MaxStreamingBitrate': 400_000_000, 'MaxStaticBitrate': 400_000_000,
    'DirectPlayProfiles': [],
    'TranscodingProfiles': [{'Type': 'Video', 'Context': 'Streaming', 'Protocol': 'hls', 'Container': 'mp4',
                             'VideoCodec': 'h264,hevc', 'AudioCodec': 'eac3,ac3,aac', 'MaxAudioChannels': '6',
                             'MinSegments': 1, 'BreakOnNonKeyFrames': True}],
    'CodecProfiles': [
        {'Type': 'Video', 'Codec': 'hevc', 'Conditions': [
            {'Condition': 'EqualsAny', 'Property': 'VideoProfile', 'Value': 'main|main 10', 'IsRequired': False},
            {'Condition': 'EqualsAny', 'Property': 'VideoRangeType', 'IsRequired': False,
             'Value': 'SDR|HDR10|HDR10Plus|HLG|DOVI|DOVIWithHDR10|DOVIWithHDR10Plus|DOVIWithHLG|DOVIWithSDR'}]},
        {'Type': 'Video', 'Codec': 'h264', 'Conditions': [
            {'Condition': 'EqualsAny', 'Property': 'VideoProfile', 'Value': 'high|main|baseline|constrained baseline',
             'IsRequired': False},
            {'Condition': 'EqualsAny', 'Property': 'VideoRangeType', 'Value': 'SDR', 'IsRequired': False}]}],
    'SubtitleProfiles': [{'Format': f, 'Method': 'Hls'} for f in ('vtt', 'srt', 'subrip', 'ass', 'ssa')]}
# A copy to keep on a Mac: one MP4 file, sent as Jellyfin writes it, at most 8 Mbps (about 3.6 GB an hour). The picture
# is H.264, re-encoded (and HDR mapped to SDR) unless it already is and fits: Jellyfin copies HEVC into this file in a
# form Apple's player plays without a picture.
SAVE_BITRATE = 8_000_000
SAVE_PROFILE = {**VIDEO_PROFILE, 'MaxStreamingBitrate': SAVE_BITRATE, 'MaxStaticBitrate': SAVE_BITRATE,
                'TranscodingProfiles': [{'Type': 'Video', 'Context': 'Streaming', 'Protocol': 'http', 'Container': 'mp4',
                                         'VideoCodec': 'h264', 'AudioCodec': 'aac,ac3,eac3', 'MaxAudioChannels': '6'}]}
# What a phone or a Mac says it plays as it is, in a download request: HEVC and AV1 where its hardware decodes them, and
# the kinds of HDR. H.264 and SDR it always plays.
PLAYS = ('hevc', 'av1', 'hdr10', 'hlg', 'dolbyVision')
# Jellyfin's reasons for re-encoding that are about the picture, not the sound.
PICTURE_REASONS = ('Video', 'RefFrames', 'Anamorphic', 'Interlaced', 'UnknownVideo', 'ContainerBitrate')


def ranges(plays):
    """The kinds of HEVC or AV1 picture a device that plays these shows as they are. Dolby Vision whose picture
    underneath is HDR10, HLG or SDR is among them when that picture is: it shows without Dolby Vision."""
    return (['SDR', 'DOVIWithSDR'] + ['HDR10', 'HDR10Plus', 'DOVIWithHDR10', 'DOVIWithHDR10Plus', 'DOVIInvalid'] * ('hdr10' in plays)
            + ['HLG', 'DOVIWithHLG'] * ('hlg' in plays) + ['DOVI'] * ('dolbyVision' in plays))


def plays_as_is(picture, plays):
    """Whether Jellyfin copies this picture for a device that plays these. Jellyfin checks the kind and the profile only
    once the copy starts, not in its reasons, so they are checked here as it will."""
    codec, profile = picture.get('Codec'), (picture.get('Profile') or '').lower()
    if codec == 'h264':
        return picture.get('VideoRangeType', 'SDR') == 'SDR' and profile in ('high', 'main', 'baseline', 'constrained baseline')
    return (codec in plays and picture.get('VideoRangeType', 'SDR') in ranges(plays)
            and (codec != 'hevc' or profile in ('main', 'main 10')))


def own_profile(plays):
    """A copy to keep on a device that plays these, in one MP4 file: the original picture and sound wherever it plays
    them as they are. Otherwise Jellyfin re-encodes, in HEVC when the device plays it."""
    pictures = [c for c in ('hevc', 'av1') if c in plays] + ['h264']
    return {**VIDEO_PROFILE,
            'TranscodingProfiles': [{'Type': 'Video', 'Context': 'Streaming', 'Protocol': 'http', 'Container': 'mp4',
                                     'VideoCodec': ','.join(pictures), 'AudioCodec': 'eac3,ac3,aac', 'MaxAudioChannels': '8'}],
            'CodecProfiles': [
                {'Type': 'Video', 'Codec': 'hevc', 'Conditions': [
                    {'Condition': 'EqualsAny', 'Property': 'VideoProfile', 'Value': 'main|main 10', 'IsRequired': False},
                    {'Condition': 'EqualsAny', 'Property': 'VideoRangeType', 'Value': '|'.join(ranges(plays)), 'IsRequired': False}]},
                {'Type': 'Video', 'Codec': 'av1', 'Conditions': [
                    {'Condition': 'EqualsAny', 'Property': 'VideoRangeType', 'Value': '|'.join(ranges(plays)), 'IsRequired': False}]},
                *VIDEO_PROFILE['CodecProfiles'][1:]]}     # H.264 as for a stream: SDR.


# Jellyfin's own, with VideoToolbox, for smaller copies.
FFMPEG = (SETTINGS.get('jellyfin') or {}).get('ffmpeg') if VIDEO else None
# The smaller copies the server makes, by height: each picture fits within this width and height.
SIZES = {1440: (2560, 1440), 1080: (1920, 1080), 720: (1280, 720)}
RANGE_NAMES = {'DOVI': 'Dolby Vision', 'DOVIWithHDR10': 'Dolby Vision', 'DOVIWithHDR10Plus': 'Dolby Vision', 'DOVIWithHLG': 'Dolby Vision',
               'DOVIWithSDR': 'Dolby Vision', 'HDR10Plus': 'HDR10+', 'HDR10': 'HDR10', 'HLG': 'HLG'}
# What a smaller copy keeps of each kind of picture: Dolby Vision's own layer is lost, the picture under it stays.
# Profile 5 has none under it, and its colours need Dolby's decoding, which Jellyfin's ffmpeg lacks.
KEPT_RANGES = {'SDR': 'SDR', 'DOVIWithSDR': 'SDR', 'HDR10': 'HDR10', 'HDR10Plus': 'HDR10', 'DOVIWithHDR10': 'HDR10',
               'DOVIWithHDR10Plus': 'HDR10', 'HLG': 'HLG', 'DOVIWithHLG': 'HLG'}
# What a download is being made, one note a download, for `making`: by the helper sending it, named by its process.
MAKING = STATE / 'making'
CODEC_NAMES = {'hevc': 'HEVC', 'h264': 'H.264', 'av1': 'AV1', 'vp9': 'VP9', 'mpeg2video': 'MPEG-2', 'vc1': 'VC-1',
               'eac3': 'E-AC-3', 'ac3': 'AC-3', 'aac': 'AAC', 'truehd': 'TrueHD', 'dts': 'DTS', 'flac': 'FLAC', 'opus': 'Opus',
               'mp3': 'MP3', 'pcm_s16le': 'PCM', 'pcm_s24le': 'PCM', 'alac': 'ALAC', 'vorbis': 'Vorbis'}


def picture_size(wide, high):
    """A picture's size as people say it: "4K", "1080p", "SD"."""
    if wide <= 1024 and high <= 576:
        return 'SD'
    return next((f'{h}p' for h, (w, most) in sorted(SIZES.items()) if wide <= w and high <= most), '4K')


def picture_words(picture):
    """A picture as a download sends it as it is: "4K HEVC Dolby Vision"."""
    size = picture_size(picture.get('Width') or 0, picture.get('Height') or 0)
    codec = CODEC_NAMES.get(picture.get('Codec'), (picture.get('Codec') or '').upper()[:12])
    return ' '.join(filter(None, (size, codec, RANGE_NAMES.get(picture.get('VideoRangeType', 'SDR'), 'SDR'))))


def sound_words(codec, channels, atmos=False):
    """A sound as "E-AC-3 5.1 Atmos"."""
    layout = {1: 'mono', 2: 'stereo', 6: '5.1', 7: '6.1', 8: '7.1'}.get(channels or 0, f'{channels} channels' if channels else '')
    return ' '.join(filter(None, (CODEC_NAMES.get(codec, (codec or '').upper()[:12]), layout, 'Atmos' if atmos else '')))


def sound_of_stream(sound):
    return sound_words(sound.get('Codec'), sound.get('Channels'), 'atmos' in (sound.get('Profile') or sound.get('DisplayTitle') or '').lower())


def making_words(picture, encoded_as, bitrate, sound, sound_encoded, channels):
    """What a download will be, for the apps to show while it comes: the picture as it is ("4K HEVC Dolby Vision") or as
    it is re-encoded ("1440p HEVC HDR10", at `bitrate`), and the sound, with what it was when it is re-encoded."""
    words = {'encoded': encoded_as is not None, 'picture': encoded_as or picture_words(picture),
             'bitrate': int(bitrate or 0) if encoded_as else int(picture.get('BitRate') or 0)}
    if sound:
        words['sound'] = sound_words('eac3', channels) if sound_encoded else sound_of_stream(sound)
        words['soundFrom'] = sound_of_stream(sound) if sound_encoded else ''
    else:
        words['sound'], words['soundFrom'] = '', ''
    return words


def note_making(**fields):
    """This helper's note for `making`, rewritten whole each time, so a reader never sees half of one."""
    MAKING.mkdir(exist_ok=True)
    with tempfile.NamedTemporaryFile('w', dir=MAKING, suffix='.part', delete=False) as file:
        json.dump(fields, file)
    os.replace(file.name, MAKING / f'{os.getpid()}.json')


def forget_making():
    (MAKING / f'{os.getpid()}.json').unlink(missing_ok=True)


def making(id):
    """How far the server has got re-encoding a download of this movie or episode (Jellyfin's ID): the seconds of it made
    so far, frames a second, and how many times faster than it plays. Nothing while none is being re-encoded. A copy
    the server makes itself reports through its ffmpeg; one Jellyfin re-encodes, through Jellyfin's sessions."""
    notes = []
    for path in MAKING.glob('*.json') if MAKING.is_dir() else []:
        try:
            os.kill(int(path.stem), 0)     # A helper killed outright leaves its note behind.
            notes.append((path.stat().st_mtime, json.loads(path.read_text())))
        except ProcessLookupError:
            path.unlink(missing_ok=True)
        except (ValueError, OSError):
            continue
    noted = next((n for _, n in sorted(notes, key=lambda pair: pair[0], reverse=True) if n.get('id') == id), None)
    if not noted:
        return {'encoding': None}
    duration = float(noted.get('duration') or 0)
    if noted.get('device'):
        sessions = jellyfin(f"/Sessions?deviceId={urllib.parse.quote(noted['device'])}", token=jellyfin_key(), timeout=5) or []
        info = next((s['TranscodingInfo'] for s in sessions if s.get('TranscodingInfo')), None)
        if not info:
            return {'encoding': None}
        fps, done = float(info.get('Framerate') or 0), info.get('CompletionPercentage')
        rate = float(noted.get('rate') or 0)
        return {'encoding': {'at': round(float(done) / 100 * duration, 1) if done is not None and duration else None,
                             'fps': round(fps, 1), 'speed': round(fps / rate, 2) if rate else 0}}
    if time.time() - float(noted.get('updated') or 0) > 30:
        return {'encoding': None}     # Not heard from ffmpeg lately: stalled, or not started.
    return {'encoding': {'at': noted.get('at'), 'fps': noted.get('fps', 0), 'speed': noted.get('speed', 0)}}


def number_of(word):
    """ffmpeg's "3.21x", "96.4" or "N/A" as a number."""
    try:
        return float(str(word).rstrip('x'))
    except ValueError:
        return 0.0


def follow_ffmpeg(ffmpeg, noted):
    """ffmpeg's progress (-progress pipe:2), into this helper's note as each report ends. Every line is read to the end,
    so ffmpeg never waits on a full pipe."""
    block = {}
    for line in ffmpeg.stderr:
        key, _, value = line.decode(errors='replace').strip().partition('=')
        block[key] = value
        if key != 'progress':
            continue
        with contextlib.suppress(OSError):
            at = number_of(block.get('out_time_us', 'N/A')) / 1_000_000
            note_making(**noted, at=round(at, 1) if at > 0 else None, fps=round(number_of(block.get('fps')), 1),
                        speed=round(number_of(block.get('speed')), 2), updated=time.time())
        block = {}


def streams(own, kind):
    return [s for s in own.get('MediaStreams') or [] if s.get('Type') == kind]


def file_track(own, index):
    """A track's number in the file itself, as ffmpeg reading the file numbers it, from Jellyfin's `index`: its place
    among the file's own tracks. Jellyfin lists external files (a subtitle file beside the movie) first and numbers
    the file's tracks after them, so with one there its 1 is the file's 0."""
    return sorted(s['Index'] for s in own.get('MediaStreams') or [] if not s.get('IsExternal')).index(index)


def sound_of(own, index=None):
    """The audio picked (by its index), else the file's default, else its first."""
    sounds = streams(own, 'Audio')
    return (next((s for s in sounds if s.get('Index') == index), None) or next((s for s in sounds if s.get('IsDefault')), None)
            or (sounds[0] if sounds else None))


def sound_in(own, codes):
    """The audio in a language with one of these codes, the file's default among them first; None, for Jellyfin's own
    pick (the file's default), when the file has none in it."""
    sounds = [s for s in streams(own, 'Audio') if language_of(s).lower() in codes]
    return next((s['Index'] for s in sounds if s.get('IsDefault')), sounds[0]['Index'] if sounds else None)


def keeps_sound(sound):
    """Whether Apple's player plays this sound as it is in MP4. Others become 640 kbps E-AC-3 5.1."""
    return sound.get('Codec') in ('aac', 'ac3', 'eac3') and (sound.get('Channels') or 0) <= 8


def original_size(item, own, sound):
    """About how large a download of the original is: its picture and one sound, as `copy` sends them."""
    picture = next(iter(streams(own, 'Video')), {})
    seconds = (item.get('RunTimeTicks') or 0) / TICKS
    sound_rate = ((sound.get('BitRate') or 640_000) if keeps_sound(sound) else 640_000) if sound else 0
    most = own.get('Size') or 0
    return min(most, int(seconds * (picture['BitRate'] + sound_rate) / 8)) if picture.get('BitRate') and seconds else most


def smaller(item, own, sound):
    """The smaller copies the server can make of this file, by height: (width, height, picture bitrate, about how many
    bytes). Each is HEVC at the original picture's bitrate times its share of the pixels to the power 0.75 (a quarter
    of the pixels takes about a third of the bits), and is offered only below the original's size and when it comes to
    at most 80% of the original's download. Only MKV is read as it arrives from Jellyfin, so only MKV files have them."""
    picture = next(iter(streams(own, 'Video')), None)
    seconds = (item.get('RunTimeTicks') or 0) / TICKS
    if (not picture or own.get('Container') != 'mkv' or picture.get('VideoRangeType', 'SDR') not in KEPT_RANGES
            or not picture.get('Width') or not picture.get('Height') or not seconds or not own.get('Size') or not sound):
        return {}
    rate = picture.get('BitRate') or own['Size'] * 8 / seconds
    sound_rate = (sound.get('BitRate') or 640_000) if keeps_sound(sound) else 640_000
    made = {}
    for height, (most_wide, most_high) in SIZES.items():
        scale = min(most_wide / picture['Width'], most_high / picture['Height'])
        if scale >= 1:
            continue
        wide, high = round(picture['Width'] * scale / 2) * 2, round(picture['Height'] * scale / 2) * 2
        bitrate = max(int(rate * (wide * high / (picture['Width'] * picture['Height'])) ** 0.75), 1_000_000)
        size = int(seconds * (bitrate + sound_rate) / 8)
        if size <= original_size(item, own, sound) * 0.8:
            made[height] = (wide, high, bitrate, size)
    return made


def own_height(picture):
    """The standard height a picture comes under by its size: 720, 1080, 1440, or 2160 for anything larger."""
    wide, high = picture.get('Width') or 0, picture.get('Height') or 0
    return next((h for h, (most_wide, most_high) in sorted(SIZES.items()) if wide <= most_wide and high <= most_high), 2160)


def choices(item):
    """What a download of this movie or episode can be, for the apps' menus: the original with the height it comes under
    (`own`), then each smaller copy, which the helper makes with Jellyfin's ffmpeg where the server has it."""
    own = next((s for s in (item or {}).get('MediaSources') or [] if s.get('Id') == item.get('Id')), None)
    picture = own and next(iter(streams(own, 'Video')), None)
    if not picture:
        return []
    lines, kind = own_height(picture), picture.get('VideoRangeType', 'SDR')
    label = f"Original · {'4K' if lines == 2160 else f'{lines}p'} · {RANGE_NAMES.get(kind, 'SDR')}"
    sound = sound_of(own)
    return ([{'height': 0, 'own': lines, 'label': label, 'size': original_size(item, own, sound)}]
            + [{'height': h, 'label': f'{h}p · {KEPT_RANGES[kind]}', 'size': made[3]}
               for h, made in (smaller(item, own, sound) if FFMPEG else {}).items()])


def boxes(data, start, end):
    """The MP4 boxes from `start` to `end` of `data`: where each starts, its size and its type."""
    while start + 8 <= end:
        size, kind = struct.unpack('>I4s', data[start:start + 8])
        if size < 8 or start + size > end:
            return
        yield start, size, kind
        start += size


def for_apple(head, vision):
    """The start of a copy with an HEVC picture, copied or re-encoded, as Apple's player wants it; any other comes back
    as it was. Jellyfin names the picture hev1, which that player won't open, and drops a copied picture's Dolby Vision
    box, without which it shows profile 5's colours wrong and profile 8 as plain HDR. The picture is renamed hvc1 (dvh1
    for profile 5), and a copied one given its box from Jellyfin's details of it (`vision`) when the device plays Dolby
    Vision. The box takes room from the moov's udta,
    which only names the encoder: the moov keeps its size, so the fragments' offsets after it stay right."""
    def child(parent, kind, skip=8):
        return next((b for b in boxes(head, parent[0] + skip, parent[0] + parent[1]) if b[2] == kind), None)

    moov = next((b for b in boxes(head, 0, len(head)) if b[2] == b'moov'), None)
    for trak in (b for b in boxes(head, moov[0] + 8, moov[0] + moov[1]) if b[2] == b'trak') if moov else ():
        path = [trak]
        for kind in (b'mdia', b'minf', b'stbl', b'stsd'):
            path.append(child(path[-1], kind))
            if not path[-1]:
                break
        entry = path[-1] and (child(path[-1], b'hev1', 16) or child(path[-1], b'hvc1', 16))
        if not entry:
            continue
        head = bytearray(head)
        head[entry[0] + 4:entry[0] + 8] = b'dvh1' if vision and vision['DvProfile'] == 5 else b'hvc1'
        config, room = child(entry, b'hvcC', 86), child(moov, b'udta')
        if not vision or not config or not room or room[0] < config[0] or room[1] < 40:
            return bytes(head)
        profile = vision['DvProfile']
        box = (struct.pack('>I4sBBH', 32, b'dvvC' if profile > 7 else b'dvcC', vision['DvVersionMajor'], vision['DvVersionMinor'],
                           profile << 9 | vision['DvLevel'] << 3 | vision['RpuPresentFlag'] << 2 | vision['ElPresentFlag'] << 1
                           | vision['BlPresentFlag'])
               + bytes([vision['DvBlSignalCompatibilityId'] << 4]) + bytes(19))
        for at, size, _ in path + [entry]:
            head[at:at + 4] = struct.pack('>I', size + len(box))
        end = config[0] + config[1]
        free = struct.pack('>I4s', room[1] - len(box), b'free') + bytes(room[1] - len(box) - 8)
        return bytes(head[:end] + box + head[end:room[0]] + free + head[room[0] + room[1]:])
    return head
BOOK_TYPES = ['audio/mpeg', 'audio/mp4', 'audio/x-m4a', 'audio/x-m4b', 'audio/aac', 'audio/flac', 'audio/x-flac', 'audio/wav']


def stream_host():
    """The address this Mac reached the server at, so it reaches the players at the same one. On the server, itself.
    A phone comes through the front door, which names the server's Tailscale address, as there is no ssh connection."""
    host = os.environ.get('MEDIA_MANAGER_STREAM_HOST', '')
    if not re.fullmatch(r'[0-9a-fA-F.:]{3,45}', host):
        parts = os.environ.get('SSH_CONNECTION', '').split()
        host = parts[2] if len(parts) == 4 else '127.0.0.1'
    return f'[{host}]' if ':' in host else host


# Where the device asking is, for a stream's start (automatic_cap): on this server's own network ("home"), or away. A
# device reaches the server over Tailscale even at home, so its address is a tailnet one; Tailscale's own status says
# by which path its packets come: straight from an address on this server's network is home, from an address
# elsewhere is away (that network, by its public address), and through one of Tailscale's relays ("relayed") is away
# too, as slow as relays are, wherever the device is. Nothing to ask of the device, so no permission on it.
TAILSCALE = shutil.which('tailscale') or next((p for p in ('/opt/homebrew/bin/tailscale',
                                                           '/Applications/Tailscale.app/Contents/MacOS/Tailscale')
                                               if os.access(p, os.X_OK)), '/opt/homebrew/bin/tailscale')
TAILNET = (ipaddress.ip_network('100.64.0.0/10'), ipaddress.ip_network('fd7a:115c:a1e0::/48'))
# Away, a stream starts at this cap, in the server's own 10-bit HEVC with HDR kept (away_plan): at equal bits it looked
# the same as Jellyfin's H.264 or better, and kept HDR (compared by eye, Dec 11). Lower where the network is known to be slower.
AWAY_CAP = 12_000_000
LINKS = STATE / 'links.json'     # The speed last measured on each network away, by the apps (`link`).
LINK_DAYS = 30


def peer_address():
    """The tailnet (or local) address of the device asking: the front door names it; over ssh, ssh does. '' for a
    call on this Mac itself."""
    address = os.environ.get('MEDIA_MANAGER_PEER', '')
    if not address:
        parts = os.environ.get('SSH_CONNECTION', '').split()
        address = parts[0] if len(parts) == 4 else ''
    return address


def same_network(ip):
    """Whether this address is on this server's own network: in the /24 (IPv4) or /64 (IPv6) of the address this
    server reaches it from. Asks the system's routes only; nothing is sent."""
    with contextlib.suppress(OSError, ValueError):
        with socket.socket(socket.AF_INET6 if ip.version == 6 else socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.connect((str(ip), 9))
            local = ipaddress.ip_address(probe.getsockname()[0].split('%')[0])
        return ip == local or ip in ipaddress.ip_network(f'{local}/{64 if ip.version == 6 else 24}', strict=False)
    return False


def network_of(address):
    """'home', 'relayed', or the network the device is on away, named by its public address (IPv6 by its /64)."""
    try:
        ip = ipaddress.ip_address(address.strip('[]').split('%')[0]) if address else None
    except ValueError:
        return 'home'
    if ip is None or ip.is_loopback:
        return 'home'
    if any(ip in net for net in TAILNET):
        try:
            status = json.loads(subprocess.run([TAILSCALE, 'status', '--json'], capture_output=True, timeout=5).stdout)
            peer = next(p for p in (status.get('Peer') or {}).values() if address in (p.get('TailscaleIPs') or []))
        except (OSError, subprocess.TimeoutExpired, ValueError, StopIteration, AttributeError):
            return 'relayed'
        current = (peer.get('CurAddr') or '').rsplit(':', 1)[0].strip('[]') or straight_path(address)
        if not current:
            return 'relayed'
        try:
            ip = ipaddress.ip_address(current)
        except ValueError:
            return 'relayed'
    if same_network(ip):
        return 'home'
    return str(ipaddress.ip_network(f'{ip}/64', strict=False)) if ip.version == 6 else str(ip)


def straight_path(address):
    """The address a device's packets come from straight, found by pinging it over Tailscale, or '' if only a relay
    reaches it. A device idle a while shows as relayed until something is sent to it; a ping finds the straight path
    within a second where there is one (a phone at home, seen Dec 11)."""
    try:
        pinged = subprocess.run([TAILSCALE, 'ping', '-c', '3', '--timeout', '1s', address], capture_output=True, text=True,
                                timeout=4).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ''
    found = re.findall(r' via (\[[0-9a-fA-F:.]+\]|[0-9.]+):\d+ in ', pinged)
    return found[-1].strip('[]') if found else ''


def link_speed(network):
    """Bits a second last measured on this network away, within LINK_DAYS, else 0."""
    with contextlib.suppress(OSError, ValueError, KeyError, TypeError, AttributeError):
        kept = json.loads(LINKS.read_text())[network]
        if -60 <= time.time() - kept['at'] < LINK_DAYS * 86400:
            return float(kept['speed'])
    return 0


def automatic_cap(network, full):
    """Where Automatic starts (the apps ask with -1): the original at home, and away where the network last carried it
    with a fifth to spare; else AWAY_CAP, or 70% of what the network last carried if that is less. The apps go on
    measuring from there."""
    if network == 'home':
        return 0
    speed = link_speed(network)
    if speed and full and full * 1.2 < speed:
        return 0
    return min(AWAY_CAP, max(int(speed * 0.7), 1_000_000)) if speed else AWAY_CAP


def link(speed):
    """An app measured this speed while streaming (bits a second): kept for this network, if away, for the next start."""
    network = network_of(peer_address())
    if network == 'home':
        return {}
    with open(LINKS.with_suffix('.lock'), 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            kept = json.loads(LINKS.read_text())
            kept = kept if isinstance(kept, dict) else {}
        except (OSError, ValueError):
            kept = {}
        now = time.time()
        kept = {k: v for k, v in kept.items() if isinstance(v, dict) and now - v.get('at', 0) < LINK_DAYS * 86400}
        kept[network] = {'speed': round(speed), 'at': round(now)}
        save_private(LINKS, dict(sorted(kept.items(), key=lambda item: -item[1]['at'])[:50]))
    return {}


def stream_words(wide, high, range_type, rate=None, whole=True):
    """What streams, for the Quality menu's Automatic: "4K HDR · 12 Mbps", "4K Dolby Vision · Original", "8 Mbps". The
    original's picture with its sound converted (TrueHD or DTS, say, or 7.1 mixed down to 5.1) is "Original picture"."""
    kind = RANGE_NAMES.get(range_type or 'SDR', '')
    picture = ' '.join(filter(None, (picture_size(wide, high) if wide and high else '',
                                     'HDR' if kind in ('HDR10', 'HDR10+') else kind)))
    return ' · '.join(filter(None, (picture, ('Original' if whole else 'Original picture') if rate is None
                                    else f'{max(round(rate / 1e6), 1)} Mbps')))


# What a stream's TranscodingUrl says Jellyfin was asked, by its own names: TranscodeReasons, VideoBitrate, AudioBitrate.
def asked_of(source):
    query = urllib.parse.parse_qs(urllib.parse.urlsplit(source.get('TranscodingUrl') or '').query)
    return {'reasons': [r for r in (query.get('TranscodeReasons') or [''])[0].split(',') if r],
            **{k: int(query[k][0]) if (query.get(k) or [''])[0].isdigit() else 0 for k in ('VideoBitrate', 'AudioBitrate')}}


def stream_copies(picture, reasons=()):
    """Whether Jellyfin's stream (VIDEO_PROFILE) sends the file's own picture: its codec is on the profile's list, it
    meets that codec's conditions there, as Jellyfin checks them only once the copy starts, and none of Jellyfin's
    reasons for the stream is about the picture. Anything else it converts to H.264 (SDR), as a VP9 or AV1 file always."""
    codec = picture.get('Codec')
    rules = next((p['Conditions'] for p in VIDEO_PROFILE['CodecProfiles'] if p['Codec'] == codec), None)
    if rules is None or codec not in VIDEO_PROFILE['TranscodingProfiles'][0]['VideoCodec'].split(','):
        return False
    # A condition that isn't IsRequired holds where Jellyfin doesn't know the value, as for a profile it didn't read.
    has = {'VideoProfile': (picture.get('Profile') or '').lower(), 'VideoRangeType': (picture.get('VideoRangeType') or 'SDR').lower()}
    return (all(has[rule['Property']] in rule['Value'].lower().split('|') or not has[rule['Property']] and not rule['IsRequired']
                for rule in rules)
            and not any(r.startswith(PICTURE_REASONS) for r in reasons))


def stream_keeps_sound(sound, reasons=()):
    """Whether Jellyfin's stream sends this sound as it is: a codec on the profile's list, in no more channels than it
    allows (more are mixed down to 5.1), and no reason of Jellyfin's about the sound."""
    profile = VIDEO_PROFILE['TranscodingProfiles'][0]
    return (sound.get('Codec') in profile['AudioCodec'].split(',') and (sound.get('Channels') or 0) <= int(profile['MaxAudioChannels'])
            and not any(r.startswith('Audio') for r in reasons))


def converted_rate(own, sound=None, cap=0):
    """About how many bits a second Jellyfin's stream carries when it converts this file's picture to H.264, under `cap`
    (0 for none), by Jellyfin's own sum (EncodingHelper.GetVideoBitrateParamValue and ScaleBitrate, 10.11): the picture's
    bitrate, raised for a low one, for one of more than 8 bits, and by how many more bits H.264 needs than HEVC or VP9
    (1/0.6) or AV1 (1/0.5) for the same picture, then held to what was asked; and the sound's. A 4K VP9 picture at 11.2
    Mbps comes to 18.7 (seen on a new server, Dec 28): more than the file, which the apps took for what streamed."""
    picture = next(iter(streams(own, 'Video')), {})
    total = own.get('Bitrate') or 0
    rate = picture.get('BitRate') or total
    sound_rate = ((sound.get('BitRate') or 640_000) if stream_keeps_sound(sound) else 640_000) if sound else 0
    asked = max((cap or VIDEO_PROFILE['MaxStreamingBitrate']) - sound_rate, 64_000)
    if not rate:
        return 0
    video = min(rate * (2.5 if rate <= 2_000_000 else 2 if rate <= 3_000_000 else 1), asked)
    if (picture.get('BitDepth') or 8) > 8:
        video *= 1.5 if rate <= 4_000_000 else 1.2 if rate <= 8_000_000 else 1.1 if rate <= 12_000_000 else 1.05
    scale = 1 / {'hevc': 0.6, 'h265': 0.6, 'vp9': 0.6, 'av1': 0.5}.get(picture.get('Codec'), 1)
    scale = (max(scale, 4) if video <= 500_000 else max(scale, 3) if video <= 1_000_000 else max(scale, 2.5) if video <= 2_000_000
             else max(scale, 2) if video <= 3_000_000 else 1 if video >= 30_000_000 else scale)
    return int(min(video * scale, asked) + sound_rate)


def full_rate(own, sound=None, reasons=()):
    """What a stream of this file carries with no cap, for Automatic: the file's own bitrate where Jellyfin sends its
    picture as it is, else its conversion's. `reasons` are Jellyfin's for a stream with no cap, where it was asked for one."""
    picture = next(iter(streams(own, 'Video')), {})
    copied = stream_copies(picture, reasons)
    return (own.get('Bitrate') or 0) if copied else converted_rate(own, sound) or own.get('Bitrate') or 0


def listed_rate(master):
    """The bits a second Jellyfin's list of streams gives its first stream (BANDWIDTH): its own sum of what it sends."""
    found = re.search(r'^#EXT-X-STREAM-INF:(?:.*,)?BANDWIDTH=(\d+)', master or '', re.M)
    return int(found[1]) if found else 0


def jellyfin_key():
    """Media Manager's key in Jellyfin, which setup made with Jellyfin's API."""
    return SETTINGS['jellyfin']['key']


def jellyfin_request(path, body=None, token=None, device=None, method=None):
    auth = 'MediaBrowser Client="Media Manager", Version="1"'
    if device:
        auth += f', Device="{device[0]}", DeviceId="{device[1]}"'
    if token:
        auth += f', Token="{token}"'
    return urllib.request.Request(JELLYFIN + path, None if body is None else json.dumps(body).encode(),
                                  {'Authorization': auth, 'Content-Type': 'application/json'}, method=method)


def jellyfin(path, body=None, token=None, device=None, method=None, raw=False, timeout=20):
    """One call to Jellyfin. `device` is (name, ID) for a Mac signing in, or calling as itself. `raw` gives the text."""
    with urllib.request.urlopen(jellyfin_request(path, body, token, device, method), timeout=timeout) as response:
        data = response.read(30_000_000)
    return data.decode() if raw else json.loads(data) if data.strip() else None


ADMINS = {}     # The administrator found, by key, and when: a play asks for it twice.


def jellyfin_user(key, timeout=20):
    """The administrator, whose resume points and watched marks the TV's and phone's Jellyfin apps show."""
    found = ADMINS.get(key)
    if found and time.monotonic() - found[1] < 60:
        return found[0]
    admins = [u['Id'] for u in jellyfin('/Users', token=key, timeout=timeout) if (u.get('Policy') or {}).get('IsAdministrator')]
    if len(admins) != 1:
        raise Refused('Jellyfin needs exactly one administrator for Prism to play as.')
    ADMINS[key] = (admins[0], time.monotonic())
    return admins[0]


def jellyfin_movies(timeout=20):
    """Jellyfin's movies by TMDB number, with the owner's resume point and watched mark on each."""
    key = jellyfin_key()
    user = jellyfin_user(key, timeout)
    items = jellyfin(f'/Items?userId={user}&Recursive=true&IncludeItemTypes=Movie&HasTmdbId=true&Fields=ProviderIds,MediaSources'
                     '&EnableImages=false', token=key, timeout=timeout)['Items']
    found = {int(tmdb): i for i in items if (tmdb := str((i.get('ProviderIds') or {}).get('Tmdb') or '')).isdigit()}
    keep_movie_ids(found)
    return found


def jellyfin_videos(timeout=20):
    """Every movie and video Jellyfin has, with the owner's resume point and watched mark, for `videos`."""
    key = jellyfin_key()
    user = jellyfin_user(key, timeout)
    # Each movie by itself: a collection of them otherwise comes in their place.
    return jellyfin(f'/Items?userId={user}&Recursive=true&IncludeItemTypes=Movie,Video&CollapseBoxSetItems=false'
                    '&Fields=ProviderIds,Path,DateCreated&EnableImageTypes=Primary&ImageTypeLimit=1', token=key,
                    timeout=timeout)['Items']


def home_videos(items, movies, names):
    """What Jellyfin plays that Radarr doesn't know: a video of the person's own put in a library's folder, which has
    no match on TMDB, or one Radarr never added. A movie Radarr has, by its TMDB number or its file's name, isn't one.
    Each by Jellyfin's ID, with Jellyfin's own picture where it made one from the video."""
    known = {str(m.get('tmdbId')) for m in movies or []}
    rows = []
    for item in items:
        tmdb = str((item.get('ProviderIds') or {}).get('Tmdb') or '')
        if not AN_ID.fullmatch(item.get('Id') or '') or (tmdb and tmdb in known) or file_name(item.get('Path')) in names:
            continue
        rows.append({'id': item['Id'], 'title': safe(item.get('Name') or 'Video')[:200],
                     'year': item.get('ProductionYear') or 0, 'runtime': round((item.get('RunTimeTicks') or 0) / TICKS),
                     'added': epoch(item.get('DateCreated')), 'viewing': viewing(item),
                     'picture': f"video:{item['Id']}" if (item.get('ImageTags') or {}).get('Primary') else None})
    return sorted(rows, key=lambda row: -(row['added'] or 0))


def video_picture(id):
    """A home video's picture, which Jellyfin made from the video itself: through here, as the apps load pictures
    only from TMDB and the like."""
    try:
        with urllib.request.urlopen(jellyfin_request(f'/Items/{id}/Images/Primary?maxWidth=1280&quality=85',
                                                     token=jellyfin_key()), timeout=20) as response:
            image = response.read(10_000_001)
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return {'image': None}
        raise
    return {'image': base64.b64encode(image).decode() if len(image) <= 10_000_000 else None}


def keep_movie_ids(found):
    """Keeps Jellyfin's ID for each movie, so a play finds its movie without listing them all (video). Written only
    when one changed."""
    ids = {str(tmdb): item['Id'] for tmdb, item in found.items() if AN_ID.fullmatch(item.get('Id') or '')}
    with contextlib.suppress(OSError, ValueError):
        if json.loads(JELLYFIN_MOVIE_IDS.read_text()) == ids:
            return
    with contextlib.suppress(OSError):
        with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
            json.dump(ids, file)
        os.replace(file.name, JELLYFIN_MOVIE_IDS)


def kept_movie_id(tmdb):
    """The ID Jellyfin last had for this movie, or None."""
    try:
        found = json.loads(JELLYFIN_MOVIE_IDS.read_text()).get(str(tmdb))
    except (OSError, ValueError, AttributeError):
        return None
    return found if isinstance(found, str) and AN_ID.fullmatch(found) else None


def movie_logo(tmdb):
    """A movie's name as a picture, for over its backdrop. Radarr has none, so TMDB's, as Jellyfin finds them."""
    item = jellyfin_movies().get(tmdb)
    if not item:
        return {'logo': None}
    found = jellyfin(f"/Items/{item['Id']}/RemoteImages?type=Logo&limit=1&IncludeAllLanguages=false", token=jellyfin_key())
    return {'logo': picture(next((i.get('Url') for i in found.get('Images') or []), None))}


def episode_still(id):
    """An episode's picture, for a phone's Up Next: TMDB's or TVDB's, as Jellyfin finds them. Jellyfin's own copy is at
    an address the phone doesn't load pictures from."""
    found = jellyfin(f'/Items/{id}/RemoteImages?type=Primary&limit=5&IncludeAllLanguages=false', token=jellyfin_key())
    return {'picture': next(filter(None, (picture(i.get('Url')) for i in found.get('Images') or [])), None)}


def viewing(item):
    """Where the owner got to, whether they finished it, and when they last played it."""
    data = item.get('UserData') or {}
    return {'position': round((data.get('PlaybackPositionTicks') or 0) / TICKS, 1), 'played': bool(data.get('Played')),
            'last': epoch(data.get('LastPlayedDate'))}


LEFT_WATCHING = STATE / 'left-watching.json'     # When a title was taken off Continue Watching: 'movie:603' or 'show:81189'.
MARKED = STATE / 'marked.json'     # When a movie or an episode was marked as watched, or not, by Jellyfin's ID.


def times(path):
    """What note_time keeps in one of these."""
    try:
        kept = json.loads(path.read_text())
    except (OSError, ValueError):
        kept = {}
    return {k: v for k, v in kept.items() if type(v) in (int, float)} if isinstance(kept, dict) else {}


def note_time(path, name):
    """Notes that this was done now. The last 500 are kept."""
    with path.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        kept = {**times(path), name: time.time()}
        with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
            json.dump(dict(sorted(kept.items(), key=lambda kv: -kv[1])[:500]), file)
        os.replace(file.name, path)


def is_left(left, key, last):
    """Whether this was taken off Continue Watching and not played since."""
    return key in left and left[key] >= (last or 0)


def leave_watching(what, id):
    """Takes a movie (by TMDB number) or a show (by TVDB number) off Continue Watching until it is played again. Where
    the owner got to stays, so its page still offers Resume."""
    note_time(LEFT_WATCHING, f'{what}:{id}')


def left_show(episode, key, user):
    """The TVDB number of this episode's show, when that is off Continue Watching."""
    left = times(LEFT_WATCHING)
    if not any(name.startswith('show:') for name in left):
        return None
    show = str(jellyfin(f'/Items/{episode}?userId={user}', token=key).get('SeriesId') or '')
    if not AN_ID.fullmatch(show):
        return None
    tvdb = str((jellyfin(f'/Items/{show}?userId={user}', token=key).get('ProviderIds') or {}).get('Tvdb') or '')
    return int(tvdb) if f'show:{tvdb}' in left and episodes(int(tvdb))['left'] else None


def mark_watched(what, id, watched):
    """Marks a movie or an episode as watched, as playing it to its end does, or as not watched. Either way it starts
    from the beginning next. It isn't playing: a show taken off Continue Watching stays off."""
    matching(what, id)
    key = jellyfin_key()
    user = jellyfin_user(key)
    show = None
    if what == 'movie':
        item = jellyfin_movies().get(id)
        if not item:
            raise Refused('Jellyfin hasn’t added this movie yet. It does within a few minutes of a download finishing.')
        id = item['Id']
    try:
        if what == 'episode':
            show = left_show(id, key, user)
        jellyfin(f'/UserPlayedItems/{id}?userId={user}', token=key, method='POST' if watched else 'DELETE')
    except urllib.error.HTTPError as error:
        if error.code in (400, 404):
            raise Refused('That is no longer in Jellyfin.') from None
        raise
    if show:     # Jellyfin dates an episode never played with the time it was marked.
        leave_watching('show', show)
    note_time(MARKED, id)
    drop_copies('browse')     # Because You Watched.


def device_name(name):
    """The Mac's name as it goes in Jellyfin's Devices list: letters, digits, spaces and . _ - only."""
    return re.sub(r'[^\w .-]', '', name).strip()[:60] or 'Mac'


def signed_in(key, user, name):
    """This Mac's own Jellyfin sign-in. Made once with Quick Connect, approved with the server's key, and made
    again if it was removed in Jellyfin's Devices list."""
    device = (device_name(name), 'media-manager-' + hashlib.sha256(device_name(name).encode()).hexdigest()[:20])
    with JELLYFIN_DEVICES.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            tokens = json.loads(JELLYFIN_DEVICES.read_text())
        except (OSError, ValueError):
            tokens = {}
        token = tokens.get(device[1])
        if token:
            try:
                jellyfin('/Users/Me', token=token, device=device)
            except urllib.error.HTTPError as error:
                if error.code != 401:
                    raise
                token = None
        if not token:
            started = jellyfin('/QuickConnect/Initiate', {}, device=device, method='POST')
            jellyfin(f"/QuickConnect/Authorize?code={urllib.parse.quote(started['Code'])}&userId={user}", token=key, method='POST')
            token = jellyfin('/Users/AuthenticateWithQuickConnect', {'Secret': started['Secret']}, device=device)['AccessToken']
            tokens[device[1]] = token
            with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
                os.chmod(file.name, 0o600)
                json.dump(tokens, file)
            os.replace(file.name, JELLYFIN_DEVICES)
    return device, token


def up_next(episodes):
    """The one to play next, of a show's episodes in order: the one played last while it is part way through, else the
    first after it not watched yet, else simply the one after it, in a show being watched again. The first of all in a
    show not started, or once the last one is finished. One opened for a moment, which has no place in it, doesn't
    count as played."""
    begun = [i for i, e in enumerate(episodes) if e['played'] or e['position'] > 0]
    if not begun:
        return next(iter(episodes), None)
    at = max(begun, key=lambda i: (episodes[i]['last'] or 0, i))
    if not episodes[at]['played']:
        return episodes[at]
    after = episodes[at + 1:]
    return next((e for e in after if not e['played']), (after or episodes)[0])


def episodes(tvdb):
    """The episodes Jellyfin has of one show, in order, and the one to play next."""
    key = jellyfin_key()
    user = jellyfin_user(key)
    shows = jellyfin(f'/Items?userId={user}&Recursive=true&IncludeItemTypes=Series&HasTvdbId=true&Fields=ProviderIds'
                     '&EnableImages=false', token=key)['Items']
    show = next((s for s in shows if str((s.get('ProviderIds') or {}).get('Tvdb')) == str(tvdb)), None)
    if not show:
        return {'episodes': [], 'next': None, 'show': None, 'last': None, 'left': False}
    found = jellyfin(f"/Shows/{show['Id']}/Episodes?userId={user}&IsMissing=false&EnableImages=false&Fields=MediaSources,Overview",
                     token=key)['Items']
    rows = sorted(({'id': e['Id'], 'season': e.get('ParentIndexNumber') or 0, 'number': e.get('IndexNumber') or 0,
                    'title': safe(e.get('Name') or '')[:200], 'overview': safe(e.get('Overview') or '')[:600],
                    'runtime': round((e.get('RunTimeTicks') or 0) / TICKS),
                    'size': sum(m.get('Size') or 0 for m in (e.get('MediaSources') or [])[:1]),
                    'choices': choices(e), **viewing(e)}
                   for e in found if e.get('LocationType') != 'Virtual' and AN_ID.fullmatch(e.get('Id') or '')),
                  key=lambda e: (e['season'] == 0, e['season'], e['number']))
    tmdb = str((show.get('ProviderIds') or {}).get('Tmdb') or '')
    stills = episode_stills(tvdb, int(tmdb) if tmdb.isdigit() else None, {f"{e['season']}:{e['number']}" for e in rows})
    for row in rows:
        row['still'] = stills.get(f"{row['season']}:{row['number']}")
    up = up_next([e for e in rows if e['season']])     # Never a special.
    played = max((e['last'] for e in rows if e['last']), default=None)     # For Continue Watching: any of them, last.
    return {'episodes': rows, 'next': up and up['id'], 'show': show['Id'] if AN_ID.fullmatch(show.get('Id') or '') else None,
            'last': played, 'left': is_left(times(LEFT_WATCHING), f'show:{tvdb}', played)}



def episode_about(id):
    """What one episode's own page shows beyond the show's list (episodes()): all of what happens in it, when it first
    aired, its US rating, IMDb's score with its page, who directed and wrote it and who guest stars, and its file as
    Sonarr has it, as a movie's page shows a movie's (file_facts()), with why it is a lesser copy where it is. Jellyfin's
    part is the episode; Sonarr's, a part that doesn't answer, is left out."""
    key = jellyfin_key()
    user = jellyfin_user(key)
    try:
        item = jellyfin(f'/Items/{id}?userId={user}', token=key)
    except urllib.error.HTTPError as error:
        if error.code in (400, 404):
            raise Refused('That is no longer in Jellyfin.') from None
        raise
    if item.get('Type') != 'Episode':
        raise Refused('That is no longer in Jellyfin.')
    season, number = item.get('ParentIndexNumber') or 0, item.get('IndexNumber') or 0
    # Its file's name, which is how Sonarr's episode is found below: Jellyfin numbers a show's episodes as its own
    # source does (often TMDB) and Sonarr as TVDB does, and the two differ for specials, split seasons and anime. The
    # folders are mounted at different places in each, so only the name is compared.
    path = item.get('Path') or next((m.get('Path') for m in item.get('MediaSources') or [] if isinstance(m, dict) and m.get('Path')), '')
    name = str(path or '').replace('\\', '/').rsplit('/', 1)[-1]

    def day(stamp):
        """The day a stamp starts with ('2024-05-06T00:00:00.0000000Z', or Sonarr's '2024-05-06'), as its midnight in
        UTC: Jellyfin keeps an episode's premiere as a day at midnight UTC, which the apps read in GMT."""
        found = re.match(r'\d{4}-\d\d-\d\d', str(stamp or ''))
        return epoch(found[0] + 'T00:00:00Z') if found else None
    people = [p for p in item.get('People') or [] if isinstance(p, dict) and isinstance(p.get('Name'), str) and p['Name'].strip()]

    def named(kind, most):
        return list(dict.fromkeys(safe(p['Name'].strip())[:100] for p in people if p.get('Type') == kind))[:most]
    imdb = str((item.get('ProviderIds') or {}).get('Imdb') or '')
    imdb = imdb if re.fullmatch(r'tt\d{1,10}', imdb) else None
    score = imdb and imdb_rating(imdb)
    about = {
        'id': id, 'season': season, 'number': number, 'title': safe(item.get('Name') or '')[:200],
        'overview': safe(item.get('Overview') or '')[:3000],
        'aired': day(item.get('PremiereDate')), 'certification': safe(str(item.get('OfficialRating') or ''))[:10],
        'ratings': {'imdb': imdb and {**(score or {'score': None, 'votes': None}), 'url': f'https://www.imdb.com/title/{imdb}/',
                                      'reviews': f'https://www.imdb.com/title/{imdb}/reviews/'},
                    'rottenTomatoes': None, 'letterboxd': None},
        'directors': named('Director', 4), 'writers': named('Writer', 6),
        'guests': list({safe(p['Name'].strip())[:100]: {'name': safe(p['Name'].strip())[:100], 'character': safe(str(p.get('Role') or '').strip())[:100]}
                        for p in people if p.get('Type') == 'GuestStar'}.values())[:12],
        'file': None,
    }
    with contextlib.suppress(OSError, ValueError, KeyError, TypeError, IndexError):
        if not name:
            return about
        show = jellyfin(f"/Items/{item['SeriesId']}?userId={user}", token=key)
        series = int(arr('sonarr', f"series?tvdbId={int(show['ProviderIds']['Tvdb'])}")[0]['id'])
        file = next((f for f in arr('sonarr', f'episodefile?seriesId={series}')
                     if isinstance(f, dict) and str(f.get('path') or '').replace('\\', '/').rsplit('/', 1)[-1] == name), None)
        if not file:     # Sonarr doesn't know this file: nothing of Sonarr's is surely about this episode.
            return about
        # The episode Sonarr has it for; of a file holding two (S01E01-E02), the one Jellyfin numbers the same, if any.
        held = [e for e in arr('sonarr', f'episode?seriesId={series}') if isinstance(e, dict) and e.get('episodeFileId') == file.get('id')]
        found = next((e for e in held if (e.get('seasonNumber'), e.get('episodeNumber')) == (season, number)), held[0] if held else {})
        about['aired'] = about['aired'] or day(found.get('airDate'))
        note = found and lesser_note(selector_settled().get(f"tv:{found.get('id')}"), file.get('id'), selector_looks())
        about['file'] = {**file_facts(file), 'added': epoch(file.get('dateAdded')), **({'note': note} if note else {})}
    return about

STILLS = STATE / 'stills.json'


def episode_stills(tvdb, tmdb, wanted):
    """Each episode's own picture, by '1:3' for season 1 episode 3: TMDB's still as Seerr lists a season's episodes,
    else the screenshot Sonarr has from TVDB. Kept three days, or six hours while an episode in the library has none."""
    try:
        kept = json.loads(STILLS.read_text())
    except (OSError, ValueError):
        kept = {}
    entry = kept.get(str(tvdb)) if isinstance(kept, dict) else None
    entry = entry if isinstance(entry, dict) else {}
    found, age = entry.get('stills') if isinstance(entry.get('stills'), dict) else {}, time.time() - (entry.get('at') or 0)
    if age < 3 * 86400 and (wanted <= found.keys() or age < 6 * 3600):
        return found
    found = {}
    if tmdb:
        app = seerr()

        def season(number):
            try:
                listed = app.api.get(f'/tv/{int(tmdb)}/season/{int(number)}')
            except (ApiError, OSError, ValueError):
                return []
            return listed.get('episodes') or [] if isinstance(listed, dict) else []
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            for listed in pool.map(season, sorted({int(key.split(':')[0]) for key in wanted})):
                for e in listed:
                    if isinstance(e, dict) and type(e.get('seasonNumber')) is int and type(e.get('episodeNumber')) is int:
                        # Seerr gives a season's stills as whole links ('https://image.tmdb.org/t/p/original//a.jpg').
                        name = str(e.get('stillPath') or '').rsplit('/', 1)[-1]
                        still = picture('https://image.tmdb.org/t/p/w500/' + name) if name else None
                        if still:
                            found[f"{e['seasonNumber']}:{e['episodeNumber']}"] = still
    if not wanted <= found.keys():
        with contextlib.suppress(OSError, ValueError, KeyError, TypeError, IndexError):
            series = arr('sonarr', f'series?tvdbId={int(tvdb)}')[0]
            for e in arr('sonarr', f"episode?seriesId={int(series['id'])}&includeImages=true"):
                shot = picture(next((i.get('remoteUrl') for i in e.get('images') or [] if i.get('coverType') == 'screenshot'), None))
                if shot:
                    found.setdefault(f"{e.get('seasonNumber')}:{e.get('episodeNumber')}", shot)
    kept = kept if isinstance(kept, dict) else {}
    kept[str(tvdb)] = {'at': time.time(), 'stills': found}
    with contextlib.suppress(OSError):
        with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
            json.dump(kept, file)
        os.replace(file.name, STILLS)
    return found


ORIGINALS = STATE / 'originals.json'


def original_language(item, user, token, device):
    """The codes of a movie's or a show's original language, as Radarr or Sonarr has it: ['hin'], or ['zho', 'chi'] for
    a language written two ways, from Jellyfin's list of languages. None when neither knows it, or a lookup fails, so
    the title still plays. Kept once found, by the movie's or the show's Jellyfin ID."""
    episode = item.get('Type') == 'Episode'
    key = item.get('SeriesId') if episode else item.get('Id')
    try:
        kept = json.loads(ORIGINALS.read_text())
    except (OSError, ValueError):
        kept = {}
    kept = kept if isinstance(kept, dict) else {}
    if isinstance(kept.get(key), list):
        return kept[key]
    found = []
    with contextlib.suppress(OSError, ValueError, KeyError, TypeError, IndexError, ET.ParseError):
        if episode:
            series = jellyfin(f"/Items/{key}?userId={user}", token=token, device=device)
            name = arr('sonarr', f"series?tvdbId={int(series['ProviderIds']['Tvdb'])}")[0]['originalLanguage']['name']
        else:
            name = arr('radarr', f"movie?tmdbId={int(item['ProviderIds']['Tmdb'])}")[0]['originalLanguage']['name']
        cultures = jellyfin('/Localization/Cultures', token=token, device=device)
        for wanted in (name, name.split(' (')[0]):     # Radarr's "Portuguese (Brazil)" is Jellyfin's Portuguese.
            culture = next((c for c in cultures if wanted in (c.get('Name'), c.get('DisplayName'))), None)
            if culture:
                found = [code.lower() for code in culture.get('ThreeLetterISOLanguageNames') or [] if re.fullmatch('[A-Za-z]{3}', code)]
                break
        if 'nor' in found:     # Norwegian audio is tagged as Bokmål or Nynorsk, often "nob".
            found += ['nob', 'nno']
    if found and AN_ID.fullmatch(key or ''):
        kept[key] = found
        with contextlib.suppress(OSError):
            with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
                json.dump(kept, file)
            os.replace(file.name, ORIGINALS)
    return found


PLAYED_AS = {'movie': ('Movie',), 'episode': ('Episode',), 'video': ('Movie', 'Video')}     # Jellyfin's types.


def video(what, id, device):
    """A movie (by TMDB number) or an episode in Jellyfin, with its own file's details and this Mac's sign-in. A movie
    is found by the ID Jellyfin last had for it, which is checked, and else among all of Jellyfin's movies (40 to 65 ms
    more, measured Dec 10)."""
    key = jellyfin_key()
    user = jellyfin_user(key)

    def listed(tmdb):
        item = jellyfin_movies().get(tmdb)
        if not item:
            raise Refused('Jellyfin hasn’t added this movie yet. It does within a few minutes of a download finishing.')
        return item['Id']
    tmdb, known = (id, kept_movie_id(id)) if what == 'movie' else (None, None)
    if what == 'movie':
        id = known or listed(tmdb)
    device, token = signed_in(key, user, device)

    def read(id):
        try:
            return jellyfin(f'/Items/{id}?userId={user}&Fields=Chapters,MediaSources,Trickplay,ProviderIds', token=token, device=device)
        except urllib.error.HTTPError as error:
            if not known or error.code not in (400, 404):
                raise
            return {}
    item = read(id)
    if known and (item.get('Type') != 'Movie' or str((item.get('ProviderIds') or {}).get('Tmdb') or '') != str(tmdb)):
        item = read(listed(tmdb))     # Gone, or replaced by another file under a new ID.
    if item.get('Type') not in PLAYED_AS[what]:
        raise Refused('That is no longer in Jellyfin.')
    own = next((s for s in item.get('MediaSources') or [] if s.get('Id') == item['Id']), {})
    return user, device, token, item, own


def play_video(what, id, device, from_start, max_bitrate, burn, audio):
    times = Stopwatch()
    try:
        return stream_video(what, id, device, from_start, max_bitrate, burn, audio, times)
    except BaseException as error:
        times.steps['failed'] = type(error).__name__
        if isinstance(error, Refused):     # What the device said. Any other error's own words can hold links or keys.
            times.steps['said'] = str(error)
        raise
    finally:
        note_play_times(times, what, id, max_bitrate)


def stream_video(what, id, device, from_start, max_bitrate, burn, audio, times):
    # Automatic (-1): where the device is decides where the stream starts (automatic_cap), found while Jellyfin is asked.
    located = {}
    if max_bitrate < 0:
        locating = threading.Thread(target=lambda: located.update(network=network_of(peer_address())), daemon=True)
        locating.start()
    user, device, token, item, own = video(what, id, device)
    times.lap('find')
    if max_bitrate < 0:
        locating.join(6)
        network = located.get('network', 'relayed')
        max_bitrate = automatic_cap(network, full_rate(own, sound_of(own, audio if audio >= 0 else None)))
        times.steps.update(network='home' if network == 'home' else 'relayed' if network == 'relayed' else 'away',
                           startCap=max_bitrate)
        times.lap('located')
    id = item['Id']
    pictures = {s['Index'] for s in own.get('MediaStreams') or [] if s.get('Type') == 'Subtitle' and not s.get('IsTextSubtitleStream')}
    if burn >= 0 and burn not in pictures:
        raise Refused('Those subtitles are no longer in this title.')
    # The audio picked in the Audio menu, else the title's original language where the file has it (-1).
    sounds = [s for s in own.get('MediaStreams') or [] if s.get('Type') == 'Audio']
    if audio >= 0 and audio not in {s['Index'] for s in sounds}:
        raise Refused('That audio is no longer in this title.')
    original = original_language(item, user, token, device)
    if audio < 0:
        audio = sound_in(own, original)
        audio = -1 if audio is None else audio
    # Picture-based subtitles in English or this audio's language are read into text in the background, for next time.
    start_text_subtitles(id, own, picture_only(own, {'eng', language_of(sound_of(own, audio if audio >= 0 else None) or {}).lower()}))
    times.lap('language')
    # No subtitle chosen (-1) unless a picture-based one is to be burned in: Jellyfin would otherwise pick one the file
    # marks as its default, and burn it in. It takes the choice only with the version named (the item's own ID). Below
    # the Mac's measured speed (max_bitrate), Jellyfin re-encodes to H.264 instead of copying; burning in re-encodes
    # anyway, at no more than the file's own bitrate.
    # A phone's player draws text subtitles itself from Jellyfin's list of streams (`master`), which names every text
    # subtitle once one is chosen with the HLS method, and marks the chosen one its default: English is chosen for it,
    # plain before forced, else the first. A Mac's stream stays as it was.
    texts = [s for s in streams(own, 'Subtitle') if s.get('IsTextSubtitleStream')]
    english = [s for s in texts if language_of(s).lower() == 'eng']
    first = next((s for s in english if not s.get('IsForced')), None) or next(iter(english or texts), None)
    chosen = burn if burn >= 0 else first['Index'] if first and from_phone() else -1
    bitrate = max_bitrate or VIDEO_PROFILE['MaxStreamingBitrate']
    if burn >= 0 and own.get('Bitrate'):
        bitrate = min(bitrate, own['Bitrate'])
    # Under a cap, the server encodes the stream itself where it can, keeping HDR (away_plan); Jellyfin streams the rest.
    plan = away_plan(own, audio, max_bitrate) if max_bitrate and burn < 0 and max_bitrate < (own.get('Bitrate') or 0) else None
    info = jellyfin(f'/Items/{id}/PlaybackInfo?userId={user}', {'MediaSourceId': id,
        'DeviceProfile': VIDEO_PROFILE, 'MaxStreamingBitrate': bitrate,
        'EnableDirectPlay': False, 'EnableDirectStream': False, 'EnableTranscoding': True,
        'AllowVideoStreamCopy': True, 'AllowAudioStreamCopy': True, 'SubtitleStreamIndex': chosen,
        **({'AudioStreamIndex': audio} if audio >= 0 else {})}, token=token, device=device)
    times.lap('info')
    source = next((s for s in info.get('MediaSources') or [] if s.get('TranscodingUrl')), None)
    if not source:
        raise Refused('Jellyfin can’t stream this one.')
    position = 0 if from_start else viewing(item)['position']
    base = f"http://{stream_host()}:{SETTINGS['jellyfin']['streamPort']}"
    folder = base + source['TranscodingUrl'].split('?')[0].rsplit('/', 1)[0] + '/'
    # The stream's own playlist, not Jellyfin's list of streams: that list marks an HDR picture, and Apple's player
    # refuses an HDR entry on a Mac without an HDR screen, though it plays the same stream named directly. A phone's
    # list is read for its subtitles, which stay Jellyfin's when the server encodes the picture.
    master = jellyfin(source['TranscodingUrl'], token=token, device=device, raw=True) if not plan or from_phone() else ''
    times.lap('master')
    if plan:
        made = start_away(plan, item, own, token, info['PlaySessionId'], position, master, folder)
        url, listed = made['url'], made.get('master')
        # The front door starts encoding at the resume point while Jellyfin is told what plays and the rest is read. A
        # phone's player picks between twins by its screen, and reading the one it picks starts that one instead:
        # starting both here takes the hardware twice as long (2.5 s against 1.4, measured Dec 11).
        warming = threading.Thread(target=warm_away, args=(made['local'], -1 if made['twin'] else position, times), daemon=True)
    else:
        stream = next((l for l in master.splitlines() if l and not l.startswith('#')), None)
        if not stream:
            raise Refused('Jellyfin can’t stream this one.')
        url = urllib.parse.urljoin(folder, stream)
        listed = base + source['TranscodingUrl']
        # While Jellyfin is told what plays and the rest is read, it starts a Mac's stream at the resume point. A phone's
        # player picks among the streams in `master` by its screen, and Jellyfin keeps one encoding per asker and title
        # whichever stream it is, so one started here could be handed to another of them: its stream starts as before.
        warming = threading.Thread(target=warm_stream, args=(url, 0 if from_phone() else position, times), daemon=True)
    warming.start()
    jellyfin('/Sessions/Playing', {'ItemId': id, 'MediaSourceId': source['Id'], 'PlaySessionId': info['PlaySessionId'],
                                   'PositionTicks': int(position * TICKS), 'PlayMethod': 'Transcode', 'CanSeek': True,
                                   'IsPaused': True}, token=token, device=device)
    times.lap('playing')
    shown = details(what, user, device, token, item, source)
    times.lap('details')
    warming.join(WARM_WAIT)
    times.lap('warm')
    # What streams, in bits a second and in words. "Original" only for the file's own picture, sent as it is: a picture
    # Jellyfin converts (a VP9 or AV1 file, say, or subtitles burned in) streams as H.264 at Jellyfin's own bitrate,
    # which can be more than the file's.
    picture, sound, reasons = next(iter(streams(own, 'Video')), {}), sound_of(own, audio if audio >= 0 else None), asked_of(source)['reasons']
    capped = bool(max_bitrate and max_bitrate < (own.get('Bitrate') or 0))
    if plan:
        streamed = plan['total']
        words = stream_words(plan['wide'], plan['high'], {'SDR': 'SDR', 'HLG': 'HLG'}.get(plan['kind'], 'HDR10'), plan['total'])
    elif burn < 0 and not capped and stream_copies(picture, reasons):
        streamed = min(source.get('Bitrate') or bitrate, bitrate)
        words = stream_words(picture.get('Width'), picture.get('Height'), picture.get('VideoRangeType'),
                             whole=not sound or stream_keeps_sound(sound, reasons))
    else:
        streamed = listed_rate(master) or converted_rate(own, sound, 0 if bitrate >= VIDEO_PROFILE['MaxStreamingBitrate'] else bitrate)
        # Converted at the file's own size, but under a cap Jellyfin may make it smaller.
        words = (stream_words(0, 0, None, streamed) if capped else
                 stream_words(picture.get('Width'), picture.get('Height'), 'SDR', streamed))
    return {**shown, 'session': info['PlaySessionId'],
            'url': url, 'mime': None,
            # A phone's: the list of streams, with this device's sign-in in it as `url` has.
            **({'master': listed} if from_phone() else {}),
            # What streams, and what a stream with no cap carries (full_rate): a Mac that measured a slow link once can see
            # the original fits now.
            'bitrate': streamed,
            'sourceBitrate': full_rate(own, sound, () if capped or burn >= 0 else reasons),
            # The cap it streams under (0 for none): Automatic's start (-1) is the server's to pick. What streams, in words.
            'cap': max_bitrate, 'stream': words,
            **({'network': 'home' if located['network'] == 'home' else 'away'} if 'network' in located else {}),
            'position': position,
            'audio': [{'title': safe(s.get('DisplayTitle') or s.get('Language') or 'Audio')[:200], 'index': s['Index'],
                       'language': language_of(s)} for s in sounds],
            'audioIndex': audio if audio >= 0 else source.get('DefaultAudioStreamIndex'),
            # The title's original language ("hin"), or "": the apps go by it where the audio has no language.
            'original': original[0] if original else ''}


# The longest a play waits for Jellyfin to have the piece at the resume point (warm_stream): more than that and the
# player is let go to wait for it itself.
WARM_WAIT = 4


class Stopwatch:
    """How long each step of a play took, in ms, for play-times.log."""
    def __init__(self):
        self.began = self.last = time.monotonic()
        self.steps = {}

    def lap(self, step):
        now = time.monotonic()
        self.steps[step] = round((now - self.last) * 1000)
        self.last = now


def note_play_times(times, what, id, max_bitrate):
    """A line in play-times.log for this play: when, from where, what, and its steps, so a slow start says which step
    was slow, and a refused one what the device was told. Kept to the last few hundred plays."""
    line = json.dumps({'at': datetime.datetime.now(datetime.timezone.utc).isoformat(timespec='seconds'),
                       'caller': caller() or 'mac', 'what': what, 'id': str(id), 'cap': max_bitrate, **dict(times.steps),
                       'total': round((time.monotonic() - times.began) * 1000)})
    with contextlib.suppress(OSError):
        with PLAY_TIMES.open('a') as file:
            file.write(line + '\n')
        if PLAY_TIMES.stat().st_size > 150_000:
            with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
                file.write('\n'.join(PLAY_TIMES.read_text().splitlines()[-400:]) + '\n')
            os.replace(file.name, PLAY_TIMES)


def warm_stream(url, position, times=None):
    """Asks Jellyfin, from here, for the piece of the stream that holds `position`, so its encoder starts there once.
    Left alone, Apple's player asks for the stream's opening part first, which starts the encoder at the start, then
    for the piece at the resume point, which starts it again there: 0.7 to 1.2 s before the picture, against 0.2 s
    this way (measured Dec 10). Jellyfin keeps one encoding per asker, told apart by the name it asks under among other
    things, so this asks under the Mac player's name (PLAYER_AGENT); a player asking under another gets one of its
    own, as before. Best effort: whatever fails here, the player asks for the piece anyway. From the start the player
    asks in the right order itself. Only for a Mac, which plays `url` itself (stream_video)."""
    started = time.monotonic()
    try:
        if position <= 0:
            return
        parts = urllib.parse.urlsplit(url)
        local = JELLYFIN.rstrip('/') + urllib.parse.urlunsplit(('', '', parts.path, parts.query, ''))

        def get(address):
            asking = urllib.request.Request(address, headers={'User-Agent': PLAYER_AGENT})
            with urllib.request.urlopen(asking, timeout=WARM_WAIT) as response:
                return response.read()
        starts, pieces, at = [], [], 0.0
        for line in get(local).decode().splitlines():
            if line.startswith('#EXTINF:'):
                starts.append(at)
                at += float(line[8:].split(',')[0])
            elif line and not line.startswith('#'):
                pieces.append(line)
        piece = max((i for i, start in enumerate(starts) if start <= position), default=None)
        if piece is not None and piece < len(pieces):
            get(urllib.parse.urljoin(local, pieces[piece]))
    except (OSError, ValueError, http.client.HTTPException):
        if times:
            times.steps['warmFailed'] = True
    finally:
        if times:
            times.steps['warmed'] = round((time.monotonic() - started) * 1000)


# Away from home the server encodes a capped stream itself: Jellyfin re-encodes only to 8-bit and maps HDR to SDR,
# whatever it is asked. This keeps HDR10 or HLG, in 10-bit HEVC from the Mac's hardware encoder at a constant bitrate
# under the cap, in 1 s pieces that the front door hands out, encoding ahead of the player and again from wherever it
# seeks to (frontdoor.py, Away). Jellyfin's ffmpeg reads the original as Jellyfin sends it, as for smaller copies (a
# LaunchAgent's processes stall reading the drive), seeking in it by range. At a 12 Mbps cap the picture stays 4K, and
# the busiest scenes come to 12 to 14 Mbps a piece (measured Dec 11 on four 4K HDR films, 4 to 7 times real time).
AWAY = STATE / 'away'
AWAY_DOOR = AWAY / 'door.json'     # Written by the front door while it runs: its ports, for the addresses below.
# Seconds a piece. Apple's player starts once it has a piece or two, so away, where the link is what it waits on, 1 s
# pieces put the picture on screen in 2.6 s from Play against 3.5 s for 2 s pieces and 5 s for Jellyfin's 3 s (from
# a Mac away at 20 Mbps, three rounds each, Dec 11); a keyframe each second costs nothing seen (SSIM and PSNR the same
# to the third decimal at 10 Mbps on Spider-Verse and Sinners).
PIECE = 1
# Each picture fits within this size at a cap of at least this many bits a second.
AWAY_SIZES = ((7_000_000, 3840, 2160), (3_500_000, 1920, 1080), (2_000_000, 1280, 720), (0, 960, 540))
SOUND_CODECS = {'eac3': 'ec-3', 'ac3': 'ac-3', 'aac': 'mp4a.40.2'}     # As a list of streams names them.


def away_door():
    """The front door's ports and address while one that hands out away streams runs here, else None."""
    try:
        door = json.loads(AWAY_DOOR.read_text())
        os.kill(int(door['pid']), 0)
        return door if int(door['port']) > 0 and int(door['forwarded']) > 0 else None
    except (OSError, ValueError, KeyError, TypeError):
        return None


def away_plan(own, audio, cap):
    """How the server encodes this title's stream under `cap` bits a second, or None to leave it to Jellyfin: a picture
    the Mac's hardware decodes (H.264 or HEVC, not interlaced), of a kind a 10-bit HEVC copy keeps (KEPT_RANGES), with
    the front door running. The sound is copied where Apple's player plays it as it is, else E-AC-3 5.1; below 5 Mbps
    it is AAC stereo, to leave the picture more."""
    picture = next(iter(streams(own, 'Video')), None)
    sound = sound_of(own, audio if audio >= 0 else None)
    if (not FFMPEG or not picture or picture.get('Codec') not in ('hevc', 'h264') or picture.get('IsInterlaced')
            or picture.get('VideoRangeType', 'SDR') not in KEPT_RANGES or not picture.get('Width')
            or not picture.get('Height') or not away_door()):
        return None
    _, most_wide, most_high = next(size for size in AWAY_SIZES if cap >= size[0])
    scale = min(1, most_wide / picture['Width'], most_high / picture['Height'])
    wide, high = round(picture['Width'] * scale / 2) * 2, round(picture['Height'] * scale / 2) * 2
    kind = KEPT_RANGES[picture.get('VideoRangeType', 'SDR')]
    deep = (picture.get('BitDepth') or 8) > 8 or kind != 'SDR'
    # Converted sound opens with the encoder's delay, a first frame that starts 256 samples before the picture for
    # E-AC-3 and 1,024 for AAC: from the start of a title, a time below 0 in the first piece, which Google TV's player
    # refuses ("io unspecified"). That frame is dropped, so the sound starts at 0 (AAC, whose first frame is only the
    # delay) or 27 ms in (E-AC-3), each frame at its own time; from anywhere else no frame is before 0, nothing changes.
    at_zero = ['-bsf:a', 'noise=drop=lt(pts\\,0)']
    if not sound:
        sound_options, sound_rate, sound_codec = [], 0, None
    elif cap < 5_000_000:
        sound_options, sound_rate, sound_codec = ['-codec:a:0', 'aac', '-ac', '2', '-b:a', '160k', *at_zero], 160_000, 'aac'
    elif keeps_sound(sound):
        # Jellyfin's way: the sound before the start is dropped, as the picture starts at a keyframe made there.
        sound_options = ['-codec:a:0', 'copy', '-bsf:a', 'noise=drop=lt(pts*tb\\,{start})']
        sound_rate, sound_codec = int(sound.get('BitRate') or 640_000), sound['Codec']
    else:
        sound_options, sound_rate, sound_codec = ['-codec:a:0', 'eac3', '-ac', '6', '-b:a', '640k', *at_zero], 640_000, 'eac3'
    # The hardware encoder at a constant bitrate keeps each piece near it; asked for an average, a busy piece can come
    # to half as much again (16.4 Mbps on an 11.2 Mbps target, against 14.2 constant).
    video = max(int(cap * 0.92) - sound_rate, 400_000)
    rate = float(picture.get('RealFrameRate') or picture.get('AverageFrameRate') or 24) or 24
    colours = [option for name, key in (('-color_primaries', 'ColorPrimaries'), ('-color_trc', 'ColorTransfer'),
                                         ('-colorspace', 'ColorSpace'))
               if re.fullmatch('[a-z0-9-]{2,20}', str(picture.get(key) or '')) for option in (name, picture[key])]
    level = 150 if wide * high > 2_228_224 else 123 if wide * high > 983_040 else 93
    codecs = (f'hvc1.2.4.L{level}.B0' if deep else f'hvc1.1.6.L{level}.B0') + (f',{SOUND_CODECS[sound_codec]}' if sound_codec else '')
    return {'picture': file_track(own, picture['Index']), 'sound': file_track(own, sound['Index']) if sound else None,
            'soundOptions': sound_options,
            'wide': wide, 'high': high, 'deep': deep, 'kind': kind, 'colours': colours, 'video': video,
            'total': video + sound_rate, 'rate': rate, 'keyframes': max(round(rate * PIECE), 1), 'codecs': codecs}


def start_away(plan, item, own, token, session, position, master, folder):
    """The folder the front door hands this stream out from (AWAY/<name>, the name being the stream's only key): what to
    run, with where to start left for the front door, the stream's playlist, and for a phone a list of streams with
    Jellyfin's subtitles (`master`, its addresses under `folder`). A phone's HDR picture also gets an SDR twin in sdr/,
    mapped as Jellyfin maps it, for a screen that doesn't show HDR: Apple's player skips an HDR stream there, and
    refuses one whose list calls it SDR. Its addresses: on the tailnet for the device, and the front door's own for the
    helper."""
    door = away_door()
    if not door:
        raise Refused(f'{server_name()} stopped streaming. Try again in a minute.')
    AWAY.mkdir(mode=0o700, exist_ok=True)
    name = secrets.token_urlsafe(24)
    place = AWAY / name
    place.mkdir(mode=0o700)
    duration = max((item.get('RunTimeTicks') or 0) / TICKS, PIECE / 2)
    count = max(int((duration - 0.001) // PIECE) + 1, 1)
    source = f"{JELLYFIN.rstrip('/')}/Videos/{item['Id']}/stream?static=true&mediaSourceId={own['Id']}&ApiKey={token}"

    def command(into, picture):
        return [FFMPEG, '-hide_banner', '-loglevel', 'warning', '-nostats', '-nostdin',
                '-reconnect', '1', '-reconnect_on_network_error', '1', '-reconnect_delay_max', '4',
                '-analyzeduration', '200M', '-probesize', '1G', '-ss', '{start}',
                '-init_hw_device', 'videotoolbox=vt', '-hwaccel', 'videotoolbox', '-hwaccel_output_format', 'videotoolbox_vld',
                '-noautorotate', '-i', source, '-noautoscale', '-map_metadata', '-1', '-map_chapters', '-1', '-threads', '0',
                '-map', f"0:{plan['picture']}", *(['-map', f"0:{plan['sound']}"] if plan['sound'] is not None else []),
                '-codec:v:0', 'hevc_videotoolbox', '-tag:v:0', 'hvc1', '-prio_speed', '1', '-constant_bit_rate', '1',
                '-b:v', str(plan['video']), '-qmin', '-1', '-qmax', '-1', *picture, '-force_key_frames:0',
                f'expr:gte(t,n_forced*{PIECE})', '-g:v:0', str(plan['keyframes']), '-keyint_min:v:0', str(plan['keyframes']),
                *plan['soundOptions'], '-copyts', '-avoid_negative_ts', 'disabled', '-max_muxing_queue_size', '2048',
                '-f', 'hls', '-max_delay', '5000000', '-hls_time', str(PIECE), '-hls_segment_type', 'fmp4',
                '-hls_fmp4_init_filename', 'init.mp4', '-start_number', '{piece}', '-hls_segment_filename', str(into / '%d.mp4'),
                '-hls_playlist_type', 'vod', '-hls_list_size', '0', '-hls_flags', 'temp_file',
                '-hls_segment_options', 'movflags=+frag_discont+skip_sidx', '-y', str(into / 'encoder.m3u8')]
    size = f"scale_vt=w={plan['wide']}:h={plan['high']}"
    commands = {'main': command(place, ['-profile:v:0', 'main10' if plan['deep'] else 'main',
                                        '-vf', f"{size}:format={'p010' if plan['deep'] else 'nv12'}", *plan['colours']])}
    if plan['kind'] != 'SDR' and master:
        (place / 'sdr').mkdir(mode=0o700)
        # Tagging the colours too would have ffmpeg add a software conversion it can't link to the hardware's frames.
        commands['sdr'] = command(place / 'sdr', ['-profile:v:0', 'main', '-vf', f'{size}:format=nv12:color_matrix=bt709:'
                                                  'color_primaries=bt709:color_transfer=bt709'])
    last = duration - (count - 1) * PIECE
    playlist = ['#EXTM3U', '#EXT-X-PLAYLIST-TYPE:VOD', '#EXT-X-VERSION:7', f'#EXT-X-TARGETDURATION:{PIECE}',
                '#EXT-X-MEDIA-SEQUENCE:0', '#EXT-X-INDEPENDENT-SEGMENTS', '#EXT-X-MAP:URI="init.mp4"']
    for piece in range(count):
        playlist += [f'#EXTINF:{PIECE if piece < count - 1 else last:.6f},', f'{piece}.mp4']
    for variant in commands:
        (place / ('sdr' if variant == 'sdr' else '') / 'main.m3u8').write_text('\n'.join(playlist + ['#EXT-X-ENDLIST']) + '\n')
    host = str(door.get('host') or '') or stream_host().strip('[]')
    address = f"http://{f'[{host}]' if ':' in host else host}:{door['forwarded']}/away/{name}/"
    if master:
        (place / 'master.m3u8').write_text(away_master(master, folder, plan, address))
    save_private(place / 'session.json', {'commands': commands, 'pieces': count, 'start': int(position // PIECE),
                                          'session': session, 'cap': plan['total'], 'made': time.time()})
    return {'url': address + 'main.m3u8', 'local': f"http://127.0.0.1:{door['port']}/away/{name}/",
            'twin': 'sdr' in commands, **({'master': address + 'master.m3u8'} if master else {})}


def away_master(master, folder, plan, address):
    """Jellyfin's list of streams for a phone with this stream in place of Jellyfin's, and its SDR twin after it: its
    subtitles stay, at their addresses in Jellyfin made whole, as the phone's player draws them from this list."""
    lines, group = ['#EXTM3U'], None
    for line in master.splitlines():
        if line.startswith('#EXT-X-MEDIA:'):
            lines.append(re.sub(r'URI="([^"]+)"', lambda found: f'URI="{urllib.parse.urljoin(folder, found.group(1))}"', line))
        elif line.startswith('#EXT-X-STREAM-INF:') and group is None:
            found = re.search(r'SUBTITLES="([^"]+)"', line)
            group = found.group(1) if found else ''
    shared = (f"BANDWIDTH={plan['total']},AVERAGE-BANDWIDTH={plan['total']},RESOLUTION={plan['wide']}x{plan['high']},"
              f"FRAME-RATE={plan['rate']:.3f}" + (f',SUBTITLES="{group}"' if group else ''))
    sound = plan['codecs'].partition(',')[2]
    level = plan['codecs'].split('.')[3]
    if plan['kind'] != 'SDR':
        lines += [f'#EXT-X-STREAM-INF:{shared},CODECS="{plan["codecs"]}",VIDEO-RANGE={"HLG" if plan["kind"] == "HLG" else "PQ"}',
                  address + 'main.m3u8']
        lines += [f'#EXT-X-STREAM-INF:{shared},CODECS="hvc1.1.6.{level}.B0{"," + sound if sound else ""}",VIDEO-RANGE=SDR',
                  address + 'sdr/main.m3u8']
    else:
        lines += [f'#EXT-X-STREAM-INF:{shared},CODECS="{plan["codecs"]}",VIDEO-RANGE=SDR', address + 'main.m3u8']
    return '\n'.join(lines) + '\n'


def warm_away(local, position, times=None):
    """Has the front door start encoding at the piece that holds `position` (none if below 0) and waits for it, at most
    WARM_WAIT: the player asks for that piece first. Best effort, as warm_stream."""
    started = time.monotonic()
    try:
        if position >= 0:
            asking = urllib.request.Request(f'{local}{int(position // PIECE)}.mp4', method='HEAD')
            with urllib.request.urlopen(asking, timeout=WARM_WAIT):
                pass
    except (OSError, ValueError, http.client.HTTPException):
        if times:
            times.steps['warmFailed'] = True
    finally:
        if times:
            times.steps['warmed'] = round((time.monotonic() - started) * 1000)


def stop_away(session):
    """Tells the front door that the stream played under this Jellyfin session ended, so it stops encoding it now."""
    with contextlib.suppress(OSError):
        for place in AWAY.iterdir():
            with contextlib.suppress(OSError, ValueError, AttributeError):
                if json.loads((place / 'session.json').read_text()).get('session') == session:
                    (place / 'stopped').touch()


def details(what, user, device, token, item, source):
    """What the player shows of a movie or an episode, besides the stream: its chapters, subtitles, the next episode,
    and the intro, recap and credits Intro Skipper found, for Skip Intro and Up Next."""
    id = item['Id']
    episode = f"S{item.get('ParentIndexNumber') or 0} E{item.get('IndexNumber') or 0}"
    following = None
    if what == 'episode' and item.get('ParentIndexNumber') and AN_ID.fullmatch(item.get('SeriesId') or ''):
        # The one after it in the show, across seasons, among the episodes Jellyfin has files for. Specials are left out.
        rows = jellyfin(f"/Shows/{item['SeriesId']}/Episodes?userId={user}&startItemId={id}&isMissing=false&limit=30",
                        token=token, device=device).get('Items') or []
        following = next((e for e in rows if e.get('Id') != id and e.get('ParentIndexNumber') and AN_ID.fullmatch(e.get('Id') or '')), None)
    kinds = {'Intro': 'intro', 'Recap': 'recap', 'Outro': 'credits'}
    segments = [{'kind': kinds[m['Type']], 'start': m['StartTicks'] / TICKS, 'end': m['EndTicks'] / TICKS}
                for m in jellyfin(f'/MediaSegments/{id}', token=token, device=device).get('Items') or []
                if m.get('Type') in kinds and isinstance(m.get('StartTicks'), int) and isinstance(m.get('EndTicks'), int)
                and 0 <= m['StartTicks'] < m['EndTicks']]
    return {'what': what, 'id': id, 'source': source['Id'], 'title': safe(item.get('Name') or '')[:200],
            'subtitle': safe(f"{item.get('SeriesName') or ''} · {episode}" if what == 'episode' else str(item.get('ProductionYear') or '')),
            'duration': (item.get('RunTimeTicks') or 0) / TICKS,
            'chapters': [{'title': safe(c.get('Name') or '')[:200], 'start': (c.get('StartPositionTicks') or 0) / TICKS}
                         for c in item.get('Chapters') or []],
            'subtitles': menu_subtitles(source),
            'show': item['SeriesId'] if what == 'episode' and AN_ID.fullmatch(item.get('SeriesId') or '') else None,
            'picture': None,
            'next': following and {'id': following['Id'], 'title': safe(following.get('Name') or '')[:200],
                                   'subtitle': f"S{following.get('ParentIndexNumber') or 0} E{following.get('IndexNumber') or 0}"},
            'segments': segments, 'thumbnails': thumbnail_sheets(item, source)}


def thumbnail_sheets(item, source):
    """How Jellyfin's trickplay images of this version are laid out, for the pictures over the timeline: sheets of
    `columns` by `rows` pictures, one every `interval` seconds. None until Jellyfin has made them."""
    sizes = ((item.get('Trickplay') or {}).get(source['Id']) or {})
    width = min((int(w) for w in sizes if str(w).isdigit()), default=None)
    info = width and sizes[str(width)]
    if not info or not all(isinstance(info.get(k), int) and info[k] > 0 for k in ('Width', 'Height', 'TileWidth', 'TileHeight',
                                                                              'ThumbnailCount', 'Interval')):
        return None
    return {'width': info['Width'], 'height': info['Height'], 'columns': info['TileWidth'], 'rows': info['TileHeight'],
            'count': info['ThumbnailCount'], 'interval': info['Interval'] / 1000}


# Words in a subtitle track's name for a region or a script that its language code doesn't tell, as the apps' Packer reads them.
VARIANTS = ((('simplified',), 'Simplified'), (('traditional',), 'Traditional'), (('canad',), 'Canada'),
            (('latin', 'latam'), 'Latin America'), (('brazil', 'brasil'), 'Brazil'), (('castilian', 'spain'), 'Spain'),
            (('portugal', 'european portuguese'), 'Portugal'))


def menu_subtitles(source):
    """A title's subtitles as the players list them. First the text ones, which the player draws, named by language and
    kind ("English", "English (SDH)", "English Forced", "French (Canada)"), with a number after a name already given;
    plain first, then those for the deaf, then forced, then commentary, as players take the first. Then the
    picture-based ones, which Jellyfin burns into the picture, under Jellyfin's names, in the same order; one that a
    text track in its language covers is left out, as it would only burn in the same lines: plain and SDH cover each
    other, forced covers forced. Each keeps Jellyfin's number for it."""
    def described(s):
        forced, deaf = subtitle_kind(s)
        words = (s.get('Title') or '').lower()
        kind = 3 if 'commentary' in words else 2 if forced else 1 if deaf else 0
        variant = next((name for keys, name in VARIANTS if any(key in words for key in keys)), None)
        return s, forced, kind, variant
    every = sorted((described(s) for s in source.get('MediaStreams') or [] if s.get('Type') == 'Subtitle'), key=lambda t: t[2])
    texts = [t for t in every if t[0].get('IsTextSubtitleStream')]
    # Plain and SDH text cover each other's pictures.
    covered = {(language_of(s).lower(), max(kind, 1), variant) for s, _, kind, variant in texts}
    listed, seen = [], {}
    for s, forced, kind, variant in texts:
        name = (s.get('LocalizedLanguage') or s['Language']) if language_of(s) else 'Unknown Language'
        notes = [variant] * bool(variant) + ['SDH'] * (kind == 1)
        name += (f" ({', '.join(notes)})" if notes else '') + {2: ' Forced', 3: ' Commentary'}.get(kind, '')
        seen[name] = seen.get(name, 0) + 1
        listed.append({'title': safe(name if seen[name] == 1 else f'{name} {seen[name]}')[:200], 'index': s['Index'],
                       'burnIn': False, 'language': language_of(s), 'forced': forced})
    return listed + [{'title': safe(s.get('DisplayTitle') or s.get('Language') or 'Subtitles')[:200], 'index': s['Index'],
                      'burnIn': True, 'language': language_of(s), 'forced': forced}
                     for s, forced, kind, variant in every
                     if not s.get('IsTextSubtitleStream') and (language_of(s).lower(), max(kind, 1), variant) not in covered]


def language_of(stream):
    """A stream's language as Jellyfin has it ("eng"), or "" when it has none."""
    word = stream.get('Language') or ''
    return word if re.fullmatch('[A-Za-z-]{1,12}', word) and word.lower() != 'und' else ''


def play_book(id, device, from_start):
    """A listening session in Audiobookshelf. A book in one file is played as it is; one in several files is joined
    into one stream, so its chapters and its position cover the whole book."""
    port = SETTINGS['audiobookshelf']['streamPort']     # Where devices on the tailnet reach it.
    host = (urllib.parse.urlsplit(AUDIOBOOKSHELF).netloc if stream_host() == '127.0.0.1'
            else stream_host() + ('' if port == 80 else f':{port}'))
    with audiobookshelf() as call:
        item = json.loads(call(f'/api/items/{id}'))
        files = [f for f in (item.get('media') or {}).get('audioFiles') or [] if not f.get('exclude')]
        if not files:
            raise Refused('That book has no audiobook in Audiobookshelf.')
        session = json.loads(call(f'/api/items/{id}/play', {
            'deviceInfo': {'clientName': 'Media Manager', 'deviceName': device_name(device)}, 'mediaPlayer': 'AVPlayer',
            'supportedMimeTypes': BOOK_TYPES, 'forceDirectPlay': len(files) == 1, 'forceTranscode': len(files) > 1}))
    tracks = session.get('audioTracks') or []
    if len(tracks) != 1 or not AN_ITEM.fullmatch(session.get('id') or ''):
        raise Refused('Audiobookshelf didn’t start the book.')
    track = tracks[0]
    url = (f"http://{host}{track['contentUrl']}" if len(files) > 1     # /hls/<session>/output.m3u8, which needs no sign-in.
           else f"http://{host}/public/session/{session['id']}/track/{int(track.get('index') or 1)}")
    if len(files) > 1 and not re.fullmatch(r'/hls/[0-9a-f-]{36}/output\.m3u8', track.get('contentUrl') or ''):
        raise Refused('Audiobookshelf didn’t start the book.')
    return {'what': 'book', 'id': id, 'session': session['id'], 'source': '',
            'title': safe(session.get('displayTitle') or '')[:200], 'subtitle': safe(session.get('displayAuthor') or '')[:200],
            'url': url, 'bitrate': None, 'sourceBitrate': None, 'subtitles': [], 'mime': 'audio/mp4' if len(files) == 1 and 'mp4' in str(track.get('mimeType')) else None,
            'position': 0 if from_start else float(session.get('currentTime') or 0), 'duration': float(session.get('duration') or 0),
            'chapters': [{'title': safe(c.get('title') or '')[:200], 'start': float(c.get('start') or 0)}
                         for c in session.get('chapters') or []],
            'picture': 'library:' + id, 'next': None, 'segments': [], 'audio': [], 'audioIndex': None, 'show': None}


def download_book(id, device):
    """An audiobook for a phone or a Mac to keep, as one MP4 file of AAC sound, which Apple's player plays with
    its chapters and seeks in. Audiobookshelf sends each of its files through a listening session that needs no
    sign-in, as `play` takes a book in one file, and ffmpeg joins them. A book in one AAC file keeps its sound as it
    is; the rest is re-encoded to AAC, as MP3 in MP4 doesn't play on Apple's devices and AAC files copied end to end
    break where they meet. The reply, then the file on standard output. The session is closed after without a place,
    so nothing already heard changes."""
    with audiobookshelf() as call:
        item = json.loads(call(f'/api/items/{id}'))
        files = [f for f in (item.get('media') or {}).get('audioFiles') or [] if not f.get('exclude')]
        if not files:
            raise Refused('That book has no audiobook in Audiobookshelf.')
        try:
            place = json.loads(call(f'/api/me/progress/{id}'))
        except urllib.error.HTTPError as error:
            if error.code != 404:
                raise
            place = {}
        session = json.loads(call(f'/api/items/{id}/play', {
            'deviceInfo': {'clientName': 'Media Manager', 'deviceName': device_name(device)}, 'mediaPlayer': 'AVPlayer',
            'supportedMimeTypes': BOOK_TYPES, 'forceDirectPlay': True, 'forceTranscode': False}))
    tracks = sorted(session.get('audioTracks') or [], key=lambda t: int(t.get('index') or 0))
    if not tracks or not AN_ITEM.fullmatch(session.get('id') or ''):
        raise Refused('Audiobookshelf didn’t start the book.')
    copied = len(files) == 1 and str(files[0].get('codec') or '').lower() == 'aac'
    duration = float(session.get('duration') or 0)
    reply = {'what': 'book', 'id': id, 'source': '', 'title': safe(session.get('displayTitle') or '')[:200],
             'subtitle': safe(session.get('displayAuthor') or '')[:200], 'duration': duration,
             'chapters': [{'title': safe(c.get('title') or '')[:200], 'start': float(c.get('start') or 0)}
                          for c in session.get('chapters') or []],
             'subtitles': [], 'show': None, 'next': None, 'segments': [],
             'position': float(place.get('currentTime') or 0), 'played': bool(place.get('isFinished')),
             'size': sum(int((f.get('metadata') or {}).get('size') or 0) for f in files) if copied else int(duration * 96_000 / 8),
             'making': None}
    listed = ''.join(f"file '{AUDIOBOOKSHELF}/public/session/{session['id']}/track/{int(t.get('index') or 1)}'\n" for t in tracks)

    def send():
        with tempfile.NamedTemporaryFile('w', suffix='.txt', dir=STATE) as listing:
            listing.write('ffconcat version 1.0\n' + listed)
            listing.flush()
            # In ten-second pieces: sound has no keyframes to cut at, and a book in one piece doesn't play.
            ffmpeg = subprocess.Popen(
                [SETTINGS['ffmpeg'], '-hide_banner', '-loglevel', 'error', '-xerror', '-f', 'concat', '-safe', '0', '-protocol_whitelist', 'file,http,tcp',
                 '-i', listing.name, '-map', '0:a:0', *(['-c:a', 'copy'] if copied else ['-c:a', 'aac', '-b:a', '96k']),
                 '-map_metadata', '-1', '-map_chapters', '-1',
                 '-f', 'mp4', '-movflags', 'frag_keyframe+empty_moov+delay_moov', '-frag_duration', '10000000', 'pipe:1'],
                stdout=sys.stdout, stderr=subprocess.DEVNULL)
            try:
                if ffmpeg.wait() != 0:
                    raise OSError('The copy was cut short.')
            finally:     # Also when the app stopped reading, or was gone.
                if ffmpeg.poll() is None:
                    ffmpeg.kill()
                    ffmpeg.wait()
                with contextlib.suppress(Exception), audiobookshelf() as call:
                    call(f"/api/session/{session['id']}/close", {})
    return Stream(reply, send)


def matching(what, id):
    """A movie by its TMDB number, an episode or a home video by Jellyfin's ID, a book by Audiobookshelf's."""
    if not {'movie': type(id) is int, 'episode': isinstance(id, str) and AN_ID.fullmatch(id),
            'video': isinstance(id, str) and AN_ID.fullmatch(id),
            'book': isinstance(id, str) and AN_ITEM.fullmatch(id)}[what]:
        raise Refused('The request has a value that is not allowed. Nothing was changed.')


def play(what, id, device, fromStart, maxBitrate, burn, audio):
    """burn names picture-based subtitles to burn into the picture, or is -1; audio names the audio, or is -1 for
    Jellyfin's own pick."""
    matching(what, id)
    if what == 'book':
        return play_book(id, device, fromStart)
    return play_video(what, id, device, fromStart, maxBitrate, burn, audio)


class Stream:
    """A reply followed by a file: the app keeps what comes after the reply's line."""
    def __init__(self, reply, send):
        self.reply, self.send = reply, send


def save(what, id, device, language):
    """A copy of a movie or an episode for this Mac to keep, with its audio in this language where it has it ("" for the
    original language), at most
    8 Mbps. The reply, then the file on standard output. Nothing is reported as playing, and the encoding is stopped
    when the Mac stops reading. The Mac apps before `download` ask for this."""
    return copy(what, id, device, language, None)


def download(what, id, device, language, plays, height):
    """A copy for a phone or a Mac to keep. With no `height`, the original, as good as the device plays it: the
    original picture and sound where it plays them as they are, HDR and Dolby Vision kept. A picture it can't play is
    re-encoded at its own size, at up to 40 Mbps for 4K and 15 Mbps below; a sound it can't play, to 640 kbps. With a
    `height`, the one of `choices`' smaller copies that comes nearest. A book is its audiobook, as it is
    (`download_book`)."""
    if what == 'book':
        matching(what, id)
        return download_book(id, device)
    return copy(what, id, device, language, plays, height)


def copy(what, id, device, language, plays, height=0):
    """`save` for no `plays`, else `download` at its best for a device that plays these, or a smaller copy."""
    matching(what, id)
    user, device, token, item, own = video(what, id, device)
    id = item['Id']
    # In the language asked for, else in the title's original language, else Jellyfin's pick.
    original = original_language(item, user, token, device)
    sound = sound_in(own, [language.lower()] if language else original)
    # The download's audio language, which its player goes by, and the title's original language: for every copy.
    languages = {'language': language_of(sound_of(own, sound) or {}), 'original': original[0] if original else ''}
    picture = next((s for s in own.get('MediaStreams') or [] if s.get('Type') == 'Video'), {})
    if height:
        # This height, else the nearest below it that the server makes, else the original: which is what an original no
        # larger than that comes as. The next episode is asked for before its sizes are read (Download Next Episode, away
        # from the server).
        made = smaller(item, own, sound_of(own, sound)) if own_height(picture) > height else {}
        height = max((h for h in made if h <= height), default=0)
        if height:
            return remake(what, user, device, token, item, own, picture, sound_of(own, sound), height, made[height], languages)

    def ask(profile, bitrate):
        info = jellyfin(f'/Items/{id}/PlaybackInfo?userId={user}', {'MediaSourceId': id,
            'DeviceProfile': profile, 'MaxStreamingBitrate': bitrate,
            'EnableDirectPlay': False, 'EnableDirectStream': False, 'EnableTranscoding': True,
            'AllowVideoStreamCopy': True, 'AllowAudioStreamCopy': True, 'SubtitleStreamIndex': -1,
            **({'AudioStreamIndex': sound} if sound is not None else {})}, token=token, device=device)
        source = next((s for s in info.get('MediaSources') or [] if s.get('TranscodingUrl')), None)
        path = source and source['TranscodingUrl']
        if not path or not re.match(r'/videos/[0-9a-f-]{32,36}/stream\.mp4\?', path):
            raise Refused('Jellyfin can’t make a copy of this one.')
        return info, source, path, urllib.parse.parse_qs(urllib.parse.urlsplit(path).query)

    copied = False
    if plays is None:
        info, source, path, asked = ask(SAVE_PROFILE, SAVE_BITRATE)
    else:
        info, source, path, asked = ask(own_profile(plays), VIDEO_PROFILE['MaxStreamingBitrate'])
        copied = (plays_as_is(picture, plays)
                  and not any(r.startswith(PICTURE_REASONS) for r in asked.get('TranscodeReasons', [''])[0].split(',')))
        if not copied:     # Asked again with a cap that sets the re-encoded picture's bitrate.
            info, source, path, asked = ask(own_profile(plays), 40_000_000 if (picture.get('Width') or 0) > 1920 else 15_000_000)
    vision = picture if (copied and picture.get('Codec') == 'hevc' and 'dolbyVision' in plays and picture.get('DvProfile')
                         and picture.get('VideoRangeType', '').startswith('DOVI') and picture['VideoRangeType'] != 'DOVIInvalid') else None
    # About how large the file will be: the picture's own bitrate when it is copied, else the most Jellyfin may send,
    # and never more than the file itself (Jellyfin asks for its cap even when it copies).
    rates = {k: int(asked[k][0]) if asked.get(k, [''])[0].isdigit() else 0 for k in ('VideoBitrate', 'AudioBitrate')}
    bitrate = (picture.get('BitRate') if copied and picture.get('BitRate') else rates['VideoBitrate']) + rates['AudioBitrate']
    most = int(((item.get('RunTimeTicks') or 0) / TICKS) * (bitrate or SAVE_BITRATE) / 8)
    reply = {**details(what, user, device, token, item, source), **viewing(item), 'size': min(most, own.get('Size') or most),
             **languages}
    reply['subtitles'] = kept_subtitles(item['Id'], own, reply['subtitles'], languages['language'])     # As files; none burned in.
    chosen = sound_of(own, sound)
    if plays is not None:
        # Jellyfin re-encodes to the first picture codec on the device's list, at the file's own size, HDR mapped to SDR;
        # and a sound the device can't play to E-AC-3, at most 5.1.
        reasons = asked.get('TranscodeReasons', [''])[0].split(',')
        sound_encoded = bool(chosen) and (not keeps_sound(chosen) or any(r.startswith('Audio') for r in reasons))
        codec = asked.get('VideoCodec', ['h264'])[0].split(',')[0]
        encoded_as = None if copied else ' '.join((picture_size(picture.get('Width') or 0, picture.get('Height') or 0),
                                                   CODEC_NAMES.get(codec, 'H.264'), 'SDR'))
        reply['making'] = making_words(picture, encoded_as, rates['VideoBitrate'], chosen, sound_encoded,
                                       min((chosen or {}).get('Channels') or 6, 6))
    # How fast Jellyfin re-encodes, for `making`, from its sessions: only while it re-encodes the picture.
    watched = plays is not None and not copied

    def send():
        if watched:
            # Jellyfin reports an encoding's progress only on a session the device already has, and a device that
            # hasn't played anything since Jellyfin started has none: one is opened, as a Jellyfin app does at start.
            with contextlib.suppress(Exception):
                jellyfin('/Sessions/Capabilities?playableMediaTypes=Video&supportsMediaControl=false', {}, token=token,
                         device=device, method='POST', timeout=5)
            note_making(id=id, device=device[1], duration=float(reply['duration'] or 0),
                        rate=float(picture.get('RealFrameRate') or picture.get('AverageFrameRate') or 0))
        try:
            with urllib.request.urlopen(jellyfin_request(path, token=token, device=device), timeout=120) as response:
                head = b''     # The moov comes first, in Jellyfin's first few KB.
                while len(head) < 1 << 20 and (chunk := response.read((1 << 20) - len(head))):
                    head += chunk
                sys.stdout.buffer.write(for_apple(head, vision))
                while chunk := response.read(1 << 20):
                    sys.stdout.buffer.write(chunk)
            sys.stdout.buffer.flush()
        finally:     # Also when the Mac stopped reading, or was gone: Jellyfin would otherwise encode to the end.
            if watched:
                forget_making()
            with contextlib.suppress(Exception):
                jellyfin(f"/Videos/ActiveEncodings?deviceId={urllib.parse.quote(device[1])}"
                         f"&playSessionId={urllib.parse.quote(info['PlaySessionId'])}", token=token, device=device, method='DELETE')
    return Stream(reply, send)


def remake(what, user, device, token, item, own, picture, sound, height, made, languages):
    """A smaller copy, made here, as `smaller` has it (`made`): Jellyfin re-encodes HDR only to SDR. Jellyfin's ffmpeg reads
    the original as Jellyfin sends it (a LaunchAgent's processes stall reading the drive), re-encodes it in the Mac's
    hardware to HEVC at this height, HDR10 or HLG kept, and writes one MP4 file to standard output. One at a time."""
    wide, high, bitrate, size = made
    lock = (STATE / 'remake.lock').open('a')
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        lock.close()
        raise Refused(f'{server_name()} is making another smaller copy. Try again when it’s done.') from None
    deep = picture.get('BitDepth', 8) > 8 or KEPT_RANGES[picture.get('VideoRangeType', 'SDR')] != 'SDR'
    colours = [option for name, key in (('-color_primaries', 'ColorPrimaries'), ('-color_trc', 'ColorTransfer'),
                                         ('-colorspace', 'ColorSpace'))
               if re.fullmatch('[a-z0-9-]{2,20}', str(picture.get(key) or '')) for option in (name, picture[key])]
    command = [FFMPEG, '-hide_banner', '-loglevel', 'error', '-hwaccel', 'videotoolbox', '-hwaccel_output_format', 'videotoolbox_vld',
               '-i', 'pipe:0', '-map', f"0:{file_track(own, picture['Index'])}", '-map', f"0:{file_track(own, sound['Index'])}",
               '-vf', f"scale_vt=w={wide}:h={high}:format={'p010le' if deep else 'nv12'}",
               '-c:v', 'hevc_videotoolbox', '-profile:v', 'main10' if deep else 'main', '-b:v', str(bitrate), '-tag:v', 'hvc1',
               '-allow_sw', '0', *colours,
               *(['-c:a', 'copy'] if keeps_sound(sound) else ['-c:a', 'eac3', '-b:a', '640k', '-ac', '6']),
               '-map_chapters', '-1', '-nostats', '-progress', 'pipe:2', '-stats_period', '2',
               '-f', 'mp4', '-movflags', 'frag_keyframe+empty_moov+delay_moov', 'pipe:1']
    reply = {**details(what, user, device, token, item, own), **viewing(item), 'size': size, **languages}
    reply['subtitles'] = kept_subtitles(item['Id'], own, reply['subtitles'], languages['language'])     # As files; none burned in.
    reply['making'] = making_words(picture, f"{height}p HEVC {KEPT_RANGES[picture.get('VideoRangeType', 'SDR')]}", bitrate,
                                   sound, not keeps_sound(sound), 6)

    def send():
        noted = {'id': item['Id'], 'duration': float(reply['duration'] or 0)}
        note_making(**noted, updated=time.time())
        ffmpeg = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=sys.stdout, stderr=subprocess.PIPE)
        threading.Thread(target=follow_ffmpeg, args=(ffmpeg, noted), daemon=True).start()
        try:
            read = 0
            with urllib.request.urlopen(jellyfin_request(f"/Videos/{item['Id']}/stream?static=true&mediaSourceId={own['Id']}",
                                                         token=token, device=device), timeout=120) as original:
                while chunk := original.read(1 << 20):
                    ffmpeg.stdin.write(chunk)
                    read += len(chunk)
            ffmpeg.stdin.close()
            # A copy that ends early still makes a good file, only shorter: the app must not keep it.
            if ffmpeg.wait() != 0 or read < own['Size']:
                raise OSError('The copy was cut short.')
        finally:     # Also when the app stopped reading, or was gone.
            if ffmpeg.poll() is None:
                ffmpeg.kill()
                ffmpeg.wait()
            forget_making()
            lock.close()
    return Stream(reply, send)


def place(what, id, device, position, at):
    """Where the owner got to in a copy kept on a Mac, watched at `at` (seconds since 1970); none only reads where Jellyfin has
    them. It is kept only if the title was neither played nor marked since, so a later viewing elsewhere wins. Jellyfin
    decides what counts as watched, as when a stream stops."""
    matching('episode', id)     # A kept movie goes by Jellyfin's ID.
    key = jellyfin_key()
    user = jellyfin_user(key)
    device, token = signed_in(key, user, device)
    try:
        item = jellyfin(f'/Items/{id}?userId={user}', token=token, device=device)
    except urllib.error.HTTPError as error:
        if error.code in (400, 404):
            raise Refused('That is no longer in Jellyfin.') from None
        raise
    if item.get('Type') not in PLAYED_AS[what]:
        raise Refused('That is no longer in Jellyfin.')
    last = max(epoch((item.get('UserData') or {}).get('LastPlayedDate')) or 0, times(MARKED).get(id, 0))
    if position is not None and last < at:
        jellyfin('/Sessions/Playing/Stopped', {'ItemId': id, 'MediaSourceId': id, 'PositionTicks': int(position * TICKS),
                                                'PlayMethod': 'DirectPlay'}, token=token, device=device)
        # Jellyfin dates a viewing by its start, which it wasn't told of. Without a date, a copy watched on a device
        # wouldn't bring its title to the front of Continue Watching, or back on it.
        with contextlib.suppress(urllib.error.HTTPError):
            seen = datetime.datetime.fromtimestamp(min(at, time.time()), datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
            jellyfin(f'/UserItems/{id}/UserData?userId={user}', {'LastPlayedDate': seen}, token=token, device=device)
        item = jellyfin(f'/Items/{id}?userId={user}', token=token, device=device)
    return viewing(item)


def book_place(id, position, at, forward=False):
    """Where the owner got to in a book kept on a phone or a Mac, listened to at `at` (seconds since 1970); none only reads
    where Audiobookshelf has them. It is kept only if Audiobookshelf's place is older, so a later listen elsewhere
    wins, as `place` does with Jellyfin. With `forward` (Keep Audiobooks in Step), only if it is also ahead of
    Audiobookshelf's place, and never in a book the person finished."""
    with audiobookshelf() as call:
        def progress():
            try:
                return json.loads(call(f'/api/me/progress/{id}'))
            except urllib.error.HTTPError as error:
                if error.code != 404:
                    raise
                return {}

        found = progress()
        if (position is not None and float(found.get('lastUpdate') or 0) / 1000 < at     # Milliseconds.
                and not (forward and (found.get('isFinished') or position <= float(found.get('currentTime') or 0)))):
            try:
                # Only the expanded item has the duration.
                duration = float((json.loads(call(f'/api/items/{id}?expanded=1')).get('media') or {}).get('duration') or 0)
            except urllib.error.HTTPError as error:
                if error.code == 404:
                    # Nobody to tell, so the device stops asking. A refusal would read as an older helper's.
                    return {'position': 0, 'played': False}
                raise
            call(f'/api/me/progress/{id}', {'currentTime': position, 'duration': duration,
                                            'progress': min(position / duration, 1) if duration else 0,
                                            'isFinished': bool(duration) and position >= duration - 5}, method='PATCH')
            found = progress()
            LIBRARY_CACHE.unlink(missing_ok=True)     # So the library shows the new place.
    return {'position': round(float(found.get('currentTime') or 0), 1), 'played': bool(found.get('isFinished'))}


# Text subtitles made from picture-based ones (a DVD's VobSub, a Blu-ray's PGS) with macOS's own text recognition, so a
# download keeps them as text and a stream needn't burn them into the picture. A worker (helper.py --text-subtitles ID)
# reads each track as Jellyfin keeps it extracted, decodes every picture with its own start and end, reads it with Vision
# and keeps the text here as SRT. It then gives Jellyfin the file, which writes it beside the movie and lists it as a
# text track for every app; until then `subtitles` serves it from here. Only English and the audio's language: a track
# takes a minute or two. Jellyfin numbers every track again once it has an external file, and lists those first, so the
# worker waits until nobody plays the title, whose player sends back the numbers it was given; and a download lists its
# subtitles under numbers of their own (`track_number`), as the phone fetches them later, sometimes hours later.
TEXT_SUBTITLES = STATE / 'text-subtitles'     # <item>/<number>.srt, and <number>.pending until the worker is done with it.
FFPROBE = str(Path(FFMPEG or '/Applications/Jellyfin.app/Contents/MacOS/ffmpeg').with_name('ffprobe'))
PICTURE_FORMATS = {'dvdsub': 'mks', 'dvd_subtitle': 'mks', 'pgssub': 'sup', 'hdmv_pgs_subtitle': 'sup'}     # As Jellyfin keeps them.
EMBEDDED_TRACK, EXTERNAL_TRACK = 1000, 2000     # The first of a download's numbers for tracks in the file, and for external files.
PLAYING_WAIT, PLAYING_CHECK = 6 * 3600, 60     # Seconds the worker waits at most for a title to stop playing, and checks every.
OCR_PROGRAM = r'''
// Media Manager's text recognition. Pictures of subtitles on standard input, each "WIDTH HEIGHT SCALE\n" and then
// WIDTH*HEIGHT bytes of grey, dark text on white, read at that scale; one JSON line out for each, its lines of text from the top. The
// argument is the language ("en-US"), or "" for Vision to tell. "--languages" lists those Vision reads instead, as
// {"eng": "en-US"}; "--language" gives the likely languages of the text on standard input, as {"en": 0.98}.
import Foundation
import NaturalLanguage
import Vision

let argument = CommandLine.arguments.dropFirst().first ?? ""
if argument == "--languages" {
    var codes: [String: String] = [:]
    for tag in (try? VNRecognizeTextRequest().supportedRecognitionLanguages()) ?? [] {
        if let code = Locale.Language(identifier: tag).languageCode?.identifier(.alpha3), codes[code] == nil { codes[code] = tag }
    }
    print(String(decoding: try! JSONSerialization.data(withJSONObject: codes), as: UTF8.self))
    exit(0)
}
if argument == "--language" {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self))
    let likely = recognizer.languageHypotheses(withMaximum: 3).map { ($0.key.rawValue, $0.value) }
    print(String(decoding: try! JSONSerialization.data(withJSONObject: Dictionary(uniqueKeysWithValues: likely)), as: UTF8.self))
    exit(0)
}
var buffer = Data()
func more() -> Bool {
    guard let data = try? FileHandle.standardInput.read(upToCount: 1 << 20), !data.isEmpty else { return false }
    buffer.append(data)
    return true
}
func picture() -> (Int, Int, Double, Data)? {
    var end = buffer.firstIndex(of: 10)
    while end == nil {
        guard more() else { return nil }
        end = buffer.firstIndex(of: 10)
    }
    let numbers = String(decoding: buffer[buffer.startIndex..<end!], as: UTF8.self).split(separator: " ").compactMap { Double($0) }
    buffer = buffer.subdata(in: end! + 1..<buffer.endIndex)
    guard numbers.count == 3, numbers[0] >= 1, numbers[1] >= 1, numbers[2] > 0 else { return nil }
    let (wide, high) = (Int(numbers[0]), Int(numbers[1]))
    while buffer.count < wide * high { guard more() else { return nil } }
    defer { buffer = buffer.subdata(in: buffer.startIndex + wide * high..<buffer.endIndex) }
    return (wide, high, numbers[2], buffer.subdata(in: buffer.startIndex..<buffer.startIndex + wide * high))
}
func read(_ wide: Int, _ high: Int, _ scale: Double, _ grey: Data) -> [String] {
    let grays = CGColorSpaceCreateDeviceGray()
    guard let provider = CGDataProvider(data: grey as CFData),
          var image = CGImage(width: wide, height: high, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: wide, space: grays,
                              bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { return [] }
    // Smoothed to the size asked, Vision tells I from l and sees apostrophes better than in a large hard-edged picture.
    if scale != 1, let small = CGContext(data: nil, width: max(1, Int((Double(wide) * scale).rounded())),
                                         height: max(1, Int((Double(high) * scale).rounded())), bitsPerComponent: 8,
                                         bytesPerRow: 0, space: grays, bitmapInfo: 0) {
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
        image = small.makeImage() ?? image
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    if argument.isEmpty { request.automaticallyDetectsLanguage = true } else { request.recognitionLanguages = [argument] }
    try? VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }.compactMap { $0.topCandidates(1).first?.string }
}
while true {
    var batch: [(Int, Int, Double, Data)] = []
    while batch.count < 32, let next = picture() { batch.append(next) }
    if batch.isEmpty { break }
    var lines = [[String]](repeating: [], count: batch.count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: batch.count) { i in
        let found = read(batch[i].0, batch[i].1, batch[i].2, batch[i].3)
        lock.lock()
        lines[i] = found
        lock.unlock()
    }
    for found in lines { print(String(decoding: try! JSONSerialization.data(withJSONObject: found), as: UTF8.self)) }
    fflush(stdout)
}
'''
SOUND_CUE = re.compile(r'^-?\s*(?:[\[(][^\])]{2,}[\])]|[A-Z][A-Z .\'-]+:)')     # (DOOR CLOSES), [laughs], MAN:
DARK = bytes(0 if v <= 60 else 1 for v in range(256))
INVERT = bytes(255 - v for v in range(256))
QUOTES = str.maketrans({'‘': "'", '’': "'", '“': '"', '”': '"', '—': '--'})
ENGLISH_FIXES = [     # What Vision misreads in plain sans-serif subtitles, where I and l are the same stroke.
    (re.compile(r"(?<=[A-Za-z])'I[lI]\b"), "'ll"),
    (re.compile(r"\b(They|We|You|He|She|It|That|There) Il\b"), r"\1'll"),
    (re.compile(r"\bIl\b"), "I'll"),
    (re.compile(r"\bIll(?= [a-z])"), "I'll"),
    (re.compile(r"\bl(?='(?:m|ll|ve|d)\b)"), 'I'),
    (re.compile(r"(?<![\w'-])l(?![\w'-])"), 'I'),
    (re.compile(r"\blt(?='s\b|\b)"), 'It'),
    (re.compile(r"(?<!\S)[|¡](?=[a-z]|\s|$)"), 'I'),
]
THIN = str.maketrans('', '', "I' ")


def ocr_program(build=True):
    """Vision's reader, made once with Xcode's Swift compiler: its path, or None if it can't be made. Only the worker
    and the install make it (`build`), as it takes a minute: never a call the apps wait for."""
    program = TEXT_SUBTITLES / f"ocr-{hashlib.sha256(OCR_PROGRAM.encode()).hexdigest()[:12]}"
    if program.exists() or not build:
        return program if program.exists() else None
    try:
        TEXT_SUBTITLES.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=TEXT_SUBTITLES) as folder:
            (Path(folder) / 'ocr.swift').write_text(OCR_PROGRAM)
            subprocess.run(['/usr/bin/xcrun', 'swiftc', '-O', 'ocr.swift', '-o', 'ocr'], cwd=folder, capture_output=True,
                           timeout=300, check=True)
            os.replace(Path(folder) / 'ocr', program)
    except (OSError, subprocess.SubprocessError):
        return None
    for old in TEXT_SUBTITLES.glob('ocr-*'):
        if not old.name.startswith(program.name):
            old.unlink(missing_ok=True)
    return program


def vision_languages(build=True):
    """The languages Vision reads, by Jellyfin's code: {"eng": "en-US"}. Before the reader is made, English, which it
    always reads; none when it can't be made."""
    program = ocr_program(build)
    if not program:
        return {} if build else {'eng': 'en-US'}
    kept = program.with_name(program.name + '.json')
    try:
        return json.loads(kept.read_text())
    except (OSError, ValueError):
        pass
    try:
        found = json.loads(subprocess.run([str(program), '--languages'], capture_output=True, timeout=60, check=True).stdout)
        kept.write_text(json.dumps(found))
        return found
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}


def picture_only(own, wanted):
    """The picture-based subtitles in these languages ("eng") with no text subtitles in the same language, that Vision
    reads. In a title with no English subtitles at all, those with no language too: they may be (`english_pictures`)."""
    subtitles = streams(own, 'Subtitle')
    wanted = wanted - {language_of(s).lower() for s in subtitles if s.get('IsTextSubtitleStream')}
    if 'eng' in wanted and not any(language_of(s).lower() == 'eng' for s in subtitles):
        wanted = wanted | {''}
    readable = vision_languages(build=False)
    return [s for s in subtitles if not s.get('IsTextSubtitleStream') and (s.get('Codec') or '').lower() in PICTURE_FORMATS
            and language_of(s).lower() in wanted and (language_of(s).lower() or 'eng') in readable
            and 'commentary' not in (s.get('Title') or '').lower()]


def subtitle_kind(stream):
    """Whether subtitles are forced, and whether they are for the deaf and hard of hearing, by Jellyfin's flags or the
    track's own name ("English SDH", "Dubbed-Forced")."""
    words = (stream.get('Title') or '').lower()
    return (bool(stream.get('IsForced')) or 'forced' in words,
            bool(stream.get('IsHearingImpaired')) or 'sdh' in words or 'hearing' in words)


def kept_subtitles(id, own, listed, language):
    """A download's subtitles, kept as files, under numbers of their own (`track_number`): its text ones, and the
    picture-based ones in English or the download's audio language that have no text version, read into text while
    the download comes (`start_text_subtitles`). One with no language is listed as English, and kept only if it is."""
    readable = {s['Index']: s for s in picture_only(own, {'eng', language.lower()})}
    start_text_subtitles(id, own, readable.values())
    seen, kept = {}, []
    for s in listed:
        if s['burnIn'] and s['index'] not in readable:
            continue
        if s['burnIn']:     # Named by language and kind, as "English (SDH)"; two plain in a language are told apart.
            stream = readable[s['index']]
            forced, deaf = subtitle_kind(stream)
            name = (stream.get('LocalizedLanguage') if s['language'] else None) or 'English'
            name += ' Forced' if forced else ' (SDH)' if deaf else ''
            seen[name] = seen.get(name, 0) + 1
            s = {**s, 'burnIn': False, 'language': s['language'] or 'eng', 'forced': forced,
                 'title': name if seen[name] == 1 else f'{name} {seen[name]}'}
        kept.append({**s, 'index': track_number(id, own, s['index'])})
    return kept


def track_number(id, own, index):
    """The number a download lists a subtitle track under, which always means that track (`numbered_track`): one in
    the file by its place among the file's own tracks, an external file by its name, numbered the first time it is."""
    every = own.get('MediaStreams') or []
    stream = next((s for s in every if s.get('Index') == index), None)
    if stream is None:
        return index
    if not stream.get('IsExternal'):
        return EMBEDDED_TRACK + file_track(own, index)
    names, name = external_names(id), Path(stream.get('Path') or '').name
    if name not in names:
        names.append(name)
        (TEXT_SUBTITLES / id).mkdir(parents=True, exist_ok=True)
        save_atomically(TEXT_SUBTITLES / id / 'external.json', json.dumps(names))
    return EXTERNAL_TRACK + names.index(name)


def external_names(id):
    try:
        names = json.loads((TEXT_SUBTITLES / id / 'external.json').read_text())
        return names if isinstance(names, list) else []
    except (OSError, ValueError):
        return []


def numbered_track(id, own, number):
    """The subtitle track a download's number means now (`track_number`), or None if it is gone."""
    every = own.get('MediaStreams') or []
    if number >= EXTERNAL_TRACK:
        names = external_names(id)
        name = names[number - EXTERNAL_TRACK] if number - EXTERNAL_TRACK < len(names) else None
        found = next((s for s in every if s.get('IsExternal') and Path(s.get('Path') or '').name == name), None)
    else:
        embedded = sorted((s for s in every if not s.get('IsExternal')), key=lambda s: s['Index'])
        found = embedded[number - EMBEDDED_TRACK] if 0 <= number - EMBEDDED_TRACK < len(embedded) else None
    return found if found and found.get('Type') == 'Subtitle' else None


def start_text_subtitles(id, own, subtitles):
    """Starts the worker on these picture-based subtitles, unless their text is made or being made."""
    folder = TEXT_SUBTITLES / id
    wanted = [n for n in (track_number(id, own, s['Index']) for s in subtitles)
              if not any((folder / f'{n}.{end}').exists() for end in ('srt', 'failed'))]
    if not wanted:
        return
    with contextlib.suppress(OSError):
        folder.mkdir(parents=True, exist_ok=True)
        for number in wanted:
            (folder / f'{number}.pending').touch()
        subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--text-subtitles', id], stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def worker_running(folder):
    try:
        with (folder / 'worker.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return False
    except BlockingIOError:
        return True
    except OSError:
        return False


def made_subtitles(id, number):
    """The text made from these picture-based subtitles, as WebVTT, waiting for the worker if it is on them; None when
    there is none."""
    folder = TEXT_SUBTITLES / id
    made, pending = folder / f'{number}.srt', folder / f'{number}.pending'
    deadline = time.time() + 590     # The apps wait 600 seconds.
    while not made.exists() and time.time() < deadline:
        try:
            # A worker gone without finishing (or never started) leaves its marker: a few seconds' grace, then no wait.
            if time.time() - pending.stat().st_mtime > 15 and not worker_running(folder):
                break
        except OSError:
            break
        time.sleep(1)
    try:
        return as_vtt(made.read_text())
    except OSError:
        return None


def title_source(id, key):
    """A title's own version, with its tracks as Jellyfin numbers them now."""
    found = jellyfin(f'/Items?ids={id}&fields=MediaSources', token=key).get('Items') or [{}]
    return next((s for s in found[0].get('MediaSources') or [] if s.get('Id') == id), {})


def playing(id, key):
    """Whether any device plays this title now, paused included, as Jellyfin's sessions say."""
    return any((s.get('NowPlayingItem') or {}).get('Id') == id for s in jellyfin('/Sessions', token=key) or [])


def text_subtitles_worker(id):
    """Makes the text of every picture-based track waiting here for this title (`start_text_subtitles`), one at a time
    and in order, then gives Jellyfin the tracks in a language it has no text subtitles in, once nobody plays it."""
    folder = TEXT_SUBTITLES / id
    folder.mkdir(parents=True, exist_ok=True)
    lock = (folder / 'worker.lock').open('a')
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return     # Another worker is on it, and takes this one's tracks too.
    key = jellyfin_key()
    own = title_source(id, key)
    languages, done = vision_languages(), set()
    texts = {language_of(s).lower() for s in streams(own, 'Subtitle') if s.get('IsTextSubtitleStream')}
    while waiting := sorted(int(p.stem) for p in folder.glob('*.pending') if p.stem.isdigit() and int(p.stem) not in done):
        number = waiting[0]
        done.add(number)
        stream = numbered_track(id, own, number) or {}
        language = language_of(stream).lower()
        try:
            tag = languages.get(language or 'eng')
            if tag and not stream.get('IsTextSubtitleStream') and (stream.get('Codec') or '').lower() in PICTURE_FORMATS:
                cues = picture_cues(id, stream, key)
                if language or english_pictures(cues):
                    made = read_pictures(cues, tag, (language or 'eng') == 'eng')
                    if made:
                        save_atomically(folder / f'{number}.srt', as_srt(made))
            if not (folder / f'{number}.srt').exists():     # Not tried again on every play.
                (folder / f'{number}.failed').touch()
        except Exception:     # This track stays as pictures; the next one may read.
            pass
        finally:
            (folder / f'{number}.pending').unlink(missing_ok=True)
    waited = 0
    while waited < PLAYING_WAIT and playing(id, key):
        time.sleep(PLAYING_CHECK)
        waited += PLAYING_CHECK
    # Looked at again just before: text that came meanwhile (Bazarr's, say) wins, and the menu doesn't list two.
    own = title_source(id, key)
    texts |= {language_of(s).lower() for s in streams(own, 'Subtitle') if s.get('IsTextSubtitleStream')}
    give_to_jellyfin(id, own, texts, key)


def english_pictures(cues):
    """Whether a track with no language is English: its first 40 pictures read with Vision telling the language, and
    that text's language as macOS's NaturalLanguage judges it."""
    program, sample = ocr_program(), read_pictures(cues[:40], '', False)
    if not program or not sample:
        return False
    try:
        likely = json.loads(subprocess.run([str(program), '--language'], input='\n'.join(c['text'] for c in sample).encode(),
                                           capture_output=True, timeout=60, check=True).stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return False
    return isinstance(likely, dict) and likely.get('en', 0) >= 0.9


def save_atomically(path, text):
    with tempfile.NamedTemporaryFile('w', dir=path.parent, delete=False, suffix='.part') as part:
        part.write(text)
    os.replace(part.name, path)


def picture_cues(id, stream, key):
    """Every picture of a track as Jellyfin keeps it extracted (`track_cues`)."""
    form = PICTURE_FORMATS[stream['Codec'].lower()]
    with tempfile.NamedTemporaryFile(suffix='.' + form) as track:
        # Jellyfin reads a track out of the whole file the first time, and keeps it.
        with urllib.request.urlopen(jellyfin_request(f"/Videos/{id}/{id}/Subtitles/{stream['Index']}/0/Stream.{form}",
                                                     token=key), timeout=600) as response:
            shutil.copyfileobj(response, track, 1 << 20)
        track.flush()
        return track_cues(track.name, form)


def track_cues(path, form):
    """Every picture of a track, a Blu-ray's .sup or a DVD's in Matroska (.mks): its start and end in seconds, its
    brightness times opacity as bytes, and the height of the picture it is drawn on (the video's, as a rule)."""
    if form == 'sup':
        return pgs_cues(Path(path).read_bytes())
    found = json.loads(subprocess.run([FFPROBE, '-v', 'error', '-show_streams', '-show_packets', '-show_data', '-of', 'json', path],
                                      capture_output=True, timeout=300, check=True).stdout)
    header = unhex((found.get('streams') or [{}])[0].get('extradata'))
    size = re.search(rb'size: *(\d+) *x *(\d+)', header)
    canvas = int(size[2]) if size else 480
    palette = spu_palette(header)
    cues = []
    for packet in found.get('packets') or []:
        if packet.get('pts_time') is not None:
            cue = spu_cue(float(packet['pts_time']), float(packet.get('duration_time') or 0), unhex(packet.get('data')), palette)
            if cue:
                cues.append({**cue, 'canvas': canvas})
    return cues


def unhex(dump):
    """ffprobe's hex dump ("00000000: 7369 7a65 ...  size") as bytes."""
    return bytes.fromhex(''.join(line[10:49].replace(' ', '') for line in (dump or '').splitlines()))


def spu_palette(header):
    """The brightness of the 16 colours in a VobSub header's "palette:" line."""
    for line in header.decode('latin-1').splitlines():
        if line.startswith('palette:'):
            colours = [int(c.strip(), 16) for c in line[8:].split(',') if re.fullmatch(r'[0-9a-fA-F]{6}', c.strip())][:16]
            return [(299 * (c >> 16) + 587 * (c >> 8 & 255) + 114 * (c & 255)) // 1000 for c in colours] + [0] * (16 - len(colours))
    return [0, 255, 0, 0] + [0] * 12


def spu_cue(start, duration, data, palette):
    """One DVD subtitle picture (an SPU): when its control sequences show and hide it, and its picture, or None."""
    if len(data) < 4:
        return None
    colours, alphas, area, fields, shown, hidden, forced = [0, 1, 2, 3], [0, 15, 15, 15], None, None, None, None, False
    at, seen = struct.unpack_from('>H', data, 2)[0], set()
    while at + 4 <= len(data) and at not in seen:
        seen.add(at)
        delay, following = struct.unpack_from('>HH', data, at)
        when, i = delay * 1024 / 90000, at + 4
        while i < len(data):
            command, i = data[i], i + 1
            if command in (0x00, 0x01):     # Start showing it (0x00: forced, shown even with subtitles off).
                forced = forced or command == 0x00
                shown = when if shown is None else shown
            elif command == 0x02:
                hidden = when
            elif command in (0x03, 0x04) and i + 2 <= len(data):     # The four pixel values' colours, or opacities.
                values = [data[i + 1] & 15, data[i + 1] >> 4, data[i] & 15, data[i] >> 4]
                colours, alphas = (values, alphas) if command == 0x03 else (colours, values)
                i += 2
            elif command == 0x05 and i + 6 <= len(data):
                b = data[i:i + 6]
                area = (b[0] << 4 | b[1] >> 4, (b[1] & 15) << 8 | b[2], b[3] << 4 | b[4] >> 4, (b[4] & 15) << 8 | b[5])
                i += 6
            elif command == 0x06 and i + 4 <= len(data):     # Where the top and bottom fields' lines start.
                fields = struct.unpack_from('>HH', data, i)
                i += 4
            elif command == 0x07 and i + 2 <= len(data):
                i += struct.unpack_from('>H', data, i)[0]
            else:     # 0xFF ends the sequence.
                break
        if following == at:
            break
        at = following
    if area is None or fields is None or shown is None:
        return None
    wide, high = area[1] - area[0] + 1, area[3] - area[2] + 1
    if not (0 < wide <= 4096 and 0 < high <= 4096):
        return None
    levels = [palette[colours[v]] * alphas[v] // 15 for v in range(4)]
    picture = bytearray(wide * high)
    for field, offset in enumerate(fields):     # Run lengths in 4-, 8-, 12- or 16-bit codes; each line starts on a byte.
        nibble = offset * 2
        for y in range(field, high, 2):
            x = 0
            while x < wide and nibble < 2 * len(data):
                code = 0
                for least in (4, 0x10, 0x40, 0x100):
                    if nibble >= 2 * len(data):
                        break
                    code = code << 4 | (data[nibble // 2] >> (0 if nibble % 2 else 4) & 15)
                    nibble += 1
                    if code >= least:
                        break
                run = min(code >> 2 or wide - x, wide - x)
                if levels[code & 3]:
                    picture[y * wide + x:y * wide + x + run] = bytes([levels[code & 3]]) * run
                x += run
            nibble += nibble % 2
    end = hidden if hidden is not None else duration or None
    return {'start': start + shown, 'end': start + end if end else None, 'width': wide, 'height': high,
            'grey': bytes(picture), 'forced': forced}


def pgs_cues(data):
    """A Blu-ray subtitle track (PGS, as a .sup file): each composition shown, from its display set's time to the next."""
    cues, palettes, objects, shown, pending = [], {}, {}, None, None
    i = 0
    while i + 13 <= len(data) and data[i:i + 2] == b'PG':
        start, kind, size = struct.unpack_from('>I', data, i + 2)[0] / 90000, data[i + 10], struct.unpack_from('>H', data, i + 11)[0]
        body = data[i + 13:i + 13 + size]
        i += 13 + size
        if kind == 0x16 and len(body) >= 11:     # A composition: what is on screen from now.
            if body[7] & 0x80:     # A new epoch: objects and palettes start again.
                objects, palettes = {}, {}
            placed, j = [], 11
            for _ in range(body[10]):
                if j + 8 > len(body):
                    break
                object_id, flags, x, y = struct.unpack_from('>H', body, j)[0], body[j + 3], *struct.unpack_from('>HH', body, j + 4)
                placed.append((object_id, x, y, bool(flags & 0x40)))
                j += 16 if flags & 0x80 else 8     # A cropped object has four more numbers.
            pending = {'start': start, 'size': struct.unpack_from('>HH', body, 0), 'palette': body[9], 'placed': placed}
        elif kind == 0x14 and len(body) >= 2:     # A palette: Y, Cr, Cb and opacity by entry.
            levels = palettes.setdefault(body[0], [0] * 256)
            for j in range(2, len(body) - 4, 5):
                levels[body[j]] = max(0, min(255, (body[j + 1] - 16) * 255 // 219)) * body[j + 4] // 255
        elif kind == 0x15 and len(body) >= 4:     # An object, in one or more parts.
            object_id = struct.unpack_from('>H', body, 0)[0]
            if body[3] & 0x80 and len(body) >= 11:
                objects[object_id] = (*struct.unpack_from('>HH', body, 7), bytearray(body[11:]))
            elif object_id in objects:
                objects[object_id][2].extend(body[4:])
        elif kind == 0x80 and pending:     # The display set ends: the composition before ends with it.
            if shown and pending['start'] > shown['start']:
                cues.append({**shown, 'end': pending['start']})
            shown, (wide, high) = None, pending['size']
            pictures = [(objects[o], x, y, forced) for o, x, y, forced in pending['placed'] if o in objects]
            if pictures and 0 < wide <= 4096 and 0 < high <= 4096:
                levels, canvas = palettes.get(pending['palette'], [0] * 256), bytearray(wide * high)
                for (w, h, rle), x, y, _ in pictures:
                    picture, take = pgs_picture(rle, w, h, levels), max(0, min(w, wide - x))
                    for row in range(max(0, min(h, high - y))):
                        canvas[(y + row) * wide + x:(y + row) * wide + x + take] = picture[row * w:row * w + take]
                shown = {'start': pending['start'], 'width': wide, 'height': high, 'grey': bytes(canvas),
                         'forced': all(p[3] for p in pictures), 'canvas': high}
            pending = None
    return cues


def pgs_picture(rle, wide, high, levels):
    """A PGS object's run-length bytes as brightness times opacity."""
    picture, x, y, i = bytearray(wide * high), 0, 0, 0
    while i < len(rle) and y < high:
        value, i = rle[i], i + 1
        run = 1
        if not value:
            if i >= len(rle):
                break
            flag, i = rle[i], i + 1
            if not flag:     # The end of a line.
                x, y = 0, y + 1
                continue
            run = flag & 0x3F
            if flag & 0x40:
                run, i = run << 8 | rle[i], i + 1
            if flag & 0x80:
                value, i = rle[i], i + 1
        take = max(0, min(run, wide - x))
        if levels[value] and take:
            picture[y * wide + x:y * wide + x + take] = bytes([levels[value]]) * take
        x += run
    return picture


def cropped(cue, margin=24):
    """A cue's picture cut to its text, dark on white with a margin, as Vision reads best; None for an empty one."""
    wide, high, grey = cue['width'], cue['height'], cue['grey']
    marks, top, bottom, left, right = grey.translate(DARK), None, None, wide, -1
    for y in range(high):
        row = marks[y * wide:(y + 1) * wide]
        first = row.find(1)
        if first >= 0:
            top, bottom = y if top is None else top, y
            left, right = min(left, first), max(right, row.rfind(1))
    if top is None:
        return None
    out_wide, out_high = right - left + 1 + 2 * margin, bottom - top + 1 + 2 * margin
    out = bytearray(b'\xff' * (out_wide * out_high))
    for y in range(top, bottom + 1):
        at = (y - top + margin) * out_wide + margin
        out[at:at + right - left + 1] = grey[y * wide + left:y * wide + right + 1].translate(INVERT)
    return out_wide, out_high, bytes(out)


def read_pictures(cues, tag, english):
    """The cues with their text, read by Vision in this language ("en-US") and tidied; empty ones left out."""
    program = ocr_program()
    pictures = [(cue, cropped(cue)) for cue in cues]
    pictures = [(cue, picture) for cue, picture in pictures if picture]
    if not program or not pictures:
        return []
    reader = subprocess.Popen([str(program), tag], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)

    def feed():     # Each picture twice, its text about 40 and 27 pixels high on a 1080-line picture.
        with contextlib.suppress(OSError):
            for cue, (wide, high, grey) in pictures:
                for lines in (810, 540):
                    reader.stdin.write(b'%d %d %.4f\n' % (wide, high, lines / (cue.get('canvas') or 480)) + grey)
            reader.stdin.close()
    threading.Thread(target=feed, daemon=True).start()
    read = ['\n'.join(json.loads(line)) for line in reader.stdout]
    reader.wait()
    if len(read) != 2 * len(pictures):
        return []
    texts = [tidy(merged(larger, smaller), english) for larger, smaller in zip(read[::2], read[1::2])]
    # Dialogue dashes as most of the track has them: "-Run!" or "- Run!".
    spaced = sum(len(re.findall(r'(?m)^- ', t)) for t in texts) > sum(len(re.findall(r'(?m)^-(?=\S)', t)) for t in texts)
    texts = [re.sub(r'(?m)^-\s*(?=\S)', '- ' if spaced else '-', t) for t in texts]
    made = []
    for (cue, _), text in zip(pictures, texts):
        if text:
            end = cue['end'] if cue.get('end') and cue['end'] > cue['start'] else cue['start'] + 4
            made.append({'start': cue['start'], 'end': end, 'text': text, 'forced': cue['forced']})
    for one, following in zip(made, made[1:]):     # A picture with no end lasts until the next.
        one['end'] = min(one['end'], following['start']) if one['end'] > following['start'] > one['start'] else one['end']
    return made


def merged(read, other):
    """The first read, with what the other has that it lost. Vision drops a thin capital I or an apostrophe now and then
    and seldom adds one, so where the two reads differ only by those, the one with more of them is kept."""
    a, b = re.split(r'( |\n)', read), re.split(r'( |\n)', other)
    kept = []
    for _, i, j, k, m in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes():
        mine, theirs = ''.join(a[i:j]), ''.join(b[k:m])
        thin = lambda text: text.count('I') + text.count("'") + text.count(' ') / 2
        kept.append(theirs if mine.translate(THIN) == theirs.translate(THIN) and thin(theirs) > thin(mine) else mine)
    return re.sub(r' +', ' ', ''.join(kept)).strip()


def tidy(text, english):
    text = '\n'.join(line.strip() for line in text.translate(QUOTES).splitlines() if line.strip())
    if english:
        for wrong, right in ENGLISH_FIXES:
            text = wrong.sub(right, text)
    return text


def as_srt(cues):
    def clock(seconds):
        ms = round(seconds * 1000)
        return f'{ms // 3_600_000:02}:{ms // 60_000 % 60:02}:{ms // 1000 % 60:02},{ms % 1000:03}'
    return ''.join(f"{n}\n{clock(c['start'])} --> {clock(c['end'])}\n{c['text']}\n\n" for n, c in enumerate(cues, 1))


def as_vtt(srt):
    cues = re.findall(r'(?ms)^\d+\n(\d\d:\d\d:\d\d),(\d{3}) --> (\d\d:\d\d:\d\d),(\d{3})\n(.*?)(?:\n\n|\Z)', srt)
    return 'WEBVTT\n\n' + ''.join(f'{a}.{b} --> {c}.{d}\n{text.strip()}\n\n' for a, b, c, d, text in cues)


def give_to_jellyfin(id, own, texts, key):
    """Gives Jellyfin the text made here in languages it has no text subtitles in, once each:
    it writes the file beside the movie and lists it as a text track. Full dialogue first, then subtitles for the deaf
    and hard of hearing (sound cues and speakers' names), then forced ones."""
    folder, tracks = TEXT_SUBTITLES / id, []
    for made in folder.glob('*.srt'):
        stream, given = made.stem.isdigit() and numbered_track(id, own, int(made.stem)), made.with_suffix('.given')
        language = stream and (language_of(stream).lower() or 'eng')     # One with no language is read only if English.
        if stream and not given.exists() and language not in texts:
            text = made.read_text()
            lines = re.findall(r'(?ms)^\d\d:\d\d:\d\d,\d{3} --> .*?\n(.*?)(?:\n\n|\Z)', text)
            forced, deaf = subtitle_kind(stream)
            deaf = not forced and (deaf or sum(bool(SOUND_CUE.search(line)) for line in lines) >= max(10, len(lines) // 20))
            tracks.append((forced, deaf, int(made.stem), language, text, given))
    for forced, deaf, _, language, text, given in sorted(tracks):
        jellyfin(f'/Videos/{id}/Subtitles', {'Language': language, 'Format': 'srt', 'IsForced': forced, 'IsHearingImpaired': deaf,
                                             'Data': base64.b64encode(text.encode()).decode()}, token=key, method='POST', timeout=120)
        given.touch()


def subtitles(id, source, index):
    """A text subtitle track as WebVTT, through here because macOS won't let the app fetch plain http itself. The
    first time, Jellyfin reads the track out of the whole file, which takes minutes for a large one. A download's come
    by its own numbers (`track_number`), picture-based ones as the text read from them here (`made_subtitles`)."""
    key = jellyfin_key()
    if index >= EMBEDDED_TRACK:
        stream = numbered_track(id, title_source(id, key), index)
        if not stream:
            raise Refused('Those subtitles are no longer in this title.')
        if not stream.get('IsTextSubtitleStream'):
            made = made_subtitles(id, index)
            if made is None:
                raise Refused('These subtitles couldn’t be read.')
            return {'text': made}
        index = stream['Index']
    return {'text': jellyfin(f'/Videos/{id}/{source}/Subtitles/{index}/0/Stream.vtt', token=key, raw=True, timeout=600)}


def thumbnails(id, source, width, sheet):
    """One sheet of Jellyfin's trickplay pictures, as JPEG, through here for the same reason as subtitles."""
    path = f'/Videos/{id}/Trickplay/{width}/{sheet}.jpg?MediaSourceId={source}'
    try:
        with urllib.request.urlopen(jellyfin_request(path, token=jellyfin_key()), timeout=20) as response:
            return {'image': base64.b64encode(response.read(10_000_000)).decode()}
    except urllib.error.HTTPError as error:
        if error.code == 404:
            raise Refused('Jellyfin has no pictures for that part of the title.')
        raise


def played(what, id, session, source, position, listened, paused, done, device):
    """Where the owner is, sent while playing and when it stops. Jellyfin and Audiobookshelf decide what counts as watched."""
    matching('episode' if what == 'movie' else what, id)     # Once playing, a movie goes by Jellyfin's ID too.
    if what == 'book':
        # A sign-in each time: the app sends this once a minute while playing, so it stays well under the limit.
        with audiobookshelf() as call:
            call(f'/api/session/{session}/{"close" if done else "sync"}', {'currentTime': position, 'timeListened': listened})
        if done:
            LIBRARY_CACHE.unlink(missing_ok=True)     # So the library shows where they stopped.
        if (paused or done) and 'koreaderSync' in server_parts():     # Keep Audiobooks in Step.
            with contextlib.suppress(OSError):
                subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--koreader-listened', id, f'{position:.3f}', device],
                                 stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return {}
    key = jellyfin_key()
    device, token = signed_in(key, jellyfin_user(key), device)
    jellyfin('/Sessions/Playing/Stopped' if done else '/Sessions/Playing/Progress',
             {'ItemId': id, 'MediaSourceId': source, 'PlaySessionId': session, 'PositionTicks': int(position * TICKS),
              'IsPaused': paused, 'PlayMethod': 'Transcode', 'CanSeek': True}, token=token, device=device)
    if done:
        drop_copies('browse')     # Because You Watched.
        stop_away(session)
        # A TV's front door gives each version of a title after the first a session of its own, <session>-2 and on
        # (frontdoor.py lan_playlist), which Stopped doesn't end: Jellyfin would encode it for another minute.
        for version in range(2, 5):
            with contextlib.suppress(Exception):
                jellyfin(f'/Videos/ActiveEncodings?deviceId={urllib.parse.quote(device[1])}'
                         f'&playSessionId={urllib.parse.quote(f"{session}-{version}")}', token=token, device=device,
                         method='DELETE', timeout=5)
    return {}


# Movie and TV requests, using Media Search's own helper for searching and requesting

SEERR = str((SETTINGS.get('seerr') or {}).get('url')) + '/api/v1'     # Only for movies and shows.
SEERR_TIMEOUT = 20  # A request can perform one fresh GET followed by one POST.


class ApiError(Exception):
    def __init__(self, status=None, message=''):
        self.status = status
        super().__init__(message)


class RequestTimeout(ApiError):
    pass


class InputError(ValueError):
    def __init__(self, message, status=400):
        self.status = status
        super().__init__(message)


class Api:
    def __init__(self):
        self.key = SETTINGS['seerr']['key']
        self.http = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def exchange(self, path, payload=None):
        body = json.dumps(payload).encode() if payload is not None else None
        request = urllib.request.Request(SEERR + path, data=body,
                    headers={'X-Api-Key': self.key, 'Content-Type': 'application/json'})
        try:
            with self.http.open(request, timeout=SEERR_TIMEOUT) as response:
                return response.status, json.load(response)
        except urllib.error.HTTPError as error:
            if payload is not None:
                return error.code, {}
            raise ApiError(error.code) from None
        except (TimeoutError, socket.timeout):
            raise RequestTimeout() from None
        except (urllib.error.URLError, OSError, ValueError, http.client.HTTPException):
            raise ApiError() from None

    def get(self, path):
        data = self.exchange(path)[1]
        if not isinstance(data, dict):
            raise ApiError()
        return data

    def post(self, path, payload):
        return self.exchange(path, payload)


def identity(kind, media_id):
    if kind not in ('movie', 'tv') or type(media_id) is not int or media_id <= 0:
        raise InputError('Choose a valid movie or TV title.')
    return kind, media_id


def brief(item, kind):
    title = item.get('title') or item.get('name') or 'Untitled'
    year = str(item.get('releaseDate') or item.get('firstAirDate') or '')[:4]
    return {'id': item['id'], 'type': kind, 'title': title, 'year': year,
            'status': (item.get('mediaInfo') or {}).get('status', 1),
            'label': f"{title} ({year or 'year unknown'}) · {'Movie' if kind == 'movie' else 'TV'}",
            'picture': picture('https://image.tmdb.org/t/p/w342' + str(item.get('posterPath') or '')),
            'summary': str(item.get('overview') or '')[:1000], 'date': date_of(item),
            'backdrop': picture('https://image.tmdb.org/t/p/w1280' + str(item.get('backdropPath') or ''))}


def title_data(item, kind):
    result = brief(item, kind)
    info = item.get('mediaInfo') or {}
    taken = {s.get('seasonNumber') for s in info.get('seasons', [])
             if s.get('status') in (2, 3, 4, 5, 6)}
    for request in info.get('requests', []):
        if not request.get('is4k', False) and request.get('status') not in (3, 5):
            taken.update(s.get('seasonNumber') for s in request.get('seasons', []))
    seasons = [{'number': s['seasonNumber'], 'episodes': s['episodeCount'],
                'requestable': s['seasonNumber'] not in taken}
               for s in item.get('seasons', [])
               if type(s.get('seasonNumber')) is int and s['seasonNumber'] > 0
               and s.get('episodeCount', 0) > 0]
    message = ''
    if result['status'] == 6:
        message = 'This title is blocked in Seerr.'
    elif result['status'] == 5:
        message = 'Already in your library.'
    elif kind == 'movie' and result['status'] in (2, 3, 4):
        message = 'Already requested. Follow its progress in Downloads.'
    elif kind == 'tv' and not any(s['requestable'] for s in seasons):
        message = 'No unrequested seasons with episodes.'
    if result['status'] in (5, 6):
        for season in seasons:
            season['requestable'] = False
    result.update(summary=str(item.get('overview') or '')[:1000],
                  canRequest=not bool(message), message=message,
                  seasons=sorted(seasons, key=lambda s: s['number']))
    return result


def outcome(name, message, **extra):
    return {'outcome': name, 'message': message, **extra}


def uncertain():
    return outcome('uncertain', 'The request was not confirmed.',
                   detail='Check status before trying again. No automatic retry was attempted.')


REQUEST_WAIT = 20     # Seconds a request waits for the one before it, such as three + pressed in a row.


class Application:
    def __init__(self, api, lock_path=None):
        self.api = api
        # One request at a time, shared with any other requester on this server that names the same lock.
        self.lock_path = Path(lock_path or SETTINGS['seerr'].get('lock') or STATE / 'seerr-request.lock')

    def search(self, query):
        if not isinstance(query, str):
            raise InputError('Enter a movie or TV title to search.')
        query = query.strip()
        if len(query) > 200:
            raise InputError('Use a shorter title to search.')
        if not query:
            return {'results': []}
        data = self.api.get('/search?' + urllib.parse.urlencode(
            {'query': query, 'language': 'en'}, quote_via=urllib.parse.quote))
        results = [brief(r, r['mediaType']) for r in data.get('results', [])
                   if r.get('mediaType') in ('movie', 'tv') and type(r.get('id')) is int and r['id'] > 0]
        return {'results': results[:20]}

    def title(self, kind, media_id):
        identity(kind, media_id)
        data = self.api.get(f'/{kind}/{media_id}')
        if type(data.get('id')) is not int or data['id'] != media_id or data.get('mediaType', kind) != kind:
            raise ApiError()
        return title_data(data, kind)

    def request(self, payload):
        kind, media_id = identity(payload.get('type'), payload.get('id'))
        seasons = payload.get('seasons')
        if kind == 'tv' and (not isinstance(seasons, list) or not 0 < len(seasons) <= 100
                             or any(type(n) is not int or n <= 0 for n in seasons)):
            raise InputError('Select the seasons you want to download.')
        self.lock_path.parent.mkdir(parents=True, exist_ok=True)
        with self.lock_path.open('a') as lock:
            deadline = time.monotonic() + REQUEST_WAIT
            while True:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() > deadline:     # Not "pending", which is a request Seerr has.
                        return 409, outcome('failed', 'Another request is still being sent. Try again in a moment.')
                    time.sleep(0.2)
            fresh = self.title(kind, media_id)
            if not fresh['canRequest']:
                return 200, outcome('unavailable', fresh['message'])
            request = {'mediaType': kind, 'mediaId': media_id, 'is4k': False}
            if kind == 'tv':
                eligible = {s['number'] for s in fresh['seasons'] if s['requestable']}
                if not set(seasons).issubset(eligible):
                    raise InputError('Some selected seasons are already requested or available. Check status and select again.')
                request['seasons'] = sorted(set(seasons))
            return 200, self.submit(request)

    def submit(self, request):
        # Once POST begins, any failure can hide an accepted request. Never retry.
        try:
            status, response = self.api.post('/request', request)
            if status == 201 and isinstance(response, dict) and type(response.get('id')) is int and response['id'] > 0:
                request_status = response.get('status')
                if type(request_status) is not int or request_status not in (1, 2, 3, 4, 5):
                    return uncertain()
                if 'media' in response:
                    media = response['media']
                    if not isinstance(media, dict) or type(media.get('tmdbId')) is not int or media['tmdbId'] != request['mediaId'] or media.get('mediaType') != request['mediaType']:
                        return uncertain()
                if request_status in (3, 4):
                    return outcome('failed', 'Seerr could not start this request.',
                                   detail='The request was declined or could not reach the download manager.')
                message = {1: 'Added · awaiting approval', 2: 'Added · searching for a release',
                           5: 'Request complete'}.get(request_status, 'Added to Requests')
                return outcome('pending' if request_status == 1 else 'requested',
                               message, requestId=response['id'])
            if status == 409:
                return outcome('duplicate', 'This title or season is already requested.')
            if status == 202:
                return outcome('unavailable', 'No selected seasons could be requested. Check status to refresh them.')
            if 400 <= status < 500:
                return outcome('failed', 'Seerr could not accept this request. Check status before trying again.')
        except Exception:
            pass  # Raw upstream exceptions may contain credentials or payloads.
        return uncertain()


def seerr():
    return Application(Api())


def date_of(item):
    """A title's release or first air date as 2026-12-16, or nothing."""
    found = str(item.get('releaseDate') or item.get('firstAirDate') or '')[:10]
    return found if re.fullmatch(r'\d{4}-\d{2}-\d{2}', found) else ''


def seerr_call(method, *arguments, connection=None):
    app = connection or seerr()
    try:
        return getattr(app, method)(*arguments)
    except InputError as error:
        raise Refused(str(error)) from None
    except ApiError:
        raise Refused('Seerr is not answering.') from None


def search(query):
    """Media Search's own results, and the people in the same reply from Seerr, which it leaves out."""
    app = connection = seerr()
    raw, get = {}, app.api.get
    app.api.get = lambda path: raw.setdefault('reply', get(path))
    found = seerr_call('search', query, connection=connection)
    listed = [r for r in raw.get('reply', {}).get('results', []) if isinstance(r, dict)]
    people = [{'id': r['id'], 'name': safe(r.get('name') or 'Unknown'), 'picture': portrait(r),
               'knownFor': safe(next((k.get('title') or k.get('name') or '' for k in r.get('knownFor') or []
                                           if isinstance(k, dict)), ''))}
              for r in listed if r.get('mediaType') == 'person' and type(r.get('id')) is int and r['id'] > 0
              and not r.get('adult')]
    return {**found, 'people': people[:12], 'peopleFirst': bool(listed) and listed[0].get('mediaType') == 'person'}


def title(type, id):
    return seerr_call('title', type, id)


def request(type, id, seasons):
    try:
        return seerr_call('request', {'type': type, 'id': id, 'seasons': seasons})[1]
    finally:
        drop_copies('browse')     # Its rows mark what was asked for.
        copy_path('title', {'type': type, 'id': id}).unlink(missing_ok=True)


def seerr_requests(api):
    """Every request, a page at a time: an old one can still be waiting."""
    found = []
    while len(found) < 500:
        page = api.get(f'/request?take=100&skip={len(found)}&sort=added')
        found += page.get('results', [])
        if not page.get('results') or len(found) >= (page.get('pageInfo') or {}).get('results', 0):
            break
    return found


def requests():
    app = seerr()
    try:     # Those of the kinds the server is for: what Radarr or Sonarr did with each is read below.
        found = [r for r in seerr_requests(app.api) if TYPE_KINDS.get(r.get('type')) in OFFERED]
        key = lambda item: f"{item.get('type')}:{(item.get('media') or {}).get('tmdbId')}"
        names = title_names(app, {key(i) for i in found if i.get('type') in ('movie', 'tv')
                                  and media_id((i.get('media') or {}).get('tmdbId'))})

        def named(item):
            kind, media = item['type'], item.get('media') or {}
            details = names.get(key(item)) or {'title': 'Unknown title', 'year': '', 'picture': None}
            status = {1: 'Waiting for approval', 3: 'Declined', 4: 'Failed'}.get(item.get('status')) or \
                {5: 'In your library', 4: 'Partly in your library', 3: 'Looking or downloading'}.get(media.get('status'), 'Requested')
            return {'id': item['id'], 'type': kind, 'title': details['title'], 'year': details['year'],
                    'picture': details['picture'], 'status': status,
                    'seasons': sorted(s['seasonNumber'] for s in item.get('seasons', []) if 'seasonNumber' in s),
                    'tmdbId': media_id(media.get('tmdbId')), 'tvdbId': media_id(media.get('tvdbId')),
                    'done': item.get('status') == 5}     # Seerr's own word that this request is fulfilled.

        listed = [named(item) for item in found]
    except ApiError:
        raise Refused('Seerr is not answering.') from None
    jobs = [j for j in selector_jobs() if j.get('state') not in ('done', 'removed', 'cancelled', 'downloading', 'paused')
            and not j.get('better')]     # A better copy of a lesser one in the library isn't anyone's request.
    looking = looking_for(jobs)
    # A server with a selector has it find every copy: its Radarr and Sonarr have no search sites of their own.
    with contextlib.suppress(Exception):     # Without what became of the rest, the list is as before.
        looking += [] if SELECTOR else what_happened(listed, looking)
    return {'requests': listed, 'looking': looking}


def looking_for(jobs):
    """The selector's unfinished jobs, with the episodes of a season together when their reason is the same. `state` and
    `next` are as finding() has them, for the app to say it in the same words: `state` is None for one of the selector's
    that the app has no words for, and a season has its episode's furthest along, the soonest of those alike."""
    movies, shows, episodes = job_titles(jobs)
    found, now = {}, time.time()
    for job in jobs:
        key, name, reason = str(job.get('key')), safe(job.get('title', 'Request')), safe(job.get('reason', ''))
        state, again = job.get('state'), when(job.get('next'))
        item = {'id': key, 'title': name, 'reason': reason, 'why': safe(job.get('why') or '')[:200], 'picture': None,
                'season': None, 'episodes': [],
                'state': 'stopped' if state in STOPPED else state if state in FINDING else None, 'next': again if again > now else 0,
                'upgrade': None if key.startswith('movie:') else False,      # The selector only upgrades movies.
                'allowed': sorted({a for a in job.get('allow') or [] if a in ALLOWABLE})}     # Let go once (copies()).
        # An ID can be reused, so the name has to be exactly the one the selector would give it.
        movie, episode = movies.get(key), episodes.get(key)
        show = shows.get(episode['seriesId']) if episode else None
        if movie and name == safe(movie['title']):
            item |= {'picture': poster(movie), 'upgrade': bool(movie.get('hasFile')), 'tmdbId': media_id(movie.get('tmdbId'))}
        elif show and name == safe(f"{show['title']} S{episode['seasonNumber']:02}E{episode['episodeNumber']:02}"):
            season = found.setdefault((show['id'], episode['seasonNumber'], reason), {
                **item, 'title': safe(show['title']), 'picture': poster(show), 'season': episode['seasonNumber'],
                'tmdbId': media_id(show.get('tmdbId')), 'tvdbId': media_id(show.get('tvdbId'))})
            season['episodes'] = sorted({*season['episodes'], episode['episodeNumber']})
            rank = lambda row: (FIRST.index(row['state'] or 'stopped'), row['next'] or float('inf'))
            if rank(item) < rank(season):
                season |= {'state': item['state'], 'next': item['next']}
            continue
        found[key] = item
    return list(found.values())


def job_titles(jobs):
    """The selector's keys are Radarr movie IDs and Sonarr episode IDs. Either can be missing if its app is not answering."""
    movies, shows, episodes = {}, {}, {}
    with contextlib.suppress(OSError, ValueError, KeyError, TypeError):
        movies = {f"movie:{movie['id']}": movie for movie in arr('radarr', 'movie')}
    wanted = [j['key'].removeprefix('tv:') for j in jobs if re.fullmatch(r'tv:\d+', str(j.get('key')))]
    if wanted:
        with contextlib.suppress(OSError, ValueError, KeyError, TypeError):
            shows = {show['id']: show for show in arr('sonarr', 'series')}
            episodes = {f"tv:{e['id']}": e for e in arr('sonarr', 'episode?' + '&'.join('episodeIds=' + w for w in wanted))}
    return movies, shows, episodes


# What became of a request no selector is finding a copy for, as on a new server, which has none. Radarr and Sonarr
# search once, as they're given a title, and after that take only a copy a site's feed lists as new: a request they
# found nothing for, couldn't look for or couldn't download waited as "Looking or downloading" without a word more
# (seen on a new server, Dec 28). Each gets a row in `looking` as the selector's do, with no state, saying what
# happened, under which the apps offer Choose a Copy.

SEARCHING_FOR = 120     # Seconds after Radarr or Sonarr is given a title that its first search may still be going.


def ago(stamp, now=None):
    """'just now', '5 minutes ago', '3 hours ago', 'yesterday', '4 days ago'."""
    seconds = max((now or time.time()) - stamp, 0)
    if seconds < 90:
        return 'just now'
    if seconds < 3600:
        return f'{round(seconds / 60)} minutes ago'
    if seconds < DAY:
        return 'an hour ago' if seconds < 5400 else f'{round(seconds / 3600)} hours ago'
    return 'yesterday' if seconds < 2 * DAY else f'{round(seconds / DAY)} days ago'


def for_how_long(seconds):
    """'25 minutes', 'an hour', '3 hours'."""
    minutes = max(round(seconds / 60), 1)
    if minutes < 60:
        return f"{minutes} minute{'s' * (minutes != 1)}"
    return 'an hour' if minutes < 90 else f'{round(minutes / 60)} hours'


def a_day(stamp):
    """'Mar 4, 2027'. Radarr's and Sonarr's release and air dates are days, at midnight UTC."""
    day = datetime.datetime.fromtimestamp(stamp, datetime.timezone.utc)
    return f'{day:%b} {day.day}, {day.year}'


class Manager:
    """What Radarr or Sonarr can do for any title, read once for a reply and only when a title asks: whether it has a
    download client, which search sites it has and when the first of those failing is back, and what its queue holds."""
    def __init__(self, app):
        self.app, self.name, self.read = app, MANAGERS.get(app) or app.capitalize(), None

    def facts(self):
        if self.read is None:
            now = time.time()
            sites = [i for i in arr(self.app, 'indexer') if i.get('enableAutomaticSearch') or i.get('enableRss')]
            off = {s.get('indexerId'): epoch(s.get('disabledTill')) or 0 for s in arr(self.app, 'indexerstatus')}
            backs = [off.get(i.get('id'), 0) for i in sites]
            records = arr(self.app, 'queue?page=1&pageSize=500').get('records') or []
            self.read = {'downloads': any(c.get('enable') for c in arr(self.app, 'downloadclient')), 'sites': len(sites),
                         'back': min(backs) if backs and all(b > now for b in backs) else 0,
                         'queued': {r.get('movieId' if self.app == 'radarr' else 'episodeId') for r in records}}
        return self.read

    def cannot(self):
        """Why it can't look for or download anything now, or ''."""
        facts = self.facts()
        if not facts['downloads']:
            return ('Nothing can download yet: this server needs a VPN first. Server Details says what’s missing.'
                    if not VPN else f'{self.name} has no download client. Server Details says what’s missing.')
        if not facts['sites']:
            return f'{self.name} has no search sites to look on. Add one in Prowlarr: Server Details says what’s missing.'
        if facts['back']:
            return (f'Every search site is off after failures for another {for_how_long(facts["back"] - time.time())}, so '
                    f'{self.name} can’t look.')
        return ''

    def history(self, path, ids=None):
        """The newest of what happened to a title's downloads: a grab, a failed download or one it ignored."""
        events = [e for e in arr(self.app, path) if isinstance(e, dict)
                  and e.get('eventType') in ('grabbed', 'downloadFailed', 'downloadIgnored')
                  and (ids is None or e.get('episodeId') in ids)]
        return max(events, key=lambda e: epoch(e.get('date')) or 0, default=None)

    def happened(self, event, searched, added, monitored):
        """The sentence for a title with nothing in the library or the queue."""
        now = time.time()
        if event and event['eventType'] == 'downloadFailed':
            said = safe((event.get('data') or {}).get('message') or '')[:140].rstrip('. ')
            return (f"The download failed{f' ({said})' if said else ''} {ago(epoch(event.get('date')) or now)}. "
                    f'{self.name} takes another copy when it finds one.')
        if event and event['eventType'] == 'grabbed' and (epoch(event.get('date')) or 0) >= (searched or 0) - 60:
            return f"{self.name} took a copy {ago(epoch(event.get('date')) or now)}, but it isn’t downloading. It may have been removed."
        if not monitored:
            return f'{self.name} isn’t looking for it: it’s not monitored there.'
        if searched:
            return f'{self.name} searched {ago(searched)} and found no copy it would take. It takes one if a site lists a new copy.'
        if now - (added or 0) < SEARCHING_FOR:
            return f'{self.name} is searching for it.'
        return f'{self.name} hasn’t searched for it.'


BRIEFS = (('download failed', 'Download failed'), ('isn’t downloading', 'Not downloading'), ('not monitored', 'Not monitored'),
          ('found no copy', 'No copy found yet'), ('is searching', 'Searching'), ('hasn’t searched', 'Not searched yet'),
          ('hasn’t been given', 'Not added yet'), ('Not out', 'Not out yet'), ('starts', 'Not aired yet'),
          ('hasn’t aired', 'Not aired yet'), ('needs a VPN', 'Downloads are off'), ('no download client', 'No download client'),
          ('no search sites', 'No search sites'), ('off after failures', 'Search sites are off'))


def in_brief(reason):
    """A request row's few words for what its sentence says, for a line too short for the sentence."""
    return next((words for sign, words in BRIEFS if sign in reason), 'Not downloading yet')


def what_happened(listed, looking):
    """A `looking` row for each request not in the library, not downloading and not among the selector's (`looking`):
    what became of it, in a sentence. Nothing for a title Radarr or Sonarr didn't answer for."""
    told = {('movie' if j['id'].startswith('movie:') else 'tv', j.get('tmdbId'), j.get('tvdbId')) for j in looking}
    told_tmdb = {(kind, tmdb) for kind, tmdb, _ in told if tmdb}
    told_tvdb = {tvdb for kind, _, tvdb in told if kind == 'tv' and tvdb}
    waiting = [r for r in listed if not r['done'] and r['status'] in ('Looking or downloading', 'Requested', 'Partly in your library')
               and (r['type'] == 'movie' and r['tmdbId'] and ('movie', r['tmdbId']) not in told_tmdb
                    or r['type'] == 'tv' and r['tvdbId'] and r['tvdbId'] not in told_tvdb and ('tv', r['tmdbId']) not in told_tmdb)]
    seen = set()
    if not waiting:
        return []

    def row(key, title, reason, picture, tmdb, tvdb, season=None, episodes=()):
        return {'id': key, 'title': safe(title)[:200], 'reason': reason, 'brief': in_brief(reason), 'why': '', 'picture': picture,
                'season': season,
                'episodes': sorted(episodes), 'state': None, 'next': 0, 'upgrade': False, 'allowed': [],
                'tmdbId': media_id(tmdb), 'tvdbId': media_id(tvdb)}

    # Radarr's and Sonarr's at once: one that hangs costs its own timeout, not both.
    def movie_rows():
        found = []
        if not any(r['type'] == 'movie' for r in waiting):
            return found
        with contextlib.suppress(Exception):
            radarr, movies = Manager('radarr'), {m.get('tmdbId'): m for m in arr('radarr', 'movie', timeout=15)}
            for request in [r for r in waiting if r['type'] == 'movie']:
                if request['tmdbId'] in seen:
                    continue
                seen.add(request['tmdbId'])
                movie = movies.get(request['tmdbId'])
                with contextlib.suppress(Exception):
                    if not movie:
                        found.append(row(f"request:{request['id']}", request['title'], 'Radarr hasn’t been given it yet.',
                                         request['picture'], request['tmdbId'], None))
                        continue
                    if movie.get('hasFile') or movie['id'] in radarr.facts()['queued']:
                        continue
                    reason = radarr.cannot()
                    if not reason and not movie.get('isAvailable'):
                        dates = [epoch(movie.get(k)) or 0 for k in (('inCinemas',) if movie.get('minimumAvailability') == 'inCinemas'
                                                                    else ('digitalRelease', 'physicalRelease'))]
                        coming = min((d for d in dates if d > time.time()), default=0)
                        reason = (f'Not out until {a_day(coming)}. Radarr takes a copy when one turns up after that.' if coming
                                  else 'Not out yet. Radarr takes a copy when one turns up after it’s released.')
                    if not reason:
                        reason = radarr.happened(radarr.history(f"history/movie?movieId={movie['id']}"), epoch(movie.get('lastSearchTime')),
                                                 epoch(movie.get('added')), movie.get('monitored'))
                    found.append(row(f"movie:{movie['id']}", movie.get('title') or request['title'], reason, poster(movie) or request['picture'],
                                     movie.get('tmdbId'), None))
        return found

    def show_rows():
        found = []
        if not any(r['type'] == 'tv' for r in waiting):
            return found
        with contextlib.suppress(Exception):
            sonarr, shows = Manager('sonarr'), {s.get('tvdbId'): s for s in arr('sonarr', 'series', timeout=15)}
            for tvdb in dict.fromkeys(r['tvdbId'] for r in waiting if r['type'] == 'tv'):
                show, asked = shows.get(tvdb), [r for r in waiting if r['type'] == 'tv' and r['tvdbId'] == tvdb]
                with contextlib.suppress(Exception):
                    if not show:
                        found.append(row(f"request:{asked[0]['id']}", asked[0]['title'], 'Sonarr hasn’t been given it yet.',
                                         asked[0]['picture'], asked[0]['tmdbId'], tvdb))
                        continue
                    found += show_happened(sonarr, show, {n for r in asked for n in r['seasons']}, row)
        return found
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        parts = [pool.submit(movie_rows), pool.submit(show_rows)]
    return [one for part in parts for one in part.result()]


def show_happened(sonarr, show, seasons, row):
    """For each season asked for (every one, when none is named) with an episode that's aired and isn't in the library
    or the queue, what became of those; and for one that hasn't aired at all, when it starts."""
    now, rows = time.time(), []
    episodes = [e for e in arr('sonarr', f"episode?seriesId={int(show['id'])}") if isinstance(e, dict)]
    numbers = sorted({e.get('seasonNumber') or 0 for e in episodes} - {0}) if not seasons else sorted(seasons)
    for number in numbers:
        these = [e for e in episodes if e.get('seasonNumber') == number]
        aired = [e for e in these if (epoch(e.get('airDateUtc')) or now + 1) <= now]
        missing = [e for e in aired if not e.get('hasFile') and e.get('id') not in sonarr.facts()['queued']]
        key = lambda episodes: f"tv:{episodes[0]['id']}"
        if not aired and these:
            coming = min((epoch(e.get('airDateUtc')) or 0 for e in these if (epoch(e.get('airDateUtc')) or 0) > now), default=0)
            reason = (f'Season {number} starts {a_day(coming)}. Sonarr takes each episode when a copy turns up after it airs.' if coming
                      else f'Season {number} hasn’t aired yet. Sonarr takes each episode when a copy turns up after it airs.')
            rows.append(row(key(these), show.get('title') or 'Show', reason, poster(show), show.get('tmdbId'), show.get('tvdbId'),
                            number, [e.get('episodeNumber') or 0 for e in these]))
            continue
        if not missing:
            continue
        reason = sonarr.cannot() or sonarr.happened(
            sonarr.history(f"history/series?seriesId={int(show['id'])}&seasonNumber={number}", {e['id'] for e in missing}),
            max((epoch(e.get('lastSearchTime')) or 0 for e in missing), default=0) or None, epoch(show.get('added')),
            any(e.get('monitored') for e in missing))
        rows.append(row(key(missing), show.get('title') or 'Show', reason, poster(show), show.get('tmdbId'), show.get('tvdbId'),
                        number, [e.get('episodeNumber') or 0 for e in missing]))
    return rows


def media_id(value):
    """A TMDB or TVDB ID as the app gets it: a whole number, or nothing."""
    return value if type(value) is int and 0 < value < 2**31 else None


# Choosing a copy, and rules let go once. Radarr and Sonarr turn copies down by their own rules: the quality profile and
# its size limits, each indexer's minimum seeders, and Settings > Indexers' burned-in subtitles, which Indian releases'
# "ESub" (English subtitles, which can be turned off) trips. A server's media selector skips more: groups it knows for
# poor encodes, too few seeders, and copies without the audio it wants. A title none of whose copies passes stays
# "Looking" however often it is looked for. `copies` lists every copy found with what turned each down. Allow Once lets
# some of those rules go for that title alone: the selector tries the copies they let through, as it tries any, until one
# starts downloading, and then the title's rules are the usual ones again; without a selector, Radarr or Sonarr gets the
# best copy they let through. Choose a Copy downloads the one the person picked, whatever turned it down, and the
# selector stops looking for the title and follows that download instead.

ALLOWABLE = ('subtitles', 'seeders', 'quality', 'size', 'groups', 'language')     # What Allow Once can let go.
LOWER = {4: 720, 5: 720, 6: 720, 14: 720}     # 720p, the same in Radarr and Sonarr: HDTV, WEB-DL, Bluray, WEBRip.
COPIES = STATE / 'copies'     # Each title's last search, so Choose a Copy can find the copy picked from it again.
COPIES_KEPT = 25 * 60     # Seconds. Radarr and Sonarr keep a search's copies 30 minutes for a grab.
SEARCH_LONGEST = 210     # Seconds a search through every indexer may take, as the selector allows it.
REJECTIONS = ((re.compile(r'^Hardcoded? subs found:? *(.*)$', re.I), 'subtitles'),
              (re.compile(r'^Not enough seeders: *(\d+)\. *Minimum seeders: *(\d+)', re.I), 'seeders'),
              (re.compile(r'is wanted, but found', re.I), 'language'),
              (re.compile(r'^(.+) is not wanted in profile$', re.I), 'quality'),
              (re.compile(r'is (?:smaller than minimum|larger than maximum) allowed|is too big, maximum size', re.I), 'size'))
OPEN_JOBS = ('waiting', 'cooldown', 'searching', 'probing')     # A selector job still looking for a copy.
STARTING = ('moving', 'grabbing', 'finalizing')     # One starting the download of the copy it found.


def plural(count, one, many=None):
    return f"{count} {one if count == 1 else many or one + 's'}"


def copy_title(type, id, season):
    """What Radarr or Sonarr has for a TMDB number: the app, its search, the selector's keys for it (a movie's, or the
    episodes of the season with no file yet), whether the library has it, its name and its original language."""
    if type == 'movie':
        found = arr('radarr', f'movie?tmdbId={int(id)}', timeout=30)
        if not found:
            raise Refused('Radarr doesn’t have this movie yet. Request it first.')
        movie = found[0]
        return {'app': 'radarr', 'search': f"release?movieId={int(movie['id'])}", 'keys': [f"movie:{movie['id']}"],
                'episodes': {}, 'name': safe(movie.get('title') or ''), 'owned': bool(movie.get('hasFile')),
                'language': safe((movie.get('originalLanguage') or {}).get('name') or ''), 'kind': 'movie'}
    if season is None:
        raise Refused('Choose a season first.')
    show = next((s for s in arr('sonarr', 'series', timeout=30) if s.get('tmdbId') == id), None)
    if not show:
        raise Refused('Sonarr doesn’t have this show yet. Request it first.')
    episodes = arr('sonarr', f"episode?seriesId={int(show['id'])}&seasonNumber={int(season)}", timeout=30)
    return {'app': 'sonarr', 'search': f"release?seriesId={int(show['id'])}&seasonNumber={int(season)}",
            'keys': [f"tv:{e['id']}" for e in episodes if not e.get('hasFile')],
            'episodes': {e['episodeNumber']: e['id'] for e in episodes if isinstance(e.get('episodeNumber'), int)},
            'name': safe(show.get('title') or ''), 'owned': False,
            'language': safe((show.get('originalLanguage') or {}).get('name') or ''), 'kind': 'tv'}


def copy_id(release):
    """The app's name for a copy. Its guid and indexer stay here: a guid can be a link."""
    return hashlib.sha256(f"{release.get('indexerId')}\n{release.get('guid')}".encode()).hexdigest()


def copies_path(type, id, season):
    return COPIES / f"{type}-{int(id)}{'' if season is None else f'-s{int(season)}'}.json"


def search_copies(title, type, id, season):
    """Every copy Radarr or Sonarr finds for the title now, through every indexer, in its own order of preference. The
    guid and indexer of each are kept a while, for Choose a Copy."""
    releases = [r for r in arr(title['app'], title['search'], timeout=SEARCH_LONGEST)
                if isinstance(r, dict) and r.get('guid') and isinstance(r.get('indexerId'), int)]
    COPIES.mkdir(mode=0o700, exist_ok=True)
    save_private(copies_path(type, id, season), {'time': time.time(), 'copies': [
        {'id': copy_id(r), 'guid': r['guid'], 'indexerId': r['indexerId'], 'episodes': covered(title, r)} for r in releases]})
    return releases


def covered(title, release):
    """The selector's keys a copy is for: the movie, or the episodes of a season pack or a single episode."""
    if title['kind'] == 'movie':
        return list(title['keys'])
    mapped = [e.get('id') for e in release.get('mappedEpisodeInfo') or [] if isinstance(e, dict)]
    if mapped and all(isinstance(e, int) for e in mapped):
        return [f'tv:{e}' for e in mapped]
    numbers = release.get('episodeNumbers') or []
    if release.get('fullSeason') or not numbers:
        return [f"tv:{e}" for e in title['episodes'].values()]
    return [f"tv:{title['episodes'][n]}" for n in numbers if n in title['episodes']]


def selector_policy(status=None):
    """The rules the server's media selector keeps besides Radarr's and Sonarr's, from the policy file it writes beside
    its status since it can let rules go once; None from one that can't, or none at all."""
    status = selector_status() if status is None else status
    if not SELECTOR or status.get('allows') is not True:
        return None
    try:
        policy = json.loads((Path(SELECTOR['status']).parent / 'policy.json').read_text())
        for rule in policy['skip']:
            rule['groups'] = [re.compile(p, re.I) for p in rule.get('groups') or []]
            rule['titles'] = [re.compile(p, re.I) for p in rule.get('titles') or []]
        return policy
    except (OSError, ValueError, TypeError, KeyError, re.error):
        return None


def release_group(release):
    """A copy's group as the selector reads it: Radarr's, or the end of its name. The same as selector.py's."""
    if release.get('releaseGroup'):
        return str(release['releaseGroup']).strip()
    title = re.sub(r'\.(mkv|mp4|m4v)$', '', str(release.get('title', '')), flags=re.I)
    bracket = re.search(r'\[([A-Za-z0-9][A-Za-z0-9._-]*)\]$', title)
    if bracket:
        return bracket.group(1)
    tail = title.rsplit('-', 1)[-1].strip() if '-' in title else ''
    bare = re.search(r'\]\s+([A-Za-z0-9][A-Za-z0-9._-]*)$', title)
    if not bare and re.search(r'\b(?:1080|2160)p\b', title, re.I) and re.search(r'\b(?:[Hx][ ._-]?26[45]|HEVC|AVC|AV1)\b', title, re.I):
        bare = re.search(r'\s+([A-Za-z0-9][A-Za-z0-9._-]*)$', title)
    return bare.group(1) if bare and (not tail or re.search(r'\s', tail)) else tail


def release_quality(release):
    quality = (release.get('quality') or {}).get('quality') or {}
    return quality.get('id'), safe(quality.get('name') or 'Unknown'), int(quality.get('resolution') or 0)


def languages_of(release):
    return [safe(x.get('name')) for x in release.get('languages') or [] if isinstance(x, dict) and x.get('name')]


def copy_blocks(release, title, policy):
    """What turned a copy down: each Radarr or Sonarr rejection, then each of the selector's own rules, as a rule Allow
    Once can let go ('other' where it can't) and a few words."""
    app = 'Radarr' if title['app'] == 'radarr' else 'Sonarr'
    quality_id, quality, _ = release_quality(release)
    seeders = max(0, int(release.get('seeders') or 0))
    blocks, said_quality, said_seeders = [], False, False
    for said in release.get('rejections') or []:
        text = safe((said.get('reason') or said.get('message')) if isinstance(said, dict) else said)
        rule, found = next(((r, m) for pattern, r in REJECTIONS if (m := pattern.search(text))), ('other', None))
        if rule == 'subtitles':
            blocks.append({'rule': rule, 'words': f'Tagged {found[1] or "with subtitles"}, which {app} reads as burned in'})
        elif rule == 'seeders':
            said_seeders = True
            blocks.append({'rule': rule, 'words': f'{plural(seeders, "seeder")}, under the {found[2]} {app} wants'}
                          if seeders else {'rule': 'other', 'words': 'No one is sharing it'})
        elif rule == 'quality':
            said_quality = True
            blocks.append({'rule': rule if quality_id in LOWER else 'other', 'words': f'{quality} isn’t in the quality profile'})
        elif rule == 'size':
            blocks.append({'rule': rule, 'words': re.sub(r'\s*\((?:for |Settings).*\)$', '', text)})
        else:
            blocks.append({'rule': rule, 'words': text})
    if not policy:
        return blocks
    # A selector that follows the title's quality profile ('profile', Dec 29) takes a lower quality the profile allows,
    # where Radarr or Sonarr said nothing of its quality, and a remux (its ids by kind, 'remux') where it allows one.
    takes = set(policy.get('qualities', [])) | (set(policy.get('lower', [])) if policy.get('profile') else set())
    if policy.get('profile') and isinstance(policy.get('remux'), dict):
        takes |= set(policy['remux'].get(title['kind']) or [])
    if quality_id not in takes and not said_quality:
        blocks.append({'rule': 'quality', 'words': f'{quality}, which the selector leaves out'} if quality_id in LOWER
                      else {'rule': 'other', 'words': f'{quality}, which the selector never takes'})
    if seeders < int(policy.get('seeders') or 0) and not said_seeders:
        blocks.append({'rule': 'seeders', 'words': f'{plural(seeders, "seeder")}, under the selector’s {policy["seeders"]}'}
                      if seeders else {'rule': 'other', 'words': 'No one is sharing it'})
    group, name = release_group(release), str(release.get('title', ''))
    for rule in policy['skip']:
        if (not rule['groups'] or any(p.search(group) for p in rule['groups'])) and \
                (not rule['titles'] or any(p.search(name) for p in rule['titles'])):
            blocks.append({'rule': 'groups', 'words': f'From {safe(group)}, a group the selector skips'} if rule.get('allowOnce')
                          else {'rule': 'other', 'words': safe(rule.get('words') or f'Matches the selector’s {rule.get("name")} rule')})
    if release.get('protocol') not in (None, 'torrent', 2):
        blocks.append({'rule': 'other', 'words': 'Not a torrent, which the selector needs'})
    if title['kind'] == 'tv' and (release.get('fullSeason') or len(release.get('episodeNumbers') or []) != 1):
        blocks.append({'rule': 'other', 'words': 'More than one episode, which the selector doesn’t take'})
    wanted, listed = copy_audio(title, policy), languages_of(release)
    if wanted and listed and not set(wanted) & set(listed):
        # Allow Once's 'language' adds the title's own language (any, where that isn't known): a dub in a third language
        # stays turned down.
        original = title['language'] if title['language'] not in ('', 'Unknown') else ''
        helps = not original or original in listed
        blocks.append({'rule': 'language' if helps else 'other',
                       'words': f'Listed as {", ".join(listed)}; the selector wants {" or ".join(wanted)} audio'})
    return blocks


def copy_audio(title, policy):
    """The audio languages the selector takes for the title: English for a new request, unless it takes the original
    language too; a movie upgrade's own language. Nothing where it doesn't say."""
    original = title['language'] if title['language'] and title['language'] != 'Unknown' else ''
    if title['owned']:     # An upgrade keeps the movie's own language.
        return [original] if original else []
    if policy.get('audio') == 'original' and original and original != 'English':
        return [original, 'English']     # The title's own language first, an English dub a plus (the selector's order).
    return ['English'] if policy.get('audio') in ('english', 'original') else []


def copy_rules(copies, title, policy):
    """Each rule Allow Once can let go that turned down at least one copy, with how many it turned down."""
    app = 'Radarr' if title['app'] == 'radarr' else 'Sonarr'
    counts = {r: [c for c in copies if any(b['rule'] == r for b in c['blocks'])] for r in ALLOWABLE}
    rules = []
    for rule, found in counts.items():
        if not found:
            continue
        n = len(found)
        if rule == 'subtitles':
            tags = sorted({m[1] for c in found for b in c['blocks'] if b['rule'] == 'subtitles'
                           and (m := re.match(r'Tagged (.+?), which', b['words']))})
            detail = f'{plural(n, "copy", "copies")} tagged {", ".join(tags) or "with subtitles"}, which {app} reads as burned in.' \
                     + (' In Indian releases ESub means English subtitles you can turn off.' if 'ESub' in tags else '')
            rules.append({'id': rule, 'name': 'Subtitle Tags', 'detail': detail, 'copies': n})
        elif rule == 'seeders':
            rules.append({'id': rule, 'name': 'Fewer Seeders', 'copies': n,
                          'detail': f'{plural(n, "copy", "copies")} with fewer seeders than wanted. They may be slow.'})
        elif rule == 'quality':
            rules.append({'id': rule, 'name': '720p', 'copies': n, 'detail': f'{plural(n, "copy", "copies")} at 720p.'})
        elif rule == 'size':
            rules.append({'id': rule, 'name': 'Size Limits', 'copies': n,
                          'detail': f'{plural(n, "copy", "copies")} smaller or larger than the size limits for this '
                                    f'{"movie" if title["kind"] == "movie" else "show"}.'})
        elif rule == 'groups':
            groups = sorted({m[1] for c in found for b in c['blocks'] if b['rule'] == 'groups'
                             and (m := re.match(r'From (.+?), a group', b['words']))})
            rules.append({'id': rule, 'name': 'Skipped Groups', 'copies': n,
                          'detail': f'{plural(n, "copy", "copies")} from {", ".join(groups)}, which the selector skips for '
                                    'poor encodes.'})
        elif rule == 'language':
            wanted = copy_audio(title, policy) if policy else []
            other = title['language'] if title['language'] not in ('', 'Unknown', 'English') else 'Other Languages'
            rules.append({'id': rule, 'name': f'Audio in {other}', 'copies': n,
                          'detail': (f'The selector wants {" or ".join(wanted)} audio. ' if wanted else '')
                                    + f'{plural(n, "copy", "copies")} {"is" if n == 1 else "are"} listed in another language.'})
    return rules


def title_jobs(keys, status=None):
    """The selector's jobs for these keys, from its status."""
    status = selector_status() if status is None else status
    wanted = set(keys)
    return [j for j in status.get('jobs') or [] if isinstance(j, dict) and j.get('key') in wanted]


def copies(type, id, season):
    title = copy_title(type, id, season)
    status = selector_status()
    policy = selector_policy(status)
    try:
        releases = search_copies(title, type, id, season)
    except (OSError, ValueError):
        raise Refused(f'{"Radarr" if title["app"] == "radarr" else "Sonarr"} couldn’t search the indexers just now. '
                      'Try again in a minute.') from None
    listed = []
    for order, release in enumerate(releases):
        quality_id, quality, resolution = release_quality(release)
        blocks = copy_blocks(release, title, policy)
        numbers = release.get('episodeNumbers') or []
        listed.append({'id': copy_id(release), 'title': safe(release.get('title') or 'Untitled')[:300], 'quality': quality,
                       'resolution': resolution, 'size': max(0, int(release.get('size') or 0)),
                       'seeders': max(0, int(release.get('seeders') or 0)), 'leechers': max(0, int(release.get('leechers') or 0)),
                       'group': safe(release_group(release))[:80], 'indexer': safe(release.get('indexer') or '')[:80],
                       'languages': languages_of(release), 'age': max(0, int(release.get('age') or 0)),
                       'episodes': '' if title['kind'] == 'movie' else 'Season pack' if release.get('fullSeason') or not numbers
                       else 'Episode ' + ', '.join(map(str, numbers)) if len(numbers) < 4 else f'{len(numbers)} episodes',
                       'order': order, 'blocks': blocks})
    jobs = title_jobs(title['keys'], status)
    allows = bool(SELECTOR) and status.get('allows') is True
    allowed = sorted({a for j in jobs for a in j.get('allow') or [] if a in ALLOWABLE})
    looking = any(j.get('state') in OPEN_JOBS for j in jobs)
    return {'app': 'Radarr' if title['app'] == 'radarr' else 'Sonarr', 'copies': listed,
            'rules': copy_rules(listed, title, policy), 'allowed': allowed, 'selector': bool(SELECTOR),
            # Allow Once needs a selector that can let rules go and is looking for the title, or none at all.
            'canAllow': (allows and looking) or not SELECTOR, 'canChoose': allows or not SELECTOR,
            'note': '' if not SELECTOR or allows else
                    'The media selector on this server can’t take a copy picked here yet, so this list is only to read.'}


def ready_selector(status):
    """Refuses unless the server's selector can let rules go and follow a copy picked here, and is working now: it drops
    what it hasn't acted on in 15 minutes. Changes nothing."""
    if status.get('allows') is not True:
        raise Refused('The media selector on this server can’t do this yet, so nothing was changed.')
    if status.get('health') != 'ready' or not isinstance(status.get('updated'), (int, float)) or time.time() - status['updated'] > 180:
        why = safe(status.get('reason') or 'it isn’t answering')[:120]
        raise Refused(f'The media selector isn’t working right now ({why}), so nothing was changed. Try again once it is.')


def selector_ask(folder, key, body=None):
    """A file in the selector's folder for a job: allow/movie-67.json with the rules let go, or handed/tv-202 for a copy
    picked here. It reads them every 10 seconds."""
    place = Path(SELECTOR['status']).parent / folder
    place.mkdir(mode=0o700, exist_ok=True)
    path = place / (key.replace(':', '-') + ('.json' if body is not None else ''))
    with tempfile.NamedTemporaryFile('w', dir=place, prefix='.', delete=False) as file:
        os.chmod(file.name, 0o600)
        json.dump(body if body is not None else {'at': time.time()}, file)
    os.replace(file.name, path)
    return path


def allow_once(type, id, season, allow):
    """Lets the rules named go for this title alone. The selector looks again at once with them, and goes back to the
    usual rules once a copy has started downloading; an empty list takes them back. Without a selector, Radarr or Sonarr
    downloads the best copy they let through now."""
    title = copy_title(type, id, season)
    if not SELECTOR:
        if not allow:
            return {'message': 'Nothing was changed.'}
        fits = [c for c in fresh_copies(title, type, id, season)
                if all(b['rule'] in allow for b in c['blocks']) and (title['kind'] == 'movie' or c['fullSeason'])]
        if not fits:
            raise Refused('No copy passes with only those let go. Choose a copy instead.' if title['kind'] == 'movie' else
                          'No season pack passes with only those let go. Choose a copy instead.')
        grab_copy(title, type, id, season, fits[0]['id'])
        return {'message': f'Downloading {fits[0]["title"]}.'}
    status = selector_status()
    ready_selector(status)
    jobs = [j for j in title_jobs(title['keys'], status) if j.get('state') in OPEN_JOBS]
    if not jobs:
        raise Refused('The media selector isn’t looking for this title now, so nothing was changed. You can still choose '
                      'a copy.')
    for job in jobs:
        selector_ask('allow', job['key'], {'allow': sorted(set(allow)), 'at': time.time()})
    return {'message': 'Looking again with those let go, this once.' if allow else 'Looking with the usual rules again.'}


def fresh_copies(title, type, id, season):
    """This title's copies as `copies` lists them, searched again, with the guid and indexer of each, for a server
    without a selector: its best copy is the first that fits, in Radarr's or Sonarr's order."""
    releases = search_copies(title, type, id, season)
    return [{'id': copy_id(r), 'title': safe(r.get('title') or ''), 'fullSeason': bool(r.get('fullSeason')),
             'blocks': copy_blocks(r, title, None)} for r in releases]


def take_copy(type, id, season, copy):
    """Downloads the copy picked from `copies`, whatever turned it down. The selector is told first, so it stops
    looking for the title, and follows the download instead once Radarr or Sonarr lists it."""
    title = copy_title(type, id, season)
    asked = []
    if SELECTOR:
        status = selector_status()
        ready_selector(status)
        kept = searched_copy(type, id, season, copy)
        keys = (kept or {}).get('episodes') or title['keys']
        jobs = title_jobs(keys, status)
        if any(j.get('state') in STARTING for j in jobs):
            raise Refused('The media selector is starting a download of this title right now. Look in Downloads, and try '
                          'again in a few minutes if you still want this copy. Nothing was changed.')
        if any(j.get('state') in ('downloading', 'paused') for j in jobs):
            raise Refused('A copy of this title is already downloading. Remove it from Downloads first if you want this '
                          'one instead. Nothing was changed.')
        asked = [selector_ask('handed', j['key']) for j in jobs if j.get('state') in OPEN_JOBS]
    try:
        grab_copy(title, type, id, season, copy)
    except BaseException:
        for path in asked:
            path.unlink(missing_ok=True)
        raise
    return {'message': 'Downloading this copy now.'}


def searched_copy(type, id, season, copy):
    try:
        kept = json.loads(copies_path(type, id, season).read_text())
    except (OSError, ValueError):
        return None
    if time.time() - kept.get('time', 0) > COPIES_KEPT:
        return None
    return next((c for c in kept.get('copies') or [] if c.get('id') == copy), None)


def grab_copy(title, type, id, season, copy):
    """Has Radarr or Sonarr download a copy from the title's last search, searching again if that is too old for them
    to have kept it. Grabbing what they found doesn't run their rules again."""
    kept = searched_copy(type, id, season, copy)
    for attempt in (1, 2):
        if kept is None:
            search_copies(title, type, id, season)
            kept = searched_copy(type, id, season, copy)
            if kept is None:
                raise Refused('That copy is no longer listed. Look for copies again. Nothing was downloaded.')
        request = urllib.request.Request(f"{SETTINGS[title['app']]['url']}/api/v3/release", method='POST',
                                         data=json.dumps({'guid': kept['guid'], 'indexerId': kept['indexerId']}).encode(),
                                         headers={'X-Api-Key': SETTINGS[title['app']]['key'], 'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(request, timeout=90) as response:
                response.read()
            return
        except urllib.error.HTTPError as error:
            if error.code == 404 and attempt == 1:     # Their copy of the search has gone: search again, once.
                kept = None
                copies_path(type, id, season).unlink(missing_ok=True)
                continue
            if error.code == 404:
                raise Refused('That copy is no longer listed. Look for copies again. Nothing was downloaded.') from None
            if error.code == 409:
                raise Refused('The indexer didn’t hand over that copy. Try another one. Nothing was downloaded.') from None
            raise


def portrait(item):
    return picture('https://image.tmdb.org/t/p/w342' + str(item.get('profilePath') or ''))


def titles(items, kind=None):
    """Seerr's titles as search results are, each once. Seerr's library record counts only if it is this title's."""
    shown, seen = [], set()
    for item in items:
        kind_ = kind or item.get('mediaType')
        if kind_ not in ('movie', 'tv') or media_id(item.get('id')) is None or item.get('adult') or (kind_, item['id']) in seen:
            continue
        info = item.get('mediaInfo')
        if isinstance(info, dict) and (info.get('tmdbId') != item['id'] or info.get('mediaType') != kind_):
            item = {**item, 'mediaInfo': None}
        seen.add((kind_, item['id']))
        shown.append({k: v for k, v in brief(item, kind_).items() if k != 'label'})
    return shown


def person(id):
    """Who someone is, and the movies and shows they were in or directed, best known first."""
    app = seerr()
    try:
        found, credits = app.api.get(f'/person/{int(id)}'), app.api.get(f'/person/{int(id)}/combined_credits')
    except ApiError:
        raise Refused('Seerr is not answering.') from None
    if found.get('id') != id:
        raise Refused('Seerr is not answering.')
    # Most voted on first. Talk, news and reality shows, and a single episode of a show, are guest spots.
    known = lambda items: sorted((i for i in items if isinstance(i, dict) and not {10763, 10764, 10767} & set(i.get('genreIds') or [])
                                  and not (type(i.get('episodeCount')) is int and i['episodeCount'] < 2)),
                                 key=lambda i: -(i.get('voteCount') if type(i.get('voteCount')) is int else 0))
    return {'id': id, 'name': safe(found.get('name') or 'Unknown'), 'picture': portrait(found),
            'department': safe(found.get('knownForDepartment') or ''),
            'born': safe(str(found.get('birthday') or '')[:10]), 'place': safe(found.get('placeOfBirth') or ''),
            'biography': safe(str(found.get('biography') or '')[:1500]),
            'cast': titles(known(credits.get('cast') or []))[:60],
            'directing': titles(known(c for c in credits.get('crew') or [] if c.get('job') == 'Director'))[:30]}


def genres():
    """TMDB's genres, which differ between movies and shows."""
    app = seerr()
    try:
        lists = {kind: app.api.exchange(f'/genres/{kind}')[1] for kind in ('movie', 'tv')}
    except ApiError:
        raise Refused('Seerr is not answering.') from None
    return {kind: [{'id': g['id'], 'name': safe(g['name'])} for g in listed if isinstance(g, dict)
                   and media_id(g.get('id')) and isinstance(g.get('name'), str)] if isinstance(listed, list) else []
            for kind, listed in lists.items()}


def discover(type, genre):
    """The two most popular pages of one genre's movies or shows, less what is on the person's streaming services when
    they hide it."""
    app = seerr()
    path = f"/discover/{'movies' if type == 'movie' else 'tv'}"
    found = []
    try:
        for page in (1, 2):
            found += app.api.get(f"{path}?genre={int(genre)}&page={page}&language=en").get('results', [])
    except ApiError:
        raise Refused('Seerr is not answering.') from None
    providers = hidden_services()
    hide = on_services(app, path, {'genre': int(genre), 'language': 'en'}, 2, providers) if providers else set()
    return {'results': titles([r for r in found if isinstance(r, dict) and genre in (r.get('genreIds') or []) and r.get('id') not in hide], type)}


def hidden_services():
    """The person's streaming services, as TMDB takes a choice of them ("8|9"), when they hide what is on them
    (Settings' Discover); '' otherwise."""
    values, _ = kept_preferences()
    return '|'.join(map(str, values.get('services') or [])) if values.get('hideOnServices') else ''


def on_services(app, path, query, pages, providers):
    """TMDB's numbers for the titles one discover query finds on these US services, in its first pages. Seerr can't
    leave them out itself, but asks TMDB for only them: sorted the same way, a title among the query's first n is
    among the first n of those, so as many pages of them cover as many of the query's."""
    found = set()
    for page in range(1, pages + 1):
        try:
            listed = app.api.get(path + '?' + urllib.parse.urlencode({**query, 'page': page, 'watchRegion': 'US',
                                                                       'watchProviders': providers})).get('results')
        except ApiError:
            break
        listed = listed if isinstance(listed, list) else []
        found |= {r.get('id') for r in listed if isinstance(r, dict)}
        if len(listed) < 20:
            break
    return found




# Explore: every movie or show TMDB knows, by what the owner picks: popular, best rated or newest, and of a genre, decade,
# lowest score, US streaming service or original language. Seerr passes these to TMDB's discover.

EXPLORE_SORTS = {'popular': ('popularity.desc', 'popularity.desc'), 'top': ('vote_average.desc', 'vote_average.desc'),
                 'new': ('primary_release_date.desc', 'first_air_date.desc')}
LANGUAGES = ('en', 'hi', 'ko', 'ja', 'fr', 'es', 'it', 'de', 'zh', 'ta', 'te', 'ml', 'pt', 'sv', 'da', 'tr')
# The services to browse by, as each is called here and the spellings TMDB has used for it.
STREAMING = (('Netflix', ('netflix',)), ('Prime Video', ('amazonprimevideo',)), ('Apple TV', ('appletv', 'appletvplus')),
             ('Disney+', ('disneyplus',)), ('HBO Max', ('hbomax', 'max')), ('Hulu', ('hulu',)),
             ('Paramount+', ('paramountplus', 'paramountpluspremium', 'paramountpluswithshowtime', 'paramountplusessential')),
             ('Peacock', ('peacockpremium', 'peacock', 'peacockpremiumplus')), ('Crunchyroll', ('crunchyroll',)),
             ('MUBI', ('mubi',)), ('Criterion Channel', ('thecriterionchannel', 'criterionchannel')),
             ('Tubi', ('tubitv', 'tubi')))


# How many votes Best Rated asks for, the first of these to find two pages of titles: a movie's first fans rate it
# highest, and 5,000 votes are past them, but a small genre, an old decade or a language with a smaller audience on TMDB
# has few titles with as many.
BEST_RATED = {'movie': (5000, 1500, 300), 'tv': (500, 100)}


def explore(type, sort, genre, decade, rating, service, language, page):
    """One page of movies or shows. Best rated needs enough votes that the score means something (BEST_RATED). The first
    page also gives the streaming services to choose from."""
    app = seerr()
    movie = type == 'movie'
    dated = 'primaryReleaseDate' if movie else 'firstAirDate'
    today = datetime.date.today().isoformat()
    query = {'page': page, 'sortBy': EXPLORE_SORTS[sort][0 if movie else 1]}
    enough = BEST_RATED[type] if sort == 'top' else (0 if sort == 'popular' else 20 if movie else 10,)
    if rating:
        enough = [max(votes, 150) for votes in enough]
    if language and language != 'en':
        enough = [votes // 5 for votes in enough]
    if genre:
        query['genre'] = genre
    if decade:
        query[dated + 'Gte'], query[dated + 'Lte'] = f'{decade}-01-01', min(f'{decade + 9}-12-31', today)
    elif sort == 'new':
        query[dated + 'Lte'] = today      # Newest that is out, not what is announced.
    elif sort == 'top':     # A new release's first fans rate it highest: best rated waits until it has been out a while.
        query[dated + 'Lte'] = (datetime.date.today() - datetime.timedelta(days=120)).isoformat()
    if rating:
        query['voteAverageGte'] = rating
    if service:
        query.update(watchRegion='US', watchProviders=service)
    if language:
        query['language'] = language
    path = f"/discover/{'movies' if movie else 'tv'}"
    for votes in enough:
        if votes:
            query['voteCountGte'] = votes
        try:
            found = app.api.get(path + '?' + urllib.parse.urlencode(query))
        except ApiError:
            raise Refused('Seerr is not answering.') from None
        total = found.get('totalResults')
        if not isinstance(total, int) or total >= 40:
            break
    listed = found.get('results') if isinstance(found.get('results'), list) else []
    # What is on the person's services, when they hide it: not while they explore one service,
    # which is what they asked to see.
    # Deep pages are covered by the first five pages of them only.
    providers = '' if service else hidden_services()
    if providers:
        hide = on_services(app, path, query, min(page, 5), providers)
        listed = [r for r in listed if not isinstance(r, dict) or r.get('id') not in hide]
    pages = found.get('totalPages') if isinstance(found.get('totalPages'), int) else 1
    reply = {'results': titles([r for r in listed if isinstance(r, dict)], type), 'page': page,
             'pages': max(1, min(pages, 500))}
    if page == 1:
        reply['services'] = streaming_services(app, type)
    return reply


def streaming_services(app, type):
    """The main US streaming services, as {id, name, picture}, with TMDB's number for each. TMDB's own order puts
    stores and free channels among them, so the services and their order are these."""
    try:
        listed = app.api.exchange(f"/watchproviders/{'movies' if type == 'movie' else 'tv'}?watchRegion=US")[1]
    except ApiError:
        return []
    plain = lambda name: re.sub(r'\W', '', str(name or '')).lower()
    by_name = {}
    for provider in listed if isinstance(listed, list) else []:
        if isinstance(provider, dict) and media_id(provider.get('id')):
            by_name.setdefault(plain(provider.get('name')), provider)
    shown = []
    for name, spellings in STREAMING:
        provider = next((by_name[s] for s in spellings if s in by_name), None)
        if provider:
            shown.append({'id': provider['id'], 'name': name,
                          'picture': picture('https://image.tmdb.org/t/p/w342' + str(provider.get('logoPath') or ''))})
    return shown

# Discover: what is trending, popular and coming, more like what was watched last, and for one title its ratings,
# trailer, cast, where it streams and more like it. Seerr has these from TMDB, with Rotten Tomatoes' scores and a
# movie's IMDb rating. A show's IMDb rating comes from IMDb's own daily file, and a film's Letterboxd average from its
# Letterboxd page, read at most once a week. Every link goes to the site's own page, which the device opens.

IMDB_RATINGS = STATE / 'imdb-ratings.sqlite'
IMDB_FILE = 'https://datasets.imdbws.com/title.ratings.tsv.gz'
LETTERBOXD = STATE / 'letterboxd.json'
SAFARI = ('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) '
          'Version/18.0 Safari/605.1.15')
DAY = 86_400


def browse():
    """Discover's rows. A row whose list Seerr didn't give is empty; Seerr giving none of them is a refusal."""
    app = seerr()
    paths = {'trending': '/discover/trending', 'movies': '/discover/movies', 'shows': '/discover/tv',
             'comingMovies': '/discover/movies/upcoming', 'comingShows': '/discover/tv/upcoming'}

    def results(path):
        try:
            found = app.api.get(path + ('&' if '?' in path else '?') + 'page=1&language=en').get('results')
            return [r for r in found if isinstance(r, dict)] if isinstance(found, list) else []
        except ApiError:
            return None

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        lists = dict(zip(paths, pool.map(results, paths.values())))
        if all(found is None for found in lists.values()):
            raise Refused('Seerr is not answering.')
        try:
            watched = last_watched()
        except Exception:     # Jellyfin not answering: Discover still shows, without "Because you watched".
            watched = []
        services_found = pool.submit(streaming_services, app, 'movie')
        more = list(pool.map(lambda w: more_like(app, w[0], w[1]), watched))
    rows = {name: titles(found or [], {'movies': 'movie', 'comingMovies': 'movie', 'shows': 'tv',
                                                'comingShows': 'tv'}.get(name)) for name, found in lists.items()}
    # What is on the person's services, when they hide it: exactly for the popular rows, which are the first page of the
    # same query, and as far as the three most popular pages of each tell for the others.
    providers = hidden_services()
    if providers:
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            on = dict(zip(('movie', 'tv'), pool.map(lambda path: on_services(app, path, {'language': 'en'}, 3, providers),
                                                    ('/discover/movies', '/discover/tv'))))
        shown = lambda found: [t for t in found if t['id'] not in on[t['type']]]
        rows = {name: shown(found) for name, found in rows.items()}
        more = [shown(found) for found in more]
    today = datetime.date.today().isoformat()
    coming = sorted([t for t in rows['comingMovies'][:16] + rows['comingShows'][:8] if t.get('date', '') >= today],
                    key=lambda t: t['date'])
    return {'featured': [t for t in rows['trending'] if t.get('backdrop') and t.get('summary')][:5],
            'trending': rows['trending'], 'movies': rows['movies'], 'shows': rows['shows'], 'coming': coming,
            'charts': chart_summaries(kept_charts()), 'services': services_found.result(),
            'because': [{'type': kind, 'id': id, 'name': name, 'results': found}
                        for (kind, id, name), found in zip(watched, more) if found]}


def last_watched(count=2):
    """The movies and shows played last in Jellyfin, newest first, as (kind, TMDB number, name)."""
    key = jellyfin_key()
    user = jellyfin_user(key, 6)
    items = jellyfin(f'/Items?userId={user}&Recursive=true&IncludeItemTypes=Movie,Episode&SortBy=DatePlayed'
                     '&SortOrder=Descending&Limit=40&Fields=ProviderIds&EnableImages=false', token=key, timeout=6)['Items']
    items = [i for i in items if (i.get('UserData') or {}).get('LastPlayedDate')]
    shows = {s['Id']: s for s in jellyfin(f"/Items?userId={user}&ids={','.join({i['SeriesId'] for i in items if i.get('SeriesId')}) or 'none'}"
                                          '&Fields=ProviderIds&EnableImages=false', token=key, timeout=6)['Items']} \
        if any(i.get('SeriesId') for i in items) else {}
    found = []
    for item in items:
        kind, item = ('tv', shows.get(item.get('SeriesId'))) if item.get('Type') == 'Episode' else ('movie', item)
        tmdb = str(((item or {}).get('ProviderIds') or {}).get('Tmdb') or '')
        if tmdb.isdigit() and media_id(int(tmdb)) and (kind, int(tmdb)) not in [(k, i) for k, i, _ in found]:
            found.append((kind, int(tmdb), safe(item.get('Name') or '')[:200]))
    return found[:count]


def more_like(app, kind, id):
    """TMDB's recommendations for a title, or its similar titles when it has none."""
    for way in ('recommendations', 'similar'):
        try:
            found = app.api.get(f'/{kind}/{int(id)}/{way}?page=1&language=en').get('results') or []
        except ApiError:
            found = []
        shown = titles([r for r in found if isinstance(r, dict)], kind)
        if shown:
            return shown[:20]
    return []


def about(type, id):
    """What a title's page shows beside what the library knows: ratings with their pages, the trailer, cast, where it
    streams in the US and more like it. A part whose source doesn't answer is left out."""
    app = seerr()
    try:
        item = app.api.get(f'/{type}/{int(id)}')
    except ApiError:
        raise Refused('Seerr is not answering.') from None
    if item.get('id') != id:
        raise Refused('Seerr is not answering.')
    imdb = str(item.get('imdbId') or (item.get('externalIds') or {}).get('imdbId') or '')
    imdb = imdb if re.fullmatch(r'tt\d{1,10}', imdb) else None
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        scores = pool.submit(seerr_scores, app, type, id)
        film = pool.submit(letterboxd, id) if type == 'movie' else None
        more = pool.submit(more_like, app, type, id)
        rt, imdb_score = scores.result()
        if imdb and not imdb_score:
            imdb_score = imdb_rating(imdb)
        ratings = {'imdb': imdb and {**(imdb_score or {'score': None, 'votes': None}),
                                     'url': f'https://www.imdb.com/title/{imdb}/',
                                     'reviews': f'https://www.imdb.com/title/{imdb}/reviews/'},
                   'rottenTomatoes': rt, 'letterboxd': film and film.result()}
        shown = more.result()
    videos = [v for v in item.get('relatedVideos') or [] if isinstance(v, dict) and v.get('site') == 'YouTube'
              and re.fullmatch(r'[\w-]{6,20}', str(v.get('key') or ''))]
    trailer = next((v['key'] for v in videos if v.get('type') == 'Trailer'), next((v['key'] for v in videos if v.get('type') == 'Teaser'), None))
    us = next((p for p in item.get('watchProviders') or [] if isinstance(p, dict) and p.get('iso_3166_1') == 'US'), {})
    # The person's own streaming services first (Settings' Discover), and named apart, so
    # the page can say they have them.
    mine = set(kept_preferences()[0].get('services') or [])
    flat = [p for p in us.get('flatrate') or [] if isinstance(p, dict)]
    yours = [p for p in flat if p.get('id') in mine]
    runtime = item.get('runtime') if type == 'movie' else next(iter(item.get('episodeRunTime') or []), 0)
    return {
        'id': id, 'type': type, 'imdbId': imdb, 'ratings': ratings, 'trailer': trailer,
        'backdrop': picture('https://image.tmdb.org/t/p/w1280' + str(item.get('backdropPath') or '')),
        'runtime': runtime if isinstance(runtime, int) and 0 < runtime < 1000 else 0,
        'genres': [safe(g['name']) for g in item.get('genres') or [] if isinstance(g, dict) and isinstance(g.get('name'), str)][:6],
        'certification': certification(item, type), 'tagline': safe(str(item.get('tagline') or ''))[:200],
        'networks': [safe(n['name']) for n in item.get('networks') or [] if isinstance(n, dict) and isinstance(n.get('name'), str)][:3],
        'seasons': item.get('numberOfSeasons') if isinstance(item.get('numberOfSeasons'), int) else None,
        'streaming': streaming_names(yours + [p for p in flat if p not in yours]), 'yours': streaming_names(yours),
        'cast': [{'id': c['id'], 'name': safe(c.get('name') or '')[:100], 'character': safe(c.get('character') or '')[:100],
                  'picture': portrait(c)}
                 for c in ((item.get('credits') or {}).get('cast') or [])[:12] if isinstance(c, dict) and media_id(c.get('id'))],
        'more': shown}


# TMDB lists live TV and cable networks among subscriptions in the US; "Watch on YouTube TV" isn't what anyone means.
LIVE_TV = {'YouTube TV', 'Sling TV', 'Fubo', 'fuboTV', 'DIRECTV', 'DIRECTV STREAM', 'DirecTV', 'Philo', 'Frndly TV',
           'Hulu Live TV', 'Spectrum On Demand', 'Xfinity Stream', 'TNT', 'TBS', 'truTV', 'USA Network', 'FXNow',
           'Freeform', 'Adult Swim', 'AMC', 'Bravo', 'Syfy', 'E!', 'Oxygen', 'CNN', 'Cinemax'}
LIVE_KEYS = {re.sub(r'\W', '', name).lower() for name in LIVE_TV}     # TMDB writes "tru TV" as well as "truTV".


def streaming_names(providers):
    """The streaming services a title is on, once each: "HBO Max Amazon Channel" is HBO Max, and live TV is left out."""
    names = []
    for provider in providers:
        name = provider.get('name') if isinstance(provider, dict) else None
        if not isinstance(name, str):
            continue
        name = safe(re.sub(r'\s+(Amazon|Apple TV|Roku Premium)\s+Channel$', '', name).strip())
        if name and re.sub(r'\W', '', name).lower() not in LIVE_KEYS and 'Channel' not in name and name not in names:
            names.append(name)
    return names[:3]


def certification(item, kind):
    """The US rating: PG-13, TV-MA."""
    if kind == 'movie':
        dates = next((r.get('release_dates') or [] for r in (item.get('releases') or {}).get('results') or []
                      if isinstance(r, dict) and r.get('iso_3166_1') == 'US'), [])
        found = next((d.get('certification') for d in sorted(dates, key=lambda d: d.get('type') != 3)
                      if isinstance(d, dict) and d.get('certification')), '')
    else:
        found = next((r.get('rating') for r in (item.get('contentRatings') or {}).get('results') or []
                      if isinstance(r, dict) and r.get('iso_3166_1') == 'US'), '')
    return safe(str(found or ''))[:10]


def seerr_scores(app, kind, id):
    """Rotten Tomatoes' scores with their page, and a movie's IMDb rating, as Seerr gives them."""
    try:
        found = app.api.get(f'/movie/{int(id)}/ratingscombined') if kind == 'movie' else {'rt': app.api.get(f'/tv/{int(id)}/ratings')}
    except ApiError:
        return None, None
    rt, imdb = found.get('rt') or {}, found.get('imdb') or {}
    score = lambda v: v if isinstance(v, int) and 0 <= v <= 100 else None
    url = str(rt.get('url') or '')
    tomatoes = None
    if re.fullmatch(r'https://www\.rottentomatoes\.com/(m|tv)/[\w-]+/?', url) and score(rt.get('criticsScore')) is not None:
        tomatoes = {'critics': rt['criticsScore'], 'criticsRating': safe(str(rt.get('criticsRating') or ''))[:30],
                    'audience': score(rt.get('audienceScore')), 'audienceRating': safe(str(rt.get('audienceRating') or ''))[:30],
                    'url': url.rstrip('/'), 'reviews': url.rstrip('/') + '/reviews' if '/m/' in url else url.rstrip('/')}
    rating, votes = imdb.get('criticsScore'), imdb.get('criticsScoreCount')     # Seerr names IMDb's user rating so.
    imdb_score = {'score': round(float(rating), 1), 'votes': votes if isinstance(votes, int) and votes >= 0 else None} \
        if isinstance(rating, (int, float)) and 0 < rating <= 10 else None
    return tomatoes, imdb_score


def imdb_rating(id):
    """A title's rating and votes in IMDb's daily file, kept here as a database. A day old, it is fetched again in the
    background, and today's lookups use yesterday's."""
    try:
        age = time.time() - IMDB_RATINGS.stat().st_mtime
    except OSError:
        age = None
    if age is None or age > DAY:
        with contextlib.suppress(OSError):
            subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--imdb'], stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    if age is None:
        return None
    try:
        with contextlib.closing(sqlite3.connect(f'file:{urllib.parse.quote(str(IMDB_RATINGS))}?mode=ro', uri=True, timeout=5)) as db:
            row = db.execute('select rating, votes from ratings where id = ?', (int(id[2:]),)).fetchone()
    except sqlite3.Error:
        return None
    return row and {'score': row[0], 'votes': row[1]}


def refresh_imdb():
    """Fetches IMDb's ratings file into a new database beside the old one, then swaps it in. One at a time; after a
    failure the old one is kept for another hour."""
    STATE.mkdir(parents=True, exist_ok=True)
    with open(STATE / 'imdb-ratings.lock', 'w') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return
        with contextlib.suppress(OSError):
            if time.time() - IMDB_RATINGS.stat().st_mtime < DAY:
                return     # Another one just finished.
        work = STATE / 'imdb-ratings.sqlite.new'
        with contextlib.suppress(OSError):
            work.unlink()
        try:
            request = urllib.request.Request(IMDB_FILE, headers={'User-Agent': 'media-manager'})
            with urllib.request.urlopen(request, timeout=120) as response, gzip.GzipFile(fileobj=response) as data, \
                    contextlib.closing(sqlite3.connect(work)) as db:
                db.execute('create table ratings (id integer primary key, rating real not null, votes integer not null)')
                rows = (line.split(b'\t') for line in data if line.startswith(b'tt'))
                db.executemany('insert or replace into ratings values (?, ?, ?)',
                               ((int(r[0][2:]), float(r[1]), int(r[2])) for r in rows if len(r) == 3))
                count = db.execute('select count(*) from ratings').fetchone()[0]
                db.commit()
            if count < 100_000:
                raise ValueError('too few ratings')
            os.replace(work, IMDB_RATINGS)
        except Exception:
            with contextlib.suppress(OSError):
                work.unlink()
            with contextlib.suppress(OSError):
                os.utime(IMDB_RATINGS, (time.time() - DAY + 3600,) * 2)


def letterboxd(tmdb):
    """A film's Letterboxd page and average rating. Its page is read at most once a week, once a day while it has no
    rating yet, and after a failure not for six hours; meanwhile the link goes through Letterboxd's own TMDB redirect."""
    key, now = str(int(tmdb)), time.time()
    try:
        kept = json.loads(LETTERBOXD.read_text())
    except (OSError, ValueError):
        kept = {}
    entry = kept.get(key) if isinstance(kept, dict) else None
    wait = None if not isinstance(entry, dict) else 7 * DAY if entry.get('score') else DAY if entry.get('read') else 6 * 3600
    fresh = paced_letterboxd(tmdb) if wait is None or now - (entry.get('at') or 0) > wait else None
    if fresh is not None:
        entry = fresh | {'at': now}
        try:
            kept = json.loads(LETTERBOXD.read_text())
        except (OSError, ValueError):
            kept = {}
        kept = dict(sorted((kept if isinstance(kept, dict) else {}).items(), key=lambda kv: -(kv[1].get('at') or 0))[:4999])
        kept[key] = entry
        with contextlib.suppress(OSError):
            with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
                json.dump(kept, file)
            os.replace(file.name, LETTERBOXD)
    entry = entry if isinstance(entry, dict) else {}
    if entry.get('read') and not entry.get('url'):
        return None     # Letterboxd doesn't have this film.
    url = entry.get('url') or f'https://letterboxd.com/tmdb/{int(tmdb)}/'
    return {'score': entry.get('score'), 'votes': entry.get('votes'), 'reviewCount': entry.get('reviewCount'), 'url': url,
            'reviews': url + 'reviews/by/activity/' if entry.get('url') else url}


def paced_letterboxd(tmdb):
    """Letterboxd read by one helper at a time, two seconds apart at least. None when another has held it for ten
    seconds: the page then shows the link alone, and the next page asks again."""
    with site_turn('letterboxd') as turn:
        return read_letterboxd(tmdb) if turn else None


@contextlib.contextmanager
def site_turn(site, wait=10, gap=2):
    """Gives True once no other helper is asking `site` (its lock file names it) and the last call was `gap` seconds
    ago; False after `wait` seconds of another holding it. A page someone has open goes before a sweep, which can wait
    a minute or more: two sweeps taking turns could keep the page waiting until it gave up."""
    lock_path, waiting = STATE / f'{site}.lock', STATE / f'{site}.waiting'     # Touched while a page waits.
    is_sweep = wait >= 60

    def page_waits():
        with contextlib.suppress(OSError):
            return abs(time.time() - waiting.stat().st_mtime) < 1     # Not one from before the clock was set back.
        return False

    with open(lock_path, 'a+') as lock:
        deadline = time.time() + wait
        while True:
            with contextlib.suppress(BlockingIOError):
                if not is_sweep or not page_waits():
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
            if time.time() > deadline:
                yield False
                return
            if not is_sweep:
                with contextlib.suppress(OSError):
                    waiting.touch()
            time.sleep(0.2)
        used = os.fstat(lock.fileno())     # Empty until a first call, so a lock made just now doesn't wait.
        since = time.time() - used.st_mtime
        if 0 <= since < gap and used.st_size:
            time.sleep(gap - since)
        try:
            yield True
        finally:
            with contextlib.suppress(OSError):
                if not used.st_size:
                    lock.write('.')
                    lock.flush()
                os.utime(lock_path)


def read_letterboxd(tmdb):
    """Letterboxd's page for a TMDB number: its address once redirected, and the rating in its structured data."""
    request = urllib.request.Request(f'https://letterboxd.com/tmdb/{int(tmdb)}/', headers={
        'User-Agent': SAFARI, 'Accept': 'text/html', 'Accept-Language': 'en-US,en;q=0.9'})
    try:
        with urllib.request.urlopen(request, timeout=8) as response:
            final, page = response.geturl(), response.read(3_000_000).decode('utf-8', 'replace')
    except Exception:
        return {'read': False}
    if not re.fullmatch(r'https://letterboxd\.com/film/[\w-]+/', final):
        return {'read': True, 'url': None}     # A TMDB number Letterboxd doesn't know lands on another page.
    found = {'read': True, 'url': final}
    data = re.search(r'<script type="application/ld\+json">(.*?)</script>', page, re.S)
    try:
        rating = json.loads(re.sub(r'/\*.*?\*/', '', data[1], flags=re.S)).get('aggregateRating') or {} if data else {}
    except (ValueError, AttributeError):
        rating = {}
    value, votes, reviews = rating.get('ratingValue'), rating.get('ratingCount'), rating.get('reviewCount')
    if isinstance(value, (int, float)) and 0 < value <= 5:
        found |= {'score': round(float(value), 2), 'votes': votes if isinstance(votes, int) else None,
                  'reviewCount': reviews if isinstance(reviews, int) else None}
    return found


# Top lists. IMDb's Top 250 as Letterboxd member Dave keeps it (IMDb's own chart is behind a challenge page), Letterboxd's
# own Top 500 films, and Rotten Tomatoes' 300 best movies of all time. Each title is
# matched to TMDB once, by its title and year through Seerr, or for a Letterboxd film from its page. Read again weekly in
# the background; a list that can't be read, or comes back short, keeps its last copy.

CHARTS = STATE / 'charts.json'
CHART_LISTS = {     # Each list's name, the site its copy is read from, and where.
    'imdb': ('IMDb Top 250', 'letterboxd', 'https://letterboxd.com/dave/list/imdb-top-250/'),
    'letterboxd': ('Letterboxd Top 500', 'letterboxd', 'https://letterboxd.com/official/list/letterboxds-top-500-films/'),
    'rottenTomatoes': ('Rotten Tomatoes 300 Best', 'rottenTomatoes',
                       'https://editorial.rottentomatoes.com/guide/best-movies-of-all-time/'),
}
WEEK = 7 * DAY


def kept_charts():
    """The lists as last read. Starts a fresh read in the background when one is a week old, at most once a day."""
    try:
        kept = json.loads(CHARTS.read_text())
    except (OSError, ValueError):
        kept = {}
    kept = kept if isinstance(kept, dict) else {}
    lists, now = kept.get('lists') or {}, time.time()
    stale = any(now - ((lists.get(key) or {}).get('at') or 0) > WEEK for key in CHART_LISTS)
    if stale and now - (kept.get('tried') or 0) > DAY:
        with contextlib.suppress(OSError):
            subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--charts'], stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    return kept


def chart_summaries(kept):
    """Discover's Top Lists row: each list that has been read, with its first few posters."""
    shown = []
    for key, (name, _, _) in CHART_LISTS.items():
        found = (kept.get('lists') or {}).get(key)
        if not isinstance(found, dict) or not found.get('items'):
            continue
        posters = [picture('https://image.tmdb.org/t/p/w342' + str(((kept.get('titles') or {}).get(str(row['id'])) or {}).get('posterPath') or ''))
                   for row in found['items'][:8]]
        shown.append({'id': key, 'name': name, 'count': len(found['items']),
                      'pictures': [p for p in posters if p][:4]})
    return shown


def chart(list):
    """One top list in its order, each title with its place and, from Rotten Tomatoes, its Tomatometer."""
    kept = kept_charts()
    found = (kept.get('lists') or {}).get(list)
    if not isinstance(found, dict) or not found.get('items'):
        raise Refused('This list is still being put together. Try again in a few minutes.')
    app = seerr()
    known = seerr_movies(app)
    stored, places, items = kept.get('titles') or {}, {}, []
    for place, row in enumerate(found['items'], 1):
        item = stored.get(str(row['id']))
        if isinstance(item, dict) and row['id'] not in places:
            # The list's own place, so one title that wasn't matched doesn't move those after it up.
            places[row['id']] = (row.get('rank') if isinstance(row.get('rank'), int) else place, row.get('score'))
            items.append({**item, 'mediaInfo': known.get(row['id'])})
    shown = titles(items, 'movie')
    for title in shown:
        title['rank'], score = places.get(title['id'], (None, None))
        if isinstance(score, int):
            title['tomatometer'] = score
    name, _, url = CHART_LISTS[list]
    return {'id': list, 'name': name, 'url': url, 'updated': int(found.get('at') or 0), 'results': shown}


def seerr_movies(app):
    """What Seerr knows of each movie, by TMDB number: in the library, requested or neither."""
    known = {}
    for page in range(10):
        try:
            found = app.api.get(f'/media?take=500&skip={page * 500}&sort=added')
        except ApiError:
            break
        listed = found.get('results') if isinstance(found.get('results'), list) else []
        for info in listed:
            if isinstance(info, dict) and info.get('mediaType') == 'movie' and media_id(info.get('tmdbId')):
                known[info['tmdbId']] = info
        if len(listed) < 500:
            break
    return known


def refresh_charts():
    """Reads each list that is a week old, matching the titles not seen before. One at a time, at most once a day."""
    STATE.mkdir(parents=True, exist_ok=True)
    with open(STATE / 'charts.lock', 'w') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return
        try:
            kept = json.loads(CHARTS.read_text())
        except (OSError, ValueError):
            kept = {}
        kept = kept if isinstance(kept, dict) else {}
        if time.time() - (kept.get('tried') or 0) < DAY:
            return     # Another one just finished.
        kept['tried'] = time.time()
        for part in ('lists', 'titles', 'matched'):
            kept[part] = kept.get(part) if isinstance(kept.get(part), dict) else {}
        save_charts(kept)
        app = seerr()
        for key, (name, source, url) in CHART_LISTS.items():
            if time.time() - ((kept['lists'].get(key) or {}).get('at') or 0) < WEEK:
                continue
            try:
                rows = letterboxd_list(url) if source == 'letterboxd' else rotten_list(url)
            except Exception:
                rows = []
            if len(rows) < 100:
                continue     # The page changed or didn't answer: the last copy stays.
            items = []
            for slug, title_, year, score, place in rows:
                mark = ('lb:' if source == 'letterboxd' else 'rt:') + slug
                id = kept['matched'].get(mark)
                if id is None or (id and str(id) not in kept['titles']):
                    item = chart_match(app, title_, year, slug if source == 'letterboxd' else None)
                    id = item['id'] if item else 0
                    if item:
                        kept['titles'][str(id)] = {k: v for k, v in item.items() if k != 'mediaInfo'}
                    kept['matched'][mark] = id
                if id:
                    items.append({'id': id, 'rank': place, **({'score': score} if isinstance(score, int) else {})})
            kept['lists'][key] = {'at': time.time(), 'items': items}
            save_charts(kept)


def save_charts(kept):
    with contextlib.suppress(OSError):
        with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
            json.dump(kept, file)
        os.replace(file.name, CHARTS)


def read_page(url):
    request = urllib.request.Request(url, headers={'User-Agent': SAFARI, 'Accept': 'text/html',
                                                   'Accept-Language': 'en-US,en;q=0.9'})
    with urllib.request.urlopen(request, timeout=20) as response:
        return response.read(8_000_000).decode('utf-8', 'replace')


def letterboxd_list(url):
    """A Letterboxd list's films in order, as (slug, title, year, None), a page of 100 at a time, three seconds apart."""
    films, seen = [], set()
    for page in range(1, 8):
        with site_turn('letterboxd', wait=60, gap=3) as turn:
            if not turn:
                return []
            text = read_page(url if page == 1 else f'{url}page/{page}/')
        found = 0
        for tag in re.findall(r'<[^<>]*\bdata-item-slug="[^"]*"[^<>]*>', text):
            slug = re.search(r'\bdata-item-slug="([a-z0-9-]{1,200})"', tag)
            named = re.search(r'\bdata-item-name="([^"]{1,300})"', tag)
            dated = named and re.fullmatch(r'(.+?)\s+\((\d{4})\)', html.unescape(named[1]).strip())
            if slug and dated and slug[1] not in seen:
                seen.add(slug[1])
                films.append((slug[1], dated[1], int(dated[2]), None, len(films) + 1))
                found += 1
        if found < 100:
            break
    return films


def rotten_list(url):
    """Rotten Tomatoes' editorial list in order, as (slug, title, year, Tomatometer, place), from its table's rows. The
    Tomatometer comes before the title in each row; a few rows hold only their place, which the next ones keep."""
    rows, seen, place = [], set(), 0
    pattern = (r'href="https://www\.rottentomatoes\.com/m/([\w-]{1,200})/?"[^>]*>\s*([^<]{1,300}?)\s*</a>'
               r'(?:\s*<[^>]+>)*\s*\((\d{4})\)')
    for row in re.findall(r'<tr\b[^>]*>(.*?)</tr>', read_page(url), re.S):
        found = re.search(pattern, row)
        # The row's own number when it has one that follows on, otherwise the next.
        number = re.search(r'>\s*#?(\d{1,4})\.?\s*<', row)
        if found or number:
            place = int(number[1]) if number and place < int(number[1]) <= place + 5 else place + 1
        if not found or found[1] in seen:
            continue
        seen.add(found[1])
        score = re.search(r'tMeterScore">\s*(\d{1,3})%', row)
        rows.append((found[1], html.unescape(found[2]).strip(), int(found[3]),
                     int(score[1]) if score and int(score[1]) <= 100 else None, place))
    return rows


def chart_match(app, title_, year, slug=None):
    """Seerr's movie for a title and year: the same name and year first, then (not for Letterboxd) the same year, then
    a year either side with the same name. A Letterboxd film not found that way is looked up by the TMDB number on its
    own page."""
    plain = lambda text: re.sub(r'\W', '', unicodedata.normalize('NFKD', str(text or ''))).lower()
    try:
        found = app.api.get('/search?' + urllib.parse.urlencode({'query': title_, 'page': 1, 'language': 'en'},
                                                                 quote_via=urllib.parse.quote))     # Seerr refuses a + for a space.
        listed = [r for r in found.get('results') or [] if isinstance(r, dict) and r.get('mediaType') == 'movie'
                  and media_id(r.get('id')) and not r.get('adult')]
    except ApiError:
        listed = []
    year_of = lambda r: int(date_of(r)[:4]) if date_of(r) else None
    same = lambda r: plain(title_) in (plain(r.get('title')), plain(r.get('originalTitle')))
    tests = [lambda r: year_of(r) == year and same(r)]
    if not slug:     # A Letterboxd film's page gives its TMDB number, surer than any film of that year by another name.
        tests.append(lambda r: year_of(r) == year)
    tests.append(lambda r: year_of(r) in (year - 1, year + 1) and same(r))
    for test in tests:
        hit = next((r for r in listed if test(r)), None)
        if hit:
            return hit
    if slug:
        with site_turn('letterboxd', wait=60, gap=3) as turn:
            text = read_page(f'https://letterboxd.com/film/{slug}/') if turn else ''
        tmdb = re.search(r'\bdata-tmdb-id="(\d{1,10})"', text)
        if tmdb and media_id(int(tmdb[1])):
            try:
                item = app.api.get(f'/movie/{int(tmdb[1])}')
            except ApiError:
                return None
            return item if item.get('id') == int(tmdb[1]) else None
    return None


# Books, through Shelfmark

# Where Shelfmark looks for each format's copies: settings' shelfmark.sources where setup set it up (Prowlarr's sites for
# both), else ebooks through Prowlarr and audiobooks from AudiobookBay, as a Shelfmark set up by hand had them.
SOURCES = {'ebook': 'prowlarr', 'audiobook': 'audiobookbay', **((SETTINGS.get('shelfmark') or {}).get('sources') or {})}


SHELFMARK = (SETTINGS.get('shelfmark') or {}).get('url')


def shelfmark():
    """A call to Shelfmark, signed in."""
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))

    def api(path, data=None, method=None):
        body = json.dumps(data).encode() if data is not None else None
        request = urllib.request.Request(SHELFMARK + path, data=body, method=method, headers={'Content-Type': 'application/json'})
        with opener.open(request, timeout=180) as response:
            return json.load(response)

    if not api('/api/auth/login', SETTINGS['shelfmark']['login']).get('success'):
        raise RuntimeError('Shelfmark login failed')
    return api


def cover_source(link):
    """Shelfmark's cover links carry the original one, encoded."""
    encoded = urllib.parse.parse_qs(urllib.parse.urlsplit(link or '').query).get('url', [''])[0]
    try:
        return base64.urlsafe_b64decode(encoded + '=' * (-len(encoded) % 4)).decode()
    except ValueError:
        return ''


def cover_link(book):
    """The link Shelfmark gave for this cover, rebuilt from its ID."""
    if not book['picture']:
        return None
    original = f"https://covers.openlibrary.org/b/id/{book['picture'].removeprefix('openlibrary:')}-L.jpg"
    return (f"/requests/api/covers/{book['provider']}_{book['id']}?"
            + urllib.parse.urlencode({'url': base64.urlsafe_b64encode(original.encode()).decode()}))


def book_search(query):
    found = shelfmark()('/api/metadata/search?' + urllib.parse.urlencode({'query': query.strip(), 'limit': 30}))
    return {'books': [{'provider': b['provider'], 'id': b['provider_id'], 'title': b.get('title') or 'Untitled',
                       'authors': b.get('authors') or [], 'year': str(b.get('publish_year') or ''),
                       'picture': picture(cover_source(b.get('cover_url')))}
                      for b in found.get('books', []) if b.get('provider') and b.get('provider_id')]}


def release_id(release):
    return hashlib.sha256(f"{release['source']}\n{release['source_id']}".encode()).hexdigest()


def find_releases(api, provider, id, title, author, format, picture=None):
    query = {'title': title, 'author': author, 'source': SOURCES[format], 'content_type': format,
             'provider': provider, 'book_id': id}
    return [r for r in api('/api/releases?' + urllib.parse.urlencode(query)).get('releases', [])
            if r.get('source') == SOURCES[format] and r.get('source_id')]


def book_releases(**book):
    return {'releases': [{'id': release_id(r), 'title': safe(r.get('title') or ''), 'format': r.get('format') or '',
                          'language': r.get('language') or '', 'size': r.get('size') or '',
                          'seeders': int(r.get('seeders') or 0), 'indexer': r.get('indexer') or ''}
                         for r in find_releases(shelfmark(), **book)]}


def book_order(release, book):
    """The whole release as Shelfmark returned it, with the chosen book's details, as its own page sends it."""
    return {**release, 'title': book['title'], 'author': book['author'], 'content_type': book['format'],
            'preview': cover_link(book)}


def book_download(release, **book):
    api = shelfmark()
    # The release's links stay here, so find it again instead of sending them to the app.
    chosen = next((r for r in find_releases(api, **book) if release_id(r) == release), None)
    if not chosen:
        raise Refused('That release is no longer listed. Search again. Nothing was downloaded.')
    api('/api/releases/download', book_order(chosen, book))


def books():
    status, removed = shelfmark()('/api/status'), removed_books()
    names = {'queued': 'Queued', 'resolving': 'Finding the download', 'locating': 'Finding the files',
             'downloading': 'Downloading', 'complete': 'In your library', 'error': 'Failed', 'cancelled': 'Cancelled'}
    return {'books': [{'id': id, 'title': safe(task.get('title') or 'Book'),
                       'author': safe(task.get('author') or ''), 'status': names[group],
                       'picture': picture(cover_source(task.get('preview'))),
                       'state': group, 'format': 'audiobook' if 'audio' in str(task.get('content_type') or '') else 'ebook',
                       'progress': fraction(task.get('progress')), 'added': added_time(task),
                       'reason': why_unfinished(task) if group in UNFINISHED else ''}
                      for group in names for id, _, task in book_tasks(status, group)
                      if group not in UNFINISHED or removed.get(id) != added_time(task)]}


UNFINISHED = ('error', 'cancelled')     # How a book's download ends without the book.
REMOVED_BOOKS = STATE / 'removed-books.json'     # Unfinished ones the person took off the list, and when each was asked for.


def book_tasks(status, group):
    """Shelfmark's downloads in one state, each as (the ID the apps know it by, Shelfmark's own, what it says)."""
    return [(hashlib.sha256(str(key).encode()).hexdigest(), str(key), task) for key, task in (status.get(group) or {}).items()
            if isinstance(task, dict)]


def added_time(task):
    return float(task.get('added_time') or 0)


# A link, an address, a path, or a word that comes before a password or a key.
NOT_FOR_THE_APPS = re.compile(r'(?i)://|magnet:|api_?key|pass(key|word|_)|token|secret|auth|host=|\?\S+=|/\S+/|\d+\.\d+\.\d+\.\d+')


def why_unfinished(task):
    """Shelfmark's own words, or '' when they hold something that stays on the server, or run on as an error of Python's does."""
    words = safe(task.get('status_message') or '')
    return '' if len(words) > 160 or NOT_FOR_THE_APPS.search(words) else words


def unfinished_book(status, id):
    found = next((task for group in UNFINISHED for task in book_tasks(status, group) if task[0] == id), None)
    if not found:
        raise Refused('That book is no longer among the ones that failed. Nothing was changed.')
    return found


def book_retry(id):
    """Has Shelfmark try the same copy again."""
    api = shelfmark()
    _, key, _ = unfinished_book(api('/api/status'), id)
    try:
        api(f"/api/download/{urllib.parse.quote(key, safe='')}/retry", {})
    except urllib.error.HTTPError as error:
        if error.code in (404, 405, 409):     # One it can't try again, or a Shelfmark from before it could.
            raise Refused('Shelfmark can’t try this copy again. Choose another one on the book’s page in Discover.') from None
        raise
    keep_removed(lambda removed: {i: at for i, at in removed.items() if i != id})     # It may fail again, and shows then.


def removed_books():
    try:
        kept = json.loads(REMOVED_BOOKS.read_text())
    except (OSError, ValueError):
        kept = {}
    return kept if isinstance(kept, dict) else {}


def book_remove(id):
    """Takes an unfinished book off the list. Shelfmark keeps it for a while and can't be told to forget one, so it's
    left out here, until the book is asked for again."""
    status = shelfmark()('/api/status')
    _, _, task = unfinished_book(status, id)
    listed = {i for group in UNFINISHED for i, _, _ in book_tasks(status, group)}
    keep_removed(lambda removed: {**{i: at for i, at in removed.items() if i in listed}, id: added_time(task)})


def keep_removed(change):
    with REMOVED_BOOKS.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        removed = removed_books()
        kept = change(removed)
        if kept == removed:
            return
        with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
            json.dump(kept, file)
        os.replace(file.name, REMOVED_BOOKS)


def fraction(progress):
    """Shelfmark counts progress to 100."""
    try:
        return min(max(float(progress or 0) / 100, 0.0), 1.0)
    except (TypeError, ValueError):
        return 0.0


# The book library, read from Audiobookshelf. One entry per book, whichever formats and folders it has.

LIBRARY_CACHE = STATE / 'book-library.json'
LIBRARY_AGE = 120     # Audiobookshelf allows 40 logins in 10 minutes, shared by everything on the server.
AN_ITEM = re.compile(r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}')


@contextlib.contextmanager
def audiobookshelf(timeout=15):
    """A call to Audiobookshelf, signed in. Signs out again, so no session is left behind."""
    def call(path, body=None, headers=None, method=None):
        request = urllib.request.Request(AUDIOBOOKSHELF + path, None if body is None else json.dumps(body).encode(),
                                         {'Content-Type': 'application/json', **(headers or {})}, method=method)
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.read(50_000_000)

    user = json.loads(call('/login', SETTINGS['audiobookshelf']['login'], {'x-return-tokens': 'true'}))['user']
    signed_in = {'Authorization': 'Bearer ' + user['accessToken']}
    try:
        yield lambda path, body=None, method=None: call(path, body, signed_in, method)
    finally:
        with contextlib.suppress(OSError):
            call('/logout', {}, {'x-refresh-token': user.get('refreshToken') or ''})


def audiobookshelf_items(progress=None):
    """Every item in its book libraries, in full, and, into `progress` if given, the owner's place in each item they started,
    under the same sign-in."""
    with audiobookshelf() as call:
        items = []
        for library in json.loads(call('/api/libraries'))['libraries']:
            if library.get('mediaType') == 'book':
                listed = json.loads(call(f"/api/libraries/{library['id']}/items?limit=0"))['results']
                if listed:
                    items += json.loads(call('/api/items/batch/get', {'libraryItemIds': [i['id'] for i in listed]}))['libraryItems']
        if progress is not None:
            progress.update({p['libraryItemId']: p for p in json.loads(call('/api/me')).get('mediaProgress') or []
                             if p.get('libraryItemId') and not p.get('episodeId')})
        return items


def words(text):
    """Lower case, without accents or punctuation, so spellings of one name compare equal."""
    text = ''.join(c for c in unicodedata.normalize('NFKD', text or '') if not unicodedata.combining(c))
    return ' '.join(re.findall(r'[^\W_]+', text.casefold().replace('&', ' and ')))


def given_name_first(name):
    """'Doyle, Arthur Conan' as 'Arthur Conan Doyle'. A suffix after the comma, as in 'King, Jr.', stays."""
    name = ' '.join(name.split())
    last, comma, first = name.partition(', ')
    if comma and first and ',' not in first and not re.fullmatch(r'(?i)(jr|sr|i+|iv|phd|md)\.?', first):
        return f'{first} {last}'
    return name


def people(names):
    """'Cixin Liu & Liu, Cixin' as one person. Order kept, repeats dropped."""
    found = {}
    for name in names:
        for one in re.split(r'\s*(?:&|;)\s*', name or ''):
            if words(one):
                found.setdefault(words(given_name_first(one)), given_name_first(one))
    return list(found.values())


def library_entry(item, progress=None):
    """What one Audiobookshelf item holds, field by field, and where the owner is in its audiobook: `heard` is when
    they last listened, or 0 if they took it off Continue Listening. Paths, inodes and author ids stay here; the item's id goes."""
    media, about = item.get('media') or {}, (item.get('media') or {}).get('metadata') or {}
    place = (progress or {}).get(item['id']) or {}
    title, _, rest = str(about.get('title') or 'Untitled').partition(':')
    audio = [f for f in media.get('audioFiles') or [] if not f.get('exclude')]
    ebook = media.get('ebookFile')
    series = next((s for s in about.get('series') or [] if s.get('name')), {})
    volume = re.sub(r'\.0+$', '', str(series.get('sequence') or '').strip())
    year = str(about.get('publishedYear') or '')
    return {
        'id': item['id'], 'title': title.strip() or 'Untitled', 'subtitle': str(about.get('subtitle') or rest).strip(),
        'authors': people([a.get('name') for a in about.get('authors') or []] or [about.get('authorName')]),
        'year': year if re.fullmatch(r'\d{1,4}', year) else '',
        'series': str(series.get('name') or ''), 'volume': '' if volume == '0' else volume,
        'ebook': {'item': item['id'], 'size': int((ebook.get('metadata') or {}).get('size') or 0)} if ebook else None,
        'audiobook': {'item': item['id'], 'size': sum(int((f.get('metadata') or {}).get('size') or 0) for f in audio),
                      'duration': float(media.get('duration') or 0),
                      'narrators': people(about.get('narrators') or []),
                      'place': float(place.get('currentTime') or 0), 'finished': bool(place.get('isFinished')),
                      'heard': 0 if place.get('hideFromContinueListening') else float(place.get('lastUpdate') or 0) / 1000}
                     if audio else None,
        'added': float(item.get('addedAt') or 0) / 1000,
        'cover': bool(media.get('coverPath'))}


def same_book(one, other):
    """Same author and same title, where a subtitle counts only when both have one. Never two volumes."""
    if not {words(a) for a in one['authors']} & {words(a) for a in other['authors']}:
        return False
    if one['volume'] and other['volume'] and one['volume'] != other['volume']:
        return False
    if words(one['title']) != words(other['title']):
        return False
    return not (one['subtitle'] and other['subtitle']) or words(one['subtitle']) == words(other['subtitle'])


def merge_books(entries):
    """Groups entries that are the same book. An entry joins a group only if it is the same book as every
    entry in it. Titles without a subtitle come last, and join a group only when exactly one fits."""
    groups = []
    for entry in sorted(entries, key=lambda e: (not e['subtitle'], e['added'], e['id'])):
        fits = [g for g in groups if all(same_book(entry, other) for other in g)]
        if len(fits) == 1:
            fits[0].append(entry)
        else:
            groups.append([entry])
    books = []
    for group in groups:
        first = group[0]
        ebooks = [e['ebook'] for e in group if e['ebook']]
        audio = max((e['audiobook'] for e in group if e['audiobook']), key=lambda a: a['duration'], default=None)
        covered = next((e['id'] for e in group if e['cover']), None)
        books.append({
            'id': first['id'], 'items': [e['id'] for e in group], 'title': first['title'],
            'subtitle': next((e['subtitle'] for e in group if e['subtitle']), ''),
            'authors': people([a for e in group for a in e['authors']]),
            'year': next((e['year'] for e in group if e['year']), ''),
            'series': next((e['series'] for e in group if e['series']), ''),
            'volume': next((e['volume'] for e in group if e['series']), ''),
            'ebook': max(ebooks, key=lambda b: b['size']) if ebooks else None, 'audiobook': audio,
            'added': min(e['added'] for e in group), 'picture': 'library:' + covered if covered else None})
    return books


def book_library():
    """Read at most once every two minutes, whichever Mac asks, and a failed read counts too, so polling never
    runs into Audiobookshelf's sign-in limit. One reader at a time, so a burst signs in once. Older than that, a copy
    read within a day is answered at once and read again in the background (read ahead), and a read that fails keeps it."""
    with LIBRARY_CACHE.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        good = None
        with contextlib.suppress(OSError, ValueError, KeyError, TypeError):
            cached = json.loads(LIBRARY_CACHE.read_text())
            age = time.time() - cached['time']
            if 0 <= age < LIBRARY_AGE and 'about' in cached:
                if cached['reply'] is None:
                    raise Refused('Audiobookshelf isn’t answering.')
                return cached['reply']
            if 0 <= age < DAY and 'about' in cached and isinstance(cached['reply'], dict):
                good = cached['reply']
                if not REFRESHING:
                    read_again({'action': 'bookLibrary'})
                    return good
        try:
            progress = {}
            items = audiobookshelf_items(progress)
            reply = {'books': merge_books([library_entry(i, progress) for i in items
                                           if not i.get('isMissing') and not i.get('isInvalid')])}
            files = {i['id']: item_files(i) for i in items if not i.get('isMissing') and not i.get('isInvalid')}
            about = books_about(reply['books'], {i['id']: i for i in items})
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            reply, files, about = None, {}, {}
        if reply is None and good is not None:
            return good
        with tempfile.NamedTemporaryFile('w', dir=LIBRARY_CACHE.parent, delete=False) as file:
            json.dump({'time': time.time(), 'reply': reply, 'files': files, 'about': about}, file)
        os.replace(file.name, LIBRARY_CACHE)
        if reply is None:
            raise Refused('Audiobookshelf isn’t answering.')
        return reply


REVIEW_SOURCE = re.compile(r'(?m)^((?:From |An )?(?:Publishers Weekly|Booklist|Library Journal|School Library Journal|'
                           r'Kirkus Reviews|Amazon\.com Review|Amazon Review|Starred Review|Review))(?=[A-Z])')


def book_genres(metadata):
    """A book's genres from all its items, once each: "Fiction - Science Fiction" counts as Fiction and Science Fiction,
    and neither "General" nor a subject code, as "PSY039000", is one."""
    genres = {}
    for m in metadata:
        for genre in m.get('genres') or []:
            for part in re.split(r'\s+[-/]\s+|\s*[>,;]\s*', str(genre)):
                part = ' '.join(part.split())
                if part and part.lower() != 'general' and not re.fullmatch(r'[A-Z]{3}\d{6}', part):
                    genres.setdefault(part.lower(), part)
    return list(genres.values())[:6]


def plain_text(text, longest=6000):
    """A description as Audiobookshelf keeps it, often HTML from Audible or Google, as plain paragraphs. A bold
    heading run into the next word ("<b>From Publishers Weekly</b>The…") ends its line, a leading "Summary:" goes,
    and a few words alone, such as a series' name, aren't a description."""
    text = re.sub(r'(?i)<br\s*/?>|</(p|div|li|h[1-6])>|</(b|strong)>(?=[A-Z])', '\n', str(text or ''))
    text = html.unescape(re.sub(r'<[^>]*>', '', text))
    # A review's source glued to its first word in plain text, as "From Publishers WeeklyIn 1965…".
    text = re.sub(REVIEW_SOURCE, r'\1\n', text)
    paragraphs = [' '.join(line.split()) for line in text.split('\n')]
    text = re.sub(r'(?i)^(summary|synopsis|description)\s*:\s*', '', '\n\n'.join(p for p in paragraphs if p))
    if len(text) < 40:
        return ''
    return text if len(text) <= longest else text[:longest].rsplit(' ', 1)[0] + '…'


def chapter_title(title):
    """"Chapter 3" for a chapter named "003", as a file's tracks often are."""
    title = ' '.join(str(title or '').split())[:200]
    return f'Chapter {int(title)}' if re.fullmatch(r'\d{1,4}', title) else title


def books_about(books, items):
    """What a book's page shows beyond the library's list, by book: from whichever of its items says it, the
    audiobook's first. Its chapters are the audiobook's."""
    about = {}
    for book in books:
        audio, ebook = (book.get('audiobook') or {}).get('item'), (book.get('ebook') or {}).get('item')
        order = [i for i in dict.fromkeys([audio, ebook, *book['items']]) if i in items]
        metadata = [((items[i].get('media') or {}).get('metadata') or {}) for i in order]
        first = lambda key: next((str(m[key]).strip() for m in metadata if str(m.get(key) or '').strip()), '')
        media = (items.get(audio) or {}).get('media') or {}
        published = first('publishedDate') or first('publishedYear')
        about[book['id']] = {
            'description': next((t for t in (plain_text(m.get('description')) for m in metadata) if t), ''),
            'genres': book_genres(metadata),
            'publisher': first('publisher')[:200], 'published': published[:10] if re.match(r'\d{4}', published) else '',
            'language': first('language')[:40], 'isbn': first('isbn')[:20], 'asin': first('asin')[:20],
            'chapters': [{'title': chapter_title(c.get('title')), 'start': float(c.get('start') or 0),
                          'end': float(c.get('end') or 0)} for c in (media.get('chapters') or [])[:2000]],
            'audioFiles': len([f for f in media.get('audioFiles') or [] if not f.get('exclude')]),
            'ebookFormat': str((((items.get(ebook) or {}).get('media') or {}).get('ebookFile') or {}).get('ebookFormat') or '')[:10],
            'ebook': ebook, 'audio': audio}
    return about


def book_about(id):
    """A book's description, chapters and the rest, from the library's two-minute copy, whether it can be read along
    with now: "ready", "aligning", "failed", "none" (never matched) or "unavailable" (no ebook with one audio file), and
    its ratings (book_ratings)."""
    book_library()
    try:
        cached = json.loads(LIBRARY_CACHE.read_text())
    except (OSError, ValueError):
        cached = {}
    about = dict((cached.get('about') or {}).get(id) or {})
    book = next((b for b in (cached.get('reply') or {}).get('books') or [] if b.get('id') == id), None)
    if not about or not book:
        raise Refused('That book is no longer in Audiobookshelf.')
    ebook, audio = about.pop('ebook', None), about.pop('audio', None)
    # A server without the aligner can't match a book to its audiobook.
    state = read_along_state(ebook) if ebook and audio and 'readAlong' in server_parts() else 'unavailable'
    if state != 'ready' and not (ebook and audio and pair_files(cached.get('files') or {}, ebook, audio)):
        state = 'unavailable'
    return {**about, 'readAlong': state, 'ratings': book_ratings(book, about.get('isbn') or '')}


def book_library_cover(id):
    """Audiobookshelf's cover for one of the library's items. Its cover route needs no sign-in."""
    if id not in {item for book in book_library()['books'] for item in book['items']}:
        return {'image': None}
    try:
        request = urllib.request.Request(f'{AUDIOBOOKSHELF}/api/items/{id}/cover?width=500&format=jpeg')
        with urllib.request.urlopen(request, timeout=15) as response:
            image = response.read(10_000_001)
    except OSError:
        image = None     # No cover. The app draws a stand-in.
    return {'image': base64.b64encode(image).decode() if image and len(image) <= 10_000_000 else None}


# Book ratings: Hardcover's (hardcover.app), through its GraphQL API with the owner's token, which never leaves the
# server, Goodreads' score read from its book page (below), and a link to The StoryGraph. A library book is
# matched to a Hardcover book once, by ISBN, else by title and author, in the background (helper.py --hardcover), and
# its rating is read again after a week. Reviews are kept a day. Hardcover allows 60 calls a minute: one helper at a
# time calls it, 1.1 seconds apart, one query per call.

HARDCOVER_TOKEN = STATE / 'hardcover-token.json'     # A token added from the apps (setHardcover), over settings.json's.


def added_hardcover_token():
    try:
        token = json.loads(HARDCOVER_TOKEN.read_text()).get('token')
    except (OSError, ValueError, AttributeError):
        return None
    return token if isinstance(token, str) and token else None


HARDCOVER = dict(SETTINGS.get('hardcover') or {})
if added_hardcover_token():
    HARDCOVER['token'] = added_hardcover_token()
HARDCOVER_API = HARDCOVER.get('url') or 'https://api.hardcover.app/v1/graphql'     # Another only for tests' fake one.
HARDCOVER_STATE = STATE / 'hardcover.json'
HARDCOVER_REVIEWS = STATE / 'hardcover-reviews.json'
# What is kept of a book. Goodreads ids are per edition (platform 1); a few are ISBNs filed as Goodreads ids.
HARDCOVER_BOOK = '''id title subtitle slug rating ratings_count reviews_count users_count users_read_count release_year
    pages description cached_contributors cached_tags image { url }
    book_series { featured position series { id name books_count primary_books_count } }
    book_mappings(where: {platform_id: {_eq: 1}}, order_by: {id: asc}, limit: 40) { external_id edition_id }'''


def ask_hardcover(query, variables=None, wait=10):
    """Hardcover's `data` for one query, or None: not answering, an error, another helper holding it for `wait`
    seconds, or a refused token, which is noted for Settings. A 429 is waited out and tried once more."""
    body = json.dumps({'query': query, 'variables': variables or {}}).encode()
    for attempt in (1, 2):
        with site_turn('hardcover', wait=wait, gap=1.1) as turn:
            if not turn:
                return None
            request = urllib.request.Request(HARDCOVER_API, body, {
                'authorization': 'Bearer ' + HARDCOVER['token'], 'content-type': 'application/json',
                'User-Agent': 'Prism/1'})
            try:
                with urllib.request.urlopen(request, timeout=8) as response:
                    data = json.loads(response.read(20_000_000)).get('data')
                return data if isinstance(data, dict) else None
            except urllib.error.HTTPError as error:
                if error.code == 429 and attempt == 1:
                    time.sleep(1)     # "Try again in 1 seconds", then the turn's own gap.
                    continue
                if error.code == 401:     # An unknown token. A 403 is a query Hardcover doesn't allow.
                    update_hardcover(lambda kept: kept.update(refused=time.time()))
                return None
            except (OSError, ValueError, AttributeError):
                return None
    return None


def read_hardcover():
    try:
        kept = json.loads(HARDCOVER_STATE.read_text())
    except (OSError, ValueError):
        kept = {}
    kept = kept if isinstance(kept, dict) else {}
    for part in ('matched', 'books'):
        kept[part] = kept.get(part) if isinstance(kept.get(part), dict) else {}
    return kept


def set_hardcover(token):
    """A Hardcover token from the apps, for a server set up without one: Books' Discover, ratings and reviews then come
    from Hardcover. Hardcover is asked who the token belongs to first, so one copied wrong is turned down with nothing
    kept. Kept in a file of its own that only this account can read, over any in settings.json, and never sent back.
    The kept helper reads it again at its next call."""
    token = token.strip()
    if token.lower().startswith('bearer '):     # As Hardcover's page shows it.
        token = token[7:].strip()
    request = urllib.request.Request(HARDCOVER_API, json.dumps({'query': '{ me { id } }'}).encode(), {
        'authorization': 'Bearer ' + token, 'content-type': 'application/json', 'User-Agent': 'Prism/1'})
    turned_down = 'Hardcover didn’t accept that token. Copy it again from hardcover.app/account/api, all of it.'
    try:
        with urllib.request.urlopen(request, timeout=10) as response:
            answer = json.loads(response.read(100_000))
    except urllib.error.HTTPError as error:
        raise Refused(turned_down if error.code in (401, 403) else 'Hardcover isn’t answering. Try again in a minute.') from None
    except (OSError, ValueError):
        raise Refused('Hardcover isn’t answering. Try again in a minute.') from None
    if not (isinstance(answer, dict) and isinstance(answer.get('data'), dict) and answer['data'].get('me')):
        raise Refused(turned_down)
    save_private(HARDCOVER_TOKEN, {'token': token, 'added': int(time.time())})
    HARDCOVER['token'] = token
    update_hardcover(lambda kept: kept.pop('refused', None))
    return server_info()


def update_hardcover(change):
    """Changes hardcover.json as it is now, one helper at a time, keeping the 5,000 books read last."""
    with open(STATE / 'hardcover-state.lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        kept = read_hardcover()
        change(kept)
        kept['books'] = dict(sorted(kept['books'].items(), key=lambda kv: -(kv[1].get('at') or 0))[:5000])
        save_private(HARDCOVER_STATE, kept)


def isbn_forms(isbn):
    """An ISBN as ISBN-10s and ISBN-13s to look for: each given also as the other, where it has one."""
    digits = re.sub(r'[^0-9Xx]', '', isbn or '').upper()
    tens, thirteens = [], []
    if re.fullmatch(r'\d{9}[\dX]', digits):
        core = '978' + digits[:9]
        tens, thirteens = [digits], [core + str(-sum(int(d) * (3 if i % 2 else 1) for i, d in enumerate(core)) % 10)]
    elif re.fullmatch(r'97[89]\d{10}', digits):
        thirteens = [digits]
        if digits.startswith('978'):
            check = -sum(int(d) * (10 - i) for i, d in enumerate(digits[3:12])) % 11
            tens = [digits[3:12] + ('X' if check == 10 else str(check))]
    return tens, thirteens


def search_hardcover(text):
    """Hardcover's search for books: its hits, each {id, title, author_names, users_count}. None when it didn't answer.
    Only background workers search, so a turn behind Discover's own calls is waited for."""
    data = ask_hardcover('query($q: String!) { search(query: $q, query_type: "Book", per_page: 10, page: 1) { results } }',
                     {'q': text}, wait=60)
    if data is None:
        return None
    results = (data.get('search') or {}).get('results')
    hits = results.get('hits') if isinstance(results, dict) else None
    return [h['document'] for h in hits or [] if isinstance(h, dict) and isinstance(h.get('document'), dict)
            and str(h['document'].get('id') or '').isdigit()]


def match_hardcover(book, isbn):
    """The Hardcover book for a library book, with the edition its ISBN found: by ISBN, else by title (its subtitle
    left out) and a shared author, searching "title author", then the title alone. Of several, the one with the most
    readers: Hardcover has stub records with no ratings beside some books. (None, None) when none fits; None when
    Hardcover didn't answer. Only background workers match, so a turn behind Discover's own calls is waited for."""
    tens, thirteens = isbn_forms(isbn)
    readers = lambda found: found[0].get('users_count') or 0
    if tens or thirteens:
        data = ask_hardcover('query($i13: [String!], $i10: [String!]) { editions(where: {_or: [{isbn_13: {_in: $i13}}, '
                         '{isbn_10: {_in: $i10}}]}, limit: 20) { id book { ' + HARDCOVER_BOOK + ' } } }',
                         {'i13': thirteens, 'i10': tens}, wait=60)
        if data is None:
            return None
        found = [(e['book'], e.get('id')) for e in data.get('editions') or []
                 if isinstance(e, dict) and isinstance(e.get('book'), dict) and isinstance(e['book'].get('id'), int)]
        if found:
            return max(found, key=readers)
    title, authors = words(book['title']), {words(a) for a in book['authors']}
    for text in dict.fromkeys([' '.join([book['title'], *book['authors'][:1]]), book['title']]):
        hits = search_hardcover(text)
        if hits is None:
            return None
        fits = [h for h in hits if words(str(h.get('title') or '').split(':')[0]) == title
                and authors & {words(given_name_first(str(a))) for a in h.get('author_names') or []}]
        if fits:
            best = max(fits, key=lambda h: h.get('users_count') or 0)
            data = ask_hardcover('query($id: Int!) { books(where: {id: {_eq: $id}}) { ' + HARDCOVER_BOOK + ' } }',
                             {'id': int(best['id'])}, wait=60)
            if data is None:
                return None
            found = [b for b in data.get('books') or [] if isinstance(b, dict) and isinstance(b.get('id'), int)]
            return (found[0], None) if found else (None, None)
    return None, None


def kept_book(found, edition=None):
    """What is kept of a Hardcover book: its rating, counts, series (the featured one first) and Goodreads id, and the
    rest a page for a book not in the library shows."""
    number = lambda value: value if isinstance(value, int) and value >= 0 else 0
    series = [s for s in found.get('book_series') or [] if isinstance(s, dict) and isinstance(s.get('series'), dict)
              and isinstance(s['series'].get('name'), str)]
    series.sort(key=lambda s: (not s.get('featured'), s['series'].get('id') or 0))
    tags = found.get('cached_tags') if isinstance(found.get('cached_tags'), dict) else {}
    top = lambda kind: [safe(t['tag'])[:60] for t in tags.get(kind) or [] if isinstance(t, dict) and isinstance(t.get('tag'), str)][:3]
    image = str((found.get('image') or {}).get('url') or '') if isinstance(found.get('image'), dict) else ''
    rating = found.get('rating')
    return {
        'id': found['id'], 'title': safe(found.get('title') or '')[:300], 'subtitle': safe(found.get('subtitle') or '')[:300],
        'slug': str(found.get('slug') or '') if re.fullmatch(r'[a-z0-9-]{1,200}', str(found.get('slug') or '')) else '',
        'rating': round(float(rating), 2) if isinstance(rating, (int, float)) and 0 < rating <= 5 else None,
        'ratings': number(found.get('ratings_count')), 'reviews': number(found.get('reviews_count')),
        'readers': number(found.get('users_count')), 'read': number(found.get('users_read_count')),
        'year': found.get('release_year') if isinstance(found.get('release_year'), int)
        and 100 <= found['release_year'] <= datetime.date.today().year + 10 else None,     # Not The Famished Road's 3.
        'pages': found.get('pages') if isinstance(found.get('pages'), int) else None,
        'description': plain_text(found.get('description')),
        'authors': people([str((c.get('author') or {}).get('name') or '') for c in found.get('cached_contributors') or []
                           if isinstance(c, dict) and isinstance(c.get('author'), dict) and c.get('contribution') in (None, 'Author')])[:6],
        'genres': top('Genre'), 'moods': top('Mood'), 'image': image if image.startswith('https://assets.hardcover.app/') else '',
        'series': [{'id': s['series'].get('id'), 'name': safe(s['series']['name'])[:200],
                    'position': s.get('position') if isinstance(s.get('position'), (int, float)) else None,
                    'count': number(s['series'].get('primary_books_count')) or number(s['series'].get('books_count'))}
                   for s in series[:4]],
        'goodreads': goodreads_of(found, edition), 'at': time.time()}


def goodreads_of(found, edition=None):
    """A Hardcover book's Goodreads id: the edition its ISBN found's, if it has one, else its first."""
    ids = [m for m in found.get('book_mappings') or [] if isinstance(m, dict)
           and A_GOODREADS_ID.fullmatch(str(m.get('external_id') or ''))]
    ids.sort(key=lambda m: m.get('edition_id') != edition)
    return str(ids[0]['external_id']) if ids else None


def hardcover_due(kept, id):
    """Whether a library book's match or rating should be read again: nothing kept; a failed call 6 hours old; no match
    a week old; or a rating a week old, not tried in the last 6 hours."""
    match, now = kept['matched'].get(id), time.time()
    if not isinstance(match, dict):
        return True
    age = now - (match.get('at') or 0)
    if match.get('id') is None:
        return age > 6 * 3600
    if not match['id']:
        return age > WEEK
    found = kept['books'].get(str(match['id']))
    return not isinstance(found, dict) or now - (found.get('at') or 0) > WEEK and now - (found.get('tried') or 0) > 6 * 3600


def refresh_hardcover(id):
    """Matches one library book to Hardcover, or reads its book's rating again, if that is due. One at a time."""
    try:
        cached = json.loads(LIBRARY_CACHE.read_text())
        book = next(b for b in cached['reply']['books'] if b['id'] == id)
        isbn = str(((cached.get('about') or {}).get(id) or {}).get('isbn') or '')
    except (OSError, ValueError, KeyError, TypeError, StopIteration):
        return
    with open(STATE / 'hardcover-work.lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        kept = read_hardcover()
        if not hardcover_due(kept, id):
            return     # Another just did it.
        match = kept['matched'].get(id) or {}
        if match.get('id'):
            data = ask_hardcover('query($id: Int!) { books(where: {id: {_eq: $id}}) { ' + HARDCOVER_BOOK + ' } }',
                             {'id': match['id']}, wait=60)
            found = [b for b in (data or {}).get('books') or [] if isinstance(b, dict) and b.get('id') == match['id']]
            if data is None:
                update_hardcover(lambda kept: kept['books'].get(str(match['id']), {}).update(tried=time.time()))
                return
            if found:
                fresh = kept_book(found[0], match.get('edition'))

                def save_book(kept):
                    kept['books'][str(fresh['id'])] = fresh
                    kept.pop('refused', None)
                update_hardcover(save_book)
                return
            # Gone from Hardcover: matched again.
        matched = match_hardcover(book, isbn)
        now = time.time()

        def save(kept):
            if matched is None:
                kept['matched'][id] = {'id': None, 'at': now}
                return
            found, edition = matched
            kept['matched'][id] = {'id': found['id'] if found else 0, 'edition': edition, 'at': now}
            if found:
                kept['books'][str(found['id'])] = kept_book(found, edition)
            kept.pop('refused', None)
        update_hardcover(save)


def book_ratings(book, isbn):
    """A library book's ratings for its page: Hardcover's, with its series, when matched, and the Goodreads and
    StoryGraph pages. Nothing kept for it: the match is waited for at most 4 seconds. A week-old rating is answered as
    it is and read again in the background."""
    tens, thirteens = isbn_forms(isbn)
    wanted = (thirteens or tens or [' '.join([book['title'], *book['authors'][:1]])])[0]
    found = None
    if 'hardcover' in server_parts():
        kept = read_hardcover()
        if hardcover_due(kept, book['id']):
            with contextlib.suppress(OSError):
                ahead = ['ahead'] if READING_AHEAD else []     # Read ahead: the worker leaves Goodreads to the sweep.
                worker = subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--hardcover', book['id'], *ahead],
                                          stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                          start_new_session=True)
                match = kept['matched'].get(book['id']) or {}
                if not (match.get('id') and str(match['id']) in kept['books']):
                    with contextlib.suppress(subprocess.TimeoutExpired):
                        worker.wait(4)
                    kept = read_hardcover()
        match = kept['matched'].get(book['id']) or {}
        found = kept['books'].get(str(match.get('id'))) if match.get('id') else None
        read_goodreads_soon((found or {}).get('goodreads'))
    return ratings_of(found, wanted)


def ratings_of(found, wanted):
    """A book page's ratings, from what is kept of its Hardcover book (or None), and the Goodreads and StoryGraph pages,
    searched for `wanted` (an ISBN, or "title author") where Hardcover gives no Goodreads id. Goodreads' carries its id
    and how many of its reviews are kept (`kept`) when some are, for goodreadsReviews."""
    series = next(iter((found or {}).get('series') or []), None)
    whole = series and isinstance(series.get('position'), (int, float)) and float(series['position']).is_integer() \
        and 1 <= series['position'] <= series['count'] and series['count'] > 1     # "Book 2 of 6"; never "1 of 1".
    goodreads = read_goodreads()['books'].get((found or {}).get('goodreads') or '') or {}
    return {
        'hardcover': found and {
            'id': found['id'], 'score': round(found['rating'], 1) if found.get('rating') else None,
            'votes': found['ratings'], 'reviews': found['reviews'],
            'url': f"https://hardcover.app/books/{found['slug']}" if found.get('slug') else None,
            'series': {'name': series['name'], 'position': int(series['position']), 'count': series['count']} if whole else None},
        'goodreads': {'url': f"https://www.goodreads.com/book/show/{found['goodreads']}" if (found or {}).get('goodreads')
                      else 'https://www.goodreads.com/search?q=' + urllib.parse.quote(wanted),
                      **({'score': round(goodreads['score'], 1), 'votes': goodreads.get('votes'),
                          'reviews': goodreads.get('reviews')} if goodreads.get('score') else {}),
                      **({'id': found['goodreads'], 'kept': goodreads['kept']} if goodreads.get('kept') else {})},
        'storygraph': {'url': 'https://app.thestorygraph.com/browse?search_term=' + urllib.parse.quote(wanted)}}


# Goodreads' score for a book Hardcover has a Goodreads id for, from the structured data on its book page, and its ten
# most liked reviews from the same page's own data. Goodreads' terms forbid reading it; the person chose to on Dec 9:
# each book at most once a week, a page opened 3 seconds after the last read and the sweep's a minute apart, one helper
# at a time, nothing for a day once Goodreads blocks the server and nothing for 6 hours after three failed reads in a
# row. Never on a page's wait: the page answers with what is kept and a read that is due runs in the background
# (helper.py --goodreads <id>, and the Goodreads sweep after the library's Hardcover pass: the library's books, then
# Discover's, at most 300).

GOODREADS = (SETTINGS.get('goodreads') or {}).get('url') or (None if HARDCOVER.get('url') else 'https://www.goodreads.com')
# Another only for tests' fake one: a test's fake Hardcover without one leaves Goodreads unread.
GOODREADS_SWEEP_GAP = (SETTINGS.get('goodreads') or {}).get('sweepGap') or 60     # Seconds; shorter only in tests.
GOODREADS_STATE = STATE / 'goodreads.json'
GOODREADS_REVIEWS = STATE / 'goodreads-reviews.json'
A_GOODREADS_ID = re.compile(r'[1-9]\d{0,8}')
GOODREADS_MOST = 300     # Books the sweep reads, and books whose reviews are kept.


def read_goodreads():
    try:
        kept = json.loads(GOODREADS_STATE.read_text())
    except (OSError, ValueError):
        kept = {}
    kept = kept if isinstance(kept, dict) else {}
    for part in ('books', 'ids'):     # Ids: Discover's books' Goodreads ids, by their Hardcover ids, asked a week ago.
        kept[part] = kept.get(part) if isinstance(kept.get(part), dict) else {}
    return kept


def goodreads_due(kept, id):
    """Whether a book's Goodreads page should be read: never while Goodreads is blocking the server (a day) or after
    three failed reads in a row (6 hours); nothing kept; a failed read 6 hours old; no score a day old; a score a week
    old."""
    now = time.time()
    held = 6 * 3600 if kept.get('blockedBy') == '503' else DAY     # A 503 an older helper kept as a block.
    if not (id and GOODREADS) or now - (kept.get('blocked') or 0) < held or now - (kept.get('paused') or 0) < 6 * 3600:
        return False
    book = kept['books'].get(id)
    if not isinstance(book, dict):
        return True
    if (book.get('tried') or 0) > (book.get('at') or 0):
        return now - book['tried'] > 6 * 3600
    return now - (book.get('at') or 0) > (WEEK if book.get('score') else DAY)


def goodreads_page(id):
    """A Goodreads book page's score and reviews: {'score', 'votes', 'reviews', 'said'} (score None where it has none,
    said None where the page has no review list); why Goodreads is blocking the server ("429", "a page with no book
    (202)", "sent to /user/sign_in"); or None for a read that failed. A book page always has a Book in its structured
    data; a page without one is a challenge."""
    request = urllib.request.Request(f'{GOODREADS}/book/show/{id}', headers={
        'User-Agent': SAFARI, 'Accept': 'text/html', 'Accept-Language': 'en-US,en;q=0.9'})
    try:
        with urllib.request.urlopen(request, timeout=8) as response:
            status, final, page = response.status, response.geturl(), response.read(3_000_000).decode('utf-8', 'replace')
    except urllib.error.HTTPError as error:
        # A 503 may be a passing error: tried again after 6 hours, as a failed read.
        return str(error.code) if error.code in (403, 429) else {'score': None} if error.code == 404 else None
    except Exception:
        return None
    path = urllib.parse.urlsplit(final).path
    if not re.match(r'/book/show/\d', path):
        return 'sent to ' + path[:100]
    book = None
    for block in re.findall(r'<script type="application/ld\+json">(.*?)</script>', page, re.S):
        with contextlib.suppress(ValueError):
            data = json.loads(block)
            if isinstance(data, dict) and data.get('@type') == 'Book':
                book = data
                break
    if book is None:
        return f'a page with no book ({status})'
    rating = book.get('aggregateRating') if isinstance(book.get('aggregateRating'), dict) else {}
    value, votes, reviews = rating.get('ratingValue'), rating.get('ratingCount'), rating.get('reviewCount')
    with contextlib.suppress(TypeError, ValueError):
        value = float(value)
    count = lambda n: n if type(n) is int and n >= 0 else None
    said = page_reviews(page)
    if isinstance(value, float) and 0 < value <= 5 and count(votes):
        return {'score': round(value, 2), 'votes': votes, 'reviews': count(reviews), 'said': said}
    return {'score': None, 'said': said}


def page_reviews(page):
    """The ten most liked reviews in a Goodreads book page's own data (Next.js' apolloState: the list the page shows,
    each review's creator by reference), as Hardcover's are kept; or None where the page has no review list. A review
    without text or a name is left out, and one with a spoiler inside it is folded whole."""
    found = re.search(r'<script id="__NEXT_DATA__" type="application/json">(.*?)</script>', page, re.S)
    try:
        apollo = json.loads(found[1])['props']['pageProps']['apolloState']
        edges = apollo['ROOT_QUERY']['getReviews']['edges']
    except (TypeError, ValueError, KeyError):
        return None
    if not isinstance(apollo, dict) or not isinstance(edges, list):
        return None
    reviews, now = [], time.time()
    for edge in edges:
        node = edge.get('node') if isinstance(edge, dict) else None
        review = apollo.get(node.get('__ref')) if isinstance(node, dict) and isinstance(node.get('__ref'), str) else None
        if not isinstance(review, dict) or review.get('__typename') != 'Review' or not isinstance(review.get('text'), str):
            continue
        creator = review.get('creator') if isinstance(review.get('creator'), dict) else {}
        user = apollo.get(creator.get('__ref')) if isinstance(creator.get('__ref'), str) else None
        name = ' '.join(safe(user['name']).split())[:60] if isinstance(user, dict) and isinstance(user.get('name'), str) else ''
        text = review_text(re.sub(r'<br\s*/?>|</?(?:p|div|blockquote)\b[^>]*>', '\n', review['text'], flags=re.I), 2000)
        rating, likes, made = review.get('rating'), review.get('likeCount'), review.get('createdAt')     # Milliseconds.
        if text and name:
            reviews.append({'user': name, 'rating': float(rating) if type(rating) is int and 1 <= rating <= 5 else None,
                            'text': text, 'spoiler': review.get('spoilerStatus') is True or 'class="spoiler' in review['text'],
                            'likes': likes if type(likes) is int and likes >= 0 else 0,
                            'date': datetime.datetime.fromtimestamp(made / 1000, datetime.timezone.utc).date().isoformat()
                            if type(made) is int and 631152000000 <= made <= (now + DAY) * 1000 else ''})
    return sorted(reviews, key=lambda r: -r['likes'])[:10]


def read_goodreads_reviews():
    try:
        kept = json.loads(GOODREADS_REVIEWS.read_text())
    except (OSError, ValueError):
        kept = {}
    return {k: v for k, v in kept.items() if isinstance(v, dict) and isinstance(v.get('reviews'), list)} if isinstance(kept, dict) else {}


def refresh_goodreads(id):
    """Reads one book's Goodreads page, if that is due, and keeps what it says: its score in goodreads.json, its reviews
    in goodreads-reviews.json (the 300 books read last), and how many it has there as `kept`. A failed read or a block
    keeps what was read before; three failed reads in a row hold every read for 6 hours. One at a time, at least 3
    seconds after the last."""
    with open(STATE / 'goodreads-work.lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        kept = read_goodreads()
        if not goodreads_due(kept, id):
            return     # Another just did it, or Goodreads is blocking the server.
        with site_turn('goodreads', wait=60, gap=3) as turn:
            found = goodreads_page(id) if turn else None
        now = time.time()
        book = kept['books'].get(id) if isinstance(kept['books'].get(id), dict) else {}
        if isinstance(found, str):
            kept.update(blocked=now, blockedBy=found, failed=0)
        elif found:
            said = found.pop('said', None)
            book = {**found, 'at': now, **({'kept': book['kept']} if said is None and book.get('kept') else {})}
            kept['failed'] = 0
            if said is not None:
                reviews = read_goodreads_reviews()
                reviews.pop(id, None)
                if said:
                    reviews[id], book['kept'] = {'reviews': said, 'at': now}, len(said)
                for gone in sorted(reviews, key=lambda k: -(reviews[k].get('at') or 0))[GOODREADS_MOST:]:
                    del reviews[gone]
                    if isinstance(kept['books'].get(gone), dict):
                        kept['books'][gone].pop('kept', None)
                save_private(GOODREADS_REVIEWS, reviews)
        elif turn:
            kept['failed'] = (kept.get('failed') or 0) + 1
            if kept['failed'] >= 3:
                kept.update(paused=now, failed=0)
        kept['books'][id] = {**book, 'tried': now}
        kept['books'] = dict(sorted(kept['books'].items(), key=lambda kv: -(kv[1].get('tried') or 0))[:5000])
        save_private(GOODREADS_STATE, kept)


def goodreads_reviews(goodreads):
    """A book's Goodreads reviews as kept from its page, most liked first, and its page. Goodreads isn't read here."""
    entry = read_goodreads_reviews().get(goodreads) or {}
    return {'reviews': entry.get('reviews') or [], 'url': f'https://www.goodreads.com/book/show/{goodreads}'}


READING_AHEAD = False     # Set by `screen`: its book pages are read ahead, not opened.


def read_goodreads_soon(id):
    """Starts reading a book's Goodreads page in the background when that is due: only for a page that was opened. The
    book pages `screen` reads ahead leave Goodreads to the sweep, a minute apart (they once read all 17 library books 3
    seconds apart)."""
    if not READING_AHEAD and goodreads_due(read_goodreads(), id):
        with contextlib.suppress(OSError):
            subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--goodreads', id], stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def library_goodreads(kept, id):
    """A library book's Goodreads id, where Hardcover matched it and has one."""
    match = kept['matched'].get(id)
    return (kept['books'].get(str(match.get('id'))) or {}).get('goodreads') if isinstance(match, dict) else None


def review_text(text, longest=4000):
    """A review as plain paragraphs: no markup, no runs of spaces or blank lines, at most `longest` characters."""
    text = html.unescape(re.sub(r'<[^>]*>', '', str(text or '')))
    paragraphs = [' '.join(re.sub(r'[\x00-\x1f\x7f]', ' ', line).split()) for line in text.split('\n')]
    text = '\n\n'.join(p for p in paragraphs if p)
    return text if len(text) <= longest else text[:longest - 1].rsplit(' ', 1)[0] + '…'


def book_reviews(hardcover):
    """Up to ten of a Hardcover book's reviews, most liked first, and its page. Kept a day; a kept copy answers while
    Hardcover doesn't."""
    key, now = str(hardcover), time.time()
    try:
        kept = json.loads(HARDCOVER_REVIEWS.read_text())
    except (OSError, ValueError):
        kept = {}
    kept = kept if isinstance(kept, dict) else {}
    entry = kept.get(key) if isinstance(kept.get(key), dict) else None
    if not entry or now - (entry.get('at') or 0) > DAY:
        data = ask_hardcover('query($id: Int!) { user_books(where: {book_id: {_eq: $id}, has_review: {_eq: true}}, '
                         'order_by: {likes_count: desc}, limit: 10) { rating review_raw review_has_spoilers likes_count '
                         'reviewed_at user { username } book { slug } } }', {'id': hardcover})
        rows = (data or {}).get('user_books')
        if isinstance(rows, list):
            rows = [r for r in rows if isinstance(r, dict)]
            slug = next((str((r.get('book') or {}).get('slug') or '') for r in rows if isinstance(r.get('book'), dict)), '') \
                or str((read_hardcover()['books'].get(key) or {}).get('slug') or '')
            reviews = []
            for row in rows:
                text = review_text(row.get('review_raw'))
                rating, date = row.get('rating'), str(row.get('reviewed_at') or '')[:10]
                if text:
                    reviews.append({'user': safe((row.get('user') or {}).get('username') or '')[:60] if isinstance(row.get('user'), dict) else '',
                                    'rating': float(rating) if isinstance(rating, (int, float)) and 0 < rating <= 5 else None,
                                    'text': text, 'spoiler': row.get('review_has_spoilers') is True,
                                    'likes': row['likes_count'] if isinstance(row.get('likes_count'), int) else 0,
                                    'date': date if re.fullmatch(r'\d{4}-\d{2}-\d{2}', date) else ''})
            entry = {'reviews': reviews, 'slug': slug if re.fullmatch(r'[a-z0-9-]{1,200}', slug) else '', 'at': now}
            kept = dict(sorted(((k, v) for k, v in kept.items() if isinstance(v, dict)), key=lambda kv: -(kv[1].get('at') or 0))[:499])
            kept[key] = entry
            with contextlib.suppress(OSError):
                save_private(HARDCOVER_REVIEWS, kept)
        elif not entry:
            if now - (read_hardcover().get('refused') or 0) < 60:
                raise Refused(f'Hardcover refused the token on {server_name()}. Make a new one at hardcover.app/account/api.')
            raise Refused('Hardcover isn’t answering. Try again in a few minutes.')
    return {'reviews': entry['reviews'], 'url': f"https://hardcover.app/books/{entry['slug']}" if entry.get('slug') else None}


# Discover inside Books: Hardcover's trending books, the next book in each series the person has, top lists and genres,
# each book as a card marked In Library or requested; and a book that isn't in the library, found in Shelfmark and its
# best English copy sent. Only what Hardcover gives is kept (30 minutes, a day for a book's page and a series' books);
# the marks are worked out at each call, so a Get or a finished download shows at once.

BROWSE = STATE / 'book-browse.json'
BROWSE_AGE = 30 * 60
BROWSE_RETRY = 120     # A read that failed is tried again after two minutes, not thirty.
BOOK_CHARTS = STATE / 'book-charts.json'
WIKIDATA = SETTINGS.get('wikidata') or 'https://query.wikidata.org/sparql'     # Another only for tests' fake one.
# Each top list's name and, for an award, its Wikidata item: the winners are the works it was given to, by the year
# of the statement.
BOOK_LISTS = {'popular': ('Most Read This Year', None), 'hugo': ('Hugo Award Winners', 'Q255032'),
              'booker': ('Booker Prize Winners', 'Q160082'), 'pulitzer': ('Pulitzer Prize for Fiction', 'Q833633')}
# Browse's genres and the Hardcover genre tags each takes in. Anyone can tag a book, so a book counts only when one of
# them is among its own top three (The Fellowship of the Ring is tagged Biography).
BOOK_GENRES = {'Science Fiction': ['Science Fiction'], 'Fantasy': ['Fantasy'], 'Mystery': ['Mystery'],
               'Thriller': ['Thriller'], 'Romance': ['Romance'],
               'Biography & Memoir': ['Biography', 'Memoir', 'Biography & Autobiography'], 'History': ['History'],
               'Self-Help': ['Self-Help', 'Self help'], 'Horror': ['Horror'], 'Historical Fiction': ['Historical Fiction'],
               'Literary Fiction': ['Literary Fiction'], 'Nonfiction': ['Nonfiction', 'non-fiction'],
               'Psychology': ['Psychology'], 'Business': ['Business'], 'Science': ['Science'], 'Young Adult': ['Young Adult']}
GENRE_PAGE = 60     # Books asked for per page, of which those really of the genre are shown.
# What a card needs of a book.
HARDCOVER_CARD = '''id title subtitle rating ratings_count users_count release_year image { url } cached_contributors
    book_series { featured position series { id name books_count primary_books_count } }'''


def book_card(found):
    """A Hardcover book (as kept_book keeps it) as Discover shows it: its featured series, and its place there. The
    subtitle is null when it has none, so a book's page lays out its first frame whole."""
    series = next(iter(found.get('series') or []), None)
    position = series and series.get('position')
    return {'hardcover': found['id'], 'title': found['title'], 'subtitle': found.get('subtitle') or None,
            'authors': found['authors'], 'year': found['year'],
            'score': round(found['rating'], 1) if found.get('rating') else None, 'votes': found['ratings'],
            'picture': picture(found.get('image')), 'series': series['name'] if series else None,
            'position': int(position) if isinstance(position, float) and position.is_integer() else position,
            'count': series['count'] if series else None}


def read_browse():
    try:
        kept = json.loads(BROWSE.read_text())
    except (OSError, ValueError):
        kept = {}
    kept = kept if isinstance(kept, dict) else {}
    for part in ('trending', 'series', 'details', 'genres'):
        kept[part] = kept.get(part) if isinstance(kept.get(part), dict) else {}
    return kept


@contextlib.contextmanager
def browse_file():
    """Discover's Hardcover copy, changed by one helper at a time and saved afterwards, keeping the newest entries."""
    with open(STATE / 'book-browse.lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        kept = read_browse()
        yield kept
        for part, most in (('series', 200), ('details', 100), ('genres', 60)):
            kept[part] = dict(sorted(kept[part].items(), key=lambda kv: -(kv[1].get('at') or 0))[:most])
        with contextlib.suppress(OSError):
            save_private(BROWSE, kept)


def fresh(entry, age=BROWSE_AGE):
    """Whether a kept read still stands: `age` seconds once it worked, two minutes when it didn't."""
    if not isinstance(entry, dict):
        return False
    return 0 <= time.time() - (entry.get('at') or 0) < (age if entry.get('ok') else BROWSE_RETRY)


def isbn_of(found):
    """A Hardcover book's ISBN-13, from its main print edition, else its main ebook."""
    for edition in ('default_physical_edition', 'default_ebook_edition'):
        isbn = str((found.get(edition) or {}).get('isbn_13') or '') if isinstance(found.get(edition), dict) else ''
        if re.fullmatch(r'97[89]\d{10}', isbn):
            return isbn
    return ''


def read_trending():
    """Hardcover's 40 books most added this past month, one card per series (its lowest-numbered trending book, where
    the series first comes), and the first few with a description to feature, with their place in the month."""
    today = datetime.date.today()
    data = ask_hardcover('query($f: date!, $t: date!) { books_trending(from: $f, to: $t, limit: 40, offset: 0) { ids } }',
                         {'f': str(today - datetime.timedelta(days=30)), 't': str(today)})
    ids = [i for i in (((data or {}).get('books_trending') or {}).get('ids') or []) if type(i) is int][:40]
    data = ids and ask_hardcover('query($ids: [Int!]) { books(where: {id: {_in: $ids}}) { ' + HARDCOVER_BOOK +
                                 ' default_physical_edition { isbn_13 } default_ebook_edition { isbn_13 } } }', {'ids': ids})
    rows = {b['id']: b for b in (data or {}).get('books') or [] if isinstance(b, dict) and type(b.get('id')) is int}
    if not rows:
        return {'at': time.time(), 'ok': False, 'books': [], 'featured': []}
    shown, places = [], {}
    for id in ids:
        if id not in rows:
            continue
        found = kept_book(rows[id])
        series = next(iter(found['series']), None)
        place = places.get(series['id']) if series else None
        if place is None:
            if series:
                places[series['id']] = len(shown)
            shown.append((found, id))
        elif (series.get('position') or 1e9) < (next(iter(shown[place][0]['series']))['position'] or 1e9):
            shown[place] = (found, id)
    featured = [{**book_card(found), 'rank': ids.index(id) + 1, 'description': found['description'],
                 'genres': found['genres'], 'pages': found['pages'],
                 'ratings': ratings_of(found, isbn_of(rows[id]) or ' '.join([found['title'], *found['authors'][:1]]))}
                for found, id in shown if found['description']][:5]
    return {'at': time.time(), 'ok': True, 'books': [book_card(found) for found, _ in shown], 'featured': featured}


def series_books(kept, ids):
    """Each series' books in order, one per place (the one most read: box sets and other editions share places), from
    the copy kept a day; those not kept, or older, read together in one call."""
    wanted = [id for id in dict.fromkeys(ids) if not fresh(kept['series'].get(str(id)), DAY)]
    if wanted:
        data = ask_hardcover('query($ids: [Int!]) { series(where: {id: {_in: $ids}}) { id name books_count primary_books_count '
                             'book_series(where: {featured: {_eq: true}}, order_by: {position: asc}) { position book { '
                             + HARDCOVER_CARD + ' } } } }', {'ids': wanted})
        found = {s['id']: s for s in (data or {}).get('series') or [] if isinstance(s, dict) and type(s.get('id')) is int}
        for id in wanted:
            one = found.get(id)
            if data is None and str(id) in kept['series']:
                continue     # Hardcover not answering: the older copy stays.
            places = {}
            for row in (one or {}).get('book_series') or []:
                book, position = row.get('book') if isinstance(row, dict) else None, row.get('position') if isinstance(row, dict) else None
                if not isinstance(book, dict) or type(book.get('id')) is not int or not isinstance(position, (int, float)) or position <= 0:
                    continue
                if position not in places or (book.get('users_count') or 0) > (places[position].get('users_count') or 0):
                    places[position] = book
            count = (one or {}).get('primary_books_count') or (one or {}).get('books_count') or 0
            books = [{**book_card(kept_book(book)), 'series': safe(one['name'])[:200], 'count': count,
                      'position': int(p) if float(p).is_integer() else p} for p, book in sorted(places.items())]
            kept['series'][str(id)] = {'at': time.time(), 'ok': data is not None, 'books': books}
    return {id: (kept['series'].get(str(id)) or {}).get('books') or [] for id in ids}


def book_context():
    """What marks each card: the library, which library book was matched to which Hardcover book, and Shelfmark's
    requests. Audiobookshelf or Shelfmark not answering leaves its marks out."""
    library, tasks = [], []
    if 'books' in server_parts():
        with contextlib.suppress(Refused, OSError, ValueError, KeyError, TypeError):
            library = book_library()['books']
    if 'bookDownloads' in server_parts():
        with contextlib.suppress(OSError, ValueError, KeyError, TypeError, RuntimeError):
            tasks = books()['books']
    matched = {id: m['id'] for id, m in read_hardcover()['matched'].items() if isinstance(m, dict) and m.get('id')}
    return library, tasks, matched


def owned_book(card, library, matched):
    """The library book that is this one: matched to it on Hardcover, else the same title and an author in common."""
    hit = next((b['id'] for b in library if matched.get(b['id']) == card['hardcover']), None)
    entry = {'title': card['title'].split(':')[0], 'subtitle': '', 'authors': card['authors'], 'volume': ''}
    return hit or next((b['id'] for b in library if same_book(entry, b)), None)


def requested_formats(card, tasks):
    """The formats Shelfmark has asked for of this book, and not failed or been cancelled."""
    title, authors = words(card['title'].split(':')[0]), {words(a) for a in card['authors']}
    return sorted({t['format'] for t in tasks if t['state'] not in ('error', 'cancelled')
                   and words(t['title'].split(':')[0]) == title
                   and authors & {words(a) for a in [t['author'], *t['author'].split(', ')]}})


def marked(cards, context):
    library, tasks, matched = context
    for card in cards:
        card.update(library=owned_book(card, library, matched), requested=requested_formats(card, tasks))
    return cards


def match_library_soon(library):
    """Starts matching the library's books to Hardcover in the background when one is due, so Next in Your Series
    doesn't wait for each book's page to be opened, or the Goodreads sweep when a book's page is due or a Discover
    book's Goodreads id isn't known."""
    kept, goodreads = read_hardcover(), read_goodreads()
    queue, unknown = goodreads_queue(kept, goodreads)
    if any(hardcover_due(kept, b['id']) for b in library) or any(goodreads_due(goodreads, id) for id in queue) \
            or GOODREADS and unknown and time.time() - (goodreads.get('unanswered') or 0) > 6 * 3600:
        with contextlib.suppress(OSError):
            subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--hardcover-library'], stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def match_library():
    """Every library book that is due, matched or read again one at a time. One of these at a time; the Goodreads
    sweep follows it."""
    with open(STATE / 'hardcover-library.lock', 'a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return
        try:
            ids = [b['id'] for b in json.loads(LIBRARY_CACHE.read_text())['reply']['books']]
        except (OSError, ValueError, KeyError, TypeError):
            return
        for id in ids:
            refresh_hardcover(id)


def goodreads_queue(hardcover, goodreads):
    """The Goodreads sweep's books in order, at most 300: the library's, then Discover's as it last showed them (the
    featured books, Trending, Next in Your Series), then the top lists'. Their Goodreads ids, and the Hardcover ids of
    those whose Goodreads id isn't known or was asked a week ago."""
    try:
        library = [b['id'] for b in json.loads(LIBRARY_CACHE.read_text())['reply']['books']]
    except (OSError, ValueError, KeyError, TypeError):
        library = []
    shown, charts = read_browse().get('shown'), read_book_charts()
    ids = [(hardcover['matched'].get(id) or {}).get('id') for id in library if isinstance(hardcover['matched'].get(id), dict)]
    ids += shown if isinstance(shown, list) else []
    ids += [i.get('hardcover') for key in BOOK_LISTS for i in (charts['lists'].get(key) or {}).get('items') or [] if isinstance(i, dict)]
    queue, unknown, now = [], [], time.time()
    for id in [i for i in dict.fromkeys(ids) if type(i) is int and i > 0][:GOODREADS_MOST]:
        book, asked = hardcover['books'].get(str(id)), goodreads['ids'].get(str(id))
        if isinstance(book, dict):
            found = book.get('goodreads')
        elif isinstance(asked, dict) and 0 <= now - (asked.get('at') or 0) < WEEK:
            found = asked.get('goodreads')
        else:
            unknown.append(id)
            continue
        if found and found not in queue:
            queue.append(found)
    return queue, unknown


def ask_goodreads_ids(ids):
    """Asks Hardcover which Goodreads book each of these is, 100 a call, and keeps the answers (None where it has none)
    in goodreads.json a week. When Hardcover doesn't answer, the rest are asked again after 6 hours."""
    found, now = {}, time.time()
    for start in range(0, len(ids), 100):
        batch = ids[start:start + 100]
        data = ask_hardcover('query($ids: [Int!]) { books(where: {id: {_in: $ids}}) { id book_mappings(where: {platform_id: '
                             '{_eq: 1}}, order_by: {id: asc}, limit: 5) { external_id } } }', {'ids': batch}, wait=60)
        if data is None:
            break
        rows = {b['id']: b for b in data.get('books') or [] if isinstance(b, dict) and type(b.get('id')) is int}
        found.update({str(id): {'goodreads': goodreads_of(rows.get(id) or {}), 'at': now} for id in batch})
    with open(STATE / 'goodreads-work.lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        kept = read_goodreads()
        kept['ids'] = dict(sorted({**kept['ids'], **found}.items(), key=lambda kv: -(kv[1].get('at') or 0))[:2000])
        if len(found) < len(ids):
            kept['unanswered'] = now
        save_private(GOODREADS_STATE, kept)


def sweep_goodreads():
    """Each Goodreads page that is due, one at a time and a minute after the last read, in goodreads_queue's order, the
    Discover books' Goodreads ids not known asked of Hardcover first. One of these at a time; a block or a pause leaves
    the rest unread. The minute is waited holding no lock, so a page opened meanwhile is read 3 seconds after the
    last."""
    if not GOODREADS:
        return
    with open(STATE / 'goodreads-sweep.lock', 'a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return
        hardcover, goodreads = read_hardcover(), read_goodreads()
        queue, unknown = goodreads_queue(hardcover, goodreads)
        if unknown and time.time() - (goodreads.get('unanswered') or 0) > 6 * 3600:
            ask_goodreads_ids(unknown)
            queue, _ = goodreads_queue(hardcover, read_goodreads())
        for id in queue:
            while goodreads_due(read_goodreads(), id):
                try:
                    used = (STATE / 'goodreads.lock').stat()     # site_turn's: its time is the last read's end.
                except OSError:
                    break
                left = GOODREADS_SWEEP_GAP - (time.time() - used.st_mtime) if used.st_size else 0
                if not 0 < left <= GOODREADS_SWEEP_GAP:
                    break
                time.sleep(left)     # Again after, in case a page opened meanwhile was read.
            refresh_goodreads(id)


def next_in_series(kept, library, matched):
    """For each series the person has books of: the first whole-numbered book after their first one there that the
    library hasn't got and that is out (a .5 novella only when no whole one is left), the series they read or added
    last first."""
    hardcover, groups = read_hardcover(), {}
    for book in library:
        found = hardcover['books'].get(str(matched.get(book['id'])))
        series = next(iter((found or {}).get('series') or []), None)
        if not series or type(series.get('id')) is not int or not isinstance(series.get('position'), (int, float)):
            continue
        group = groups.setdefault(series['id'], {'owned': {}, 'when': 0})
        group['owned'][series['position']] = book['title']
        group['when'] = max(group['when'], (book.get('audiobook') or {}).get('heard') or 0, book.get('added') or 0)
    lists, shown = series_books(kept, list(groups)), []
    for id, group in sorted(groups.items(), key=lambda kv: -kv[1]['when']):
        books = lists.get(id) or []
        owned = dict(group['owned'])
        owned.update({b['position']: b['title'] for b in books if b['position'] not in owned and owned_book(b, library, matched)})
        later = [b for b in books if b['position'] > min(group['owned']) and b['position'] not in owned
                 and b['year'] and b['year'] <= datetime.date.today().year]     # Not one still to come out.
        pick = min([b for b in later if float(b['position']).is_integer()] or later, key=lambda b: b['position'], default=None)
        if pick:
            before = max((p for p in owned if p < pick['position']), default=None)
            shown.append({**pick, 'after': owned.get(before) or ''})
    return shown


def book_browse():
    """Discover's rows: requests, then (with a Hardcover token) the featured books, Trending, Next in Your Series, the
    top lists and the genres. Hardcover not answering leaves its rows empty, and no call is refused for it."""
    context = book_context()
    library, tasks, matched = context
    reply = {'requests': sorted(tasks, key=lambda t: -t['added']), 'featured': [], 'trending': [], 'next': [],
             'lists': [], 'genres': []}
    if 'hardcover' not in server_parts():
        return reply
    with browse_file() as kept:
        if not fresh(kept['trending']):
            kept['trending'] = read_trending()
        rows = kept['trending']
        upcoming = next_in_series(kept, library, matched)
        kept['shown'] = [c['hardcover'] for c in [*rows['featured'], *rows['books'], *upcoming]]     # For the sweep.
    match_library_soon(library)
    return {**reply, 'featured': marked(rows['featured'], context), 'trending': marked(rows['books'], context),
            'next': marked(upcoming, context), 'lists': book_list_summaries(kept_book_charts()), 'genres': list(BOOK_GENRES)}


def book_genre(genre, page):
    """A genre's books on Hardcover, most read first, 60 asked for a page and those really of the genre shown."""
    key = f'{genre}|{page}'
    with browse_file() as kept:
        entry = kept['genres'].get(key)
        if not fresh(entry):
            data = ask_hardcover('query($t: [String!], $o: Int!) { books(where: {taggings: {tag: {tag: {_in: $t}, '
                                 'tag_category_id: {_eq: 1}}}}, order_by: {users_read_count: desc}, limit: ' + str(GENRE_PAGE) +
                                 ', offset: $o) { ' + HARDCOVER_CARD + ' cached_tags } }',
                                 {'t': BOOK_GENRES[genre], 'o': (page - 1) * GENRE_PAGE})
            rows = [b for b in (data or {}).get('books') or [] if isinstance(b, dict) and type(b.get('id')) is int]
            top = lambda b: [t.get('tag') for t in ((b.get('cached_tags') or {}).get('Genre') or [])
                             if isinstance(t, dict)][:3] if isinstance(b.get('cached_tags'), dict) else []
            if data is not None or not entry:
                entry = {'at': time.time(), 'ok': data is not None, 'more': len(rows) == GENRE_PAGE,
                         'books': [book_card(kept_book(b)) for b in rows if set(top(b)) & set(BOOK_GENRES[genre])]}
                kept['genres'][key] = entry
    if not entry['ok'] and not entry['books']:
        raise Refused('Hardcover isn’t answering. Try again in a few minutes.')
    return {'genre': genre, 'page': page, 'more': entry['more'], 'books': marked(entry['books'], book_context())}


def hardcover_details(hardcover):
    """What a book's page needs from Hardcover, kept a day: the book, its ISBN and its series' books. None when
    Hardcover doesn't answer and nothing is kept."""
    with browse_file() as kept:
        entry = kept['details'].get(str(hardcover))
        if not fresh(entry, DAY):
            data = ask_hardcover('query($id: Int!) { books(where: {id: {_eq: $id}}) { ' + HARDCOVER_BOOK +
                                 ' default_physical_edition { isbn_13 } default_ebook_edition { isbn_13 } } }', {'id': hardcover})
            rows = [b for b in (data or {}).get('books') or [] if isinstance(b, dict) and b.get('id') == hardcover]
            if rows:
                entry = {'at': time.time(), 'ok': True, 'book': kept_book(rows[0]), 'isbn': isbn_of(rows[0])}
            elif data is not None:
                raise Refused('Hardcover doesn’t have that book any more.')
            if entry and entry.get('book'):
                kept['details'][str(hardcover)] = entry
        if not entry or not entry.get('book'):
            return None
        series = next(iter(entry['book']['series']), None)
        books = series_books(kept, [series['id']])[series['id']] if series and type(series.get('id')) is int else []
        return {**entry, 'series': books}


def no_hardcover():
    if now_refused():
        raise Refused(f'Hardcover refused the token on {server_name()}. Make a new one at hardcover.app/account/api.')
    raise Refused('Hardcover isn’t answering. Try again in a few minutes.')


def now_refused():
    return time.time() - (read_hardcover().get('refused') or 0) < 60


def book_details(hardcover):
    """The page for a book that isn't in the library."""
    details = hardcover_details(hardcover)
    if not details:
        no_hardcover()
    found, context = details['book'], book_context()
    read_goodreads_soon(found.get('goodreads'))
    card = marked([book_card(found)], context)[0]
    series = next(iter(found['series']), None)
    others = [b for b in details['series'] if float(b['position']).is_integer()] or details['series']
    return {**card, 'pages': found['pages'], 'description': found['description'],
            'genres': found['genres'], 'moods': found['moods'], 'isbn': details['isbn'],
            'ratings': ratings_of(found, details['isbn'] or ' '.join([found['title'], *found['authors'][:1]])),
            'seriesBooks': marked(others, context) if series else []}


def book_details_ahead(hardcover):
    """bookDetails as the apps read it ahead for Books' Discover rows: the same answer, but Goodreads is left to the
    sweep, a minute apart, as for the book pages `screen` reads ahead (a dozen pages read ahead at once would otherwise
    start a dozen Goodreads reads)."""
    global READING_AHEAD
    READING_AHEAD = True
    return book_details(hardcover)


def shelfmark_book(found, isbn):
    """Shelfmark's book for a Hardcover book: searched by its ISBN, else by "title author"; the first with the same
    title (before any colon) and an author in common."""
    title, authors = words(found['title'].split(':')[0]), {words(a) for a in found['authors']}
    for query in dict.fromkeys(q for q in (isbn, ' '.join([found['title'].split(':')[0], *found['authors'][:1]])) if q):
        hit = next((b for b in book_search(query)['books'] if words(b['title'].split(':')[0]) == title
                    and authors & {words(given_name_first(a)) for a in b['authors']}), None)
        if hit:
            return hit
    raise Refused('Shelfmark can’t find this book. Search for it by name.')


def book_find(hardcover):
    """Shelfmark's book for Choose a Copy, which lists its copies with bookReleases."""
    if 'hardcover' not in server_parts():
        raise Refused(f'{server_name()} doesn’t have a Hardcover token.')
    details = hardcover_details(hardcover)
    if not details:
        no_hardcover()
    return shelfmark_book(details['book'], details['isbn'])


# A copy whose name says it holds more than one book, or numbers it as another.
PACK = re.compile(r' (?:series|collection|complete|omnibus|anthology|box set|boxset|boxed set|\d{1,2} (?:books|novels)|'
                  r'(?:books?|vols?|volumes?|seasons?|parts?|episodes?) \d{1,3} (?:to |and )?\d{1,3}) ')
VOLUME = re.compile(r' (?:book|vol|volume|season|part|tome)s? 0*(\d{1,3}) ')
NOT_EPUB = {'azw3', 'azw', 'mobi', 'pdf', 'djvu', 'fb2', 'cbz', 'cbr', 'lit', 'kfx', 'txt', 'rtf', 'doc', 'docx'}


def best_copy(releases, found, format, series):
    """The copy Get sends, of Shelfmark's releases as it lists them: one of this very book (its title in the name, and
    no other book of its series, no other number and no pack), in English, and for an ebook an EPUB; those with
    listed seeders first, most first, then those whose source lists none (AudiobookBay never does), in Shelfmark's
    order. Listed zeros are refused."""
    plain = lambda text: re.sub(r'^(?:the|a|an) ', '', words(str(text).split(':')[0]))
    title, place = plain(found['title']), next(iter(found['series']), {}).get('position')
    place = int(place) if isinstance(place, (int, float)) and float(place).is_integer() else None
    name = plain(next(iter(found['series']), {}).get('name') or '')
    others = [o for o in (plain(b['title']) for b in series if b['hardcover'] != found['id']) if o and f' {o} ' not in f' {title} ']
    fits = []
    for release in releases:
        text = f" {words(release.get('title') or '')} "
        if str(release.get('language') or '').lower() not in ('', 'en', 'eng', 'english') or f' {title} ' not in text:
            continue
        if PACK.search(text) or any(f' {o} ' in text for o in others):
            continue
        numbers = {int(n) for n in VOLUME.findall(text)}
        if name and place:
            numbers |= {int(n) for n in re.findall(rf' {re.escape(name)} 0*(\d{{1,3}}) ', text)}
        if place and numbers - {place}:
            continue
        named, given = set(text.split()) & (NOT_EPUB | {'epub'}), str(release.get('format') or '').lower()
        if format == 'ebook' and ((given and given != 'epub') or (named and 'epub' not in named)):
            continue
        fits.append(release)
    count = lambda r: int(r['seeders']) if str(r.get('seeders')).isdigit() else None
    listed = sorted((r for r in fits if count(r)), key=lambda r: -count(r))
    unknown = [r for r in fits if r.get('seeders') in (None, '')]
    if listed or unknown:
        return (listed + unknown)[0]
    if fits:
        raise Refused('No copy has seeders right now. Choose a Copy to see them all.')
    raise Refused('No English copy of this book was found. Choose a Copy to see them all.')


def book_get(hardcover, format):
    """Sends the best English copy of a book that isn't in the library, and gives Shelfmark's book. One at a time, and
    never one already on its way: a retry after the app's call ran out would otherwise send it twice."""
    if 'hardcover' not in server_parts():
        raise Refused(f'{server_name()} doesn’t have a Hardcover token.')
    details = hardcover_details(hardcover)
    if not details:
        no_hardcover()
    with open(STATE / 'book-get.lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        shelf = shelfmark_book(details['book'], details['isbn'])
        title = words(shelf['title'].split(':')[0])
        if any(t['format'] == format and t['state'] in ('queued', 'resolving', 'locating', 'downloading')
               and words(t['title'].split(':')[0]) == title for t in books()['books']):
            raise Refused(f"That {'ebook' if format == 'ebook' else 'audiobook'} is already on its way. Nothing else was downloaded.")
        book = {'provider': shelf['provider'], 'id': shelf['id'], 'title': shelf['title'], 'author': ', '.join(shelf['authors']),
                'format': format, 'picture': shelf['picture']}
        api = shelfmark()
        chosen = best_copy(find_releases(api, **book), details['book'], format, details['series'])
        api('/api/releases/download', book_order(chosen, book))
    return shelf


# Top lists, read weekly in the background (`--book-charts`): the books most read on Hardcover of those out this year,
# and the Hugo, Booker and Pulitzer winners from Wikidata, one a year, each matched to Hardcover once. A list that
# can't be read keeps its last copy.

def read_book_charts():
    try:
        kept = json.loads(BOOK_CHARTS.read_text())
    except (OSError, ValueError):
        kept = {}
    kept = kept if isinstance(kept, dict) else {}
    for part in ('lists', 'books', 'matched'):
        kept[part] = kept.get(part) if isinstance(kept.get(part), dict) else {}
    return kept


def kept_book_charts():
    """The lists as last read. Starts a fresh read in the background when one is a week old, at most once a day."""
    kept, now = read_book_charts(), time.time()
    stale = any(now - ((kept['lists'].get(key) or {}).get('at') or 0) > WEEK for key in BOOK_LISTS) or bool(unfilled_cards(kept))
    if stale and now - (kept.get('tried') or 0) > DAY:
        with contextlib.suppress(OSError):
            subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--book-charts'], stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    return kept


def unfilled_cards(kept):
    """The listed books whose cards were kept before cards carried a subtitle: a page opened from one lays out again
    when its subtitle arrives."""
    listed = {str(i.get('hardcover')) for found in kept['lists'].values() if isinstance(found, dict)
              for i in found.get('items') or [] if isinstance(i, dict)}
    return sorted(int(id) for id in listed if isinstance(kept['books'].get(id), dict) and 'subtitle' not in kept['books'][id])


def fill_cards(kept):
    """Reads again, once, the cards unfilled_cards finds, 50 a call, keeping what the card knew of its readers. A book
    Hardcover no longer has keeps its card, with no subtitle, so it isn't asked for again."""
    ids = unfilled_cards(kept)
    for start in range(0, len(ids), 50):
        batch = ids[start:start + 50]
        data = ask_hardcover('query($ids: [Int!]) { books(where: {id: {_in: $ids}}) { ' + HARDCOVER_CARD + ' } }',
                             {'ids': batch}, wait=60)
        if data is None:
            return     # Not answering: tried again on the next day's read.
        found = {b['id']: b for b in data.get('books') or [] if isinstance(b, dict) and type(b.get('id')) is int}
        for id in batch:
            card = kept['books'][str(id)]
            kept['books'][str(id)] = ({**book_card(kept_book(found[id])), **({'readers': card['readers']} if 'readers' in card else {})}
                                      if id in found else {**card, 'subtitle': None})


def list_range(key, found):
    years = [i['awarded'] for i in found['items'] if i.get('awarded')]
    return f"Hardcover · {found.get('year')}" if key == 'popular' else f'{min(years)} – {max(years)}' if years else ''


def book_list_summaries(kept):
    """Top Lists: each list that has been read, with its years and first covers."""
    shown = []
    for key, (name, _) in BOOK_LISTS.items():
        found = kept['lists'].get(key)
        if not isinstance(found, dict) or not found.get('items'):
            continue
        covers = [(kept['books'].get(str(i['hardcover'])) or {}).get('picture') for i in found['items'][:8]]
        shown.append({'id': key, 'name': name, 'range': list_range(key, found), 'count': len(found['items']),
                      'pictures': [c for c in covers if c][:4]})
    return shown


def book_chart(list):
    """One top list in its order, an award's with the year each was given."""
    kept = kept_book_charts()
    found = kept['lists'].get(list)
    if not isinstance(found, dict) or not found.get('items'):
        raise Refused('This list is still being put together. Try again in a few minutes.')
    cards = [{**{k: v for k, v in kept['books'][str(i['hardcover'])].items() if k != 'readers'},
              **({'awarded': i['awarded']} if i.get('awarded') else {})}
             for i in found['items'] if isinstance(kept['books'].get(str(i['hardcover'])), dict)]
    return {'id': list, 'name': BOOK_LISTS[list][0], 'range': list_range(list, found), 'updated': int(found.get('at') or 0),
            'books': marked(cards, book_context())}


def wikidata_winners(award):
    """An award's winners from Wikidata, newest first: {item, title, year, authors}, people left out. At most one query a
    minute, as Wikidata asks of busy clients; [] when it doesn't answer."""
    query = ('SELECT ?work ?workLabel ?year (GROUP_CONCAT(DISTINCT ?authorLabel; separator="|") AS ?authors) WHERE { '
             f'?work p:P166 ?st . ?st ps:P166 wd:{award} . ?st pq:P585 ?date . FILTER NOT EXISTS {{ ?work wdt:P31 wd:Q5 }} '
             'OPTIONAL { ?work wdt:P50 ?author . ?author rdfs:label ?authorLabel . FILTER(LANG(?authorLabel) = "en") } '
             'BIND(YEAR(?date) AS ?year) ?work rdfs:label ?workLabel . FILTER(LANG(?workLabel) = "en") } '
             'GROUP BY ?work ?workLabel ?year ORDER BY DESC(?year)')
    request = urllib.request.Request(WIKIDATA + '?' + urllib.parse.urlencode({'query': query, 'format': 'json'}),
                                     headers={'User-Agent': 'Prism/1', 'Accept': 'application/sparql-results+json'})
    with site_turn('wikidata', wait=300, gap=61) as turn:
        if not turn:
            return []
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                rows = json.loads(response.read(10_000_000))['results']['bindings']
        except Exception:
            return []
    winners = []
    for row in rows if isinstance(rows, list) else []:
        value = lambda name: str(((row.get(name) or {}) if isinstance(row, dict) else {}).get('value') or '')
        item = re.fullmatch(r'https?://www\.wikidata\.org/entity/(Q\d{1,12})', value('work'))
        year = int(value('year')) if re.fullmatch(r'\d{4}', value('year')) else 0
        if item and 1900 < year < 2100 and words(value('workLabel')):
            winners.append({'item': item[1], 'title': safe(value('workLabel'))[:300], 'year': year,
                            'authors': people(value('authors').split('|'))[:6]})
    return winners


def same_people(one, other):
    """An author in common, whichever order the names come in (Liu Cixin, Cixin Liu)."""
    return bool({frozenset(words(a).split()) for a in one} & {frozenset(words(a).split()) for a in other})


def winner_fits(winner, found):
    """A Hardcover book that is this winner: the same title, and an author in common or (under a pen name) out in the
    three years before the award."""
    return words(found['title'].split(':')[0]) == words(winner['title'].split(':')[0]) and (
        same_people(winner['authors'], found['authors']) or winner['year'] - 3 <= (found['year'] or 0) <= winner['year'])


def match_winners(kept, winners):
    """Each winner's Hardcover book, kept by its Wikidata item: by its exact title, 20 titles a call, the most read of
    those that fit; then those still missing searched by "title author", 40 a week. One not found is tried again after
    four weeks. A title that finds only a stray copy, read by almost no one, is searched too: Hardcover's own book may
    spell it otherwise (To Kill A Mockingbird)."""
    now, weak = time.time(), set()
    due = [w for w in winners if not isinstance(kept['matched'].get(w['item']), dict)
           or not kept['matched'][w['item']].get('id') and now - (kept['matched'][w['item']].get('at') or 0) > 4 * WEEK]
    for start in range(0, len(due), 20):
        batch = due[start:start + 20]
        data = ask_hardcover('query($t: [String!]) { books(where: {title: {_in: $t}}, order_by: {users_count: desc}, '
                             'limit: 300) { ' + HARDCOVER_CARD + ' } }', {'t': sorted({w['title'] for w in batch})}, wait=60)
        if data is None:
            return
        rows = [(kept_book(b), b.get('users_count') or 0) for b in data.get('books') or [] if isinstance(b, dict) and type(b.get('id')) is int]
        for winner in batch:
            fits = [(found, readers) for found, readers in rows if winner_fits(winner, found)]
            if fits:
                found, readers = max(fits, key=lambda fit: fit[1])
                kept['books'][str(found['id'])] = {**book_card(found), 'readers': readers}
                kept['matched'][winner['item']] = {'id': found['id'], 'at': now}
                if readers < 10:
                    weak.add(winner['item'])
    searched = {}
    for winner in [w for w in due if w['item'] in weak or not (kept['matched'].get(w['item']) or {}).get('id')][:40]:
        hits = search_hardcover(' '.join([winner['title'], *winner['authors'][:1]]))
        if hits is None:
            break
        readers = lambda h: h.get('users_count') if isinstance(h.get('users_count'), int) else 0
        hit = max((h for h in hits if words(str(h.get('title') or '').split(':')[0]) == words(winner['title'].split(':')[0])
                   and same_people(winner['authors'], [given_name_first(str(a)) for a in h.get('author_names') or []])),
                  key=readers, default=None)
        stray = kept['books'].get(str((kept['matched'].get(winner['item']) or {}).get('id'))) if winner['item'] in weak else None
        searched[winner['item']] = int(hit['id']) if hit and readers(hit) > ((stray or {}).get('readers') or 0) else 0
    ids = sorted({id for id in searched.values() if id})
    data = ids and ask_hardcover('query($ids: [Int!]) { books(where: {id: {_in: $ids}}) { ' + HARDCOVER_CARD + ' } }',
                                 {'ids': ids}, wait=60)
    found = {b['id']: b for b in (data or {}).get('books') or [] if isinstance(b, dict) and type(b.get('id')) is int}
    for item, id in searched.items():
        if id in found:
            kept['books'][str(id)] = {**book_card(kept_book(found[id])), 'readers': found[id].get('users_count') or 0}
            kept['matched'][item] = {'id': id, 'at': now}
        elif not id and item not in weak:     # The stray copy stays when the search finds nothing better.
            kept['matched'][item] = {'id': 0, 'at': now}


def refresh_book_charts():
    """Reads each list that is a week old, and any card kept before cards carried a subtitle. One at a time, at most
    once a day."""
    STATE.mkdir(parents=True, exist_ok=True)
    with open(STATE / 'book-charts.lock', 'w') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return
        kept = read_book_charts()
        if time.time() - (kept.get('tried') or 0) < DAY:
            return     # Another one just finished.
        kept['tried'] = time.time()
        save_private(BOOK_CHARTS, kept)
        for key, (_, award) in BOOK_LISTS.items():
            if time.time() - ((kept['lists'].get(key) or {}).get('at') or 0) < WEEK:
                continue
            if award is None:
                year = datetime.date.today().year
                data = ask_hardcover('query($y: Int!) { books(where: {release_year: {_eq: $y}}, order_by: {users_read_count: desc}, '
                                     'limit: 30) { ' + HARDCOVER_CARD + ' } }', {'y': year}, wait=60)
                rows = [kept_book(b) for b in (data or {}).get('books') or [] if isinstance(b, dict) and type(b.get('id')) is int]
                if len(rows) < 10:
                    continue     # Not answering, or early January: the last copy stays.
                for found in rows:
                    kept['books'][str(found['id'])] = book_card(found)
                kept['lists'][key] = {'at': time.time(), 'year': year, 'items': [{'hardcover': f['id']} for f in rows]}
            else:
                winners = wikidata_winners(award)
                if len(winners) < 10:
                    continue
                match_winners(kept, winners)
                years = {}
                for winner in winners:     # Joint winners: the one most read on Hardcover.
                    id = (kept['matched'].get(winner['item']) or {}).get('id')
                    book = kept['books'].get(str(id)) if id else None
                    if book and (book.get('readers') or 0) >= (years.get(winner['year'], (None, -1))[1]):
                        years[winner['year']] = (id, book.get('readers') or 0)
                kept['lists'][key] = {'at': time.time(), 'items': [{'hardcover': id, 'awarded': year}
                                                                   for year, (id, _) in sorted(years.items(), reverse=True)]}
            save_private(BOOK_CHARTS, kept)
        if unfilled_cards(kept):
            fill_cards(kept)
            save_private(BOOK_CHARTS, kept)


# The reader. A book's text goes to the app through here, as subtitles do: macOS won't let the app fetch plain
# http itself. Storyteller's aligner (npm @storyteller/align 0.2.18, which npm installs as `align`) matches an
# audiobook in one file to its ebook once, and the times of each sentence are kept here, with the copy of the text
# that names every sentence. Nothing of the audio is kept.

READ_ALONG = STATE / 'read-along'
ALIGNER = SETTINGS.get('aligner')


def item_files(item):
    """Where one item's ebook and audio files are, as Audiobookshelf names them, for the library's copy."""
    media = item.get('media') or {}
    audio = sorted((f for f in media.get('audioFiles') or [] if not f.get('exclude')), key=lambda f: f.get('index') or 0)
    return {'ebook': ((media.get('ebookFile') or {}).get('metadata') or {}).get('path'),
            'audio': [(f.get('metadata') or {}).get('path') for f in audio],
            'language': str((media.get('metadata') or {}).get('language') or '')}


def library_files():
    """Each item's files, from the library's two-minute copy, so a book is opened without signing in again."""
    book_library()
    with contextlib.suppress(OSError, ValueError):
        return json.loads(LIBRARY_CACHE.read_text()).get('files') or {}
    return {}


def on_drive(inside):
    """A file Audiobookshelf lists, on this drive. One outside the book library is refused."""
    real = download_on_drive(inside).resolve()
    if not real.is_relative_to(BOOK_LIBRARY.resolve()) or not real.is_file():
        raise Refused('That book’s file isn’t where Audiobookshelf says it is.')
    return real


def in_book(base, href):
    """A link inside an EPUB, as the name of the file it points to, and its fragment."""
    name, _, fragment = href.partition('#')
    path = posixpath.normpath(posixpath.join(base, urllib.parse.unquote(name))) if name else base
    return path, fragment


def epub(path, with_files):
    """An EPUB's reading order and contents list, and its files if asked. A name that would land outside the
    book's folder, or a book too large to send, is refused."""
    try:
        with zipfile.ZipFile(path) as book:
            entries = [i for i in book.infolist() if not i.is_dir()]
            names = {i.filename for i in entries}
            if (len(entries) > 5000 or sum(i.file_size for i in entries) > 150_000_000
                    or any(n.startswith('/') or '\\' in n or '..' in n.split('/') for n in names)):
                raise ValueError
            package = ET.fromstring(book.read('META-INF/container.xml')).find('.//{*}rootfile').get('full-path')
            opf, base = ET.fromstring(book.read(package)), posixpath.dirname(package)
            manifest = {item.get('id'): item for item in opf.iterfind('{*}manifest/{*}item')}
            spine = [in_book(base, manifest[r.get('idref')].get('href'))[0] for r in opf.iterfind('{*}spine/{*}itemref')
                     if r.get('idref') in manifest]
            spine = [name for name in spine if name in names]
            if not spine:
                raise ValueError
            toc = []

            def entry(title, href, at, level):
                name, fragment = in_book(at, href or '')
                title = safe(title)[:200]
                if title and name in names:
                    toc.append({'title': title, 'href': name + ('#' + fragment if fragment else ''), 'level': min(level, 3)})

            nav = next((i for i in manifest.values() if 'nav' in (i.get('properties') or '').split()), None)
            with contextlib.suppress(ET.ParseError, KeyError):
                if nav is not None:
                    at = posixpath.dirname(in_book(base, nav.get('href'))[0])
                    page = ET.fromstring(book.read(in_book(base, nav.get('href'))[0]))
                    kind = '{http://www.idpf.org/2007/ops}type'
                    found = next((n for n in page.iterfind('.//{*}nav') if n.get(kind) == 'toc'), None)

                    def walk(ol, level):
                        for li in ol.iterfind('{*}li'):
                            link = li.find('{*}a')
                            if link is not None:
                                entry(' '.join(''.join(link.itertext()).split()), link.get('href'), at, level)
                            for inner in li.iterfind('{*}ol'):
                                walk(inner, level + 1)
                    for ol in ([] if found is None else found.iterfind('{*}ol')):
                        walk(ol, 0)
            ncx = next((i for i in manifest.values() if i.get('media-type') == 'application/x-dtbncx+xml'), None)
            with contextlib.suppress(ET.ParseError, KeyError):
                if not toc and ncx is not None:
                    name = in_book(base, ncx.get('href'))[0]

                    def points(parent, level):
                        for point in parent.iterfind('{*}navPoint'):
                            label, content = point.find('{*}navLabel/{*}text'), point.find('{*}content')
                            entry(''.join(label.itertext()) if label is not None else '', content.get('src') if content is not None else '',
                                  posixpath.dirname(name), level)
                            points(point, level + 1)
                    points(ET.fromstring(book.read(name)).find('{*}navMap'), 0)
            files = [{'path': i.filename, 'data': base64.b64encode(book.read(i)).decode()}
                     for i in entries if i.filename != 'mimetype'] if with_files else None
            return {'spine': spine, 'toc': toc, 'files': files}
    except (OSError, ValueError, KeyError, AttributeError, ET.ParseError, zipfile.BadZipFile):
        raise Refused('This ebook can’t be opened.') from None


def clock(value):
    """A SMIL time, such as 587.22s, 500ms or 00:01:44.16, in seconds."""
    value = str(value or '').strip()
    for unit, scale in (('ms', 0.001), ('min', 60), ('h', 3600), ('s', 1)):
        if value.endswith(unit):
            return float(value[:-len(unit)]) * scale
    parts = [float(p) for p in value.split(':')]
    return sum(p * 60 ** i for i, p in enumerate(reversed(parts)))


def sentence_times(path):
    """When each sentence is read, from an aligned EPUB's media overlays: for each file of text, the sentences in
    the order they are read, as [id, start, end]. Its audio has to be the one file."""
    times, sources = {}, set()
    with zipfile.ZipFile(path) as book:
        for name in book.namelist():
            if not name.endswith('.smil'):
                continue
            for par in ET.fromstring(book.read(name)).iterfind('.//{*}par'):
                text, audio = par.find('{*}text'), par.find('{*}audio')
                if text is None or audio is None:
                    continue
                doc, fragment = in_book(posixpath.dirname(name), text.get('src') or '')
                sources.add(in_book(posixpath.dirname(name), audio.get('src') or '')[0])
                if fragment:
                    times.setdefault(doc, []).append([fragment, round(clock(audio.get('clipBegin')), 2), round(clock(audio.get('clipEnd')), 2)])
    if len(sources) != 1:
        raise ValueError('The aligned book has no audio, or more than one file of it.')
    for sentences in times.values():
        sentences.sort(key=lambda s: s[1])
    return times


def matched_to(ebook, audio):
    """What a book's read-along was made from: when its files changed, it is made again."""
    return [ebook.name, ebook.stat().st_size, audio.name, audio.stat().st_size]


def read_along_state(id):
    """Read from files here only, so the reader can ask while it waits."""
    folder = READ_ALONG / id
    if (folder / 'timings.json').exists() and (folder / 'text.epub').exists():
        return 'ready'
    with contextlib.suppress(OSError):
        with (folder / 'align.lock').open('a') as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return 'aligning'
    with contextlib.suppress(OSError):
        if time.time() - (folder / 'started').stat().st_mtime < 60:     # Started, and not yet holding the lock.
            return 'aligning'
    return 'failed' if (folder / 'failed').exists() else 'none'


def pair_files(files, id, audio):
    """Where the ebook and the one audio file of a book to read along with are, as Audiobookshelf names them, or
    None when it has no such pair."""
    book, sound = files.get(id) or {}, files.get(audio) or {}
    language = (sound.get('language') or book.get('language') or 'en').casefold()
    if not book.get('ebook') or len(sound.get('audio') or []) != 1 or not re.match(r'en\b|eng|english', language):
        return None
    return book['ebook'], sound['audio'][0]


def readable(id, audio):
    """The ebook and the one audio file of a book to read along with, or None when it has no such pair."""
    pair = pair_files(library_files(), id, audio)
    return (on_drive(pair[0]), on_drive(pair[1])) if pair else None


def ebook(id, have):
    """A book to read: its files, unless this Mac has these already, its reading order and its contents. Once its
    audiobook is matched to it, the text is the copy that names every sentence."""
    entry = library_files().get(id) or {}
    if not entry.get('ebook'):
        raise Refused('That ebook is no longer in Audiobookshelf.')
    original = on_drive(entry['ebook'])
    aligned = READ_ALONG / id / 'text.epub'
    with contextlib.suppress(OSError, ValueError, KeyError):
        if read_along_state(id) == 'ready' and json.loads((READ_ALONG / id / 'timings.json').read_text())['from'][:2] == matched_to(original, original)[:2]:
            original = aligned
    digest = hashlib.sha256(original.read_bytes()).hexdigest()
    return {'digest': digest, **epub(original, have != digest)}


def read_along(id, audio, start):
    """When each sentence of a book is read in its audiobook. "new" matches them if they never were, and "again"
    after it failed. Without either, only files here are read, so the reader can ask again while it waits."""
    state = read_along_state(id)
    if state == 'ready':
        timings = json.loads((READ_ALONG / id / 'timings.json').read_text())
        pair = readable(id, audio) if start else None
        if not start or (pair and timings['from'] == matched_to(*pair)):
            return {'state': 'ready', 'times': timings['times']}
        state = 'none'     # The ebook or the audiobook changed.
    if start and (state == 'none' or (state == 'failed' and start == 'again')):
        if not readable(id, audio):
            return {'state': 'unavailable', 'times': None}
        (READ_ALONG / id).mkdir(parents=True, exist_ok=True)
        (READ_ALONG / id / 'started').touch()
        # Its own session, so ssh returns at once and the matching finishes if the app goes away.
        subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--align', id, audio],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        state = 'aligning'
    return {'state': state, 'times': None}


def align_worker(id, audio):
    """Matches one book's audiobook to its ebook. Run by read_along, or by hand: helper.py --align <ebook> <audiobook>."""
    folder = READ_ALONG / id
    folder.mkdir(parents=True, exist_ok=True)
    with (folder / 'align.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        work = Path(tempfile.mkdtemp(prefix='work-', dir=folder))
        try:
            pair = readable(id, audio)
            if not pair:
                raise ValueError('This book has no ebook and audiobook in one file to match.')
            book, sound = pair
            (work / 'audio').mkdir()
            (work / 'audio' / sound.name).symlink_to(sound)
            done = subprocess.run([ALIGNER, '--ctc', '--device', 'mlx', '--model', 'quartznet15x5', '--language', 'en',
                                   '--autoupgrade', '--audiobook', str(work / 'audio'), '--epub', str(book),
                                   '--output', str(work / 'out.epub'), '--reports', str(work / 'report.json'), '--no-progress'],
                                  cwd=work, capture_output=True, text=True, timeout=4 * 3600,
                                  env={**os.environ, 'PATH': f'{Path(ALIGNER).parent}:/usr/bin:/bin'})     # Its node.
            if done.returncode:
                raise RuntimeError((done.stderr or done.stdout).strip()[-2000:])
            times = sentence_times(work / 'out.epub')
            with zipfile.ZipFile(work / 'out.epub') as aligned, zipfile.ZipFile(work / 'text.epub', 'w') as text:
                for info in aligned.infolist():
                    if not info.filename.lower().endswith(BOOK_AUDIO):
                        text.writestr(info, aligned.read(info), zipfile.ZIP_STORED if info.filename == 'mimetype' else zipfile.ZIP_DEFLATED)
            epub(work / 'text.epub', False)
            (work / 'timings.json').write_text(json.dumps({'from': matched_to(book, sound), 'times': times}))
            for name in ('text.epub', 'report.json', 'timings.json'):     # The times last: they say it's ready.
                os.replace(work / name, folder / name)
            (folder / 'failed').unlink(missing_ok=True)
        except Exception as error:     # Kept here only: the app is told it failed, never why.
            (folder / 'failed').write_text(f'{datetime.datetime.now().isoformat()} {type(error).__name__}: {error}'[:4000])
        finally:
            shutil.rmtree(work, ignore_errors=True)
            (folder / 'started').unlink(missing_ok=True)


# KOReader sync: where the person's Kindle (KOReader) and SoundLeaf got to in a book, on their own KOReader sync server
# (koreader/kosync), and where the apps' readers did. A place there is an xpointer into the book's original EPUB, as
# KOReader's engine names it: /body/DocFragment[N]/body/p[16]/text().84, N counting the spine's files. The apps show
# the original or its read-along copy, whose sentence spans split the original's inline elements, so they never handle
# xpointers: a place goes between the helper and the apps as a chapter (its index in the apps' spine) and an offset in
# that chapter's text, which is the same in both copies.

KOREADER = SETTINGS.get('koreader') or {}
KOREADER_DOCS = STATE / 'koreader-docs.json'          # Each ebook's KOReader id and chapters, by its file.
KOREADER_PLACES = STATE / 'koreader-places.json'      # The server's places as last read, for Settings.
KOREADER_DEVICES = STATE / 'koreader-devices.json'    # The apps' devices by the device_id KOReader is told.
KOREADER_APP_NAMES = ('Prism', 'Media Manager')     # The device name the apps' places carry; the second from before the rename.
KOREADER_AGE = 600     # Settings' books with a place are read again after ten minutes.
# Elements KOReader lays out as blocks: a place the apps write names the innermost one around it.
BLOCKS = frozenset(('address', 'article', 'aside', 'blockquote', 'body', 'center', 'dd', 'div', 'dl', 'dt', 'figcaption',
                    'figure', 'footer', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'header', 'hr', 'li', 'main', 'nav', 'ol', 'p',
                    'pre', 'section', 'table', 'tbody', 'td', 'tfoot', 'th', 'thead', 'tr', 'ul'))
AN_XPOINTER = re.compile(r'/body(?:\[1\])?/DocFragment\[([1-9]\d{0,4})\]((?:/[A-Za-z][\w:.-]{0,40}(?:\[[1-9]\d{0,5}\])?){0,80})'
                         r'(?:/text\(\)(?:\[([1-9]\d{0,5})\])?)?(?:\.(\d{1,8}))?')


def koreader_doc(path):
    """KOReader's id for a book file: one MD5 of 1 KB samples at 0, then 1 KB << 2i for i = 0 to 10 (1 KB, 4 KB,
    16 KB, …), stopping at the end of the file (util.partialMD5, whose first shift, by -2, comes to 0)."""
    digest = hashlib.md5()
    with open(path, 'rb') as file:
        for at in (0, *(1024 << 2 * i for i in range(11))):
            file.seek(at)
            sample = file.read(1024)
            if not sample:
                break
            digest.update(sample)
    return digest.hexdigest()


def chapter_tree(data):
    """A chapter's body as nodes in order: ('text', str) and ('el', name, children, id). HTML's named entities are
    known, as the browser knows them in an XHTML file. A file that isn't XML has no text here."""
    def numbered(found):
        name = found[1].decode()
        known = html.entities.name2codepoint.get(name)
        return f'&#{known};'.encode() if known and name not in ('amp', 'lt', 'gt', 'quot', 'apos') else found[0]
    body = None
    for given in (data, re.sub(rb'&([A-Za-z][A-Za-z0-9]{1,31});', numbered, data)):     # Named entities without a DTD too.
        parser = ET.XMLParser()
        parser.entity.update(html.entities.entitydefs)
        with contextlib.suppress(ET.ParseError):
            body = ET.fromstring(given, parser=parser).find('{*}body')
            break

    def nodes(element):
        found = [('text', element.text)] if element.text else []
        for child in element:
            if isinstance(child.tag, str):
                found.append(('el', child.tag.rpartition('}')[2].lower(), nodes(child), child.get('id')))
            if child.tail:
                found.append(('text', child.tail))
        return found
    return [] if body is None else nodes(body)


def text_size(node):
    return len(node[1]) if node[0] == 'text' else sum(map(text_size, node[2]))


def chapter_text(nodes):
    return ''.join(node[1] if node[0] == 'text' else chapter_text(node[2]) for node in nodes)


def koreader_chapters(path):
    """What a place needs of a book: the files KOReader numbers DocFragment[N] (every spine item the manifest has, in
    order, linear or not), the apps' spine (those whose file is there, as epub() gives it), each fragment's text length
    and the contents' titles by fragment."""
    with zipfile.ZipFile(path) as book:
        package = ET.fromstring(book.read('META-INF/container.xml')).find('.//{*}rootfile').get('full-path')
        opf, base = ET.fromstring(book.read(package)), posixpath.dirname(package)
        manifest = {item.get('id'): item.get('href') for item in opf.iterfind('{*}manifest/{*}item') if item.get('id') and item.get('href')}
        fragments = [in_book(base, manifest[r.get('idref')])[0] for r in opf.iterfind('{*}spine/{*}itemref') if r.get('idref') in manifest]
        names = set(book.namelist())
        lengths = [text_size(('el', '', chapter_tree(book.read(name)), None)) if name in names else 0 for name in fragments]
    contents = epub(path, False)
    titles = sorted((fragments.index(name), entry['title']) for entry in contents['toc']
                    for name in [in_book('', entry['href'])[0]] if name in fragments)
    return {'fragments': fragments, 'spine': contents['spine'], 'lengths': lengths, 'titles': titles}


def koreader_book(id):
    """An ebook item's original file and what KOReader sync needs of it, worked out once per file: kept by its path,
    size and modified time."""
    entry = library_files().get(id) or {}
    if not entry.get('ebook'):
        raise Refused('That ebook is no longer in Audiobookshelf.')
    path = on_drive(entry['ebook'])
    stat = path.stat()
    file = [str(path), stat.st_size, stat.st_mtime_ns]
    STATE.mkdir(parents=True, exist_ok=True)
    with KOREADER_DOCS.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            kept = json.loads(KOREADER_DOCS.read_text())
        except (OSError, ValueError):
            kept = {}
        book = kept.get(id) if isinstance(kept, dict) else None
        if not isinstance(book, dict) or book.get('file') != file:
            try:
                book = {'file': file, 'doc': koreader_doc(path), **koreader_chapters(path)}
            except (OSError, ValueError, KeyError, AttributeError, zipfile.BadZipFile, ET.ParseError):
                raise Refused('This ebook can’t be opened.') from None
            kept = {**{k: v for k, v in (kept if isinstance(kept, dict) else {}).items() if k != id}, id: book}
            save_private(KOREADER_DOCS, dict(list(kept.items())[-2000:]))
    return path, book


def contents_title(book, fragment):
    """The contents' title for the part a fragment is in: the last one at or before it."""
    return next((title for at, title in reversed(book['titles']) if at <= fragment), '')


def kept_texts(nodes):
    """An element's text children as KOReader keeps them, with where each starts in the element's text: it drops
    whitespace alone at the start or end, or next to a block."""
    found, at = [], 0
    for i, node in enumerate(nodes):
        if node[0] == 'text':
            beside = [nodes[j] for j in (i - 1, i + 1) if 0 <= j < len(nodes)]
            if node[1].strip(' \t\r\n') or (len(beside) == 2 and not any(n[0] == 'el' and n[1] in BLOCKS for n in beside)):
                found.append((at, node[1]))
        at += text_size(node)
    return found


def collapsed_offset(text, given):
    """Where KOReader's offset in a text is in the text here: its parser (crengine's PreProcessXmlString) makes each
    tab and line break a space and keeps each run of spaces as one, at the start of a text too."""
    at = seen = 0
    while at < len(text) and seen < given:
        if text[at] in ' \t\r\n':
            while at + 1 < len(text) and text[at + 1] in ' \t\r\n':
                at += 1
        at += 1
        seen += 1
    return at


def offset_of(nodes, steps, text_step):
    """The offset in a chapter's text that an xpointer's steps lead to: the deepest element that fits, then its text
    and the offset in it where those fit."""
    start = 0
    for name, index in steps:
        at, seen, found = start, 0, None
        for node in nodes:
            if node[0] == 'el' and node[1] == name:
                seen += 1
                if seen == int(index or 1):
                    found = node
                    break
            at += text_size(node)
        if found is None:
            return start
        start, nodes = at, found[2]
    if text_step:
        texts = kept_texts(nodes)
        k, given = text_step
        if int(k or 1) <= len(texts):
            at, text = texts[int(k or 1) - 1]
            return start + at + min(collapsed_offset(text, int(given or 0)), max(len(text) - 1, 0))
    return start


def xpointer_at(nodes, offset):
    """The steps of a paragraph for an offset in a chapter's text: the innermost block around its first letter at or
    after the offset, and the paragraph's first text when it starts with text. Elements are counted as KOReader counts
    them; an offset inside a text would depend on the whitespace it drops, so a place names the paragraph's start."""
    text = chapter_text(nodes)
    while offset < len(text) and text[offset].isspace():
        offset += 1
    if offset >= len(text):
        return None
    path, block, start = [], None, 0
    while True:
        at, counts, inside = start, {}, None
        for node in nodes:
            if node[0] == 'el':
                counts[node[1]] = counts.get(node[1], 0) + 1
            size = text_size(node)
            if at <= offset < at + size:
                inside = node if node[0] == 'el' else None
                break
            at += size
        if inside is None:
            break
        many = sum(1 for n in nodes if n[0] == 'el' and n[1] == inside[1]) > 1
        path.append(f'/{inside[1]}[{counts[inside[1]]}]' if many else f'/{inside[1]}')
        if inside[1] in BLOCKS:
            block = (''.join(path), inside[2])
        nodes, start = inside[2], at
    if block is None:
        return None
    steps, children = block
    if children and children[0][0] == 'text' and children[0][1].strip():
        steps += '/text()[1].0' if sum(1 for n in children if n[0] == 'text') > 1 else '/text().0'
    return steps


def koreader_device(given):
    """The device_id KOReader is told for one of the apps' devices, stable for the name it gives, and that name."""
    name = re.sub(r'[^\w .’\'-]', '', given).strip()[:60]
    # The id is made as before the app was named Prism, so places a device saved then stay its own.
    return hashlib.sha256(('media-manager:' + (name or 'Media Manager')).encode()).hexdigest()[:32].upper(), name or 'Prism'


def kosync(path, body=None):
    """One call to the KOReader sync server, as KOReader makes it. Raises urllib.error.HTTPError (401: the login is
    refused), OSError or ValueError."""
    request = urllib.request.Request(KOREADER['url'].rstrip('/') + path, data=None if body is None else json.dumps(body).encode(),
                                     method='GET' if body is None else 'PUT',
                                     headers={'x-auth-user': KOREADER['user'], 'x-auth-key': KOREADER['key'],
                                              'Accept': 'application/vnd.koreader.v1+json', 'Content-Type': 'application/json'})
    with urllib.request.urlopen(request, timeout=6) as reply:
        found = json.loads(reply.read(200_000) or b'{}')
    return found if isinstance(found, dict) else {}


@contextlib.contextmanager
def koreader_places():
    """The server's places as last read, by KOReader id, changed under a lock: {'docs', 'state', 'checked'}."""
    STATE.mkdir(parents=True, exist_ok=True)
    with KOREADER_PLACES.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            kept = json.loads(KOREADER_PLACES.read_text())
        except (OSError, ValueError):
            kept = {}
        if not isinstance(kept, dict) or not isinstance(kept.get('docs'), dict):
            kept = {'docs': {}}
        yield kept
        kept['docs'] = dict(list(kept['docs'].items())[-2000:])
        save_private(KOREADER_PLACES, kept)


def server_place(found):
    """What of a place the server gave is kept: only what a place has, checked."""
    place = {'progress': found.get('progress'), 'percentage': found.get('percentage'), 'device': found.get('device'),
             'device_id': found.get('device_id'), 'timestamp': found.get('timestamp')}
    fits = (isinstance(place['progress'], str) and 0 < len(place['progress']) <= 2000
            and type(place['percentage']) in (int, float) and 0 <= place['percentage'] <= 1
            and type(place['timestamp']) in (int, float) and isinstance(place['device'], str) and isinstance(place['device_id'], str))
    return {**place, 'device': place['device'][:100], 'device_id': place['device_id'][:100]} if fits else None


def read_server_place(doc):
    """The server's place for a book, noted for Settings: (place or None, state). Never raises."""
    try:
        place, state = server_place(kosync(f'/syncs/progress/{doc}')), 'ok'
    except urllib.error.HTTPError as error:
        place, state = None, 'refused' if error.code == 401 else 'unreachable'
    except (OSError, ValueError):
        place, state = None, 'unreachable'
    with koreader_places() as kept:
        kept['state'] = state
        if state == 'ok':
            kept['docs'][doc] = place
    return place, state


def device_said(place, device):
    """Which device a place came from, as the apps say it, and whether it is the asking device."""
    mine = koreader_device(device)[0]
    if place['device_id'] == mine:
        return '', True
    if place['device'] in KOREADER_APP_NAMES:
        with contextlib.suppress(OSError, ValueError, AttributeError):
            return str(json.loads(KOREADER_DEVICES.read_text()).get(place['device_id']) or 'Prism'), False
        return 'Prism', False
    if place['device'].lower().startswith('kindle'):
        return 'Kindle', False
    return place['device'] or 'Another Device', False


def apps_place(place, path, book, device):
    """A server place as the apps take it: the chapter (in the apps' spine) and the offset in its text, where it was
    read and when. A place that doesn't fit this book goes by its percentage."""
    found = AN_XPOINTER.fullmatch(place['progress'])
    fragment = int(found[1]) - 1 if found else -1
    if 0 <= fragment < len(book['fragments']) and book['fragments'][fragment] in book['spine']:
        steps = re.findall(r'/([A-Za-z][\w:.-]*)(?:\[(\d+)\])?', found[2])
        with zipfile.ZipFile(path) as file:
            nodes = chapter_tree(file.read(book['fragments'][fragment]))
        if steps and steps[0][0] == 'body':
            offset = offset_of(nodes, steps[1:], (found[3], found[4]) if '/text()' in place['progress'] else None)
        else:
            offset = 0
    else:
        # By its percentage of the book's text.
        wanted, fragment, offset = place['percentage'] * sum(book['lengths']), 0, 0
        for fragment, length in enumerate(book['lengths']):
            if wanted <= length and book['fragments'][fragment] in book['spine']:
                offset = int(wanted)
                break
            wanted -= length
        else:
            fragment = book['fragments'].index(book['spine'][-1])
    name, mine = device_said(place, device)
    return {'index': book['spine'].index(book['fragments'][fragment]), 'offset': offset, 'percentage': place['percentage'],
            'device': name, 'mine': mine, 'at': place['timestamp'], 'chapter': contents_title(book, fragment)}


def sentences_of(id, audio=None):
    """A book's read-along sentences, where they are: (times by chapter file, the aligned copy), or None when it has
    none ready, or it was made from other files (with `audio`, from that audiobook)."""
    if read_along_state(id) != 'ready':
        return None
    with contextlib.suppress(OSError, ValueError, KeyError, Refused):
        timings = json.loads((READ_ALONG / id / 'timings.json').read_text())
        pair = readable(id, audio) if audio else (on_drive((library_files().get(id) or {}).get('ebook')), None)
        if pair and timings['from'][:2] == matched_to(pair[0], pair[0])[:2] and (not audio or timings['from'] == matched_to(*pair)):
            return timings['times'], READ_ALONG / id / 'text.epub'
    return None


def sentence_offsets(copy, name):
    """Where each element with an id starts in a chapter's text, in the read-along copy."""
    with zipfile.ZipFile(copy) as file:
        nodes = chapter_tree(file.read(name))
    found, at = {}, 0

    def walk(nodes):
        nonlocal at
        for node in nodes:
            if node[0] == 'text':
                at += len(node[1])
            else:
                if node[3]:
                    found.setdefault(node[3], at)
                walk(node[2])
    walk(nodes)
    return found


def time_at(read, name, offset):
    """When the sentence at an offset in a chapter is read in the audiobook: the last one starting at or before it,
    or the chapter's first. None for a chapter with none."""
    times, copy = read
    sentences = times.get(name) or []
    if not sentences:
        return None
    starts = sentence_offsets(copy, name)
    before = [s for s in sentences if starts.get(s[0], 1 << 60) <= offset]
    return max(before, key=lambda s: starts[s[0]])[1] if before else sentences[0][1]


def book_sync_place(id, device):
    """The KOReader server's place for an ebook, as the apps take it, and when its sentence is read in the
    audiobook, where it has Read Along. None when the server has none or doesn't answer."""
    path, book = koreader_book(id)
    found, state = read_server_place(book['doc'])
    if not found:
        return {'place': None, 'listenAt': None, 'state': state}
    place = apps_place(found, path, book, device)
    read = sentences_of(id)
    listen = time_at(read, book['spine'][place['index']], place['offset']) if read else None
    return {'place': place, 'listenAt': listen, 'state': state}


def put_place(id, path, book, index, offset, at, device, forward=False):
    """Saves a place in the apps' terms on the server, unless it has a newer one, or with `forward` (Keep Audiobooks in
    Step) one at or ahead of the paragraph's start it would write: (saved, the server's place, whether the server
    answered: 'ok', 'refused' or 'unreachable')."""
    name = book['spine'][index]
    fragment = book['fragments'].index(name)
    with zipfile.ZipFile(path) as file:
        nodes = chapter_tree(file.read(name))
    if offset > text_size(('el', '', nodes, None)):
        raise Refused('The request has a value that is not allowed. Nothing was changed.')
    steps = xpointer_at(nodes, offset)
    found, state = read_server_place(book['doc'])
    if state != 'ok' or steps is None or (found and found['timestamp'] > at):
        return False, found, state
    progress = f'/body/DocFragment[{fragment + 1}]/body{steps}'
    if forward and found:
        # What is written, the paragraph's start, against the server's place, by its xpointer or else its percentage.
        there, written = (apps_place(p, path, book, device) for p in (found, {**found, 'progress': progress}))
        if (there['index'], there['offset']) >= (written['index'], written['offset']):
            return False, found, state
    device_id, said = koreader_device(device)
    place = {'document': book['doc'], 'progress': progress,
             'percentage': round((sum(book['lengths'][:fragment]) + offset) / max(1, sum(book['lengths'])), 4),
             'device': 'Prism', 'device_id': device_id}
    try:
        stamp = kosync('/syncs/progress', place).get('timestamp')
    except (OSError, ValueError):     # HTTPError is an OSError.
        return False, found, 'unreachable'
    with KOREADER_DEVICES.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            names = json.loads(KOREADER_DEVICES.read_text())
        except (OSError, ValueError):
            names = {}
        names = {**{k: v for k, v in (names if isinstance(names, dict) else {}).items() if k != device_id}, device_id: said}
        save_private(KOREADER_DEVICES, dict(list(names.items())[-50:]))
    with koreader_places() as kept:
        kept['docs'][book['doc']] = {**{k: v for k, v in place.items() if k != 'document'},
                                     'timestamp': stamp if type(stamp) in (int, float) else int(time.time())}
    return True, None, state


def set_book_sync_place(id, index, offset, at, device, audio):
    """Saves the apps' place in an ebook (a chapter of the apps' spine and an offset in its text, read at `at`) on the
    KOReader server, as its paragraph's start, unless the server has a newer one, which it answers instead. With Keep
    Audiobooks in Step, and `audio` (the audiobook, when it isn't playing under the text), the audiobook moves to the
    sentence too, only forward: not when its own place is ahead of the sentence, is newer, or the person finished it."""
    path, book = koreader_book(id)
    if index >= len(book['spine']) or (audio and not AN_ITEM.fullmatch(audio)):
        raise Refused('The request has a value that is not allowed. Nothing was changed.')
    saved, found, state = put_place(id, path, book, index, offset, at, device)
    if saved and audio and saved_preferences()['keepInStep']:
        read = sentences_of(id, audio)
        listen = time_at(read, book['spine'][index], offset) if read else None
        if listen is not None:
            with contextlib.suppress(Exception):     # The place is saved; the audiobook follows when it can.
                book_place(audio, listen, at, forward=True)
    return {'saved': saved, 'state': state, 'place': apps_place(found, path, book, device) if found and not saved else None}


def listened_place(audio, position, device):
    """Keep Audiobooks in Step, from helper.py --koreader-listened when the apps' player pauses or ends an audiobook:
    the KOReader server's place moves to the sentence being read, only forward: not when the server's place is at or
    ahead of its paragraph's start, or newer. Rewinding the audiobook leaves the reading place where it is."""
    with contextlib.suppress(Refused, OSError, ValueError, KeyError):
        if not saved_preferences()['keepInStep']:
            return
        id = next((b['ebook']['item'] for b in book_library()['books'] if b.get('ebook') and (b.get('audiobook') or {}).get('item') == audio), None)
        read = sentences_of(id, audio) if id else None
        if not read:
            return
        heard = [(s[1], name, s[0]) for name, sentences in read[0].items() for s in sentences if s[1] <= position]
        if not heard:
            return
        _, name, sentence = max(heard)
        path, book = koreader_book(id)
        offset = sentence_offsets(read[1], name).get(sentence)
        if name in book['spine'] and offset is not None:
            put_place(id, path, book, book['spine'].index(name), offset, time.time(), device, forward=True)


def book_sync_state(device):
    """KOReader sync for Settings: the account, whether the server answers, the last place saved and the books with a
    place, as last read. Read again in the background (helper.py --koreader-places) when ten minutes old."""
    with koreader_places() as kept:
        checked, state, docs = kept.get('checked') or 0, kept.get('state'), dict(kept['docs'])
    if not 0 <= time.time() - checked < KOREADER_AGE:
        with contextlib.suppress(OSError):
            subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--koreader-places'], stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    try:
        ids = json.loads(KOREADER_DOCS.read_text())
    except (OSError, ValueError):
        ids = {}
    books = []
    with contextlib.suppress(Refused):
        for entry in book_library()['books']:
            item = (entry.get('ebook') or {}).get('item')
            place = docs.get((ids.get(item) or {}).get('doc')) if isinstance(ids, dict) else None
            if place:
                said, mine = device_said(place, device)
                books.append({'id': item, 'title': entry['title'], 'percentage': place['percentage'], 'device': said, 'mine': mine,
                              'at': place['timestamp']})
    books.sort(key=lambda b: -b['at'])
    host = urllib.parse.urlsplit(KOREADER['url']).hostname or ''
    return {'user': KOREADER['user'], 'host': host, 'state': state, 'checked': checked or None, 'books': books}


def koreader_places_worker():
    """Reads the server's place for every library ebook, a third of a second apart, one worker at a time."""
    STATE.mkdir(parents=True, exist_ok=True)
    with (STATE / 'koreader-work.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        try:
            kosync('/users/auth')
            state = 'ok'
        except urllib.error.HTTPError as error:
            state = 'refused' if error.code == 401 else 'unreachable'
        except (OSError, ValueError):
            state = 'unreachable'
        if state == 'ok':
            with contextlib.suppress(Refused):
                for entry in book_library()['books']:
                    if entry.get('ebook'):
                        with contextlib.suppress(Refused, OSError):
                            _, book = koreader_book(entry['ebook']['item'])
                            if read_server_place(book['doc'])[1] != 'ok':
                                break
                            time.sleep(0.33)
        with koreader_places() as kept:
            kept.update(state=state if state != 'ok' else kept.get('state', 'ok'), checked=time.time())


BOOK_AUDIO = ('.m4b', '.m4a', '.mp3', '.mp4', '.aac', '.ogg', '.opus', '.flac', '.wav')


# Deleting. The app first asks for a plan and shows it; delete() works the plan out again and goes
# ahead only if it is the one that was shown. qBittorrent, Radarr, Sonarr and Seerr remove their own
# files and records. Audiobookshelf has the library read-only, so a book's files are removed here.

BUSY = ('probing', 'moving', 'grabbing', 'finalizing')     # The selector is moving this title's files.


def arr_send(app, method, path, body=None):
    request = urllib.request.Request(f"{SETTINGS[app]['url']}/api/v3/{path}", method=method,
                                     data=None if body is None else json.dumps(body).encode(),
                                     headers={'X-Api-Key': SETTINGS[app]['key'], 'Content-Type': 'application/json'})
    with urllib.request.urlopen(request, timeout=60) as response:
        response.read()


def seerr_media(api, kind, tmdb, tvdb=None):
    """Seerr's own records for a title: its media ID, if it has one, and its requests."""
    requests = [r for r in seerr_requests(api) if r.get('type') == kind and (
        (r.get('media') or {}).get('tvdbId') == tvdb if kind == 'tv' and tvdb else (r.get('media') or {}).get('tmdbId') == tmdb)]
    media = next(((r.get('media') or {}).get('id') for r in requests), None)
    if media is None and tmdb:
        with contextlib.suppress(Exception):
            media = (api.get(f'/{kind}/{int(tmdb)}').get('mediaInfo') or {}).get('id')
    return media, sorted(r['id'] for r in requests)


def selector_jobs():
    """The selector's jobs for the kinds of media the server is for: one of a kind setup was told to leave out is
    no one's request now, and has no tab to show it."""
    if not SELECTOR:
        return []
    try:
        jobs = json.loads(Path(SELECTOR['status']).read_text()).get('jobs', [])
    except (OSError, ValueError):
        return []
    return [j for j in jobs if isinstance(j, dict) and TYPE_KINDS.get(str(j.get('key')).split(':')[0]) in OFFERED]


def own_downloads(app, records, belongs, torrents):
    """The downloads Radarr or Sonarr recorded for these history records, when every record of the same
    download is for this title. A download shared with another title is left alone."""
    category = 'radarr' if app == 'radarr' else 'tv-sonarr'
    wanted = {str(r.get('downloadId') or '').lower() for r in records} & torrents.keys()
    kept = []
    for h in sorted(wanted):
        others = arr(app, f'history?page=1&pageSize=200&downloadId={h.upper()}').get('records', [])
        if torrents[h].get('category') == category and others and all(belongs(r) for r in others):
            kept.append(h)
    return kept


def torrent_items(hashes, torrents):
    return [{'kind': 'download', 'hash': h, 'title': safe(torrents[h].get('name', '')),
             'size': int(torrents[h].get('size') or 0)} for h in hashes]


def cleared_downloads(app, records, belongs, torrents):
    """This title's downloads that have left qBittorrent's list (cleared, or taken off with Remove) and whose files the
    helper noted then, so Delete takes them as it takes a listed one's: when every record of the download is for this
    title, as with own_downloads, and its files are where qBittorrent kept them: inside the downloads folder, below the
    folder it saved them in (a download saved without its own folder names that folder, which holds others), not a link,
    not the selector's test downloads, and neither inside nor around a listed download's. Anything else is left alone."""
    category = 'radarr' if app == 'radarr' else 'tv-sonarr'
    noted = cleared()
    gone = ({str(r.get('downloadId') or '').lower() for r in records} - torrents.keys()) & noted.keys()
    downloads = (DATA / 'torrents').resolve()
    listed = [download_on_drive(t['content_path']).resolve() for t in torrents.values() if t.get('content_path')]
    found = []
    for h in sorted(gone):
        entry, path = noted[h], download_on_drive(noted[h].get('path'))
        if entry.get('category') != category or not entry.get('save') or path.is_symlink() or not path.exists():
            continue
        real, saved = path.resolve(), download_on_drive(entry['save']).resolve()
        inside = real.relative_to(downloads).parts if real.is_relative_to(downloads) else ()
        if (not inside or inside[0] == 'selector-probes' or saved not in real.parents
                or any(real == other or real in other.parents or other in real.parents for other in listed)):
            continue
        others = arr(app, f'history?page=1&pageSize=200&downloadId={h.upper()}').get('records', [])
        if others and all(belongs(r) for r in others):
            found.append({'hash': h, 'path': str(real), 'title': safe(entry.get('name') or ''), 'size': int(entry.get('size') or 0)})
    return found


def cleared_items(found):
    return [{'kind': 'download', 'hash': e['hash'], 'title': e['title'], 'size': e['size']} for e in found]


def folder_on_drive(title):
    """A movie's or show's folder, if it has one now, so delete() can see that it went."""
    folder = DATA / str((title or {}).get('path') or '').removeprefix('/data/') if title else None
    return str(folder) if folder and folder.is_dir() and folder.parent.parent == DATA / 'media' else None


def movie_plan(tmdb, torrents):
    found = arr('radarr', f'movie?tmdbId={tmdb}')
    movie = found[0] if found else None
    app = seerr()
    media, requests = seerr_media(app.api, 'movie', tmdb)
    if not movie and media is None:
        raise Refused('That movie is no longer there. Nothing was changed.')
    plan = {'what': 'movie', 'id': tmdb, 'title': safe(movie['title'] if movie else 'Movie'), 'items': [],
            'radarr': movie['id'] if movie else None, 'seerr': media, 'requests': requests, 'hashes': [], 'cleared': [],
            'folder': folder_on_drive(movie)}
    if movie:
        job = next((j for j in selector_jobs() if j.get('key') == f"movie:{movie['id']}"), None)
        if job and job.get('state') in BUSY:
            raise Refused('The media selector is working on this movie right now. Try again in a few minutes. Nothing was changed.')
        records = arr('radarr', f"history/movie?movieId={movie['id']}") + [
            q for q in arr('radarr', 'queue?page=1&pageSize=500&includeUnknownMovieItems=true')['records'] if q.get('movieId') == movie['id']]
        plan['hashes'] = own_downloads('radarr', records, lambda r: r.get('movieId') == movie['id'], torrents)
        plan['cleared'] = cleared_downloads('radarr', records, lambda r: r.get('movieId') == movie['id'], torrents)
        if movie.get('hasFile'):
            plan['items'].append({'kind': 'library', 'title': 'Library copy', 'size': int(movie.get('sizeOnDisk') or 0)})
    plan['items'] += torrent_items(plan['hashes'], torrents) + cleared_items(plan['cleared'])
    if requests:
        plan['items'].append({'kind': 'request', 'title': 'Request', 'size': 0})
    return plan


def show_plan(tvdb, torrents):
    found = arr('sonarr', f'series?tvdbId={tvdb}')
    show = found[0] if found else None
    app = seerr()
    media, requests = seerr_media(app.api, 'tv', (show or {}).get('tmdbId'), tvdb)
    if not show and media is None:
        raise Refused('That show is no longer there. Nothing was changed.')
    plan = {'what': 'show', 'id': tvdb, 'title': safe(show['title'] if show else 'Show'), 'items': [],
            'sonarr': show['id'] if show else None, 'seerr': media, 'requests': requests, 'hashes': [], 'cleared': [],
            'folder': folder_on_drive(show)}
    if show:
        episodes = {f"tv:{e['id']}" for e in arr('sonarr', f"episode?seriesId={show['id']}")}
        if any(j.get('key') in episodes and j.get('state') in BUSY for j in selector_jobs()):
            raise Refused('The media selector is working on this show right now. Try again in a few minutes. Nothing was changed.')
        records = arr('sonarr', f"history/series?seriesId={show['id']}") + [
            q for q in arr('sonarr', 'queue?page=1&pageSize=500&includeUnknownSeriesItems=true')['records'] if q.get('seriesId') == show['id']]
        plan['hashes'] = own_downloads('sonarr', records, lambda r: r.get('seriesId') == show['id'], torrents)
        plan['cleared'] = cleared_downloads('sonarr', records, lambda r: r.get('seriesId') == show['id'], torrents)
        size = int((show.get('statistics') or {}).get('sizeOnDisk') or 0)
        if size:
            plan['items'].append({'kind': 'library', 'title': 'Library copy', 'size': size})
    plan['items'] += torrent_items(plan['hashes'], torrents) + cleared_items(plan['cleared'])
    if requests:
        plan['items'].append({'kind': 'request', 'title': 'Request', 'size': 0})
    return plan


def download_plan(hash, torrents):
    """A download brings its whole movie with it. Anything else is just the download and its files."""
    torrent = torrents.get(hash)
    if not torrent or torrent.get('category') == 'selector-probe':
        raise Refused('That download is no longer in the list. Nothing was changed.')
    if torrent.get('category') == 'radarr':
        records = arr('radarr', f'history?page=1&pageSize=200&downloadId={hash.upper()}').get('records', []) + [
            q for q in arr('radarr', 'queue?page=1&pageSize=500&includeUnknownMovieItems=true')['records']
            if str(q.get('downloadId') or '').lower() == hash]
        movies = {r.get('movieId') for r in records if r.get('movieId')}
        if len(movies) == 1:
            with contextlib.suppress(urllib.error.HTTPError):     # Radarr no longer has the movie.
                plan = movie_plan(arr('radarr', f'movie/{movies.pop()}')['tmdbId'], torrents)
                if hash in plan['hashes']:
                    return plan
    return {'what': 'download', 'id': hash, 'title': safe(torrent.get('name', 'Download')), 'hashes': [hash],
            'items': torrent_items([hash], torrents)}


def book_files(item, everything):
    """Where one Audiobookshelf item is on this drive: a title's own folder or file, below an author's folder
    in the book library, with no other item at or inside it and none around it. Anything else is refused."""
    inside = str(item.get('path') or '').rstrip('/')
    path, root = download_on_drive(inside), BOOK_LIBRARY.resolve()
    others = [str(other.get('path') or '').rstrip('/') for other in everything if other.get('id') != item.get('id')]
    alone = not any(other == inside or other.startswith(inside + '/') or inside.startswith(other + '/') for other in others)
    real = path.resolve()
    if (path.is_symlink() or not real.is_relative_to(root)
            or len(real.relative_to(root).parts) < 2 or not alone):
        raise Refused('This book’s files are not in a folder of their own, so they are left alone. Nothing was changed.')
    return str(real)


def book_plan(id):
    """Every format of one book in Audiobookshelf, read now and not from the two-minute copy. Its downloads
    are separate: their files are copies, and they are in the Downloads list."""
    everything = audiobookshelf_items()
    books = merge_books([library_entry(i) for i in everything if not i.get('isMissing') and not i.get('isInvalid')])
    book = next((b for b in books if b['id'] == id), None)
    if not book:
        raise Refused('That book is no longer there. Nothing was changed.')
    items = [{'kind': kind, 'title': title, 'size': book[kind]['size']}
             for kind, title in (('ebook', 'Ebook'), ('audiobook', 'Audiobook')) if book[kind]]
    return {'what': 'book', 'id': id, 'title': safe(book['title']), 'items': items, 'books': sorted(book['items']),
            'paths': sorted(book_files(i, everything) for i in everything if i['id'] in book['items']),
            'hashes': [], 'kindle': bool(book['ebook'])}


def make_plan(what, id):
    fits = {'download': a_hash, 'book': lambda v: isinstance(v, str) and AN_ITEM.fullmatch(v) is not None}
    if not fits.get(what, whole(1, 2**31))(id):
        raise Refused('The request has a value that is not allowed. Nothing was changed.')
    try:
        if what == 'book':
            plan = book_plan(id)
        else:
            torrents = {t['hash']: t for t in torrent_list()}
            plan = {'movie': movie_plan, 'show': show_plan, 'download': download_plan}[what](id, torrents)
    except Refused:
        raise
    except Exception:     # Any of five services, each with its own errors.
        raise Refused(f'A service on {server_name()} is not answering. Nothing was changed.') from None
    plan['digest'] = hashlib.sha256(json.dumps(plan, sort_keys=True).encode()).hexdigest()
    return plan


def shown(plan):
    """What the app sees of a plan."""
    return {key: plan[key] for key in ('what', 'title', 'items', 'digest')} | {'kindle': plan.get('kindle', False)}


def delete_plan(what, id):
    return shown(make_plan(what, id))


def left_behind(folder):
    """Radarr and Sonarr remove a title's folder a moment after they answer."""
    for _ in range(20):
        if not folder or not Path(folder).exists():
            return False
        time.sleep(1)
    return True


def delete(what, id, digest):
    with (STATE / 'delete.lock').open('a') as lock:     # One delete at a time, whichever Mac asks.
        fcntl.flock(lock, fcntl.LOCK_EX)
        plan = make_plan(what, id)
        if plan['digest'] != digest:
            raise Refused('What would be deleted has changed. Look again. Nothing was changed.')
        done = []
        try:
            if plan.get('seerr') is not None:
                app = seerr()
                request = urllib.request.Request(SEERR + f"/media/{int(plan['seerr'])}", method='DELETE',
                                                 headers={'X-Api-Key': app.api.key})
                with app.api.http.open(request, timeout=20) as response:
                    response.read()
                done.append('the request')
            if plan['hashes']:
                qbit('torrents/delete', {'hashes': '|'.join(plan['hashes']), 'deleteFiles': 'true'})
                # Radarr and Sonarr are the only record of which downloads were this title's, so those go first.
                if {t['hash'] for t in torrent_list()} & set(plan['hashes']):
                    raise OSError('The downloads are still listed.')
                done.append('the downloads')
            if plan.get('cleared'):
                # Downloads no longer listed, as qBittorrent would remove them: the noted place, file or folder.
                for path in (Path(e['path']) for e in plan['cleared']):
                    if path.is_dir() and not path.is_symlink():
                        shutil.rmtree(path)
                    else:
                        path.unlink(missing_ok=True)
                    if path.exists():
                        raise OSError('A download is still there.')
                gone = {e['hash'] for e in plan['cleared']}
                write_cleared(lambda noted: {h: e for h, e in noted.items() if h not in gone})
                if 'the downloads' not in done:
                    done.append('the downloads')
            if plan.get('radarr') is not None:
                arr_send('radarr', 'DELETE', f"movie/{plan['radarr']}?deleteFiles=true&addImportExclusion=false")
            if plan.get('sonarr') is not None:
                arr_send('sonarr', 'DELETE', f"series/{plan['sonarr']}?deleteFiles=true&addImportListExclusion=false")
            if left_behind(plan.get('folder')):
                raise Refused(f"{'Radarr' if what == 'movie' else 'Sonarr'} took it off its list but left its files on the drive.")
            if plan['what'] in ('movie', 'show'):
                with contextlib.suppress(OSError):
                    forget_taken(plan['what'], plan['id'])
            if plan.get('books'):
                # Files first, the record last, as with downloads: the record is what names the files.
                for path in map(Path, plan['paths']):
                    if path.is_dir():
                        shutil.rmtree(path)
                    else:
                        path.unlink(missing_ok=True)
                    if path.exists():
                        raise OSError('The book is still there.')
                try:
                    with audiobookshelf() as call:
                        for item in plan['books']:
                            call(f'/api/items/{item}', method='DELETE')
                except Exception:
                    raise Refused('Deleted the files, but Audiobookshelf did not answer. It lists the book as missing.') from None
                finally:
                    LIBRARY_CACHE.unlink(missing_ok=True)     # So the next read shows what is left.
                for item in plan['books']:
                    shutil.rmtree(READ_ALONG / item, ignore_errors=True)
        except Refused:
            raise
        except Exception:     # Raw errors can contain links or keys.
            raise Refused(('Deleted ' + ' and '.join(done) + ', then stopped: ' if done else 'Stopped: ')
                          + 'a service did not answer. Delete it again to finish.') from None
        finally:
            drop_copies('browse', 'pictures', 'title')


# Devices reach the helper through the front door (frontdoor.py), each with its own key: iPhones, iPads, and Macs
# without an ssh key of their own. Only a hash of each key is kept, in phones.json. A device joins by asking with Connect
# (the front door's /join) and being allowed on a device that is already connected, or with a code made on a Mac
# (Settings → Devices → Add with a Code) or with `helper.py --pair` here.
PHONES = STATE / 'phones.json'
JOINING = STATE / 'joining.json'     # The devices asking to join, and the answers they haven't collected yet.
SEEN = STATE / 'seen.json'     # Written by the front door: when each device's key was last used.
SERVER = STATE / 'server.json'     # The server's name, once renamed from a Mac.
HELLO = STATE / 'hello.json'     # The Connect screens' pictures, kept an hour.
FRONT_DOOR = STATE / 'frontdoor.json'     # Written by frontdoor.py --configure: the owner's Tailscale login and the addresses.
VERSION = 1     # Of joining, as /hello and serverInfo say it, so an app can tell what a server offers.
KINDS = ('iphone', 'ipad', 'mac', 'appletv', 'googletv', 'lgtv')
CODE_LETTERS = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'     # No 0, O, 1 or I to misread.
CODE_SECONDS = 600
CODE_TRIES = 5
REVIEW_CODE_DEVICES = 10     # A code for App Review (--review-code): how many devices it pairs,
REVIEW_CODE_MOST_DAYS = 30   # and for how long at most.
JOIN_SECONDS = 300
JOIN_MOST = 5
PUBLIC_JOIN_MOST = 2     # Of those, asked over the internet, at the public door; counted apart, so they can't fill the rest.
JOIN_WAIT = 25     # Seconds /join/<id> waits for an answer before saying it is still waiting.
REMOVED_DAYS = 30     # How long a removed key's device is told who removed it.


def asked_over_ssh():
    """What the front door asked for over its own ssh key, which sshd passes on as SSH_ORIGINAL_COMMAND: 'caller=mac'
    for a Mac's call, then 'device=<id>' for the device whose key the call came with. ('mac' or '', the ID or ''); any
    other command asks for nothing."""
    found = re.fullmatch('(caller=mac)?(?: ?device=([0-9a-f]{8}))?', os.environ.get('SSH_ORIGINAL_COMMAND', ''))
    return ('mac' if found.group(1) else '', found.group(2) or '') if found else ('', '')


def caller():
    """Who is asking: 'phone' or 'mac' through the front door, else '' (a Mac with its own ssh key, or this Mac).
    The front door's own ssh key is tied to MEDIA_MANAGER_CALLER=phone in authorized_keys, which a Mac's call can't
    change, so for a Mac's key the front door asks for the command 'caller=mac' (asked_over_ssh). Only the front door
    has that key, from 127.0.0.1 alone."""
    kind = os.environ.get('MEDIA_MANAGER_CALLER', '')
    if kind == 'phone' and asked_over_ssh()[0]:
        return 'mac'
    return kind


def acted_by():
    """Who made a change, as the other devices name them: the connected device the front door says called
    (MEDIA_MANAGER_DEVICE, or device=<id> over its ssh key), or this server when made here. None for a Mac with its own
    ssh key, which isn't listed."""
    if caller():
        id = asked_over_ssh()[1] or os.environ.get('MEDIA_MANAGER_DEVICE', '')
        return next((called(d.get('name', '')) for d in known_devices() if id and d.get('id') == id), None)
    return None if os.environ.get('SSH_CONNECTION') else server_name()


def from_phone():
    """Whether the front door passed this request on from an iPhone or an iPad."""
    return caller() == 'phone'


def a_hash_of(text):
    return hashlib.sha256(text.encode()).hexdigest()


def front_door():
    try:
        door = json.loads(FRONT_DOOR.read_text())
    except (OSError, ValueError):
        return {}
    return door if isinstance(door, dict) else {}


def server_name():
    """What devices call this server: the name given on a Mac (server.json), else the first part of its Tailscale name,
    else this Mac's own. It never fails, since every refusal can say it."""
    with contextlib.suppress(OSError, ValueError, AttributeError):
        name = json.loads(SERVER.read_text()).get('name')
        if isinstance(name, str) and name.strip():
            return name.strip()
    door = front_door()
    with contextlib.suppress(AttributeError, TypeError, ValueError):
        name = door.get('name') or (urllib.parse.urlsplit(door.get('address') or '').hostname or '').split('.')[0]
        if isinstance(name, str) and name:
            return name
    return os.uname().nodename.split('.')[0] or 'the server'


def save_private(path, value):
    with tempfile.NamedTemporaryFile('w', dir=STATE, delete=False) as file:
        os.chmod(file.name, 0o600)
        json.dump(value, file)
    os.replace(file.name, path)


def kept_devices(path):
    """What phones.json or joining.json holds, to change and save again: nothing when the file isn't there yet. One that
    is there and can't be read is left as it is and the request refused: taken for empty, the change would be saved
    over every device's key."""
    try:
        state = json.loads(path.read_text())
        if not isinstance(state, dict):
            raise ValueError
        return state
    except FileNotFoundError:
        return {}
    except (OSError, ValueError):
        raise Refused(f'The server can’t read its list of devices ({path.name}). Nothing was changed.')


@contextlib.contextmanager
def phones_file():
    """The paired devices and the code on show, changed under a lock and saved even when the change is refused, so a
    wrong try counts."""
    with PHONES.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = kept_devices(PHONES)
        state.setdefault('phones', [])
        try:
            yield state
        finally:
            save_private(PHONES, state)


@contextlib.contextmanager
def joining_file():
    """The devices asking to join, changed under a lock, the same way. One past its time is gone."""
    with JOINING.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = kept_devices(JOINING)
        now = time.time()
        state['requests'] = [r for r in state.get('requests', []) if r.get('expires', 0) > now]
        try:
            yield state
        finally:
            save_private(JOINING, state)


def known_devices():
    try:
        return json.loads(PHONES.read_text()).get('phones', [])
    except (OSError, ValueError, AttributeError):
        return []


def kind_of(device):
    """Phones paired before Connect have no kind: an iPad says so in its name, else it is an iPhone. Only the front
    door's own check decides a Mac, from the kind alone."""
    return device.get('kind') or ('ipad' if 'ipad' in device.get('name', '').lower() else 'iphone')


def called(name):
    """A device's name as people say it. An LG TV that nobody named calls itself "[LG] webOS TV OLED55B3PUA": that is
    "LG 55″ TV", by the size its model starts with (OLED55..., 43UR...), else "LG TV". A name someone gave stays."""
    found = re.fullmatch(r'\[LG\]\s*webOS TV\s*(\S*)', name.strip())
    if not found:
        return name
    size = re.match(r'(?:OLED|QNED|NANO)?(\d{2})(?=[A-Z])', found[1])
    return f'LG {size[1]}″ TV' if size else 'LG TV'


def asking(requests):
    """The requests still waiting for an answer, as the devices that can answer list them: `public` when it came over the
    internet, through the public door, and `home` from the home network's door, rather than the tailnet."""
    return [{**{k: r[k] for k in ('id', 'number', 'name', 'model', 'kind', 'asked')},
             **{where: True for where in ('public', 'home') if r.get(where)}}
            for r in requests if r['state'] == 'waiting']


def waiting_to_join():
    """For the replies the apps already poll: whoever is asking now. Read without the lock, as the file is only ever
    replaced whole, and never in the way of the reply it rides on."""
    try:
        requests = json.loads(JOINING.read_text()).get('requests', [])
        now = time.time()
        return asking([r for r in requests if r.get('expires', 0) > now])
    except (OSError, ValueError, AttributeError, KeyError, TypeError):
        return []


def join(name, model, kind, address, public=False, home=False):
    """The front door's /join: a device asks to connect, and one already connected allows it or doesn't. Not an action,
    so no device can call it. A device asks once at a time (a new ask replaces its last), and at most five ask at once.
    `public`: asked at the public door, over the internet, which the devices that allow it say; at most two of those wait
    at once, apart from the five, so asks from the internet never keep a device on the tailnet from asking. `home`: asked
    at the home network's door, which they say too."""
    if not (isinstance(name, str) and 0 < len(name.strip()) <= 60 and name.isprintable()
            and isinstance(model, str) and len(model) <= 60 and model.isprintable() and kind in KINDS
            and isinstance(address, str) and 0 < len(address) <= 45):
        raise Refused('The request has a value that is not allowed. Nothing was changed.')
    known = known_devices()
    now = int(time.time())
    with joining_file() as state:
        state['requests'] = [r for r in state['requests'] if r['address'] != address]
        public = public is True
        # Not those answered.
        if sum(r['state'] == 'waiting' and bool(r.get('public')) == public for r in state['requests']) \
                >= (PUBLIC_JOIN_MOST if public else JOIN_MOST):
            raise Refused('Too many devices are asking to connect' + (' over the internet' if public else '')
                          + '. Try again in a few minutes.')
        taken = {r['id'] for r in state['requests']} | {d.get('id') for d in known} | {'server'}
        id = next(i for i in iter(lambda: secrets.token_hex(4), None) if i not in taken)
        request = {'id': id, 'number': f'{secrets.randbelow(10_000):04d}', 'name': called(name.strip()), 'model': model.strip(),
                   'kind': kind, 'address': address, 'asked': now, 'expires': now + JOIN_SECONDS, 'state': 'waiting',
                   **({'public': True} if public else {'home': True} if home is True else {})}
        state['requests'].append(request)
    # Who can answer, for the asking device's "Sent to your Macs and your iPad". Macs with their own ssh keys aren't known.
    # An Apple TV can ask but not answer.
    devices = {k: sum(kind_of(d) == k for d in known) for k in ('iphone', 'ipad', 'mac')}
    return {'id': id, 'number': request['number'], 'expires': request['expires'], 'devices': devices}


def join_wait(id):
    """The front door's /join/<id>: the answer, waiting up to 25 seconds for one. An allowed device gets its own key here,
    once, and the request goes: allow only marks it, so the key is never kept anywhere but on the device."""
    ends = time.monotonic() + JOIN_WAIT
    while True:
        with joining_file() as state:
            request = next((r for r in state['requests'] if r['id'] == id), None)
            if request is None:
                return {'state': 'expired'}
            if request['state'] == 'denied':
                state['requests'].remove(request)
                return {'state': 'denied', **({'by': request['by']} if request.get('by') else {})}
            if request['state'] == 'allowed':
                key = secrets.token_urlsafe(32)
                with phones_file() as devices:     # Always the joining lock first, then the phones one.
                    devices['phones'].append({'id': id, 'name': request['name'], 'key': a_hash_of(key),
                                              'added': int(time.time()), 'kind': request['kind'], 'model': request['model']})
                state['requests'].remove(request)
                return {'state': 'allowed', 'key': key, 'id': id, 'name': request['name']}
        if time.monotonic() >= ends:
            return {'state': 'waiting'}
        time.sleep(1)


def join_cancel(id):
    """The front door's DELETE /join/<id>: the asking device stopped waiting, so the others stop seeing it."""
    with joining_file() as state:
        state['requests'] = [r for r in state['requests'] if r['id'] != id]
    return {'state': 'cancelled'}


def answer_request(id, answer):
    with joining_file() as state:
        request = next((r for r in state['requests'] if r['id'] == id and r['state'] == 'waiting'), None)
        if request is None:
            raise Refused('That device already has an answer, or it stopped asking.')
        request['state'] = answer
        request['expires'] = max(request['expires'], int(time.time()) + 60)     # Time for it to collect the answer.
        if answer == 'denied' and (by := acted_by()):
            request['by'] = by     # For the device's "<device> didn't allow this iPhone."
        return {'joining': asking(state['requests'])}


def allow(id):
    return answer_request(id, 'allowed')


def deny(id):
    return answer_request(id, 'denied')


def joining():
    with joining_file() as state:
        return {'joining': asking(state['requests'])}


def devices():
    """This server, then every device with a key, with when each last called."""
    try:
        seen = json.loads(SEEN.read_text())
    except (OSError, ValueError):
        seen = {}
    seen = seen if isinstance(seen, dict) else {}
    rows = [{'id': 'server', 'name': server_name(), 'model': str(front_door().get('model') or ''), 'kind': 'server',
             'added': None, 'seen': None}]
    rows += [{'id': d['id'], 'name': called(d['name']), 'model': d.get('model', ''), 'kind': kind_of(d), 'added': d['added'],
              'seen': seen.get(d['id'])} for d in known_devices()]
    return {'devices': rows}


def take_away(state, id):
    """Takes a device out of phones.json, keeping its key's hash with who removed it for 30 days, for the front door's
    refusal of that key ("removed"). Whether it was there."""
    gone = next((d for d in state['phones'] if d['id'] == id), None)
    if gone is None:
        return False
    state['phones'].remove(gone)
    now = int(time.time())
    removed = {k: v for k, v in (state.get('removed') or {}).items() if now - v.get('at', 0) < REMOVED_DAYS * 86400}
    if by := acted_by():
        removed[gone['key']] = {'by': by, 'at': now}
    state['removed'] = removed
    return True


def remove_device(id):
    """Takes a device's key away, so its next call is refused. The server itself always stays."""
    if id == 'server':
        raise Refused(f'{server_name()} itself can’t be removed.')
    with phones_file() as state:
        if not take_away(state, id):
            raise Refused('That device was already removed.')
    return devices()


def server_parts():
    """The optional parts this server has, so the apps show only what works here. A server without `parts` in its
    replies is older, and has them all."""
    books = 'books' in OFFERED
    has = {'movies': 'movies' in OFFERED, 'shows': 'shows' in OFFERED, 'books': books,
           'bookDownloads': books and 'shelfmark' in SETTINGS, 'vpn': bool(VPN), 'siteVPN': bool(SITE_PROXY),
           'selector': bool(SELECTOR), 'readAlong': books and 'aligner' in SETTINGS, 'smallerCopies': bool(FFMPEG),
           'hardcover': books and bool(HARDCOVER.get('token')),
           'koreaderSync': books and all(KOREADER.get(k) for k in ('url', 'user', 'key'))}
    return [part for part, here in has.items() if here]


def server_info():
    door = front_door()
    # media: the kinds of media the server is for, which the apps show; an older server sends none, and is for movies
    # and shows, and books when it has them (its parts say).
    return {'name': server_name(), 'owner': str(door.get('login') or ''), 'address': str(door.get('streamHost') or ''),
            'version': VERSION, 'release': RELEASE, 'parts': server_parts(), 'media': list(OFFERED)}


def rename(name):
    if from_phone():
        raise Refused('The server is renamed on a Mac.')
    save_private(SERVER, {'name': name.strip()})
    return server_info()


def library_pictures():
    """The newest titles' TMDB posters and backdrops: movies' from Radarr, shows' backdrops as library() keeps them.
    Sonarr's own posters come from TVDB, which the walls don't load."""
    titles, taken = [], taken_titles()
    with contextlib.suppress(Exception):
        titles += [(came('radarr', m, taken) or 0, poster(m), poster(m, 'fanart')) for m in arr('radarr', 'movie')
                   if m.get('hasFile') and 'movies' in OFFERED]
    with contextlib.suppress(Exception):
        if 'shows' not in OFFERED:
            raise LookupError
        try:
            backdrops = json.loads(SHOW_BACKDROPS.read_text())
        except (OSError, ValueError):
            backdrops = {}
        titles += [(came('sonarr', s, taken) or 0, poster(s), (backdrops.get(str(s.get('tmdbId'))) or {}).get('backdrop'))
                   for s in arr('sonarr', 'series') if (s.get('statistics') or {}).get('episodeFileCount')]
    titles.sort(key=lambda t: t[0], reverse=True)

    def path(found):
        return found[5:] if isinstance(found, str) and found.startswith('tmdb:') else None
    return {'posters': [path(p) for _, p, _ in titles if path(p)][:24],
            'backdrops': [path(b) for _, _, b in titles if path(b)][:12]}


def hello():
    """The front door's /hello, for the Connect screens: who this server is, and pictures from its library for their
    walls, kept an hour. A library that doesn't answer leaves the walls empty and is asked again next time."""
    try:
        kept = json.loads(HELLO.read_text())
        if not 0 <= time.time() - kept['at'] < 3600:
            raise ValueError
    except (OSError, ValueError, KeyError, TypeError):
        kept = {'at': time.time(), **library_pictures()}
        if kept['posters']:
            with contextlib.suppress(OSError):
                save_private(HELLO, kept)
    info = server_info()
    return {'name': info['name'], 'owner': info['owner'], 'version': VERSION, 'parts': info['parts'],
            'media': info['media'],
            'kinds': list(KINDS), 'posters': kept.get('posters') or [], 'backdrops': kept.get('backdrops') or []}


def pairing_code():
    """A code that pairs one device, for ten minutes. It replaces any code made before."""
    if from_phone():
        raise Refused('Devices are added with a code from a Mac.')
    address = front_door().get('ipAddress')     # Needs no name lookup on the phone.
    if not address:
        raise Refused(f'The front door isn’t installed on {server_name()}. Install it there, then try again.')
    code = ''.join(secrets.choice(CODE_LETTERS) for _ in range(8))
    expires = time.time() + CODE_SECONDS
    with phones_file() as state:
        state['code'] = {'hash': a_hash_of(code), 'expires': expires, 'tries': 0}
    shown = f'{code[:4]}-{code[4:]}'
    # With the public door on, its address too, for a device without Tailscale: the app uses the tailnet's when it can.
    public = str(front_door().get('publicAddress') or '')
    return {'code': shown, 'server': address, 'expires': expires, **({'public': public} if public else {}),
            'link': 'mediamanager://pair?' + urllib.parse.urlencode({'server': address, **({'public': public} if public else {}),
                                                                      'code': shown})}


def review_code(days):
    """A code for App Review, or anyone else trying a demo server over the internet: it pairs up to ten iPhones and
    iPads at the public door, for the days given (at most 30), beside the owner's own one-time code. Each device it pairs
    gets its own key and is listed as any other. Only with the public door on, as it works there alone (redeem());
    --review-code off ends it."""
    if days == 'off':
        with phones_file() as state:
            state.pop('reviewCode', None)
        return None
    public = str(front_door().get('publicAddress') or '')
    if not public:
        raise Refused('A code for App Review needs the public door. Turn it on with setup first '
                      '(MEDIA_MANAGER_PUBLIC_PORT, see README).')
    code = ''.join(secrets.choice(CODE_LETTERS) for _ in range(8))
    expires = time.time() + int(days) * 86400
    with phones_file() as state:
        state['reviewCode'] = {'hash': a_hash_of(code), 'expires': expires, 'left': REVIEW_CODE_DEVICES}
    shown = f'{code[:4]}-{code[4:]}'
    return {'code': shown, 'public': public, 'expires': expires,
            'link': 'mediamanager://pair?' + urllib.parse.urlencode({'public': public, 'code': shown})}


def pair_mac(name, model):
    """A Mac that calls over ssh with its own key gets a front door key too, as Connect would give it, so its calls go
    over HTTP to the helper kept loaded there: a call over ssh takes about 0.7 s before the helper starts, one through
    the front door a few hundredths. Only over ssh (or on this Mac): ssh already says it's the owner's. A Mac paired
    this way before, by the same name, gets a new key in place of its old one."""
    if caller() or not os.environ.get('SSH_CONNECTION'):
        raise Refused('Only a Mac connected over ssh pairs itself.')
    address = front_door().get('ipAddress')
    if not address:
        raise Refused(f'The front door isn’t installed on {server_name()}.')
    key = secrets.token_urlsafe(32)
    with phones_file() as state:
        before = next((d for d in state['phones'] if d.get('kind') == 'mac' and d.get('via') == 'ssh'
                       and d.get('name') == name.strip()), None)
        taken = {d.get('id') for d in state['phones']} | {'server'}
        id = before['id'] if before else next(i for i in iter(lambda: secrets.token_hex(4), None) if i not in taken)
        state['phones'] = [d for d in state['phones'] if d is not before]
        state['phones'].append({'id': id, 'name': name.strip(), 'key': a_hash_of(key), 'added': int(time.time()),
                                'kind': 'mac', 'model': model.strip(), 'via': 'ssh'})
    return {'server': address, 'key': key, 'id': id, 'name': name.strip(), 'serverName': server_name(),
            'owner': str(front_door().get('login') or '')}


def phones():
    """As older Mac builds list them."""
    if from_phone():
        raise Refused('Phones are listed on a Mac.')
    return {'phones': [{k: p[k] for k in ('id', 'name', 'added')} for p in known_devices()]}


def unpair(id):
    if from_phone():
        raise Refused('Phones are removed on a Mac.')
    with phones_file() as state:
        if not take_away(state, id):
            raise Refused('That phone was already removed.')
    return phones()


def redeem(code, name, kind=None, public=False):
    """The front door's /pair: a right code, once, gives the phone its own key. Not an action, so no phone can call it.
    A device that says what it is is listed as that; older apps say nothing, and kind_of() decides from the name.
    `public`: tried at the public door (--redeem-public), where anyone can try: a wrong code there doesn't count toward
    the five that end it, or a stranger could end the owner's code. The front door limits those tries instead."""
    if not isinstance(code, str) or not isinstance(name, str) or not 0 < len(name.strip()) <= 60 \
            or not name.isprintable():
        raise Refused('The request has a value that is not allowed. Nothing was changed.')
    letters = re.sub('[^A-Z0-9]', '', code.upper())
    with phones_file() as state:
        shown = state.get('code')
        if shown and shown['expires'] < time.time():
            state.pop('code')
            shown = None
        # App Review's code (review_code()), kept apart: the owner's can't end it, nor its wrong tries the owner's. Only
        # at the public door, where the front door limits tries and lets in only iPhones and iPads.
        review = state.get('reviewCode')
        if review and (review['expires'] < time.time() or review['left'] < 1):
            state.pop('reviewCode')
            review = None
        if not public:
            review = None
        if shown and hmac.compare_digest(a_hash_of(letters), shown['hash']):
            del state['code']
        elif review and hmac.compare_digest(a_hash_of(letters), review['hash']):
            review['left'] -= 1
        elif not shown and not review:
            raise Refused('That code has expired. Make a new one on a Mac, in Settings → Devices.')
        elif public or not shown:
            raise Refused('That code isn’t right. Check it and try again.')
        else:
            shown['tries'] += 1
            if shown['tries'] >= CODE_TRIES:
                state.pop('code')
                raise Refused('That code isn’t right, and it has now stopped working. Make a new one on a Mac.')
            raise Refused('That code isn’t right. Check it and try again.')
        key = secrets.token_urlsafe(32)
        phone = {'id': secrets.token_hex(4), 'name': name.strip(), 'key': a_hash_of(key), 'added': int(time.time())}
        if kind in KINDS and kind != 'mac':
            phone['kind'] = kind
        state['phones'].append(phone)
    return {'key': key, 'id': phone['id'], 'name': phone['name']}


# Saved preferences: how the person likes things played, read and shown, kept here so every device uses the same. Each
# device keeps a copy for offline and sends a change at once, or when the server answers again; the last one to arrive
# wins, key by key. A remembered show's audio and subtitles are kept show by show (null forgets one), so two devices
# remembering different shows keep both.

PREFERENCES = STATE / 'preferences.json'
# ISO 639-2/B, as Jellyfin names a stream's language ("fre", not "fra").
PREFERRED_LANGUAGES = ('eng', 'hin', 'spa', 'fre', 'ger', 'ita', 'jpn', 'kor', 'por', 'chi', 'rus', 'ara', 'tam', 'tel',
                       'nor', 'swe', 'dan', 'dut', 'pol', 'tur', 'tha')
TYPEFACES = ('Original', 'Athelas', 'Charter', 'Georgia', 'Iowan', 'Palatino', 'San Francisco', 'Seravek', 'Times New Roman')
SKIPS = (10, 15, 30, 45, 60)
MOST_REMEMBERED = 1000     # Shows; the oldest picks go first.
RATING_SITES = ('imdb', 'rottenTomatoes', 'letterboxd', 'hardcover')
PREFERENCE_DEFAULTS = {
    'audioLanguage': 'original', 'subtitles': 'automatic', 'subtitleLanguage': 'eng', 'playNextEpisode': True,
    'skipIntros': False, 'tracks': {}, 'readerTheme': 'automatic', 'readerTypeface': 'Original', 'readerZoom': 1,
    'readerScrolls': False, 'readerPageTurn': 'slide', 'bookSpeed': 1, 'skipBack': 15, 'skipForward': 30, 'services': [],
    'hideOnServices': False, 'ratings': dict.fromkeys(RATING_SITES, True), 'showSeasons': 'all', 'keepInStep': True}


def a_flag(value):
    return type(value) is bool


def a_language_tag(value):
    """A language as Jellyfin gives one, which may be off the list above: a show's remembered pick keeps it."""
    return isinstance(value, str) and re.fullmatch('[A-Za-z]{2,3}(-[A-Za-z0-9]{1,8})?', value) is not None


def remembered_tracks(value):
    """Shows by Jellyfin's ID, each with its audio and subtitles ("off" for none), or null to forget it."""
    return isinstance(value, dict) and len(value) <= MOST_REMEMBERED and all(
        isinstance(show, str) and re.fullmatch('[0-9A-Za-z-]{1,64}', show) and (
            picks is None or isinstance(picks, dict) and 0 < len(picks) and picks.keys() <= {'audio', 'subtitles'}
            and a_language_tag(picks.get('audio', 'eng')) and (picks.get('subtitles') == 'off' or a_language_tag(picks.get('subtitles', 'eng'))))
        for show, picks in value.items())


PREFERENCE_CHECKS = {
    'audioLanguage': one_of('original', *PREFERRED_LANGUAGES), 'subtitles': one_of('automatic', 'always', 'off'),
    'subtitleLanguage': one_of(*PREFERRED_LANGUAGES), 'playNextEpisode': a_flag, 'skipIntros': a_flag,
    'tracks': remembered_tracks, 'readerTheme': one_of('automatic', 'white', 'sepia', 'night'),
    'readerTypeface': one_of(*TYPEFACES), 'readerZoom': number(0.6, 2.4), 'readerScrolls': a_flag,
    'readerPageTurn': one_of('slide', 'none'),
    'bookSpeed': lambda v: type(v) in (int, float) and v in (0.75, 1, 1.25, 1.5, 1.75, 2),
    'skipBack': lambda v: type(v) is int and v in SKIPS, 'skipForward': lambda v: type(v) is int and v in SKIPS,
    'services': lambda v: isinstance(v, list) and len(v) <= 30 and len(set(v)) == len(v) and all(map(whole(1, 10**7), v)),
    'hideOnServices': a_flag,
    'ratings': lambda v: isinstance(v, dict) and 0 < len(v) and v.keys() <= set(RATING_SITES) and all(map(a_flag, v.values())),
    'showSeasons': one_of('all', 'latest', 'first'), 'keepInStep': a_flag}


def kept_preferences():
    """What was saved, as saved: only good values are ever written, but a file edited by hand is checked again."""
    try:
        saved = json.loads(PREFERENCES.read_text())
    except (OSError, ValueError):
        return {}, 0
    if not isinstance(saved, dict):
        return {}, 0
    values = {k: v for k, v in (saved.get('values') or {}).items() if k in PREFERENCE_CHECKS and PREFERENCE_CHECKS[k](v)}
    return values, saved.get('version') if type(saved.get('version')) is int else 0


def saved_preferences():
    values, version = kept_preferences()
    ratings = PREFERENCE_DEFAULTS['ratings'] | values.get('ratings', {})
    return {**PREFERENCE_DEFAULTS, **values, 'ratings': ratings, 'version': version}


def set_saved_preferences(changes):
    """Every key and value is checked first: one wrong refuses the whole change, as other actions do."""
    if not isinstance(changes, dict) or not changes or not all(k in PREFERENCE_CHECKS and PREFERENCE_CHECKS[k](v)
                                                               for k, v in changes.items()):
        raise Refused('The request has a value that is not allowed. Nothing was changed.')
    STATE.mkdir(parents=True, exist_ok=True)
    with PREFERENCES.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        values, version = kept_preferences()
        for key, value in changes.items():
            if key == 'tracks':
                tracks = dict(values.get('tracks', {}))
                for show, picks in value.items():
                    tracks.pop(show, None)     # A show picked again moves to the end, the newest.
                    if picks is not None:
                        tracks[show] = picks
                values['tracks'] = dict(list(tracks.items())[-MOST_REMEMBERED:])
            elif key == 'ratings':
                values['ratings'] = values.get('ratings', {}) | value
            else:
                values[key] = value
        with tempfile.NamedTemporaryFile('w', dir=STATE, prefix='.preferences.', delete=False) as file:
            json.dump({'values': values, 'version': version + 1}, file, ensure_ascii=False)
        os.replace(file.name, PREFERENCES)
    return saved_preferences()


# Read ahead. Much of what the screens open with comes from the internet (TMDB through Seerr, Rotten Tomatoes,
# Letterboxd, Hardcover) or from services that take a while to answer (Radarr's whole history, Audiobookshelf), so the
# helper keeps those answers in STATE/ready and answers from the copy at once. The library and the downloads are read
# live: from this Mac's own services they take a twentieth of a second. A copy older than its action's fresh age is still answered,
# while it is younger than the longest, and read again in the background, one reader at a time, so the next open has the
# new one. helper.py --warm reads them all ahead: the front door starts it every ten minutes, and every minute while a
# device is using the apps. A change made from the apps drops the copies it touches, so the next read is live.
# `screen` sends everything one or more screens open with in one reply, read at the same time, so a screen fills in at
# once rather than piece by piece.

READY = STATE / 'ready'
KEPT = {     # action: (fresh, longest) in seconds.
    'browse': (15 * 60, DAY),
    'genres': (WEEK, 30 * DAY),
    'about': (DAY, WEEK),
    'movieLogo': (30 * DAY, 90 * DAY),
    'pictures': (2 * 60, DAY),
}
# What else an answer depends on, so a change to it reads anew: the services the person hides, or names as theirs.
KEPT_CONTEXT = {'browse': lambda: hidden_services(),
                'about': lambda: sorted(kept_preferences()[0].get('services') or [])}
TITLE_NAMES = READY / 'titles.json'     # Each requested title's name, year and poster, for `requests`.
ASKED = READY / 'asked'     # Touched as a screen opens, so the front door can tell the apps are in use.
OPENING = ('screen', 'library', 'bookLibrary', 'browse', 'requests', 'about', 'bookAbout')     # Not the polled calls.
REFRESHING = False     # In helper.py --warm and --again, and in a pulled `screen`: answers are read anew.
SCREENS = ('home', 'library', 'discover', 'books')


def copy_path(action, fields):
    context = KEPT_CONTEXT.get(action, lambda: '')()
    name = hashlib.sha256(json.dumps([fields, context], sort_keys=True).encode()).hexdigest()[:24]
    return READY / f'{action}-{name}.json'


def keep_copy(path, reply):
    with contextlib.suppress(OSError):
        READY.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile('w', dir=READY, prefix='.new-', delete=False) as file:
            json.dump({'at': time.time(), 'reply': reply}, file, ensure_ascii=False, allow_nan=False)
        os.replace(file.name, path)


def kept_copy(path, longest):
    """A copy and its age in seconds, or (None, None)."""
    try:
        copy = json.loads(path.read_text())
        age = time.time() - copy['at']
        if 0 <= age < longest and isinstance(copy.get('reply'), dict):
            return copy['reply'], age
    except (OSError, ValueError, KeyError, TypeError):
        pass
    return None, None


def kept(action, fields, make, only_kept=False):
    """The kept answer to this call, read anew in the background when it is no longer fresh; else `make`'s, kept.
    With only_kept, None rather than a live read: for what `screen` adds only when it is ready."""
    fresh, longest = KEPT[action]
    path = copy_path(action, fields)
    if not REFRESHING or only_kept:
        reply, age = kept_copy(path, longest)
        if reply is not None:
            if age >= fresh:
                read_again({'action': action, **fields})
            return reply
        if only_kept:
            return None
    reply = make()
    keep_copy(path, reply)
    return reply


def read_again(request):
    """Starts helper.py --again for this call, unless one started for it in the last minute."""
    marker = READY / f".again-{hashlib.sha256(json.dumps(request, sort_keys=True).encode()).hexdigest()[:24]}"
    with contextlib.suppress(OSError):
        if time.time() - marker.stat().st_mtime < 60:
            return
    with contextlib.suppress(OSError):
        READY.mkdir(parents=True, exist_ok=True)
        marker.touch()
        subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--again', json.dumps(request)],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True, env=dict(os.environ, MEDIA_MANAGER_CALLER=''))


def again(raw):
    """helper.py --again: one call read anew and its copy kept, as the app's call would be checked."""
    global REFRESHING
    REFRESHING = True
    with contextlib.suppress(Refused, ValueError, TypeError):
        request = json.loads(raw)
        if isinstance(request, dict) and request.get('action') in (*KEPT, 'bookLibrary'):
            answer(json.dumps(request).encode())


def drop_copies(*actions):
    """Forgets the copies of these actions' answers, after a change made from the apps: the next read is live."""
    with contextlib.suppress(OSError):
        for path in READY.iterdir():
            if any(path.name.startswith(action + '-') for action in actions):
                path.unlink(missing_ok=True)


def note_asked():
    with contextlib.suppress(OSError):
        READY.mkdir(parents=True, exist_ok=True)
        ASKED.touch()


def title_names(app, wanted):
    """Each requested title's name, year and poster, by 'movie:603'. Kept a week: a title's name and poster
    hardly change, and asking Seerr for every request's title each time is what made the list slow."""
    try:
        names = json.loads(TITLE_NAMES.read_text())
    except (OSError, ValueError):
        names = {}
    names, now = names if isinstance(names, dict) else {}, time.time()
    missing = [key for key in wanted if not (isinstance(names.get(key), dict)
                                             and 0 <= now - (names[key].get('at') or 0) < WEEK)]

    def one(key):
        kind, tmdb = key.split(':')
        try:
            details = brief(app.api.get(f'/{kind}/{int(tmdb)}'), kind)
        except (ApiError, KeyError, TypeError, ValueError):
            return key, None
        return key, {'at': now, 'title': details['title'], 'year': details['year'], 'picture': details['picture']}
    if missing:
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            names.update({key: found for key, found in pool.map(one, missing) if found})
        keep = dict(sorted(names.items(), key=lambda kv: -(kv[1].get('at') or 0))[:2000])
        with contextlib.suppress(OSError):
            READY.mkdir(parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile('w', dir=READY, prefix='.new-', delete=False) as file:
                json.dump(keep, file, ensure_ascii=False)
            os.replace(file.name, TITLE_NAMES)
    return names


def piece(action, fields, only_kept=False):
    """One answer for `screen`, as {action, fields, data}, checked as the call itself would be; None when it is
    refused, fails, or (only_kept) isn't ready: the screen's own call then asks, and says what is wrong."""
    run, checks = ACTIONS[action]
    if fields.keys() != checks.keys() or not all(check(fields[name]) for name, check in checks.items()) \
            or lacking(action, fields):
        return None
    try:
        if action in KEPT:
            data = kept(action, fields, lambda: run(**fields) or {}, only_kept)
        else:
            data = run(**fields) or {}
    except Exception:
        return None
    return None if data is None else {'action': action, 'fields': fields, 'data': as_offered(action, data)}


def screen(names, fresh):
    """Everything the named screens open with, in one reply: each answer as its own call would give it, with that call,
    for the apps to hand to the calls their screens make. Read at the same time, from the copies kept ahead unless
    `fresh` (pulled down). What a first answer names comes second: each show's episodes for Up Next, each book's page,
    the ratings of Discover's big pictures. A ratings page or a logo is added only once it has been read ahead."""
    global REFRESHING, READING_AHEAD
    REFRESHING, READING_AHEAD = fresh, True
    books = 'books' in server_parts()
    first = {('serverInfo', '{}'): ('serverInfo', {})}     # Which parts there are, read first by every app.
    if 'home' in names:
        first.update({('library', '{}'): ('library', {}), ('services', '{}'): ('services', {}),
                      ('pictures', '{}'): ('pictures', {}), ('downloads', '{}'): ('downloads', {})})
    if 'library' in names:
        first[('library', '{}')] = ('library', {})
    if 'discover' in names:
        first.update({('browse', '{}'): ('browse', {}), ('requests', '{}'): ('requests', {}),
                      ('genres', '{}'): ('genres', {})})
    if books and ({'home', 'books'} & set(names)):
        first[('bookLibrary', '{}')] = ('bookLibrary', {})
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        answers = dict(zip(first, pool.map(lambda call: piece(*call), first.values())))
        found = lambda action: (answers.get((action, '{}')) or {}).get('data') or {}
        second = []
        if 'home' in names:
            second += [('episodes', {'tvdb': s['tvdbId']}) for s in (found('library').get('shows') or [])
                       if s.get('owned') and s.get('tvdbId')][:40]
        if 'home' in names or 'library' in names:
            second += [('movieLogo', {'tmdb': m['tmdbId']}, True) for m in found('library').get('movies') or [] if m.get('tmdbId')]
        if 'discover' in names:
            second += [('about', {'type': t['type'], 'id': t['id']}, True) for t in found('browse').get('featured') or []]
        if books and 'books' in names:
            second += [('bookAbout', {'id': b['id']}) for b in found('bookLibrary').get('books') or [] if AN_ITEM.fullmatch(str(b.get('id')))]
        more = list(pool.map(lambda call: piece(*call), second))
    listed = [a for a in [*answers.values(), *more] if a]
    if 'discover' in names:     # Each title's request state and seasons as read ahead, for its sheet to open with.
        for kind, id in row_titles(found('browse')):
            reply, _ = kept_copy(copy_path('title', {'type': kind, 'id': id}), TITLE_COPY)
            if isinstance(reply, dict):     # Only what the sheet reads: its row has the pictures.
                listed.append({'action': 'title', 'fields': {'type': kind, 'id': id},
                               'data': {k: reply[k] for k in SHEET_FIELDS if k in reply}})
    return {'answers': listed}


ABOUTS_AT_ONCE = 120
TITLE_COPY = 30 * 60     # How old a title's request state can be for its sheet to open with; the sheet reads it again.
TITLE_READ = 15 * 60     # Read again by the next --warm after this: every 20 minutes, with --warm every 10.
SHEET_FIELDS = ('title', 'year', 'summary', 'status', 'canRequest', 'message', 'seasons')


def row_titles(rows):
    """Discover's titles in their rows' order, once each, as (type, id)."""
    titles = [(t.get('type'), t.get('id')) for name in ('featured', 'trending', 'coming', 'movies', 'shows')
              for t in rows.get(name) or [] if isinstance(t, dict)]
    titles += [(t.get('type'), t.get('id')) for row in rows.get('because') or [] if isinstance(row, dict)
               for t in row.get('results') or [] if isinstance(t, dict)]
    return [t for t in dict.fromkeys(titles) if t[0] in ('movie', 'tv') and whole(1, 2**31)(t[1])]


def abouts(titles):
    """The ratings pages read ahead for these titles, for the apps to keep before a page opens, so it opens with its
    scores in place: only the copies kept, none read now (the read-ahead keeps them a day fresh), and none for a title
    not read ahead yet. Its page asks for that one itself."""
    found = []
    for kind, id in titles:
        reply, _ = kept_copy(copy_path('about', {'type': kind, 'id': id}), KEPT['about'][1])
        if reply is not None:
            found.append({'type': kind, 'id': id, 'about': reply})
    return {'abouts': found}


def a_title_list(value):
    return isinstance(value, list) and 0 < len(value) <= ABOUTS_AT_ONCE and all(
        isinstance(t, list) and len(t) == 2 and t[0] in ('movie', 'tv') and whole(1, 2**31)(t[1]) for t in value)


def warm(quick):
    """helper.py --warm: reads ahead what the screens open with. Quick (every minute while the apps are in use): the
    books and the downloads' pictures, and Jellyfin is told of new files. Otherwise also Discover's rows, Books' Discover
    (starting the Goodreads sweep), the genres, the requests' names, and the ratings page of every title on Discover and
    in the library, one at a time and only those a day old, then the library's movie logos; and Radarr and Sonarr are
    given the titles in their folders that they don't know. One run at a time, and never past nine minutes."""
    global REFRESHING
    READY.mkdir(parents=True, exist_ok=True)
    with open(READY / 'warm.lock', 'a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        started = time.time()
        REFRESHING = True
        call = lambda action, **fields: piece(action, fields)
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            jobs = [pool.submit(call, 'pictures'), pool.submit(tell_jellyfin)]
            if 'books' in server_parts():
                jobs.append(pool.submit(book_library))
            if not quick and VIDEO:
                jobs += [pool.submit(call, 'browse'), pool.submit(call, 'genres'), pool.submit(call, 'requests'), pool.submit(take_on)]
            if not quick:
                jobs.append(pool.submit(mend_site_proxy))
                # Books' Discover, which also starts the Hardcover matches and the Goodreads sweep when any is due: so
                # Goodreads is read ahead, a minute apart, before any page is opened.
                jobs.append(pool.submit(call, 'bookBrowse'))
            for job in jobs:
                with contextlib.suppress(Exception):
                    job.result()
        if quick:
            return
        REFRESHING = False     # From here, only what is a day old is read again.
        if not VIDEO:
            return
        rows, _ = kept_copy(copy_path('browse', {}), DAY)
        rows, owned = offered_only(rows or {}), piece('library', {})
        owned = (owned or {}).get('data') or {}

        def read_title(found):     # What its sheet opens with: whether it can be asked for, and its seasons.
            path = copy_path('title', {'type': found[0], 'id': found[1]})
            if kept_copy(path, TITLE_READ)[0] is None:
                with contextlib.suppress(Exception):
                    keep_copy(path, title(*found))
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            list(pool.map(read_title, row_titles(rows)))
        titles = row_titles(rows)
        titles += [('movie', m['tmdbId']) for m in owned.get('movies') or [] if m.get('tmdbId')]
        titles += [('tv', s['tmdbId']) for s in owned.get('shows') or [] if s.get('tmdbId')]
        for kind, id in dict.fromkeys(titles):
            if time.time() - started > 9 * 60:
                return
            path = copy_path('about', {'type': kind, 'id': id})
            if kept_copy(path, KEPT['about'][0])[0] is None:
                with contextlib.suppress(Exception):
                    keep_copy(path, about(kind, id))
        for movie in owned.get('movies') or []:
            if time.time() - started > 9 * 60:
                return
            if movie.get('tmdbId'):
                path = copy_path('movieLogo', {'tmdb': movie['tmdbId']})
                if kept_copy(path, KEPT['movieLogo'][0])[0] is None:
                    with contextlib.suppress(Exception):
                        keep_copy(path, movie_logo(movie['tmdbId']))


BOOK = {'provider': lambda v: isinstance(v, str) and re.fullmatch(r'[a-z0-9_-]{1,40}', v) is not None,
        'id': lambda v: isinstance(v, str) and re.fullmatch(r'[A-Za-z0-9_.:-]{1,120}', v) is not None,
        'title': text(300), 'author': lambda v: isinstance(v, str) and len(v) <= 300,
        'format': one_of('ebook', 'audiobook'),
        'picture': optional(lambda v: isinstance(v, str) and re.fullmatch(r'openlibrary:[0-9]{1,12}', v) is not None)}
MEDIA = {'type': one_of('movie', 'tv'), 'id': whole(1, 2**31)}


def a_playable(value):
    """A movie's TMDB number, a Jellyfin episode's ID or an Audiobookshelf item's."""
    return whole(1, 2**31)(value) or isinstance(value, str) and (AN_ID.fullmatch(value) or AN_ITEM.fullmatch(value)) is not None


def a_session(value):
    return isinstance(value, str) and (AN_ID.fullmatch(value) or AN_ITEM.fullmatch(value)) is not None
DELETE = {'what': one_of('movie', 'show', 'download', 'book'), 'id': lambda v: isinstance(v, str) or whole(1, 2**31)(v)}

ACTIONS = {
    'ping': (lambda: {}, {}),     # The apps' check that the server can be reached.
    'downloads': (downloads, {}),
    'pause': (pause, {'hashes': hashes}),
    'resume': (resume, {'hashes': hashes}),
    'remove': (remove, {'hashes': hashes}),
    'move': (move, {'hashes': hashes, 'to': one_of(*QUEUE_MOVES)}),
    'reannounce': (reannounce, {'hashes': hashes}),
    'downloadInfo': (download_info, {'hash': a_hash}),
    'searchAgain': (search_again, {'hash': a_hash}),
    'limitDownload': (limit_download, {'hash': a_hash, 'download': whole(0, MAX_RATE), 'upload': whole(0, MAX_RATE)}),
    'files': (files, {'hash': a_hash}),
    'pictures': (pictures, {}),
    'bookCover': (book_cover, {'hash': a_hash}),
    'chooseFiles': (choose_files, {'hash': a_hash, 'indexes': indexes, 'wanted': lambda v: type(v) is bool}),
    'settings': (settings, {}),
    'setLimits': (set_limits, {'download': whole(0, MAX_RATE), 'upload': whole(0, MAX_RATE)}),
    'setActive': (set_active, {'count': whole(1, 20)}),
    'setFinish': (set_finish, {'sharing': lambda v: type(v) is bool, 'ratio': optional(number(0.1, 10)),
                               'hours': optional(number(1, 720))}),
    'setClearFinished': (set_clear_finished, {'days': lambda v: type(v) is int and v in CLEAR_DAYS}),
    'quality': (quality, {}),
    'setQuality': (set_quality, {'kind': one_of(*QUALITY_APPS), 'choice': lambda v: type(v) is int and v in QUALITY_CHOICES}),
    'setQualityOption': (set_quality_option, {'kind': one_of(*QUALITY_APPS), 'option': one_of('size', 'hdr', 'remux'),
                                              'value': lambda v: type(v) is bool or isinstance(v, str) and v in {*QUALITY_SIZES, *HDR_SCORES}}),
    'vpn': (vpn, {}),
    'setCountry': (set_country, {'country': text(60)}),
    'reconnect': (reconnect, {}),
    'search': (search, {'query': text(200)}),
    'title': (title, MEDIA),
    'request': (request, {**MEDIA, 'seasons': optional(lambda v: isinstance(v, list) and 0 < len(v) <= 100
                                                       and all(map(whole(1, 1000), v)))}),
    'requests': (requests, {}),
    'copies': (copies, {**MEDIA, 'season': optional(whole(0, 1000))}),
    'allowOnce': (allow_once, {**MEDIA, 'season': optional(whole(0, 1000)),
                               'allow': lambda v: isinstance(v, list) and len(set(v)) == len(v) and all(a in ALLOWABLE for a in v)}),
    'takeCopy': (take_copy, {**MEDIA, 'season': optional(whole(0, 1000)),
                             'copy': lambda v: isinstance(v, str) and re.fullmatch('[0-9a-f]{64}', v) is not None}),
    'person': (person, {'id': whole(1, 2**31 - 1)}),
    'genres': (genres, {}),
    'discover': (discover, {'type': one_of('movie', 'tv'), 'genre': whole(1, 10**7)}),
    'browse': (browse, {}),
    'explore': (explore, {'type': one_of('movie', 'tv'), 'sort': one_of(*EXPLORE_SORTS), 'genre': optional(whole(1, 10**7)),
                          'decade': optional(lambda v: type(v) is int and 1900 <= v <= 2030 and v % 10 == 0),
                          'rating': optional(whole(5, 9)), 'service': optional(whole(1, 10**6)),
                          'language': optional(one_of(*LANGUAGES)), 'page': whole(1, 500)}),
    'about': (about, MEDIA),
    'chart': (chart, {'list': one_of(*CHART_LISTS)}),
    'screen': (screen, {'names': lambda v: isinstance(v, list) and 0 < len(v) <= len(SCREENS) and all(n in SCREENS for n in v)
                        and len(set(v)) == len(v), 'fresh': lambda v: type(v) is bool}),
    'abouts': (abouts, {'titles': a_title_list}),
    'books': (books, {}),
    'bookLibrary': (book_library, {}),
    'bookLibraryCover': (book_library_cover, {'id': lambda v: isinstance(v, str) and AN_ITEM.fullmatch(v) is not None}),
    'bookAbout': (book_about, {'id': lambda v: isinstance(v, str) and AN_ITEM.fullmatch(v) is not None}),
    'bookReviews': (book_reviews, {'hardcover': whole(1, 2**31)}),
    'goodreadsReviews': (goodreads_reviews, {'goodreads': lambda v: isinstance(v, str) and A_GOODREADS_ID.fullmatch(v) is not None}),
    'bookSearch': (book_search, {'query': text(200)}),
    'bookBrowse': (book_browse, {}),
    'bookChart': (book_chart, {'list': one_of(*BOOK_LISTS)}),
    'bookGenre': (book_genre, {'genre': one_of(*BOOK_GENRES), 'page': whole(1, 20)}),
    'bookDetails': (book_details, {'hardcover': whole(1, 2**31)}),
    'bookDetailsAhead': (book_details_ahead, {'hardcover': whole(1, 2**31)}),
    'bookFind': (book_find, {'hardcover': whole(1, 2**31)}),
    'bookGet': (book_get, {'hardcover': whole(1, 2**31), 'format': one_of('ebook', 'audiobook')}),
    'bookReleases': (book_releases, BOOK),
    'bookDownload': (book_download, {**BOOK, 'release': lambda v: isinstance(v, str)
                                     and re.fullmatch('[0-9a-f]{64}', v) is not None}),
    'bookRetry': (book_retry, {'id': lambda v: isinstance(v, str) and re.fullmatch('[0-9a-f]{64}', v) is not None}),
    'bookRemove': (book_remove, {'id': lambda v: isinstance(v, str) and re.fullmatch('[0-9a-f]{64}', v) is not None}),
    'services': (services, {}),
    'syncSites': (sync_sites, {}),
    'setHardcover': (set_hardcover, {'token': lambda v: isinstance(v, str) and 0 < len(v.strip()) <= 5000 and v.isprintable()}),
    'checkSite': (check_site, {'address': lambda v: isinstance(v, str) and len(v) <= 300,
                               'indexer': lambda v: isinstance(v, str) and len(v) <= 80}),
    'siteVPN': (site_vpn, {'indexer': lambda v: isinstance(v, str) and len(v) <= 80,
                           'on': lambda v: isinstance(v, bool)}),
    'media': (media, {}),
    'restart': (restart, {'service': one_of('radarr', 'sonarr', 'prowlarr', 'byparr', 'seerr', 'shelfmark', 'audiobookshelf')}),
    'library': (library, {}),
    'episodes': (episodes, {'tvdb': whole(1, 2**31)}),
    'episode': (episode_about, {'id': lambda v: isinstance(v, str) and AN_ID.fullmatch(v) is not None}),
    'markWatched': (mark_watched, {'what': one_of('movie', 'episode', 'video'), 'id': a_playable,
                                   'watched': lambda v: type(v) is bool}),
    'leaveWatching': (leave_watching, {'what': one_of('movie', 'show'), 'id': whole(1, 2**31)}),
    'movieLogo': (movie_logo, {'tmdb': whole(1, 2**31)}),
    'episodeStill': (episode_still, {'id': lambda v: isinstance(v, str) and AN_ID.fullmatch(v) is not None}),
    'videoPicture': (video_picture, {'id': lambda v: isinstance(v, str) and AN_ID.fullmatch(v) is not None}),
    'play': (play, {'what': one_of('movie', 'episode', 'video', 'book'), 'id': a_playable, 'device': text(200),
                    'fromStart': lambda v: type(v) is bool,
                    'maxBitrate': lambda v: v in (0, -1) or whole(1_000_000, 400_000_000)(v),
                    'burn': lambda v: v == -1 or whole(0, 10_000)(v), 'audio': lambda v: v == -1 or whole(0, 10_000)(v)}),
    'save': (save, {'what': one_of('movie', 'episode'), 'id': a_playable, 'device': text(200),
                    'language': lambda v: isinstance(v, str) and re.fullmatch('[A-Za-z-]{0,12}', v) is not None}),
    'download': (download, {'what': one_of('movie', 'episode', 'book'), 'id': a_playable, 'device': text(200),
                            'language': lambda v: isinstance(v, str) and re.fullmatch('[A-Za-z-]{0,12}', v) is not None,
                            'plays': lambda v: isinstance(v, list) and len(v) <= len(PLAYS) and all(p in PLAYS for p in v),
                            'height': lambda v: type(v) is int and v in (0, *SIZES)}),
    'place': (place, {'what': one_of('movie', 'episode'), 'id': lambda v: isinstance(v, str) and AN_ID.fullmatch(v) is not None,
                      'device': text(200), 'position': lambda v: v is None or number(0, 10**6)(v),
                      'at': number(1_600_000_000, 4_000_000_000)}),
    'bookPlace': (book_place, {'id': lambda v: isinstance(v, str) and AN_ITEM.fullmatch(v) is not None,
                               'position': lambda v: v is None or number(0, 10**6)(v), 'at': number(1_600_000_000, 4_000_000_000)}),
    'bookSyncPlace': (book_sync_place, {'id': lambda v: isinstance(v, str) and AN_ITEM.fullmatch(v) is not None, 'device': text(200)}),
    'setBookSyncPlace': (set_book_sync_place, {'id': lambda v: isinstance(v, str) and AN_ITEM.fullmatch(v) is not None,
                                               'index': whole(0, 10_000), 'offset': whole(0, 50_000_000),
                                               'at': number(1_600_000_000, 4_000_000_000), 'device': text(200),
                                               'audio': lambda v: v == '' or (isinstance(v, str) and AN_ITEM.fullmatch(v) is not None)}),
    'bookSyncState': (book_sync_state, {'device': text(200)}),
    'making': (making, {'id': lambda v: isinstance(v, str) and AN_ID.fullmatch(v) is not None}),
    'subtitles': (subtitles, {'id': lambda v: isinstance(v, str) and AN_ID.fullmatch(v) is not None,
                              'source': lambda v: isinstance(v, str) and AN_ID.fullmatch(v) is not None, 'index': whole(0, 10_000)}),
    'thumbnails': (thumbnails, {'id': lambda v: isinstance(v, str) and AN_ID.fullmatch(v) is not None,
                                'source': lambda v: isinstance(v, str) and AN_ID.fullmatch(v) is not None,
                                'width': whole(1, 1920), 'sheet': whole(0, 10_000)}),
    'link': (link, {'speed': number(100_000, 10_000_000_000)}),
    'played': (played, {'what': one_of('movie', 'episode', 'video', 'book'), 'id': a_playable, 'session': a_session,
                        'source': lambda v: v == '' or (isinstance(v, str) and AN_ID.fullmatch(v) is not None),
                        'position': number(0, 10**6), 'listened': number(0, 10**5),
                        'paused': lambda v: type(v) is bool, 'done': lambda v: type(v) is bool, 'device': text(200)}),
    'ebook': (ebook, {'id': lambda v: isinstance(v, str) and AN_ITEM.fullmatch(v) is not None,
                      'have': lambda v: v == '' or (isinstance(v, str) and re.fullmatch('[0-9a-f]{64}', v) is not None)}),
    'readAlong': (read_along, {'id': lambda v: isinstance(v, str) and AN_ITEM.fullmatch(v) is not None,
                               'audio': lambda v: isinstance(v, str) and AN_ITEM.fullmatch(v) is not None,
                               'start': one_of('', 'new', 'again')}),
    'deletePlan': (delete_plan, DELETE),
    'delete': (delete, {**DELETE, 'digest': lambda v: isinstance(v, str) and re.fullmatch('[0-9a-f]{64}', v) is not None}),
    'pairingCode': (pairing_code, {}),
    'pairMac': (pair_mac, {'name': lambda v: isinstance(v, str) and 0 < len(v.strip()) <= 60 and v.isprintable(),
                           'model': lambda v: isinstance(v, str) and len(v) <= 60 and v.isprintable()}),
    'phones': (phones, {}),
    'unpair': (unpair, {'id': lambda v: isinstance(v, str) and re.fullmatch('[0-9a-f]{8}', v) is not None}),
    # Joining, from any connected device. Seerr's requests and qBittorrent's remove have the plain names.
    'joining': (joining, {}),
    'allow': (allow, {'id': lambda v: isinstance(v, str) and re.fullmatch('[0-9a-f]{8}', v) is not None}),
    'deny': (deny, {'id': lambda v: isinstance(v, str) and re.fullmatch('[0-9a-f]{8}', v) is not None}),
    'devices': (devices, {}),
    'removeDevice': (remove_device, {'id': lambda v: v == 'server' or isinstance(v, str) and re.fullmatch('[0-9a-f]{8}', v) is not None}),
    'serverInfo': (server_info, {}),
    'rename': (rename, {'name': lambda v: isinstance(v, str) and 0 < len(v.strip()) <= 40 and v.isprintable()}),
    # Every server has these, and phones may change them.
    'preferences': (saved_preferences, {}),
    'setPreferences': (set_saved_preferences, {'changes': lambda v: isinstance(v, dict)}),
}


# The actions an optional part brings (server_parts). A server without that part refuses them.
# qBittorrent runs only behind the VPN, so its actions need the VPN too.
VIDEO_PART = ('movies', 'shows')     # Either: what a call for movies and shows alike needs.
# The calls for movies and shows alone. Their replies leave out, in their lists, the titles of a kind the server isn't
# for (as_offered()), as Discover on a server for movies alone shows no shows.
VIDEO_CALLS = ('search', 'title', 'request', 'requests', 'copies', 'allowOnce', 'takeCopy', 'person', 'genres',
               'discover', 'browse', 'explore', 'about', 'chart', 'abouts', 'episodes', 'episode', 'markWatched',
               'leaveWatching', 'movieLogo', 'episodeStill', 'videoPicture', 'searchAgain')
NEEDS = {**dict.fromkeys(('pause', 'resume', 'remove', 'move', 'reannounce', 'downloadInfo', 'limitDownload', 'files',
                          'chooseFiles', 'bookCover', 'settings', 'setLimits', 'setActive', 'setFinish', 'setClearFinished',
                          'vpn', 'setCountry', 'reconnect'), 'vpn'),
         'books': 'bookDownloads', 'bookSearch': 'bookDownloads', 'setHardcover': 'books',
         'bookReleases': 'bookDownloads', 'bookDownload': 'bookDownloads', 'bookLibrary': 'books', 'bookLibraryCover': 'books',
         'bookPlace': 'books', 'bookAbout': 'books', 'ebook': 'books', 'readAlong': 'readAlong', 'bookReviews': 'hardcover', 'goodreadsReviews': 'hardcover',
         'bookChart': 'hardcover', 'bookGenre': 'hardcover', 'bookDetails': 'hardcover', 'bookDetailsAhead': 'hardcover', 'bookFind': 'bookDownloads',
         'bookGet': 'bookDownloads', 'bookRetry': 'bookDownloads', 'bookRemove': 'bookDownloads', 'bookSyncPlace': 'koreaderSync', 'setBookSyncPlace': 'koreaderSync',
         'bookSyncState': 'koreaderSync', **dict.fromkeys(VIDEO_CALLS, VIDEO_PART)}
SERVICE_PARTS = {'audiobookshelf': 'books', 'shelfmark': 'bookDownloads'}     # The services that are parts.
PART_NAMES = {VIDEO_PART: 'movies or TV shows',
              'books': 'Audiobookshelf', 'bookDownloads': 'Shelfmark', 'vpn': 'a VPN', 'readAlong': 'the read-along aligner',
              'smallerCopies': 'Jellyfin’s ffmpeg', 'hardcover': 'a Hardcover token',
              'koreaderSync': 'a KOReader sync login'}


def answer(raw):
    try:
        message = json.loads(raw)
    except (ValueError, UnicodeError):
        raise Refused('The request could not be read.') from None
    if not isinstance(message, dict) or not isinstance(message.get('action'), str) or message['action'] not in ACTIONS:
        raise Refused('Unknown action.')
    action = message.pop('action')
    run, fields = ACTIONS[action]
    if message.keys() != fields.keys() or not all(check(message[name]) for name, check in fields.items()):
        raise Refused('The request has a value that is not allowed. Nothing was changed.')
    part = lacking(action, message)
    if part:
        raise Refused(f'{server_name()} doesn’t have {PART_NAMES[part]}.')
    if action in OPENING and not REFRESHING:
        note_asked()
    if action in KEPT:
        return as_offered(action, kept(action, message, lambda: run(**message) or {}))
    return as_offered(action, run(**message) or {})


def lacking(action, fields):
    """The part this call needs that the server doesn't have, or None. A tuple of parts needs any one of them."""
    part = NEEDS.get(action) or ('books' if fields.get('what') == 'book' else
                                 'smallerCopies' if action == 'download' and fields.get('height') else
                                 SERVICE_PARTS.get(fields.get('service')) if action == 'restart' else None)
    have = server_parts() if part else []
    return None if not part or (set(part) & set(have) if isinstance(part, tuple) else part in have) else part


def offered_only(value):
    """value with each movie or show in its lists left out where the server isn't for its kind, however deep."""
    if isinstance(value, list):
        return [offered_only(v) for v in value
                if not (isinstance(v, dict) and v.get('type') in TYPE_KINDS and TYPE_KINDS[v['type']] not in OFFERED)]
    if isinstance(value, dict):
        return {key: offered_only(v) for key, v in value.items()}
    return value


def as_offered(action, reply):
    """A call's reply as the apps get it: a call for movies and shows, on a server for one of them alone, without the
    other's titles."""
    return offered_only(reply) if action in VIDEO_CALLS and not {'movies', 'shows'} <= set(OFFERED) else reply


def reply_to(raw):
    """A request's reply, as one line of JSON, and the file after it for a Stream (a download)."""
    data = None
    try:
        if len(raw) > 200_000:
            raise Refused('The request is too large.')
        data = answer(raw)
        reply = {'ok': True, 'data': data.reply if isinstance(data, Stream) else data}
    except Refused as error:
        reply = {'ok': False, 'message': str(error)}
    except Exception:     # Raw errors can contain links or keys.
        reply = {'ok': False, 'message': f'A service on {server_name()} did not answer. If you were changing something, check it before trying again.'}
    return json.dumps(reply, ensure_ascii=False, allow_nan=False), data if reply['ok'] and isinstance(data, Stream) else None


# helper.py --serve <socket>: the helper kept loaded, for the front door. Each call otherwise starts Python and reads
# this whole file again, a fifth of a second before the call itself does anything. This reads it once, then forks a
# copy of itself for each call that comes to the socket, which answers that call alone and ends, so no call sees
# another's state. Each connection: one line of JSON saying who asks ({"caller": "phone" or "mac", "peer": tailnet
# address, "streamHost": the server's, "device": the calling device's ID}), then the request; the copy says "+" once it has the call, then the reply's
# line. A connection that gets no "+" was never run, so the front door runs that call the usual way: so it does while
# this restarts, after this file or settings.json changed (it ends at the next call; the front door starts it again).
# Or after Python was upgraded: Homebrew deletes the old version's files, and a copy can only use the modules this had
# loaded, so the first web request in each (which loads encodings.idna) failed every call with the catch-all message.
# Downloads still run the usual way, as their file follows the reply.
SERVE_CALLERS = ('phone', 'mac')


def serve(path):
    watched = [Path(__file__).resolve(), STATE / 'settings.json', HARDCOVER_TOKEN,
               Path(json.__file__).resolve()]     # The last: its Python.
    mtimes = [w.stat().st_mtime_ns if w.exists() else 0 for w in watched]
    with contextlib.suppress(FileNotFoundError):
        os.unlink(path)
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    old = os.umask(0o177)
    try:
        listener.bind(path)
    finally:
        os.umask(old)
    listener.listen(64)
    signal.signal(signal.SIGCHLD, signal.SIG_IGN)     # Each copy is reaped by the system once it ends.
    print('ready', flush=True)
    while True:
        try:
            connection, _ = listener.accept()
        except InterruptedError:
            continue
        if [w.stat().st_mtime_ns if w.exists() else 0 for w in watched] != mtimes:
            connection.close()
            listener.close()
            with contextlib.suppress(OSError):
                os.unlink(path)
            return
        if os.fork() == 0:
            signal.signal(signal.SIGCHLD, signal.SIG_DFL)     # Its own subprocesses are waited for, as usual.
            listener.close()
            try:
                serve_one(connection)
            finally:
                os._exit(0)
        connection.close()


def serve_one(connection):
    connection.sendall(b'+')
    connection.settimeout(60)
    received = bytearray()
    while len(received) <= 210_000 and (chunk := connection.recv(65536)):
        received += chunk
    head, _, raw = bytes(received).partition(b'\n')
    try:
        who = json.loads(head)
        kind, peer, host = who['caller'], str(who.get('peer') or ''), str(who.get('streamHost') or '')
        if kind not in SERVE_CALLERS:
            raise ValueError
    except (ValueError, KeyError, TypeError):
        connection.sendall(json.dumps({'ok': False, 'message': 'The request could not be read.'}).encode() + b'\n')
        return
    for name in ('SSH_CONNECTION', 'SSH_ORIGINAL_COMMAND', 'MEDIA_MANAGER_PEER', 'MEDIA_MANAGER_STREAM_HOST',
                 'MEDIA_MANAGER_DEVICE'):
        os.environ.pop(name, None)
    os.environ['MEDIA_MANAGER_CALLER'] = kind
    if device := str(who.get('device') or ''):
        os.environ['MEDIA_MANAGER_DEVICE'] = device
    if peer:
        os.environ['MEDIA_MANAGER_PEER'] = peer
    if host:
        os.environ['MEDIA_MANAGER_STREAM_HOST'] = host
    connection.settimeout(None)
    line, _ = reply_to(raw)     # A download's request isn't sent here; were it, only its reply would come.
    connection.sendall(line.encode() + b'\n')
    connection.shutdown(socket.SHUT_WR)


def main():
    if sys.argv[1:2] == ['--serve'] and len(sys.argv) == 3:
        serve(sys.argv[2])
        return
    if sys.argv[1:2] == ['--hold-uploads'] and sys.argv[2:] in (['on'], ['off']):     # The front door, for away streams.
        hold_uploads(sys.argv[2] == 'on')
        return
    if sys.argv[1:2] == ['--vpn-worker'] and len(sys.argv) in (3, 4):
        vpn_worker(*sys.argv[2:])
        return
    if sys.argv[1:2] == ['--align'] and len(sys.argv) == 4 and all(AN_ITEM.fullmatch(a) for a in sys.argv[2:]):
        align_worker(*sys.argv[2:])
        return
    if sys.argv[1:] == ['--charts']:     # kept_charts() starts this when a top list is a week old.
        refresh_charts()
        return
    if sys.argv[1:2] == ['--hardcover'] and len(sys.argv) in (3, 4) and AN_ITEM.fullmatch(sys.argv[2]) \
            and sys.argv[3:] in ([], ['ahead']):     # Started by book_ratings().
        refresh_hardcover(sys.argv[2])
        if sys.argv[3:] != ['ahead']:     # A page opened, not read ahead by `screen`.
            read_goodreads_soon(library_goodreads(read_hardcover(), sys.argv[2]))     # Its own process: the page doesn't wait.
        return
    if sys.argv[1:] == ['--hardcover-library']:     # Started by book_browse() when a library book or a Goodreads page is due.
        match_library()
        sweep_goodreads()
        return
    if sys.argv[1:2] == ['--goodreads'] and len(sys.argv) == 3 and A_GOODREADS_ID.fullmatch(sys.argv[2]):
        refresh_goodreads(sys.argv[2])     # Started by read_goodreads_soon().
        return
    if sys.argv[1:] == ['--koreader-places']:     # Started by book_sync_state() when its list is ten minutes old.
        koreader_places_worker()
        return
    if (sys.argv[1:2] == ['--koreader-listened'] and len(sys.argv) == 5 and AN_ITEM.fullmatch(sys.argv[2])
            and re.fullmatch(r'\d{1,7}(\.\d{1,6})?', sys.argv[3]) and text(200)(sys.argv[4])):
        listened_place(sys.argv[2], float(sys.argv[3]), sys.argv[4])     # Started by played() at a pause or the end.
        return
    if sys.argv[1:] == ['--book-charts']:     # kept_book_charts() starts this when a top list is a week old.
        refresh_book_charts()
        return
    if sys.argv[1:] in (['--warm'], ['--warm', 'quick']):     # The front door starts this (read ahead).
        warm(quick=len(sys.argv) == 3)
        return
    if sys.argv[1:2] == ['--again'] and len(sys.argv) == 3:     # read_again() starts this for a copy no longer fresh.
        again(sys.argv[2])
        return
    if sys.argv[1:] == ['--imdb']:     # imdb_rating() starts this when the ratings file is a day old.
        refresh_imdb()
        return
    if sys.argv[1:2] == ['--media'] and len(sys.argv) in (3, 4) and sys.argv[2].isdigit():     # Setup's last step.
        found = media(int(sys.argv[2]), sys.argv[3:] or None)['media']
        print(json.dumps({row['service']: row['state'] for row in found}))
        sys.stdout.flush()
        os._exit(0)     # Without waiting for a program still held by macOS's question.
    if sys.argv[1:2] == ['--text-subtitles'] and len(sys.argv) == 3 and AN_ID.fullmatch(sys.argv[2]):
        text_subtitles_worker(sys.argv[2])     # start_text_subtitles() starts this.
        return
    if sys.argv[1:] == ['--text-subtitles-reader']:     # The install makes Vision's reader once, ahead of any title.
        sys.exit(0 if vision_languages() else 'Vision’s reader couldn’t be made: Xcode’s Swift compiler is needed.')
    if sys.argv[1:2] == ['--review-code'] and len(sys.argv) == 3 \
            and (sys.argv[2] == 'off' or sys.argv[2].isdigit() and 1 <= int(sys.argv[2]) <= REVIEW_CODE_MOST_DAYS):
        try:
            made = review_code(sys.argv[2])
        except Refused as error:
            sys.exit(str(error))
        if made:
            until = time.strftime('%B %-d, %Y, %H:%M', time.localtime(made['expires']))
            print(f"Code for App Review: {made['code']} (pairs up to {REVIEW_CODE_DEVICES} iPhones and iPads, until {until})\n"
                  f"Server: {made['public']}\n"
                  "In Prism: Enter Address, type the server, then Use a Code Instead and Enter Code. Or scan or open:\n"
                  f"{made['link']}\nEnd it with --review-code off.")
        else:
            print('The code for App Review no longer works. Devices it paired keep their keys: remove them in Settings → Devices.')
        return
    if sys.argv[1:2] == ['--review-code']:
        sys.exit(f'Say for how many days, 1 to {REVIEW_CODE_MOST_DAYS}, or off: --review-code 14')
    if sys.argv[1:] == ['--pair']:
        try:
            made = pairing_code()
        except Refused as error:
            sys.exit(str(error))
        print(f"Pairing code: {made['code']} (works once, for ten minutes)\n"
              f"Server: {urllib.parse.urlsplit(made['server']).netloc}\nOn the iPhone, open: {made['link']}")
        return
    # Only the front door runs these, for devices that have no key yet: --redeem with a code and a name on stdin, --join
    # with what the device says it is and its tailnet address, --join-wait and --join-cancel with the request's ID.
    joining_ways = {'--redeem': lambda f: redeem(f.get('code'), f.get('name'), f.get('kind')),
                    '--redeem-public': lambda f: redeem(f.get('code'), f.get('name'), f.get('kind'), public=True),
                    '--join': lambda f: join(f.get('name'), f.get('model'), f.get('kind'), f.get('address'), f.get('public'),
                                             f.get('home')),
                    '--hello': lambda f: hello()}
    by_id = {'--join-wait': join_wait, '--join-cancel': join_cancel}
    if len(sys.argv) == 2 and sys.argv[1] in joining_ways or sys.argv[1:2] in (['--join-wait'], ['--join-cancel']) and len(sys.argv) == 3:
        try:
            if sys.argv[1] in by_id:
                data = by_id[sys.argv[1]](sys.argv[2]) if re.fullmatch('[0-9a-f]{8}', sys.argv[2]) else {'state': 'expired'}
            else:
                fields = json.loads(sys.stdin.buffer.read(10_000) or b'{}')
                data = joining_ways[sys.argv[1]](fields if isinstance(fields, dict) else {})
            reply = {'ok': True, 'data': data}
        except Refused as error:
            reply = {'ok': False, 'message': str(error)}
        except Exception:
            reply = {'ok': False, 'message': 'The request could not be read.'}
        print(json.dumps(reply, ensure_ascii=False), flush=True)
        return
    line, data = reply_to(sys.stdin.buffer.read(200_001))
    print(line, flush=True)
    if data:
        # The Mac going away closes standard output or hangs up; the app stopping it locally sends SIGTERM. Each
        # still tells Jellyfin to stop encoding.
        for one in (signal.SIGHUP, signal.SIGTERM):
            signal.signal(one, lambda *_: sys.exit(1))
        try:
            data.send()
        except BaseException:
            os._exit(1)     # Without the message Python prints for a closed output.


if __name__ == '__main__':
    main()
