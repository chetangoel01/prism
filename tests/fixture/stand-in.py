#!/usr/bin/env python3
"""Stands in for the server so the window can be looked at and clicked without changing anything real.

    MEDIA_MANAGER_SSH=tests/fixture/stand-in.py "build/Prism.app/Contents/MacOS/MediaManager"

It answers from the captured replies next to it, with a few downloads made active, paused, queued
and failing. Pause, resume, remove, the queue, files left out and the settings change its own state file only. A
download's details (downloadInfo) are made up from it.
MEDIA_MANAGER_FIXTURE=idle leaves every download finished, every request fulfilled and no shows in the library; =offline makes every call fail;
=unreachable (or a file beside the state file named <state>-unreachable, which a test can make and remove while the app
runs) fails every call after 5 seconds, as ssh does with the server asleep or Tailscale off (ConnectTimeout=5); a file
named <state>-drop, holding actions with spaces between, fails the next call of the first at once, as a dropped ssh
connection does, then the next call of the second, and so on;
=trouble adds the settings warnings and a failed VPN change, a stopped and an unhealthy service, a failing
and a switched-off indexer and a blocked selector, and only a failed and a cancelled book download, and Seerr takes no
request; =empty has no books in the library; =new is a server just set up, with nothing in its library (no movies, shows,
videos or books), nothing downloading, requested or being looked for, Radarr and Sonarr removing finished downloads, as
they come set up, and a server Mac's own VPN, which says nothing of where it comes out; =first the same with its first request being looked for (City Lights); =down has Docker not answering, so every container's calls fail as the
helper's do (downloads, requests and books), while Discover's rows still come from the kept copies and the library is as
last read; =changing has a VPN change running; =adding has Jellyfin still adding the newest movie, which can't play yet;
=odd sends the newest movie without its certification, as a server of another age could, and =apart every movie; =alone has one
show, which comes without its title; =unread has Radarr and Sonarr not answering on a server that never read them, so
its library is empty and names both in its errors.
A file beside the state file named <state>-mode, holding one of these names, runs that mode instead, from the next call.
Restart takes a service down and brings it back over about ten seconds.
MEDIA_MANAGER_FIXTURE_CLEAR=<days> starts with finished downloads cleared that many days after they finish (0, never, by default).
MEDIA_MANAGER_FIXTURE_VPN_SITES=<name>[,<name>...] starts with those of Prowlarr's sites going through the VPN.
Play waits a second, as the server does, then streams a test pattern or a tone it makes with ffmpeg, the first time, into the temporary folder; where
playback stops is kept in the state file and read back by the library and the episode list, as is what was marked as
watched (markWatched) or taken off Continue Watching (leaveWatching). =trouble refuses to play.
An episode's own page (`episode`) is made up from where it is: in its show's first season with a file it has all the helper
gives, people made up for it; in a later season, as a show Jellyfin knows little of.
With MEDIA_MANAGER_FIXTURE_HLS=<port>, a movie or episode's reply also names the test pattern as Jellyfin streams it to a phone ("master"):
HLS with English and French WebVTT subtitles, made in a folder of the temporary folder's hls/, which tests/phone-screens.py serves on 127.0.0.1:<port>.
A TV's book is the tone from there too (hls/book/), over HTTP as Audiobookshelf sends a book in one file.
Battleship Potemkin and Twin Peaks have the audio and subtitles tracks.json gives them, a dub as each file's default, and
start in the audio the helper would pick; their picture names the language of the audio playing. All Quiet on the Western Front there has
English audio and French subtitles alone.
A download sends the same test pattern (a book's, the tone); a second one comes slowly, about half a minute. A smaller copy's reply says it is
re-encoded, and `making` reports it as far along as its bytes, at 4x. Each download asked for is a line
of the file beside the state file named <state>-saves.txt. Every ebook opens as the same short made-up book, and bookAbout answers with a made-up description, genres and chapters,
and ratings from Hardcover for every book but the long-titled one, whose bookReviews are made up too (Othello has none;
=trouble finds Hardcover not answering). A Study in Scarlet and Discover's Dungeon Crawler Carl keep made-up Goodreads reviews too,
which goodreadsReviews sends and their ratings count as `kept`. A library book whose picture is "library:<id>" gets a
made-up cover from bookLibraryCover. Books' Discover (bookBrowse, bookChart, bookGenre, bookDetails and bookDetailsAhead) answers from bookDiscover.json:
Hardcover's trending books, series and genres as it gave them on Dec 8 and the award lists as the helper's weekly read
matched them, put through the helper's own code, with descriptions written for the tests. Its marks are worked out at
each call, as the helper's are: The War of the Worlds, made up into the rows in place of a trending book, is In Library,
Next in Your Series is The Valley of Fear (a made-up Sherlock Holmes series of the four novels), and Your Requests is the
book downloads. bookFind gives a made-up Open Library book;
bookGet waits a second and a half, then adds the book to the downloads as queued, refuses one already on its way, and
finds no English audiobook of The Stranger. bookRetry queues a failed book again, but a cancelled one can't be tried
again, and bookRemove takes either off the list. =trouble finds Hardcover not answering: no rows but the lists, and a
book's page, a genre, bookFind and bookGet are refused. A Study in Scarlet's is matched to its audiobook (the tone), Walden's is
matched 20 seconds after it is first asked for, and =trouble's matching failed. Each play and report is kept in the
state file's "log", for tests, and each call's action, with whether it was answered (and a place's id and position),
is a line of <state>-calls.txt.
Choose a Copy's `copies` makes up seven copies of a title still looked for, each turned down for something, as the helper
words it; allowOnce keeps the rules let go, which `requests` then lists for the title, and takeCopy only answers.
Joining is as the helper's, kept in <state>-joining.json under a lock of its own (every call rewrites the state file):
the front door's /hello, /join and /join/<id> run it with --hello, --join, --join-wait and --join-cancel, and its actions joining,
allow, deny, devices, removeDevice, serverInfo and rename answer from it; downloads carries `joining` while a device
asks. With MEDIA_MANAGER_STAND_IN_ALLOW=after:3, every request is allowed 3 seconds after it is made; =ask makes one
iPad ask to join as soon as the file is first read, for the pictures of the Allow sheet and Settings → Devices, and
=ask:public makes it ask over the internet, at the public door, and =ask:home on the home network's door.
The saved preferences (`preferences`, `setPreferences`) are kept in <state>-preferences.json under a lock of their own, as
the helper keeps them, with its defaults and a rougher check: a key it doesn't know or a value of the wrong kind refuses the
change. MEDIA_MANAGER_STAND_IN_PREFERENCES (JSON) starts them with those values, for pictures.
Its devices are three made up and any it allowed, each allowed one with the key "stand-in-<id>", which the front door
checks with --key <id> (the device, or once it is removed, who removed it). Who removed or didn't allow a device is the
device the front door names (MEDIA_MANAGER_DEVICE), or the server when the stand-in is called directly, as the helper
says it. As the helper, only the requests still waiting count toward the five that may ask at once. MEDIA_MANAGER_STAND_IN_NAME names the server
(Media Server by default). Each line of <state>-calls.txt also says who called (the front door's MEDIA_MANAGER_CALLER).
MEDIA_MANAGER_STAND_IN_PARTS lists the optional parts it has, as the helper's `parts`, comma-separated (empty for none;
all but koreaderSync by default, and "+koreaderSync" is those and it). As the helper, it refuses a missing part's
actions, naming it, leaves that part's services out, lists no downloads without the VPN, and offers only the original
without smaller copies. MEDIA_MANAGER_STAND_IN_MEDIA lists the kinds of media it is for, as serverInfo's `media`,
comma-separated: movies, shows and books by default, books only with the books part. As the helper, a server for
neither movies nor shows refuses their calls, and one for one of them leaves the other's titles out of the lists and
its library; one not for books has no book parts. Its downloads and the selector's rows leave out movies on a server
not for them, and shows on one not for them, as no Radarr or Sonarr is there to grab them.
KOReader sync (bookSyncState) is "reader" on sync.example.com, checked two minutes ago, with a place for the first
three library ebooks: A Study in Scarlet's from the Kindle two hours ago, The Sign of Four's from SoundLeaf, and The War
of the Worlds' from the asking device. Each place (bookSyncPlace) is at the start of chapter 2's third paragraph, and a matched book's
audiobook is as far through as the place. A place saved (setBookSyncPlace) is kept in the state file's "log". =trouble
finds the sync server not answering.
MEDIA_MANAGER_STAND_IN_VPN=wireguard makes its VPN the native WireGuard tunnel: one server, so no country or countries,
and no Gluetun or port-sync among the services.
MEDIA_MANAGER_STAND_IN_SLOW=<seconds> makes every call but joining wait that long before it answers, as each call takes
seconds on a phone's slow network. The front door's own ping still answers at once.
MEDIA_MANAGER_STAND_IN_PLAY_SLOW=<seconds> makes play alone wait that long more, before it starts or refuses.
The library's two home videos, Beach Day and Garden in Spring, play the test pattern, and videoPicture sends a frame of it for
each. Services' `missing` has Downloads off without the VPN; =trouble adds port forwarding off and, without the selector,
a search site Radarr doesn't have from Prowlarr, until syncSites, which takes two seconds. Without the selector, `requests`
says what became of each request as the helper does from Radarr and Sonarr (=trouble: Radarr has no download client).
checkSite answers for one of Prowlarr's sites or a typed address after a second and a half: reachable, or under =trouble
blocked by name, as the helper words it, with Prowlarr's own test of the site failing and Use the VPN for This Site
offered. siteVPN takes three seconds; a site set to use the VPN then shows so in Server Details, isn't failing (as in
Prowlarr, whose passing test clears a site's failures), and checkSite says Prowlarr reaches it through the VPN.
"""
import base64
import concurrent.futures
import contextlib
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse

HERE = Path(__file__).resolve().parent
MODE = os.environ.get('MEDIA_MANAGER_FIXTURE', 'busy')
HLS = os.environ.get('MEDIA_MANAGER_FIXTURE_HLS')
STATE = Path(os.environ.get('MEDIA_MANAGER_FIXTURE_STATE') or Path(tempfile.gettempdir()) / f'media-manager-fixture-{MODE}.json')
# Another mode, named in a file beside the state file, which a test can write and remove while the app runs.
if STATE.with_name(STATE.stem + '-mode').exists():
    MODE = STATE.with_name(STATE.stem + '-mode').read_text().strip() or MODE
SAVES = STATE.with_name(STATE.stem + '-saves.txt')
AWAY = STATE.with_name(STATE.stem + '-unreachable')
DROP = STATE.with_name(STATE.stem + '-drop')
CALLS = STATE.with_name(STATE.stem + '-calls.txt')
JOINING = STATE.with_name(STATE.stem + '-joining.json')
RELEASE = 19     # The helper's (server/helper.py) that it answers as: 14 takes a Hardcover token from the apps, 15
# sends sites through the VPN, 17 sets the quality the server downloads at, 18 says what kinds of media it's for
# (serverInfo's media), 19 sets File Size, HDR and Remux within that quality.
PREFERENCES = STATE.with_name(STATE.stem + '-preferences.json')
ALLOW = os.environ.get('MEDIA_MANAGER_STAND_IN_ALLOW', '')
NAME, OWNER = os.environ.get('MEDIA_MANAGER_STAND_IN_NAME', 'Media Server'), 'person@github'
PARTS = [p for p in os.environ.get('MEDIA_MANAGER_STAND_IN_PARTS', '').removeprefix('+').split(',') if p]
if os.environ.get('MEDIA_MANAGER_STAND_IN_PARTS', '+').startswith('+'):
    PARTS += ['books', 'bookDownloads', 'vpn', 'siteVPN', 'selector', 'readAlong', 'smallerCopies', 'hardcover']
# A Hardcover token added from the apps (setHardcover) since the stand-in's state was made: its part from then on.
HARDCOVER_ADDED = STATE.with_name(STATE.stem + '-hardcover')
if HARDCOVER_ADDED.exists() and 'books' in PARTS and 'hardcover' not in PARTS:
    PARTS.append('hardcover')
MEDIA = [kind for kind in os.environ.get('MEDIA_MANAGER_STAND_IN_MEDIA', 'movies,shows,books').split(',')
         if kind in ('movies', 'shows') or kind == 'books' and 'books' in PARTS]
if 'books' not in MEDIA:     # As the helper: a server not for books has none of their parts.
    PARTS = [p for p in PARTS if p not in ('books', 'bookDownloads', 'readAlong', 'hardcover', 'koreaderSync')]
PARTS = [*(kind for kind in ('movies', 'shows') if kind in MEDIA), *PARTS]
VIDEO_PART = ('movies', 'shows')     # Either, as the helper's.
VIDEO_KINDS = {'movie': 'movies', 'tv': 'shows'}     # A download's or a selector row's kind, as the kind of media.
VIDEO_CALLS = ('search', 'title', 'request', 'requests', 'copies', 'allowOnce', 'takeCopy', 'person', 'genres',
               'discover', 'browse', 'explore', 'about', 'chart', 'abouts', 'episodes', 'episode', 'markWatched',
               'leaveWatching', 'movieLogo', 'episodeStill', 'videoPicture', 'searchAgain')
# As the helper's: which part each action needs, and what the refusal calls it.
NEEDS = {**dict.fromkeys(('pause', 'resume', 'remove', 'move', 'reannounce', 'downloadInfo', 'limitDownload', 'files',
                          'chooseFiles', 'bookCover', 'settings', 'setLimits', 'setActive', 'setFinish', 'setClearFinished',
                          'vpn', 'setCountry', 'reconnect'), 'vpn'),
         'books': 'bookDownloads', 'bookSearch': 'bookDownloads', 'bookReleases': 'bookDownloads',
         'bookDownload': 'bookDownloads', 'bookLibrary': 'books', 'bookLibraryCover': 'books', 'bookPlace': 'books',
         'bookAbout': 'books', 'ebook': 'books', 'readAlong': 'readAlong', 'bookReviews': 'hardcover',
         'goodreadsReviews': 'hardcover',
         'bookChart': 'hardcover', 'bookGenre': 'hardcover', 'bookDetails': 'hardcover', 'bookDetailsAhead': 'hardcover',
         'bookFind': 'bookDownloads',
         'bookGet': 'bookDownloads', 'bookRetry': 'bookDownloads', 'bookRemove': 'bookDownloads', 'bookSyncPlace': 'koreaderSync', 'setBookSyncPlace': 'koreaderSync',
         'bookSyncState': 'koreaderSync', 'setHardcover': 'books', **dict.fromkeys(VIDEO_CALLS, VIDEO_PART)}
SERVICE_PARTS = {'audiobookshelf': 'books', 'shelfmark': 'bookDownloads', 'gluetun': 'vpn', 'qbittorrent': 'vpn',
                 'port-sync': 'vpn', 'selector': 'selector'}
WIREGUARD = os.environ.get('MEDIA_MANAGER_STAND_IN_VPN') == 'wireguard'
SLOW = float(os.environ.get('MEDIA_MANAGER_STAND_IN_SLOW') or 0)
PLAY_SLOW = float(os.environ.get('MEDIA_MANAGER_STAND_IN_PLAY_SLOW') or 0)
PART_NAMES = {VIDEO_PART: 'movies or TV shows',
              'books': 'Audiobookshelf', 'bookDownloads': 'Shelfmark', 'vpn': 'a VPN', 'readAlong': 'the read-along aligner',
              'smallerCopies': 'Jellyfin’s ffmpeg', 'selector': 'a media selector', 'hardcover': 'a Hardcover token',
              'koreaderSync': 'a KOReader sync login'}


# The streaming services Discover browses by, as the server names them (no logos in the stand-in).
SERVICES = [{'id': id, 'name': name, 'picture': None} for id, name in (
    (8, 'Netflix'), (9, 'Prime Video'), (350, 'Apple TV'), (337, 'Disney+'), (1899, 'HBO Max'), (15, 'Hulu'),
    (531, 'Paramount+'), (386, 'Peacock'), (283, 'Crunchyroll'), (11, 'MUBI'), (258, 'Criterion Channel'), (73, 'Tubi'))]


def captured(name):
    return json.loads((HERE / f'{name}.json').read_text())['data']


def fresh():
    downloads = captured('downloads')['downloads']
    downloads.sort(key=lambda d: -d['added'])
    for download in downloads:     # The capture predates `completed`: each finished a few hours after it was added.
        download['completed'] = download['added'] + 3600 * (1 + int(download['hash'][:4], 16) % 30) if download['progress'] >= 1 else 0
    if MODE != 'idle':
        now = int(time.time())
        changes = [
            dict(group='active', paused=False, progress=0.62, downloadSpeed=11_400_000, uploadSpeed=310_000,
                 seeds=48, peers=12, queuePosition=1, added=now - 1500),
            dict(group='active', paused=False, progress=0.17, downloadSpeed=3_900_000, seeds=9, peers=3,
                 queuePosition=2, added=now - 700, downloadLimit=4_000_000, note='Only a small 4K copy was available'),
            dict(group='active', paused=False, progress=0.0, detail='Queued', queuePosition=3, added=now - 300),
            dict(group='active', paused=False, progress=0.04, detail='Waiting for peers', queuePosition=4,
                 added=now - 200),
            dict(group='paused', paused=True, progress=0.41, detail='Paused', queuePosition=5, added=now - 90000),
            dict(group='problem', paused=True, progress=1.0, detail='Import needs attention', added=now - 200000,
                 messages=['No files found are eligible for import in /data/downloads/complete',
                           'Not an upgrade for existing movie file']),
            dict(group='active', paused=True, progress=1.0, detail='Waiting for library import', added=now - 4000),
        ]
        movies = [d for d in downloads if d['kind'] == 'movie']
        for download, change in zip(movies, changes):
            download.update(change)
        movies[3]['title'] = 'The Extraordinarily Long and Winding Title of a Film Nobody Could Fit on One Line (2026)'
        # One finished download still sharing, which clearing finished downloads leaves alone.
        sharing = next(d for d in downloads if d['group'] == 'finished' and d['kind'] == 'movie')     # The capture has no TV.
        sharing.update(paused=False, detail='Sharing', uploadSpeed=180_000, ratio=0.4)
        for download in downloads:
            if download['progress'] < 1 or download['group'] != 'finished':
                download['completed'] = 0
    settings, vpn = captured('settings'), captured('vpn')
    settings.setdefault('clearFinishedDays', int(os.environ.get('MEDIA_MANAGER_FIXTURE_CLEAR') or 0))
    if WIREGUARD or MODE in ('new', 'first'):     # A server Mac's own tunnel says nothing of where it comes out.
        vpn.update(country='', location='', countries=[])
    if MODE in ('new', 'first'):     # Radarr and Sonarr add qBittorrent with Remove Completed on.
        settings.update(cleanupIsOff=False)
    if MODE == 'trouble':
        settings.update(sharing=True, ratio=2, hours=48, finishRuleIsSafe=False, cleanupIsOff=False)
        vpn.update(protected=False, portMatches=False, change={
            'state': 'failed', 'message': 'Netherlands did not connect. The VPN is back on United States.', 'time': time.time()})
    if MODE == 'changing':
        vpn.update(healthy=False, protected=False, change={
            'state': 'running', 'message': 'Changing to Netherlands', 'time': time.time() + 3600})
    services = captured('services')
    vpn_sites = [name for name in os.environ.get('MEDIA_MANAGER_FIXTURE_VPN_SITES', '').split(',') if name]
    for indexer in services['indexers']:
        indexer['disabledUntil'] = None     # The capture caught one failing.
    if MODE == 'trouble':
        rows = {row['id']: row for row in services['services']}
        rows['seerr'].update(running=False, health=None, started=None, problem='Stopped')
        rows['sonarr'].update(health='unhealthy', problem='Failing its health check')
        rows['selector'].update(problem='Paused: the VPN is not healthy, so no new sources are probed.')
        for indexer in services['indexers']:
            if indexer['name'] == 'TV Tracker' and indexer['name'] not in vpn_sites:     # Through the VPN, it passes.
                indexer['disabledUntil'] = time.time() + 2400
            if indexer['name'] == 'Archive Tracker':
                indexer['enabled'] = False
    if MODE == 'down':     # Docker and Prowlarr not answering; Jellyfin and the selector still known.
        services.update(docker=False, indexers=None)
        for row in services['services'][:10]:
            row.update(running=None, health=None, started=None, problem=None, canRestart=False)
    if MODE in ('new', 'first'):
        downloads = []
    # The quality it downloads at: a new server's is setup's own, 1080p in a profile named Prism. In trouble, movies have
    # Radarr's own Any, which no choice is, and Sonarr doesn't answer.
    if MODE in ('new', 'first'):
        quality = {kind: {'choice': 1080, 'profile': 'Prism', 'app': app, 'size': 'balanced', 'hdr': 'either', 'remux': False}
                   for kind, app in (('movies', 'Radarr'), ('shows', 'Sonarr'))}
    else:
        quality = {'movies': {'choice': 2160, 'profile': 'Movies', 'app': 'Radarr', 'size': 'balanced', 'hdr': 'dv', 'remux': False},
                   'shows': {'choice': 1080, 'profile': 'Shows', 'app': 'Sonarr', 'size': 'smaller', 'hdr': 'either', 'remux': False}}
    if MODE == 'trouble':
        quality['movies'] = {'choice': 0, 'profile': 'Any', 'app': 'Radarr', 'size': 'custom', 'hdr': 'custom', 'remux': True}
        quality['shows'] = {'choice': None, 'problem': 'Sonarr isn’t answering, so the quality can’t be read now.'}
    return {'downloads': downloads, 'started': time.time(), 'removed': [], 'settings': settings, 'vpn': vpn,
            'services': services, 'restarts': {}, 'vpnSites': vpn_sites, 'quality': quality}


def services(state):
    reply = {**json.loads(json.dumps(state['services'])), 'missing': whats_missing(state)}
    for indexer in reply['indexers'] or []:
        indexer['vpn'] = indexer['name'] in state.get('vpnSites', [])
    reply['services'] = [row for row in reply['services'] if (row['id'] not in SERVICE_PARTS or SERVICE_PARTS[row['id']] in PARTS)
                         and not (WIREGUARD and row['id'] in ('gluetun', 'port-sync'))]
    for row in reply['services']:
        since = time.time() - state['restarts'].get(row['id'], -1e9)
        if since < 4:
            row.update(running=False, health=None, started=None, restarting=True, problem=None, canRestart=False)
        elif since < 1e8:
            started = state['restarts'][row['id']] + 4
            row.update(running=True, started=started, restarting=False, problem=None, canRestart=True,
                       health='starting' if since < 10 else 'healthy' if row['health'] else None)
    return reply


def finding(elapsed):
    """What the selector is finding a copy of, as the helper's `finding`: City Lights trying two copies, then starting
    its download after a minute; three episodes of The Simpsons waiting behind it; King Kong, with no copy found yet, as
    only copies below 720p are shared. =trouble adds one it stopped looking for; =idle and =new have none, =first only
    City Lights."""
    if MODE in ('idle', 'offline', 'new'):
        return []
    now = time.time()
    row = dict(kind='movie', tvdbId=None, season=None, episodes=[], episode=None, upgrade=False, copies=0, speed=0,
               next=0, waits='', after='', afterUpgrade=False, reason='', since=now - 120)
    tiger = dict(row, id='movie:67', state='probing' if elapsed < 60 else 'grabbing', title='City Lights',
                 picture='tmdb:/bXNvzjULc9jrOVhGfjcc64uKZmZ.jpg', tmdbId=901,
                 copies=2 if elapsed < 60 else 0, speed=7_400_000 if elapsed < 60 else 0)
    simpsons = dict(row, id='tv:198', kind='tv', state='waiting', title='The Simpsons',
                    picture='tmdb:/tf0CUEynk6GfmrlHIQKQ5mfFP5P.jpg', tmdbId=456, tvdbId=910012, season=37,
                    episodes=[1, 2, 3], episode=1, waits='turn', after='City Lights')
    kong = dict(row, id='movie:70', state='cooldown', title='King Kong', picture=None, tmdbId=244, next=now + 5 * 3600,
                reason='Only copies below 720p are shared; another availability check is scheduled',
                why='Only copies below 720p are shared')
    rows = [tiger] if MODE == 'first' else [tiger, simpsons, kong]
    if MODE == 'trouble':
        rows.insert(0, dict(row, id='tv:202', kind='tv', state='stopped', title='Perry Mason', picture=None,
                            tmdbId=None, tvdbId=None, season=1, episodes=list(range(1, 9)), episode=1,
                            reason='A probe was removed; selection will not restart automatically'))
    return rows


def load():
    try:
        state = json.loads(STATE.read_text())
    except (OSError, ValueError):
        return fresh()
    # A test may start it with only its own keys.
    return state if 'started' in state else {**fresh(), **state}


@contextlib.contextmanager
def joining_file():
    """The stand-in's devices and the requests to join, as the helper keeps them, under a lock."""
    with JOINING.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            kept = json.loads(JOINING.read_text())
        except (OSError, ValueError):
            now = int(time.time())
            kept = {'requests': [], 'devices': [
                {'id': '5e0c9a71', 'name': 'Alex’s iPhone', 'model': 'iPhone 18 Pro', 'kind': 'iphone', 'added': 1764900000, 'seen': now - 3600},
                {'id': '9d41b2c0', 'name': 'Mac mini', 'model': 'Mac mini', 'kind': 'mac', 'added': 1764580000, 'seen': now - 120},
                {'id': '0c7e55a3', 'name': 'Alex’s iPad', 'model': 'iPad Air 11-inch', 'kind': 'ipad', 'added': 1765100000, 'seen': now - 3600}]}
            if ALLOW in ('ask', 'ask:public', 'ask:home'):
                kept['requests'].append({'id': 'a1b2c3d4', 'number': '7305', 'name': 'Alex’s iPad', 'model': 'iPad Air 11-inch',
                                         'kind': 'ipad', 'address': '100.64.0.9', 'asked': now - 12, 'expires': now + 3600,
                                         'state': 'waiting', **({ALLOW[4:]: True} if ALLOW != 'ask' else {})})
        kept['requests'] = [r for r in kept['requests'] if r['expires'] > time.time()]
        if ALLOW.startswith('after:'):
            for request in kept['requests']:
                if request['state'] == 'waiting' and time.time() - request['asked'] >= float(ALLOW[6:]):
                    request['state'] = 'allowed'
        try:
            yield kept
        finally:
            JOINING.write_text(json.dumps(kept))


def asking(kept):
    return [{**{k: r[k] for k in ('id', 'number', 'name', 'model', 'kind', 'asked')},
             **{where: True for where in ('public', 'home') if r.get(where)}}
            for r in kept['requests'] if r['state'] == 'waiting']


def server_devices(kept):
    return {'devices': [{'id': 'server', 'name': NAME, 'model': 'MacBook Pro', 'kind': 'server', 'added': None, 'seen': None}]
            + kept['devices']}


def joined(way, argument):
    """The front door's /hello, /join and /join/<id>, as the helper answers them."""
    if way == '--hello':     # The library's newest posters and backdrops, as TMDB paths.
        library = captured('library')
        titles = sorted(library['movies'] + library['shows'], key=lambda t: -(t.get('added') or 0))
        return {'name': NAME, 'owner': OWNER, 'version': 1, 'parts': PARTS, 'media': MEDIA, 'kinds': ['iphone', 'ipad', 'mac', 'appletv', 'googletv', 'lgtv'],
                'posters': [t['picture'][5:] for t in titles if (t.get('picture') or '').startswith('tmdb:')][:24],
                'backdrops': [t['backdrop'][5:] for t in titles if (t.get('backdrop') or '').startswith('tmdb:')][:12]}
    if way == '--join-cancel':
        with joining_file() as kept:
            kept['requests'] = [r for r in kept['requests'] if r['id'] != argument]
        return {'state': 'cancelled'}
    if way == '--join':
        asked = json.loads(sys.stdin.read() or '{}')
        with joining_file() as kept:
            kept['requests'] = [r for r in kept['requests'] if r['address'] != asked['address']]
            if sum(r['state'] == 'waiting' for r in kept['requests']) >= 5:
                refuse('Too many devices are asking to connect. Try again in a few minutes.')
            now = int(time.time())
            request = {'id': secrets.token_hex(4), 'number': f'{secrets.randbelow(10_000):04d}', 'name': asked['name'],
                       'model': asked.get('model', ''), 'kind': asked['kind'], 'address': asked['address'], 'asked': now,
                       'expires': now + 300, 'state': 'waiting',
                       **({'public': True} if asked.get('public') is True else {'home': True} if asked.get('home') is True else {})}
            kept['requests'].append(request)
            devices = {k: sum(d['kind'] == k for d in kept['devices']) for k in ('iphone', 'ipad', 'mac')}
        return {'id': request['id'], 'number': request['number'], 'expires': request['expires'], 'devices': devices}
    ends = time.monotonic() + 25
    while True:
        with joining_file() as kept:
            request = next((r for r in kept['requests'] if r['id'] == argument), None)
            if request is None:
                return {'state': 'expired'}
            if request['state'] != 'waiting':
                kept['requests'].remove(request)
                if request['state'] == 'denied':
                    return {'state': 'denied', **({'by': request['by']} if request.get('by') else {})}
                kept['devices'].append({k: request[k] for k in ('id', 'name', 'model', 'kind')} | {'added': int(time.time()), 'seen': None})
                return {'state': 'allowed', 'key': f"stand-in-{request['id']}", 'id': request['id'], 'name': request['name']}
        if time.monotonic() >= ends:
            return {'state': 'waiting'}
        time.sleep(0.5)


def a_tv():
    """Whether the front door says the call came with a TV's key."""
    id = os.environ.get('MEDIA_MANAGER_DEVICE')
    with joining_file() as kept:
        return bool(id) and any(d['id'] == id and d['kind'] in ('appletv', 'googletv', 'lgtv') for d in kept['devices'])


def acted_by(kept):
    """As the helper's: the device whose key the front door says the call came with, or the server when called directly."""
    if not os.environ.get('MEDIA_MANAGER_CALLER'):
        return NAME
    id = os.environ.get('MEDIA_MANAGER_DEVICE')
    return next((d['name'] for d in kept['devices'] if id and d['id'] == id), None)


def joining_action(action, fields):
    with joining_file() as kept:
        if action in ('allow', 'deny'):
            request = next((r for r in kept['requests'] if r['id'] == fields['id'] and r['state'] == 'waiting'), None)
            if request is None:
                refuse('That device already has an answer, or it stopped asking.')
            request['state'] = 'allowed' if action == 'allow' else 'denied'
            if action == 'deny' and (by := acted_by(kept)):
                request['by'] = by
        if action == 'removeDevice':
            if fields['id'] == 'server':
                refuse(f'{NAME} itself can’t be removed.')
            if by := acted_by(kept):
                kept.setdefault('removed', {})[fields['id']] = by
            kept['devices'] = [d for d in kept['devices'] if d['id'] != fields['id']]
        if action in ('devices', 'removeDevice'):
            return server_devices(kept)
        if action in ('rename', 'serverInfo'):
            return {'name': fields.get('name', NAME), 'owner': OWNER, 'address': '127.0.0.1', 'version': 1, 'release': RELEASE,
                    'parts': PARTS, 'media': MEDIA}
        return {'joining': asking(kept)}


# As the helper's defaults.
PREFERENCE_DEFAULTS = {
    'audioLanguage': 'original', 'subtitles': 'automatic', 'subtitleLanguage': 'eng', 'playNextEpisode': True,
    'skipIntros': False, 'tracks': {}, 'readerTheme': 'automatic', 'readerTypeface': 'Original', 'readerZoom': 1,
    'readerScrolls': False, 'readerPageTurn': 'slide', 'bookSpeed': 1, 'skipBack': 15, 'skipForward': 30, 'services': [], 'hideOnServices': False,
    'ratings': {'imdb': True, 'rottenTomatoes': True, 'letterboxd': True, 'hardcover': True}, 'showSeasons': 'all',
    'keepInStep': True}


def preferences(action, fields):
    with PREFERENCES.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            kept = json.loads(PREFERENCES.read_text())
        except (OSError, ValueError):
            kept = {'values': json.loads(os.environ.get('MEDIA_MANAGER_STAND_IN_PREFERENCES') or '{}'), 'version': 0}
        values = kept['values']
        if action == 'setPreferences':
            changes = fields.get('changes')
            kind = lambda v: float if type(v) in (int, float) else type(v)
            if not isinstance(changes, dict) or not changes or any(
                    k not in PREFERENCE_DEFAULTS or kind(v) != kind(PREFERENCE_DEFAULTS[k]) for k, v in changes.items()):
                refuse('The request has a value that is not allowed. Nothing was changed.')
            for key, value in changes.items():
                if key in ('tracks', 'ratings'):     # Show by show (null forgets one), and site by site.
                    merged = {**values.get(key, {}), **value}
                    values[key] = {k: v for k, v in merged.items() if v is not None}
                else:
                    values[key] = value
            kept['version'] += 1
            PREFERENCES.write_text(json.dumps(kept))
        return {**PREFERENCE_DEFAULTS, **values, 'ratings': {**PREFERENCE_DEFAULTS['ratings'], **values.get('ratings', {})},
                'version': kept['version']}


def downloads(state):
    elapsed, rows = time.time() - state['started'], []
    for download in state['downloads']:
        download = dict(download)
        if download['group'] == 'active' and download['downloadSpeed'] and not download['paused']:
            download['progress'] = min(0.999, download['progress'] + elapsed * download['downloadSpeed'] / download['size'])
            left = (1 - download['progress']) * download['size'] / download['downloadSpeed']
            download['detail'] = f"{download['downloadSpeed'] / 1e6:.1f} MB/s · {int(left // 60)} min"
        rows.append(download)
    rows = rows if 'vpn' in PARTS else []     # qBittorrent runs only behind the VPN.
    # A server not for movies or not for shows has no Radarr or Sonarr to grab them, so none come down.
    rows = [d for d in rows if d.get('kind') not in VIDEO_KINDS or VIDEO_KINDS[d['kind']] in MEDIA]
    going = [d for d in rows if d['group'] == 'active' and not d['paused']]
    with joining_file() as kept:
        joining = asking(kept)
    found = [f for f in finding(elapsed) if VIDEO_KINDS[f['kind']] in MEDIA] if 'selector' in PARTS else []
    return {'downloads': rows, 'finding': found, 'warnings': ['The media selector is offline.'] if MODE == 'warning' else [],
            'freeSpace': 663_040_000_000, 'downloadSpeed': sum(d['downloadSpeed'] for d in going),
            'uploadSpeed': sum(d['uploadSpeed'] for d in going), **({'joining': joining} if joining else {})}


def download_info(state, download):
    """A made-up page for a download: its film and a few small files beside it, peers in proportion to its seeds, and
    Radarr's record. One waiting for peers has only part of the file among them, last seen whole two days ago."""
    row = next(r for r in downloads(state)['downloads'] if r['hash'] == download['hash'])
    progress, size, now = row['progress'], row['size'] or 1, int(time.time())
    base = download['name'].removesuffix('.mkv').removesuffix('.mp4')
    skipped = set(state.get('skipped', {}).get(download['hash'], []))
    extras = [('Sample/' + base[:40] + '.sample.mkv', 0.004), ('Subs/English.srt', 0.00003), ('Subs/French.srt', 0.00003),
              (base[:60] + '.nfo', 0.000001)] if download['kind'] == 'movie' else []
    files = [{'index': 0, 'name': f'{base}/{base}.mkv', 'size': int(size * 0.995), 'progress': progress}]
    files += [{'index': n, 'name': f'{base}/{name}', 'size': max(int(size * share), 2_000),
               'progress': 1.0 if progress >= 1 else min(1.0, progress * 1.6)} for n, (name, share) in enumerate(extras, 1)]
    for file in files:
        file['wanted'] = file['index'] not in skipped
        if not file['wanted'] and file['progress'] < 1:
            file['progress'] = 0.0
    waiting = row['detail'] == 'Waiting for peers'
    seeds, peers = row['seeds'], row['peers']
    return {'files': files, 'downloaded': int(size * progress * 1.01), 'uploaded': int(size * progress * 0.06),
            'elapsed': max(60, now - download['added']), 'averageSpeed': int(row['downloadSpeed'] * 0.82),
            'seedsInSwarm': seeds * 6 + 14 if seeds else 3, 'peersInSwarm': peers * 4 + 9, 'connections': seeds + peers,
            'availability': 0.83 if waiting else round(seeds * 0.9 + 1.4, 3) if seeds else 1.0,
            'lastSeenComplete': now - 2 * 86400 if waiting else now - 40, 'pieces': 7400, 'piecesHave': int(7400 * progress),
            'trackers': 6, 'trackersWorking': 2 if waiting else 5, 'isPrivate': False,
            'manager': 'Sonarr' if download['kind'] == 'tv' else 'Radarr' if download['kind'] == 'movie' else None,
            'indexer': 'General Tracker' if download['kind'] in ('movie', 'tv') else None,
            'quality': ('WEBDL-2160p' if 'WEB' in base.upper() else 'Bluray-2160p') if download['kind'] in ('movie', 'tv') else None,
            'formats': ['DV', 'HDR10', 'Atmos'] if 'DV' in base.upper() else ['HDR10'] if 'HDR' in base.upper() else [],
            'languages': ['English'] if download['kind'] in ('movie', 'tv') else [],
            'canFindAnother': download['kind'] in ('movie', 'tv') and download['group'] != 'finished',
            'selectorFindsAnother': True}


def refuse(message):
    raise SystemExit(print(json.dumps({'ok': False, 'message': message})))


def an_id(*parts):
    """An ID shaped like Jellyfin's, the same for the same title each time."""
    return hashlib.md5(':'.join(map(str, parts)).encode()).hexdigest()


def media(name):
    """A ten-minute test pattern with a tone, or a tone alone, as a file the player opens."""
    return made(name).as_uri()


def made(name):
    path = Path(tempfile.gettempdir()) / 'media-manager-fixture-media' / name
    if not path.exists():
        ffmpeg = shutil.which('ffmpeg') or '/opt/homebrew/bin/ffmpeg'
        if not Path(ffmpeg).exists():
            refuse('The stand-in needs ffmpeg to make its test media.')
        path.parent.mkdir(exist_ok=True)
        if name.startswith('still-'):     # A frame of the test pattern, "still-<seconds>.jpg", as Jellyfin makes a video's picture.
            part = path.with_suffix(f'.part-{os.getpid()}.jpg')
            subprocess.run([ffmpeg, '-y', '-loglevel', 'error', '-ss', name.removeprefix('still-').removesuffix('.jpg'),
                            '-i', made('picture.mp4'), '-frames:v', '1', part], check=True, timeout=120)
            part.rename(path)
            return path
        if name == 'sheet.jpg':
            # As Jellyfin makes trickplay pictures: one every ten seconds, 320 wide, ten by ten to a sheet.
            part = path.with_suffix(f'.part-{os.getpid()}.jpg')
            subprocess.run([ffmpeg, '-y', '-loglevel', 'error', '-i', made('picture.mp4'), '-vf', 'fps=1/10,scale=320:180,tile=10x10',
                            '-frames:v', '1', part], check=True, timeout=120)
            part.rename(path)
            return path
        video = name.endswith('.mp4')
        inputs = ['-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=30'] * video + ['-f', 'lavfi', '-i', 'sine=frequency=330']
        # "picture-hin.mp4": the test pattern with "Hindi audio" over it.
        language = name.removeprefix('picture-').removesuffix('.mp4') if name.startswith('picture-') else None
        if language:
            inputs += ['-i', label(f'{LANGUAGES[language]} audio'), '-filter_complex', '[0:v][2:v]overlay=(W-w)/2:48[v]',
                       '-map', '[v]', '-map', '1:a']
        codecs = ['-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p', '-b:v', '600k'] * video + ['-c:a', 'aac', '-b:a', '64k']
        # Its own part file: two stand-ins making it at once would write into one file and keep a broken video.
        part = path.with_suffix(f'.part-{os.getpid()}' + path.suffix)
        subprocess.run([ffmpeg, '-y', '-loglevel', 'error', *inputs, *codecs, '-t', '600', '-movflags', '+faststart', part],
                       check=True, timeout=120)
        part.rename(path)
    return path


LANGUAGES = {'eng': 'English', 'fre': 'French', 'hin': 'Hindi', 'por': 'Portuguese'}


def label(words):
    """These words as a picture, white on a dark box, for over the test pattern. Drawn by AppKit: Homebrew's ffmpeg
    has no text filter."""
    path = made_folder() / f"label-{words.replace(' ', '-')}.png"
    if not path.exists():
        part = path.with_suffix('.part.png')
        code = f"""import AppKit
let text = {json.dumps(words)} as NSString
let style: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 56), .foregroundColor: NSColor.white]
let size = text.size(withAttributes: style)
let (width, height) = (Int(size.width.rounded(.up)) + 48, Int(size.height.rounded(.up)) + 24)
let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
NSColor(white: 0, alpha: 0.7).setFill()
NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: height), xRadius: 14, yRadius: 14).fill()
text.draw(at: NSPoint(x: 24, y: 12), withAttributes: style)
NSGraphicsContext.current = nil
try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: {json.dumps(str(part))}))
"""
        subprocess.run(['/usr/bin/swift', '-'], input=code, text=True, check=True, timeout=300, capture_output=True)
        part.rename(path)
    return path


def made_folder():
    folder = Path(tempfile.gettempdir()) / 'media-manager-fixture-media'
    folder.mkdir(exist_ok=True)
    return folder


def hls(audio=None, texts=(('eng', False), ('fre', False))):
    """The test pattern cut for HLS (with the audio's language over it, for a title in tracks.json), with a list naming
    its WebVTT subtitles as Jellyfin's does once the phone's play chose one: each a cue every six seconds, timed to the
    video by its first timestamp. In a folder of hls/ of its own; its name."""
    name = '-'.join([audio or 'pattern'] + [language + '.forced' * forced for language, forced in texts])
    folder = made_folder() / 'hls' / name
    if (folder / 'master.m3u8').exists():
        return name
    folder.parent.mkdir(exist_ok=True)
    ffmpeg = shutil.which('ffmpeg') or '/opt/homebrew/bin/ffmpeg'
    part = folder.with_name(name + '.part')
    shutil.rmtree(part, ignore_errors=True)
    part.mkdir()
    subprocess.run([ffmpeg, '-y', '-loglevel', 'error', '-i', made(f'picture-{audio}.mp4' if audio else 'picture.mp4'), '-c', 'copy', '-f', 'hls', '-hls_time', '6',
                    '-hls_playlist_type', 'vod', '-hls_segment_filename', part / 'video%03d.ts', part / 'video.m3u8'],
                   check=True, timeout=120)
    probe = subprocess.run([str(Path(ffmpeg).with_name('ffprobe')), '-v', 'error', '-show_entries', 'format=start_time',
                            '-of', 'csv=p=0', part / 'video000.ts'], capture_output=True, text=True, check=True)
    start = round(float(probe.stdout) * 90000)
    clock = lambda seconds: f'{seconds // 3600:02d}:{seconds // 60 % 60:02d}:{seconds % 60:02d}.000'
    for language in dict(texts):
        lines = SAID.get(language, LINES)
        playlist = ['#EXTM3U', '#EXT-X-VERSION:3', '#EXT-X-TARGETDURATION:60', '#EXT-X-PLAYLIST-TYPE:VOD']
        for segment in range(10):
            cues = [f'{clock(at)} --> {clock(at + 5)}\n{lines[at // 6 % len(lines)]}\n' for at in range(segment * 60, segment * 60 + 60, 6)]
            (part / f'{language}{segment}.vtt').write_text(
                f'WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:{start},LOCAL:00:00:00.000\n\n' + '\n'.join(cues))
            playlist += ['#EXTINF:60.0,', f'{language}{segment}.vtt']
        (part / f'{language}.m3u8').write_text('\n'.join(playlist + ['#EXT-X-ENDLIST', '']))
    # Named as Jellyfin names them, the English one chosen, as the helper chooses it for a phone.
    chosen = next((language for language, forced in texts if language == 'eng' and not forced), texts[0][0])
    (part / 'master.m3u8').write_text('\n'.join([
        '#EXTM3U',
        *(f'#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="{LANGUAGES[language]}{" - Default" * (language == chosen)} - SUBRIP",'
          f'DEFAULT={"YES" if language == chosen else "NO"},FORCED=NO,AUTOSELECT=YES,URI="{language}.m3u8",LANGUAGE="{language}"'
          for language, forced in texts),
        '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1280x720,CODECS="avc1.42c01f,mp4a.40.2",SUBTITLES="subs"',
        'video.m3u8', '']))
    shutil.rmtree(folder, ignore_errors=True)
    part.rename(folder)
    return name


def viewing(state, id, default=None):
    return {'last': None, **(state.get('viewing', {}).get(id) or default or {'position': 0, 'played': False})}


def days_ago(state, days):
    """A time this long before the stand-in was started, the same at each call."""
    return round(state['started'] - days * 86400)


def home_videos(state):
    """As the helper's library `videos`: made-up videos of the person's own that Jellyfin plays and Radarr doesn't know,
    newest first, each with a picture Jellyfin made from it (videoPicture). The first is part way through."""
    rows = []
    for number, title, year, days, position in ((1, 'Beach Day', 2025, 3, 240.0), (2, 'Garden in Spring', 2024, 40, 0)):
        id = an_id('video', number)
        rows.append({'id': id, 'title': title, 'year': year, 'runtime': 600, 'added': days_ago(state, days),
                     'viewing': viewing(state, id, {'position': position, 'played': False}), 'picture': f'video:{id}'})
    return rows


def whats_missing(state):
    """As the helper's `missing`: what stops requests from finding or downloading anything."""
    rows = []
    if MODE == 'trouble' and 'selector' not in PARTS and not state.get('synced'):
        rows.append({'id': 'sync-radarr', 'fix': 'sync', 'name': 'Search Sites', 'state': 'Missing from Radarr',
                     'names': ['Movie Tracker'],
                     'words': 'Radarr doesn’t have Movie Tracker from Prowlarr, so it never searches there. Usually Radarr '
                              'turned it down because it couldn’t reach it.'})
    if 'vpn' not in PARTS:
        rows.append({'id': 'vpn', 'fix': 'vpn', 'name': 'Downloads', 'state': 'Off',
                     'words': 'Downloads are off: this server has no VPN. Choose your VPN’s WireGuard file to turn them on.'})
    elif MODE == 'trouble':
        rows.append({'id': 'forwarding', 'fix': 'vpn', 'name': 'Port Forwarding', 'state': 'Off',
                     'words': 'The VPN doesn’t forward a port, so fewer people can send you a download and it can be slow. '
                              'Choose a WireGuard file made with port forwarding (NAT-PMP) on.'})
    return rows


def check_site(state, address, indexer):
    """As the helper's: one of Prowlarr's sites, by its name (made up as <name>.example), or a typed address."""
    time.sleep(1.5)
    names = [site['name'] for site in state['services']['indexers'] or []]
    if indexer and indexer not in names:
        refuse(f'Prowlarr has no site named {indexer}.')
    host = (re.sub(r'^[a-z]+://', '', address.strip().lower()).split('/')[0].split(':')[0] if address.strip()
            else re.sub(r'[^a-z0-9]', '', indexer.lower()) + '.example' if indexer else '')
    if not re.fullmatch(r'(?:[a-z0-9-]+\.)+[a-z][a-z0-9-]+', host):
        refuse('That isn’t a site’s address. Type one like example.org.')
    site = indexer or next((name for name in names if re.sub(r'[^a-z0-9]', '', name.lower()) + '.example' == host), None)
    on, can = site in state.get('vpnSites', []), 'siteVPN' in PARTS
    steps = [{'name': 'Name lookup', 'ok': True, 'words': 'Found at 203.0.113.7.'}]
    if MODE == 'trouble':
        steps += [{'name': 'Secure connection', 'ok': False, 'words': 'Cut off as soon as the connection named the site.'},
                  {'name': 'Same address, another name', 'ok': True, 'words': 'Answers when the connection names another site.'}]
        if on:
            steps.append({'name': 'Prowlarr’s test, through the VPN', 'ok': True, 'words': 'Passed.'})
            return {'host': host, 'verdict': 'vpn', 'steps': steps,
                    'words': f'This network blocks {host}, so Prowlarr reaches it through the VPN, and its test passes.',
                    'vpn': {'can': can, 'on': True, 'offer': False, 'site': site}}
        if site:
            steps.append({'name': 'Prowlarr’s test', 'ok': False, 'words': 'Unable to connect to indexer, check your DNS '
                                                                         'settings and ensure IPv6 is working or disabled.'})
        offer = (' Or use the VPN for this site: Prowlarr then reaches it from the VPN’s network, and every other site stays '
                 'on this one.' if site else ' Or use the VPN for it: add it in Prowlarr with the tag prism-vpn, and Prowlarr '
                 'reaches it through the VPN.') if can else ''
        return {'host': host, 'verdict': 'name', 'steps': steps,
                'words': f'This network blocks {host} by name: the connection is cut off as soon as it names the site, while '
                         'the same address answers under another name. That’s the router or internet provider, not Prowlarr, '
                         'whatever Prowlarr’s error says. Choose another site.' + offer,
                'vpn': {'can': can, 'on': False, 'offer': can, 'site': site}}
    steps += [{'name': 'Secure connection', 'ok': True, 'words': 'The site’s own certificate.'},
              {'name': 'First page', 'ok': True, 'words': 'Answered: HTTP 200.'}]
    if site:
        steps.append({'name': 'Prowlarr’s test, through the VPN' if on else 'Prowlarr’s test', 'ok': True, 'words': 'Passed.'})
    return {'host': host, 'verdict': 'vpn' if on else 'ok', 'steps': steps,
            'words': (f'Prowlarr reaches {host} through the VPN, and its test passes. This network reaches it too, so it '
                      'could go back to the server’s own connection.' if on else
                      f'This server reaches {host}, and Prowlarr’s own test of {site} passes.' if site else
                      f'This server reaches {host}. If Prowlarr still can’t, its own log says why.'),
            'vpn': {'can': can, 'on': on, 'offer': False, 'site': site}}


def site_vpn(state, indexer, on):
    """As the helper's: one of Prowlarr's sites through the VPN, or back on the server's own connection."""
    time.sleep(3)
    names = [site['name'] for site in state['services']['indexers'] or []]
    if indexer and indexer not in names:
        refuse(f'Prowlarr has no site named {indexer}.')
    if not indexer:
        return {'on': False, 'words': 'Add the site in Prowlarr with the tag prism-vpn: Prowlarr then tests it, and searches '
                                      'it, through the VPN.'}
    sites = state.setdefault('vpnSites', [])
    if on and indexer not in sites:
        sites.append(indexer)
    if on:     # As Prowlarr's: a test that passes clears the site's failures.
        next(site for site in state['services']['indexers'] if site['name'] == indexer)['disabledUntil'] = None
    if not on and indexer in sites:
        sites.remove(indexer)
    return {'on': on, 'words': f'Prowlarr now reaches {indexer} through the VPN, and its test passes. Every other site '
                               'stays on this server’s own connection.' if on else
                               f'Prowlarr reaches {indexer} on this server’s own connection again.'}


def happened(state, requests):
    """As the helper's without a selector: what became of each request not in the library, as Radarr and Sonarr have it."""
    rows = []
    for request in requests:
        if request['status'] not in ('Looking or downloading', 'Requested', 'Partly in your library'):
            continue
        movie = request['type'] == 'movie'
        reason = ('Radarr has no download client, so it can’t download what it finds. Server Details says what’s missing.'
                  if movie and MODE == 'trouble' else
                  'Radarr searched 2 hours ago and found no copy it would take. It takes one if a site lists a new copy.' if movie
                  else 'Season 37 hasn’t aired yet. Sonarr takes each episode when a copy turns up after it airs.')
        brief = ('No download client' if movie and MODE == 'trouble' else 'No copy found yet' if movie else 'Not aired yet')
        rows.append({'id': f"request:{request['id']}", 'title': request['title'], 'reason': reason, 'brief': brief, 'why': '',
                     'picture': request.get('picture'), 'season': None if movie else 37, 'episodes': [], 'state': None,
                     'next': 0, 'upgrade': False, 'allowed': [], 'tmdbId': request.get('tmdbId'), 'tvdbId': request.get('tvdbId')})
    return rows


def is_left(state, key, last):
    """As the helper's: whether this was taken off Continue Watching (leaveWatching) and not played since."""
    return key in state.get('left', {}) and state['left'][key] >= (last or 0)


def choices(size):
    """What the helper offers to download of a 4K Dolby Vision file this large: the original, then smaller HDR10 copies."""
    return [{'height': 0, 'own': 2160, 'label': 'Original · 4K · Dolby Vision', 'size': size}] + [
        {'height': height, 'label': f'{height}p · HDR10', 'size': round(size * share)} for height, share in ((1440, 0.58), (1080, 0.4), (720, 0.24))
        if 'smallerCopies' in PARTS]


# Stand-in summaries of a short, a two-line and a long length, so a card's two lines can be checked.
OVERVIEWS = ['An old debt comes due.',
             'A visitor arrives at the gates with a message nobody wants to hear, and the council has to choose who answers.',
             'Plans made in secret start to unravel when a letter goes missing, and an ally of many years turns out to have '
             'been keeping a record of everything said in the room since the first day.']


def up_next(episodes):
    """As the helper's: the one played last while it is part way through, else the first after it not watched yet."""
    begun = [i for i, e in enumerate(episodes) if e['played'] or e['position'] > 0]
    if not begun:
        return next(iter(episodes), None)
    at = max(begun, key=lambda i: (episodes[i]['last'] or 0, i))
    after = episodes[at + 1:]
    return next((e for e in after if not e['played']), (after or episodes)[0]) if episodes[at]['played'] else episodes[at]


def episodes(state, tvdb):
    """Each owned episode of the show, the first two of its first season watched and the third started: a day ago in the
    library's first show, two in its second and so on."""
    shows = captured('library')['shows']
    show = next((s for s in shows if s['tvdbId'] == tvdb), None)
    rows = []
    for season in (show or {}).get('seasons', []):
        for number in range(1, season['owned'] + 1):
            id = an_id(tvdb, season['number'], number)
            first = season is next(s for s in show['seasons'] if s['number'] and s['owned'])
            start = {'position': 250.0 if first and number == 3 else 0, 'played': first and number < 3,
                     'last': days_ago(state, shows.index(show) + 1) if first and number <= 3 else None}
            rows.append({'id': id, 'season': season['number'], 'number': number, 'runtime': 600, 'size': 412_000_000,
                         'choices': choices(412_000_000), 'title': 'Pilot' if number == 1 else f'Episode {number}',
                         'overview': OVERVIEWS[(number - 1) % len(OVERVIEWS)], **viewing(state, id, start)})
    for row in rows:     # The show's backdrop stands in for each episode's still.
        row['still'] = (show or {}).get('backdrop')
    rows.sort(key=lambda e: (e['season'] == 0, e['season'], e['number']))
    up = up_next([e for e in rows if e['season']])
    played = max((e['last'] for e in rows if e['last']), default=None)
    return {'episodes': rows, 'next': up and up['id'], 'show': str(tvdb) if show else None, 'last': played,
            'left': is_left(state, f'show:{tvdb}', played)}


# Made-up people for an episode's own page.
DIRECTORS = ['Maren Holt', 'Tobias Rench', 'Ines Calloway']
WRITERS = ['Priya Odum', 'Jonah Feld', 'Clara Wexley', 'Sam Ortiz']
GUESTS = [('Della Marsh', 'Inspector Hale'), ('Owen Pike', 'The Courier'), ('Rosa Lind', 'Mrs. Abbott'), ('Theo Grant', 'Young Officer'),
          ('Nell Ward', 'Herself'), ('Arlo Benn', 'Desk Sergeant')]
# What happens in an episode, at the length an episode's page shows whole.
STORY = ('Plans made in secret start to unravel when a letter goes missing, and an ally of many years turns out to have been '
         'keeping a record of everything said in the room since the first day. With the council due to sit at dawn, the two '
         'who wrote the letter have one night to find it, and to decide which of their friends they can still trust with the truth. '
         'Meanwhile a visitor from the coast brings news that changes what everyone thought they knew about the fire.')


def episode_about(state, id):
    """An episode's own page, as the helper's `episode`: in a show's first season with a file, with all Jellyfin and
    Sonarr can say; in a later one, as a show Jellyfin knows little of (no score, nobody named). The West Wing's first four
    came as lesser copies, as its season's note says."""
    show, row = next(((s, e) for s in captured('library')['shows'] for e in episodes(state, s['tvdbId'])['episodes'] if e['id'] == id),
                     (None, None))
    if not row:
        refuse('That is no longer in Jellyfin.')
    n, first = row['number'], row['season'] == next(s['number'] for s in show['seasons'] if s['number'] and s['owned'])
    season = next(s for s in show['seasons'] if s['number'] == row['season'])
    lesser = bool(season.get('note')) and n <= 4
    return {
        'id': id, 'season': row['season'], 'number': n, 'title': row['title'], 'overview': STORY if first else row['overview'],
        'aired': days_ago(state, 900 - 7 * n) // 86400 * 86400, 'certification': 'TV-MA' if first else '',
        'ratings': {'imdb': {'score': round(7.6 + 0.2 * (n % 5), 1), 'votes': 4200 - 150 * n, 'url': 'https://www.imdb.com/title/tt0000001/',
                             'reviews': 'https://www.imdb.com/title/tt0000001/reviews/'} if first else None,
                    'rottenTomatoes': None, 'letterboxd': None},
        'directors': [DIRECTORS[n % len(DIRECTORS)]] if first else [], 'writers': WRITERS[n % 3:n % 3 + 2] if first else [],
        'guests': [{'name': name, 'character': part} for name, part in GUESTS[n % 2:]] if first else [],
        'file': {'size': row['size'], 'quality': 'HDTV-720p' if lesser else 'WEBDL-2160p', 'label': '720p' if lesser else '4K',
                 'video': {'resolution': '1280×720', 'range': '', 'codec': 'H.264'} if lesser else
                 {'resolution': '3840×2160', 'range': 'Dolby Vision', 'codec': 'HEVC'},
                 'audio': {'codec': 'Dolby Digital Plus Atmos', 'channels': '5.1', 'languages': ['eng']},
                 'subtitles': ['eng', 'spa', 'fre'], 'added': days_ago(state, 30 - n),
                 **({'note': 'Only a 720p copy was available; still looking for a better one'} if lesser else {})},
    }


def tracks(what, id, show=None):
    """A title's own audio and subtitles from tracks.json, for a movie by its TMDB number or an episode by its show."""
    return captured('tracks').get(f'movie:{id}' if what == 'movie' else f'show:{show}')


def play(state, what, id, fromStart, audio=-1):
    """`audio` names the audio picked, or is -1 for the helper's pick."""
    if MODE == 'trouble':
        refuse('Jellyfin hasn’t added this movie yet. It does within a few minutes of a download finishing.')
    chapters = [{'title': 'Opening', 'start': 0}, {'title': 'The Middle', 'start': 200}, {'title': 'The End', 'start': 400}]
    reply = {'what': what, 'session': secrets.token_hex(16), 'bitrate': None, 'sourceBitrate': None, 'duration': 600,
             'chapters': chapters, 'mime': None, 'picture': None, 'next': None, 'segments': [],
             'subtitles': [{'title': 'English', 'index': 2, 'burnIn': False, 'language': 'eng'},
                           {'title': 'French', 'index': 3, 'burnIn': False, 'language': 'fre'},
                           {'title': 'English - PGSSUB', 'index': 4, 'burnIn': True, 'language': 'eng'}],
             'audio': [{'title': 'English - AAC - Stereo - Default', 'index': 1, 'language': 'eng'},
                       {'title': 'Japanese - AAC - Stereo', 'index': 5, 'language': 'jpn'}],
             'audioIndex': 1, 'show': None,
             'thumbnails': {'width': 320, 'height': 180, 'columns': 10, 'rows': 10, 'count': 60, 'interval': 10}}
    if what == 'movie':
        movie = next(m for m in captured('library')['movies'] if m['tmdbId'] == id)
        reply.update(id=an_id(id), title=movie['title'], subtitle=str(movie['year']), url=media('picture.mp4'))
        start = viewing(state, reply['id'], movie.get('viewing'))
    elif what == 'episode':
        show, row = next((s, e) for s in captured('library')['shows'] for e in episodes(state, s['tvdbId'])['episodes']
                         if e['id'] == id)
        reply.update(id=id, title=row['title'], subtitle=f"{show['title']} · S{row['season']} E{row['number']}",
                     url=media('picture.mp4'), show=str(show['tvdbId']))
        start = row
        rows = [e for e in episodes(state, show['tvdbId'])['episodes'] if e['season']]
        after = next((rows[i + 1] for i, e in enumerate(rows[:-1]) if e['id'] == id), None)
        reply['next'] = after and {'id': after['id'], 'title': after['title'], 'subtitle': f"S{after['season']} E{after['number']}"}
        # As Intro Skipper marks an episode: its intro, and its credits over the last 40 seconds.
        reply['segments'] = [{'kind': 'intro', 'start': 10, 'end': 40}, {'kind': 'credits', 'start': 560, 'end': 600}]
    elif what == 'video':     # A home video: no chapters, as Jellyfin has none for one.
        video = next(v for v in home_videos(state) if v['id'] == id)
        reply.update(id=id, title=video['title'], subtitle=str(video['year']), url=media('picture.mp4'), chapters=[])
        start = video['viewing']
    else:
        book = next(b for b in captured('bookLibrary')['books'] if (b.get('audiobook') or {}).get('item') == id)
        reply.update(id=id, title=book['title'], subtitle=', '.join(book['authors']), url=media('tone.m4a'),
                     mime='audio/mp4', subtitles=[], picture=book['picture'], audio=[], audioIndex=None, thumbnails=None)
        if HLS and a_tv():     # Over HTTP, as Audiobookshelf sends a book in one file, for a TV's player.
            served = made_folder() / 'hls' / 'book' / 'tone.m4a'
            if not served.exists():
                served.parent.mkdir(parents=True, exist_ok=True)
                part = served.with_suffix(f'.part-{os.getpid()}.m4a')
                shutil.copyfile(made('tone.m4a'), part)
                part.rename(served)
            reply['url'] = f'http://127.0.0.1:{HLS}/book/tone.m4a'
        start = viewing(state, id, {'position': 95.0, 'played': False})
    reply['audioIndex'] = None if what == 'book' else audio if audio >= 0 else 1
    own = what != 'book' and tracks(what, id, reply['show'])
    if own:
        streams = own['streams']
        reply.update(original=own['original'][0], audioIndex=audio if audio >= 0 else own['audio'],
                     audio=[{'title': s['DisplayTitle'], 'index': s['Index'], 'language': s['Language']} for s in streams if s['Type'] == 'Audio'],
                     subtitles=[{'title': s['DisplayTitle'], 'index': s['Index'], 'burnIn': not s['IsTextSubtitleStream'],
                                 'language': s['Language'], 'forced': s['IsForced']} for s in streams if s['Type'] == 'Subtitle'])
        playing = next(a['language'] for a in reply['audio'] if a['index'] == reply['audioIndex'])
        reply['url'] = media(f'picture-{playing}.mp4')
    if HLS and what != 'book':
        texts = tuple((s['language'], s.get('forced', False)) for s in reply['subtitles'] if not s['burnIn'])
        name = hls(playing, texts) if own else hls()
        reply['master'] = f'http://127.0.0.1:{HLS}/{name}/master.m3u8'
    # Within the ten minutes of test media, wherever the captured title stopped.
    reply.update(source='' if what == 'book' else reply['id'], position=0 if fromStart else start['position'] % 600)
    return reply


# Two chapters of a made-up book, a sentence every 12.5 seconds of the ten-minute tone.
LINES = ['The wind came over the ridge an hour before dawn.', 'It carried sand, and the smell of rain that would not fall.',
         'In the town below, the lamps went out one by one.', 'Nobody looked up when the bell in the square rang twice.',
         'A cart rolled past the well with its load covered.', 'The driver kept his eyes on the road and said nothing.',
         'By the time the sun cleared the hills, the market was full.', 'Traders called out prices for salt, cloth and copper wire.',
         'A girl with a notebook wrote down every number she heard.', 'Her brother carried the water and complained about it.',
         'At noon the square emptied, as it always did.', 'Only the old clockmaker stayed at his table under the awning.']
# The phone's subtitles in each language, a line every six seconds.
SAID = {'eng': LINES,
        'fre': ['Le vent passa la crête une heure avant l’aube.', 'Il portait du sable et l’odeur d’une pluie qui ne tombait pas.',
                'En bas, les lampes s’éteignirent une à une.', 'Personne ne leva les yeux quand la cloche sonna deux fois.'],
        'por': ['O vento passou pela serra uma hora antes do amanhecer.', 'Trazia areia e o cheiro de uma chuva que não caía.'],
        'hin': ['भोर से एक घंटा पहले हवा पहाड़ी पर से गुज़री।', 'नीचे शहर में दीये एक-एक करके बुझ गए।']}


def a_book(marked=True):
    """Its files and timings; unmarked, its sentences carry no IDs, as an ebook's own text before matching."""
    files, times = {'OEBPS/style.css': 'body { font-family: Georgia, serif; } h1 { text-align: center; margin: 2em 0; }'}, {}
    for chapter in (1, 2):
        doc, rows, paragraphs = f'OEBPS/chapter{chapter}.xhtml', [], []
        for paragraph in range(4):
            spans = []
            for line in range(6):
                n = paragraph * 6 + line
                start = (chapter - 1) * 300 + n * 12.5
                rows.append([f'c{chapter}-s{n}', start, start + 12])
                spans.append(f'<span id="c{chapter}-s{n}">{LINES[n % len(LINES)]}</span>' if marked else LINES[n % len(LINES)])
            paragraphs.append('<p>' + ' '.join(spans) + '</p>')
        files[doc] = (f'<?xml version="1.0" encoding="utf-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Chapter {chapter}</title>'
                      f'<link rel="stylesheet" href="style.css"/></head><body><h1>Chapter {chapter}</h1>{"".join(paragraphs)}</body></html>')
        times[doc] = rows
    return files, times


# What a book's page shows beyond the list, made up for each book in bookLibrary.json: a description, genres, the
# publisher, and the audiobook's chapters spread over its length.
ABOUT = {
    'A Study in Scarlet': ('A doctor back from the war needs cheap rooms and takes them with a stranger who knows far '
                           'too much about everyone he meets. Within weeks the two are standing in an empty house in '
                           'south London, looking at a dead man and a single word written on the wall.\n\n'
                           'A stand-in description, written for the tests.', ['Mystery', 'Classics'], 'Stand-in Audio',
                           '1887'),
    'Walden': ('Two years in a cabin the author built himself beside a pond in Massachusetts: what he ate and what it '
               'cost, the animals and the seasons, and an argument for living deliberately on far less than his '
               'neighbours thought they needed.\n\nA stand-in description, written for the tests.',
               ['Nonfiction', 'Philosophy', 'Nature'], 'Stand-in Audio', '1854-08-09'),
}


# Hardcover's book for each book in bookLibrary.json: id, slug, rating, ratings, reviews, Goodreads id and series (name,
# place, books in it), all made up. The long-titled book has no match, and Othello no reviews.
HARDCOVER = {
    'A Study in Scarlet': (900201, 'a-study-in-scarlet', 4.1, 3120, 498, 1000049, ('Sherlock Holmes', 1, 4)),
    'The Sign of Four': (900202, 'the-sign-of-four', 3.9, 1840, 200, 1000050, ('Sherlock Holmes', 2, 4)),
    'The Hound of the Baskervilles': (900203, 'the-hound-of-the-baskervilles', 4.1, 2410, 141, None,
                                      ('Sherlock Holmes', 3, 4)),
    'The War of the Worlds': (900205, 'the-war-of-the-worlds', 3.9, 5260, 1171, 1000051, None),
    'Walden': (900206, 'walden', 3.8, 141, 14, 1000052, None),
    'Macbeth': (900107, 'macbeth', 3.9, 1204, 96, None, None),
    'Othello': (900108, 'othello', 3.8, 640, 0, None, None),
}
# Goodreads' score, ratings and reviews for the books whose page the server has read, by Goodreads id, made up. The War
# of the Worlds' isn't read yet, so its row stays a link.
GOODREADS = {1000049: (4.15, 403120, 18210), 1000052: (3.79, 95860, 10657), 1000050: (3.93, 212480, 9035),
             57127342: (4.47, 212560, 21904)}
# Every matched book's reviews, made up for the tests: a long one (for More), a spoiler and one without stars.
REVIEWS = [
    {'user': 'quietshelf', 'rating': 5.0, 'likes': 214, 'date': '2025-11-02', 'spoiler': False,
     'text': 'I put off reading this for years and regret every one of them. The opening chapters take their time, but '
             'by the middle I was reading on the train, in the queue at the shop and long past midnight.\n\nWhat stays '
             'with me is how much it trusts the reader: nothing is explained twice, and the small details from the '
             'first pages all come back. The last third is as good as anything I have read this year, and the ending '
             'earns every page before it. I have already pressed it on two friends and bought a third copy to lend.\n\n'
             'A stand-in review, written for the tests.'},
    {'user': 'marginalia_jo', 'rating': 4.0, 'likes': 131, 'date': '2025-08-19', 'spoiler': True,
     'text': 'The twist in the last act changes how every earlier chapter reads. A stand-in review, written for the tests.'},
    {'user': 'tidewater', 'rating': 3.5, 'likes': 77, 'date': '2026-01-14', 'spoiler': False,
     'text': 'Clever and well paced, though the middle drags a little. A stand-in review, written for the tests.'},
    {'user': 'b_ennis', 'rating': None, 'likes': 12, 'date': '2026-03-30', 'spoiler': False,
     'text': 'Read it for my book club. We argued about it for two hours. A stand-in review, written for the tests.'},
]


# The Goodreads books whose reviews the server keeps: A Study in Scarlet's and Discover's book 446681.
KEPT = {1000049, 57127342}
# Their kept reviews, made up for the tests (no one's real words or name): a long one (for More), a spoiler, one
# without stars, and how many liked each.
GOODREADS_REVIEWS = [
    {'user': 'Imaginary Ines', 'rating': 4.0, 'likes': 1893, 'date': '2024-06-11', 'spoiler': False,
     'text': 'The first hundred pages are a lot: a crowd of names, a world with its own rules and very little '
             'explained. Stay with it. Somewhere around the end of the first part it all clicks, and from then on I '
             'could not put it down.\n\nWhat surprised me most is how little it tells you what to think. Everyone has '
             'their reasons, and the hero is never quite as heroic as the story around him wants him to be. I finished '
             'it in a week and started the next one the same night.\n\nA stand-in review, written for the tests.'},
    {'user': 'Placeholder Pat', 'rating': 5.0, 'likes': 1210, 'date': '2023-02-27', 'spoiler': True,
     'text': 'The ending recasts the whole book as a warning rather than a triumph. A stand-in review, written for the tests.'},
    {'user': 'Fictional Farid', 'rating': 3.0, 'likes': 654, 'date': '2025-09-03', 'spoiler': False,
     'text': 'Admired it more than I enjoyed it, but I keep thinking about it. A stand-in review, written for the tests.'},
    {'user': 'Sample Sol', 'rating': None, 'likes': 311, 'date': '2025-12-20', 'spoiler': False,
     'text': 'Second time through, and I caught twice as much. A stand-in review, written for the tests.'},
    {'user': 'Testing Tamsin', 'rating': 4.5, 'likes': 98, 'date': '', 'spoiler': False,
     'text': 'The audiobook is a fine way in if the print puts you off. A stand-in review, written for the tests.'},
]


def goodreads(url):
    """As the helper's `ratings.goodreads`: Goodreads' page, its score once read, and its id with how many reviews are
    kept, for a book in KEPT."""
    id = int(url.rsplit('/', 1)[1]) if '/book/show/' in url else None
    found = GOODREADS.get(id)
    return {'url': url, **({'score': round(found[0], 1), 'votes': found[1], 'reviews': found[2]} if found else {}),
            **({'id': str(id), 'kept': len(GOODREADS_REVIEWS)} if id in KEPT else {})}


def goodreads_reviews(id):
    """As the helper's goodreadsReviews: what is kept of the book's Goodreads reviews, nothing for one with none. It
    reads nothing, so Hardcover not answering (=trouble) doesn't stop it."""
    return {'reviews': GOODREADS_REVIEWS if id.isdigit() and int(id) in KEPT else [],
            'url': f'https://www.goodreads.com/book/show/{id}'}


def book_ratings(book, isbn):
    """As the helper's `ratings` in bookAbout: Hardcover's with the part, Goodreads' once read, and the Goodreads and
    StoryGraph links."""
    found = HARDCOVER.get(book['title']) if 'hardcover' in PARTS else None
    wanted = urllib.parse.quote(isbn or ' '.join([book['title'], *book['authors'][:1]]))
    hardcover = found and {'id': found[0], 'score': found[2], 'votes': found[3], 'reviews': found[4],
                           'url': f'https://hardcover.app/books/{found[1]}',
                           'series': found[6] and dict(zip(('name', 'position', 'count'), found[6]))}
    return {'hardcover': hardcover,
            'goodreads': goodreads(f'https://www.goodreads.com/book/show/{found[5]}' if found and found[5]
                                   else f'https://www.goodreads.com/search?q={wanted}'),
            'storygraph': {'url': f'https://app.thestorygraph.com/browse?search_term={wanted}'}}


def book_reviews(id):
    """As the helper's bookReviews: =trouble finds Hardcover not answering."""
    if MODE == 'trouble':
        refuse('Hardcover isn’t answering. Try again in a few minutes.')
    found = next((f for f in HARDCOVER.values() if f[0] == id), None)
    return {'reviews': REVIEWS if found and found[4] else [], 'url': f'https://hardcover.app/books/{found[1]}' if found else None}


def book_about(state, id):
    book = next((b for b in captured('bookLibrary')['books'] if b['id'] == id), None)
    if not book:
        refuse('That book is no longer in Audiobookshelf.')
    text, genres, publisher, published = ABOUT.get(book['title'], ('', [], '', book['year']))
    audio, ebook = book.get('audiobook'), book.get('ebook')
    chapters = []
    if audio:
        names = ['Opening Credits', 'Introduction'] + [f'Chapter {n}' for n in range(1, 15)] + ['End Credits']
        step = audio['duration'] / len(names)
        chapters = [{'title': name, 'start': round(i * step, 1), 'end': round((i + 1) * step, 1)} for i, name in enumerate(names)]
    readable = bool(audio and ebook)
    state_ = ('failed' if MODE == 'trouble' else 'ready' if matched(state, ebook['item']) else 'aligning') if readable and 'readAlong' in PARTS else 'unavailable'
    isbn = '9780000000002' if ebook else ''
    return {'description': text, 'genres': genres, 'publisher': publisher, 'published': published, 'language': 'en-US',
            'isbn': isbn, 'asin': 'B000000000' if audio else '', 'chapters': chapters,
            'audioFiles': 1 if audio else 0, 'ebookFormat': 'epub' if ebook else '', 'readAlong': state_,
            'ratings': book_ratings(book, isbn)}


def book_tasks(state):
    """Shelfmark's book downloads: one going, one waiting and one failed; trouble has only a failed and a cancelled one.
    Macbeth finished long ago and is in the library, so it is not on the Downloading shelf. Each Get waits after them."""
    tasks = {'busy': [('Romeo and Juliet', 'audiobook', 'downloading', 0.42, 'openlibrary:8257991'),
                      ('King Lear', 'ebook', 'queued', 0, 'openlibrary:7420452'),
                      ('Twelfth Night, or What You Will', 'ebook', 'error', 0, 'openlibrary:9119932')],
             'trouble': [('Twelfth Night, or What You Will', 'ebook', 'error', 0, 'openlibrary:9119932'),
                         ('Cymbeline', 'audiobook', 'cancelled', 0, 'openlibrary:8997203')]}.get(MODE, [])
    names = {'queued': 'Queued', 'downloading': 'Downloading', 'complete': 'In your library', 'error': 'Failed',
             'cancelled': 'Cancelled'}
    made = []
    done = [] if MODE in ('new', 'first') else [('Macbeth', 'ebook', 'complete', 1, 'openlibrary:872432')]     # Nothing got yet.
    for title, kind, group, progress, picture in tasks + done:
        id = hashlib.sha256(title.encode()).hexdigest()
        if id in state.get('booksRemoved', []):
            continue
        group = 'queued' if id in state.get('booksRetried', []) else group
        made.append({'id': id, 'title': title, 'author': 'William Shakespeare', 'status': names[group], 'picture': picture,
                     'state': group, 'format': kind, 'progress': progress, 'added': time.time() - 600 * (len(made) + 1),
                     'reason': 'No seeders answered for two hours.' if group == 'error' else ''})
    return [{'id': get['id'], 'title': get['title'], 'author': get['author'], 'status': 'Queued', 'picture': get['picture'],
             'state': 'queued', 'format': get['format'], 'progress': 0, 'added': get['added'], 'reason': ''}
            for get in state.get('gets', [])] + made


# Discover inside Books, from Hardcover's answers of Dec 8 put through the helper's own code (the lists by its weekly
# read), with descriptions written for the tests: bookDiscover.json. As the helper's, the marks are worked out at each call.
def discovered():
    return captured('bookDiscover')


def plain(words):
    return ' '.join(''.join(c for c in words.lower() if c.isalnum() or c.isspace()).split())


def marked(cards, state):
    """As the helper's: the library book that is this one (its Hardcover match, else the same title and an author in
    common), and the formats on their way. Audiobookshelf or Shelfmark not answering leaves its marks out."""
    library = [] if MODE in ('down', 'empty', 'new', 'first') or 'books' not in PARTS else [
        b for b in captured('bookLibrary')['books'] if b['id'] not in state.get('deleted', [])]
    tasks = book_tasks(state) if 'bookDownloads' in PARTS else []
    same = lambda title, authors, other, others: (plain(title.split(':')[0]) == plain(other.split(':')[0])
                                                  and {plain(a) for a in authors} & {plain(a) for a in others})
    for card in cards:
        card['library'] = next((b['id'] for b in library if (HARDCOVER.get(b['title']) or (None,))[0] == card['hardcover']
                                or same(card['title'], card['authors'], b['title'], b['authors'])), None)
        card['requested'] = sorted({t['format'] for t in tasks if t['state'] not in ('error', 'cancelled')
                                    and same(card['title'], card['authors'], t['title'], t['author'].split(', '))})
    return cards


def book_browse(state):
    time.sleep(0.5)
    reply = {'requests': sorted(book_tasks(state), key=lambda t: -t['added']) if 'bookDownloads' in PARTS else [],
             'featured': [], 'trending': [], 'next': [], 'lists': [], 'genres': []}
    if 'hardcover' not in PARTS:
        return reply
    found = discovered()
    if MODE == 'trouble':     # Hardcover not answering: its rows are left out, the lists kept.
        return {**reply, 'lists': found['lists'], 'genres': list(found['genres'])}
    return {**reply, 'featured': marked(found['featured'], state), 'trending': marked(found['trending'], state),
            'next': [] if MODE in ('new', 'first') else marked(found['next'], state),     # No series begun.
            'lists': found['lists'], 'genres': list(found['genres'])}


CARD = ('hardcover', 'title', 'subtitle', 'authors', 'year', 'score', 'votes', 'picture', 'series', 'position', 'count')


def hardcover_book(id):
    if MODE == 'trouble':
        refuse('Hardcover isn’t answering. Try again in a few minutes.')
    return discovered()['books'].get(str(id)) or refuse('Hardcover doesn’t have that book any more.')


def book_details(state, id):
    found = discovered()
    book = dict(hardcover_book(id))
    if book.get('ratings'):
        book['ratings'] = {**book['ratings'], 'goodreads': goodreads(book['ratings']['goodreads']['url'])}
    others = [{k: found['books'][str(i)][k] for k in CARD} for i in found['series'].get(str(book.pop('seriesId', None)), [])]
    return {**marked([book], state)[0], 'seriesBooks': marked(others, state) if book['series'] else []}


def shelfmark_book(state, id):
    """Shelfmark's book for a Hardcover one, as bookFind and bookGet give it."""
    if 'hardcover' not in PARTS:
        refuse(f'{NAME} doesn’t have {PART_NAMES["hardcover"]}.')
    book = hardcover_book(id)
    return {'provider': 'openlibrary', 'id': f'OL{id}W', 'title': book['title'], 'authors': book['authors'],
            'year': str(book['year'] or ''), 'picture': book['picture']}


def book_get(state, id, format):
    """As the helper's: the best copy sent, refused when one is already on its way. The Stranger has no English
    audiobook."""
    found = shelfmark_book(state, id)
    book = hardcover_book(id)
    if format == 'audiobook' and book['title'] == 'The Stranger':
        refuse('No English copy of this book was found. Choose a Copy to see them all.')
    if format in marked([dict(book)], state)[0]['requested']:
        refuse(f'That {format} is already on its way. Nothing else was downloaded.')
    state.setdefault('gets', []).insert(0, {'id': f'get-{id}-{format}', 'hardcover': id, 'format': format, 'title': book['title'],
                                            'author': ', '.join(book['authors']), 'picture': book['picture'], 'added': time.time()})
    return found


def matched(state, id):
    return not id.endswith('05') or time.time() - state.get('matching', time.time()) > 20


def allowed(*checks):
    if not all(checks):
        refuse('The request has a value that is not allowed. Nothing was changed.')


def an_ebook(id):
    """A library ebook's id, as the helper's KOReader actions take it, or refused as `ebook` refuses one."""
    if not isinstance(id, str) or not any((b.get('ebook') or {}).get('item') == id for b in captured('bookLibrary')['books']):
        refuse('This ebook can’t be opened.')


# The KOReader sync server's places, for the library's first three ebooks: how far, from which device (the asking one's
# own is mine), and how long ago.
SYNC_PLACES = [(0.35, 'Kindle', False, 7200), (0.4, 'SoundLeaf', False, 26 * 3600), (0.13, '', True, 4 * 86400)]


def synced_books(state):
    """The library's ebooks with a place on the KOReader sync server, each with its place."""
    library = [] if MODE in ('down', 'empty', 'new', 'first') or 'books' not in PARTS else [
        b for b in captured('bookLibrary')['books'] if b.get('ebook') and b['id'] not in state.get('deleted', [])]
    return list(zip(library, SYNC_PLACES))


def book_sync_state(state):
    """As the helper's bookSyncState: the login, whether the server answered when last read, and the library's ebooks
    with a place there, newest first. =trouble's server isn't answering, its places kept from before."""
    now = time.time()
    return {'user': 'reader', 'host': 'sync.example.com', 'state': 'unreachable' if MODE == 'trouble' else 'ok',
            'checked': round(now - 120),
            'books': [{'id': b['ebook']['item'], 'title': b['title'], 'percentage': percentage, 'device': device, 'mine': mine,
                       'at': round(now - ago)} for b, (percentage, device, mine, ago) in synced_books(state)]}


def sync_paragraph():
    """Where the made-up ebook's chapter 2's third paragraph starts in the chapter's text, as the helper counts it (the
    body's text: the heading's, then each paragraph's, nothing between them)."""
    import xml.etree.ElementTree as ET
    body = ET.fromstring(a_book()[0]['OEBPS/chapter2.xhtml'].encode()).find('{*}body')
    paragraphs = body.findall('{*}p')
    return len(''.join(body.find('{*}h1').itertext())) + sum(len(''.join(p.itertext())) for p in paragraphs[:2])


def book_sync_place(state, id):
    """As the helper's bookSyncPlace: the ebook's place, at the start of chapter 2's third paragraph, and once the book
    is matched, its audiobook as far through as that. =trouble's server isn't answering."""
    if MODE == 'trouble':
        return {'place': None, 'listenAt': None, 'state': 'unreachable'}
    found = next(((b, place) for b, place in synced_books(state) if b['ebook']['item'] == id), None)
    if not found:
        return {'place': None, 'listenAt': None, 'state': 'ok'}
    book, (percentage, device, mine, ago) = found
    audio = book.get('audiobook')
    return {'place': {'index': 1, 'offset': sync_paragraph(), 'percentage': percentage, 'device': device, 'mine': mine,
                      'at': round(time.time() - ago), 'chapter': 'Chapter 2'},
            'listenAt': round(percentage * audio['duration'], 1) if audio and matched(state, id) else None, 'state': 'ok'}


def copies(state, fields):
    """A title's copies for Choose a Copy, made up from its name, turned down as Radarr and the selector turn copies down."""
    looking = captured('requests')['looking']
    name = next((j['title'] for j in looking if j.get('tmdbId') == fields['id']), 'Made-Up Title')
    esub = 'Tagged ESub, which Radarr reads as burned in'
    made = [(f'{name} 1931 1080p BluRay x265 HEVC 10bit DD 5.1 ESub ~ TombDoc', 'Bluray-1080p', 1080, 3.6, 27, 'TombDoc', '1337x', [('subtitles', esub)]),
            (f'{name} 1931 2160p WEB-DL DV HDR x265 [Musafirboy]', 'WEBDL-2160p', 2160, 6.2, 7, 'Musafirboy', 'Knaben',
             [('size', '6.2 GB is smaller than minimum allowed 9.7 GB'), ('subtitles', esub)]),
            (f'{name}.1931.1080p.WEB-DL.AAC2.0.H.264-DeepCooL', 'WEBDL-1080p', 1080, 9.4, 3, 'DeepCooL', '1337x',
             [('seeders', '3 seeders, under the 5 Radarr wants')]),
            (f'{name} (1931) 1080p BRRip x264 -YTS', 'Bluray-1080p', 1080, 2.8, 12, 'YTS', 'YTS', [('groups', 'From YTS, a group the selector skips')]),
            (f'{name} 1931 720p BluRay x264 AAC ESub-HDSector', 'Bluray-720p', 720, 1.7, 14, 'HDSector', '1337x',
             [('subtitles', esub), ('quality', 'Bluray-720p isn’t in the quality profile')]),
            (f'{name} 1931 AI Upscaled 2160p WEB-DL', 'WEBDL-2160p', 2160, 14.2, 40, 'Nobody', 'Knaben',
             [('other', 'Looks upscaled, which the selector never takes')]),
            (f'{name} 1931 DVD R NTSC', 'DVD', 480, 4.1, 0, '', 'Knaben',
             [('other', 'DVD isn’t in the quality profile'), ('other', 'No one is sharing it')])]
    listed = [{'id': hashlib.sha256(m[0].encode()).hexdigest(), 'title': m[0], 'quality': m[1], 'resolution': m[2],
               'size': int(m[3] * 1024**3), 'seeders': m[4], 'leechers': 2, 'group': m[5], 'indexer': m[6], 'languages': ['English'],
               'age': 400, 'episodes': '' if fields['type'] == 'movie' else 'Season pack', 'order': n,
               'blocks': [{'rule': r, 'words': w} for r, w in m[7]]} for n, m in enumerate(made)]
    rules = [{'id': 'subtitles', 'name': 'Subtitle Tags', 'copies': 3, 'detail': '3 copies tagged ESub, which Radarr reads as burned in. '
              'In Indian releases ESub means English subtitles you can turn off.'},
             {'id': 'seeders', 'name': 'Fewer Seeders', 'copies': 1, 'detail': '1 copy with fewer seeders than wanted. It may be slow.'},
             {'id': 'quality', 'name': '720p', 'copies': 1, 'detail': '1 copy at 720p.'},
             {'id': 'size', 'name': 'Size Limits', 'copies': 1, 'detail': '1 copy smaller or larger than the size limits for this movie.'},
             {'id': 'groups', 'name': 'Skipped Groups', 'copies': 1, 'detail': '1 copy from YTS, which the selector skips for poor encodes.'}]
    allowed = state.get('allowed', {}).get(f"{fields['type']}:{fields['id']}:{fields['season']}", [])
    return {'app': 'Radarr' if fields['type'] == 'movie' else 'Sonarr', 'copies': listed, 'rules': rules, 'allowed': allowed,
            'selector': True, 'canAllow': True, 'canChoose': True, 'note': ''}


def lacks(part):
    """Whether the stand-in lacks this part, as the helper's lacking(): a tuple of parts needs any one of them."""
    return bool(part) and not (set(part) & set(PARTS) if isinstance(part, tuple) else part in PARTS)


def offered_only(value):
    """As the helper's: each movie or show in value's lists left out where the stand-in isn't for its kind."""
    kinds = {'movie': 'movies', 'tv': 'shows'}
    if isinstance(value, list):
        return [offered_only(v) for v in value
                if not (isinstance(v, dict) and v.get('type') in kinds and kinds[v['type']] not in MEDIA)]
    if isinstance(value, dict):
        return {key: offered_only(v) for key, v in value.items()}
    return value


def offered(action, data):
    """A reply as the helper gives it for the kinds the stand-in is for: the library without the others' titles, and
    a call for movies and shows without the other's titles in its lists, the selector's rows included."""
    if action == 'requests' and isinstance(data, dict):     # The selector's rows, of those kinds alone.
        data = {**data, 'looking': [r for r in data['looking'] if VIDEO_KINDS.get(str(r['id']).split(':')[0]) in MEDIA]}
    if action == 'library' and isinstance(data, dict):
        data = {**data, **({} if 'movies' in MEDIA else {'movies': []}), **({} if 'shows' in MEDIA else {'shows': []}),
                **({} if {'movies', 'shows'} & set(MEDIA) else {'videos': []})}
    return offered_only(data) if action in VIDEO_CALLS and not {'movies', 'shows'} <= set(MEDIA) else data


def answer(state, action, fields):
    chosen = [d for d in state['downloads'] if d['hash'] in fields.get('hashes', [fields.get('hash')])]
    if MODE == 'down':     # As the helper answers with Docker stopped: each container's calls fail.
        if action in ('downloads', 'pictures', 'pause', 'resume', 'remove', 'move', 'downloadInfo'):
            refuse('qBittorrent is not answering.')
        if action in ('requests', 'request', 'title', 'search', 'explore'):
            refuse('Seerr is not answering.')
        if action in ('books', 'bookSearch', 'bookReleases', 'bookDownload', 'bookFind', 'bookGet'):
            refuse(f'A service on {NAME} did not answer. If you were changing something, check it before trying again.')
    if action == 'downloads':
        return downloads(state)
    if action == 'pictures':
        pictures = captured('pictures')['pictures']
        if MODE != 'idle' and len(state['downloads']) > 4:     # One download without a picture.
            pictures.pop(state['downloads'][4]['hash'], None)
        return {'pictures': pictures}
    if action in ('pause', 'resume'):
        for download in chosen:
            download['paused'] = action == 'pause'
            if download['progress'] < 1:
                download['group'] = 'paused' if action == 'pause' else 'active'
                download['detail'] = 'Paused' if action == 'pause' else 'Waiting for peers'
                download['downloadSpeed'] = 0 if action == 'pause' else 2_500_000
    elif action in ('remove', 'searchAgain'):     # Radarr takes a download it searches again for out of the list.
        state['downloads'] = [d for d in state['downloads'] if d not in chosen]
    elif action == 'limitDownload':
        chosen[0].update(downloadLimit=fields['download'], uploadLimit=fields['upload'])
    elif action == 'files':
        return captured('files')
    elif action == 'downloadInfo':
        if not chosen:
            refuse('That download is no longer in the list. Nothing was changed.')
        return download_info(state, chosen[0])
    elif action == 'chooseFiles':
        skipped = set(state.setdefault('skipped', {}).get(chosen[0]['hash'], []))
        skipped = skipped - set(fields['indexes']) if fields['wanted'] else skipped | set(fields['indexes'])
        state['skipped'][chosen[0]['hash']] = sorted(skipped)
    elif action == 'move':     # As qBittorrent's queue: the places of the downloads still waiting, from 1.
        queue = sorted((d for d in state['downloads'] if d['queuePosition'] > 0), key=lambda d: d['queuePosition'])
        for download in (d for d in chosen if d in queue):
            place = queue.index(download)
            to = {'top': 0, 'up': max(place - 1, 0), 'down': min(place + 1, len(queue) - 1), 'bottom': len(queue) - 1}[fields['to']]
            queue.insert(to, queue.pop(place))
        for number, download in enumerate(queue, 1):
            download['queuePosition'] = number
    elif action == 'reannounce':
        pass
    elif action == 'bookCover':
        return {'image': None}
    elif action == 'episodeStill':     # No stills in the fixture: the show's backdrop stands in.
        return {'picture': next((s.get('backdrop') for s in captured('library')['shows']
                                 if any(e['id'] == fields['id'] for e in episodes(state, s['tvdbId'])['episodes'])), None)}
    elif action == 'movieLogo':     # Metropolis's, as TMDB lists it; the other titles have none here.
        return {'logo': captured('movie-logos').get(str(fields['tmdb']))}
    elif action == 'settings':
        return state['settings']
    elif action == 'setLimits':
        state['settings'].update(downloadLimit=fields['download'], uploadLimit=fields['upload'])
        return state['settings']
    elif action == 'setActive':
        state['settings']['activeDownloads'] = fields['count']
        return state['settings']
    elif action == 'setFinish':
        # As the helper does: Radarr's and Sonarr's Remove Completed off first, then the rule, which stops.
        state['settings'].update(sharing=fields['sharing'], ratio=fields['ratio'], hours=fields['hours'],
                                 finishRuleIsSafe=True, cleanupIsOff=True)
        return state['settings']
    elif action == 'setClearFinished':     # As the helper's next read of the list would: stopped ones, finished long enough ago, no books.
        state['settings']['clearFinishedDays'] = fields['days']
        if fields['days']:
            cutoff = time.time() - fields['days'] * 86400
            state['downloads'] = [d for d in state['downloads'] if not (
                d['group'] == 'finished' and d['paused'] and d['kind'] not in ('book', 'audiobook')
                and 0 < (d.get('completed') or d['added']) < cutoff)]
        return state['settings']
    elif action == 'quality':
        return state.setdefault('quality', fresh()['quality'])     # Also in a state kept from before it had one.
    elif action == 'setQuality':     # As Radarr or Sonarr keeps it: the profile's name stays.
        quality = state.setdefault('quality', fresh()['quality'])
        if quality[fields['kind']].get('choice') is None:
            refuse('Sonarr isn’t answering, so nothing was changed.')
        if fields['choice'] == 720 or quality[fields['kind']]['choice'] == 0:     # Remux stays, but for these.
            quality[fields['kind']]['remux'] = False
        quality[fields['kind']]['choice'] = fields['choice']
        return quality
    elif action == 'setQualityOption':
        quality = state.setdefault('quality', fresh()['quality'])
        kind = quality[fields['kind']]
        if kind.get('choice') is None:
            refuse('Sonarr isn’t answering, so nothing was changed.')
        if fields['option'] == 'remux' and kind['choice'] in (0, 720):
            refuse('A remux comes at 1080p or 4K: choose one of those first.' if kind['choice']
                   else f'{kind["app"]}’s quality profile “{kind["profile"]}” is set up by hand: choose a quality first.')
        kind[fields['option']] = fields['value']
        return quality
    elif action == 'vpn':
        change = state['vpn'].get('change')
        if change and change['state'] == 'running' and time.time() - change['time'] > 12:
            words = {'Reconnecting': 'Reconnected'}.get(change['message'], change['message'].replace('Changing', 'Changed'))
            state['vpn']['change'] = {'state': 'done', 'message': words, 'time': time.time()}
        return state['vpn']
    elif action in ('setCountry', 'reconnect'):
        if action == 'setCountry':
            state['vpn'].update(country=fields['country'], location=fields['country'])
        words = f'Changing to {fields["country"]}' if action == 'setCountry' else 'Reconnecting'
        state['vpn']['change'] = {'state': 'running', 'message': words, 'time': time.time()}
        return state['vpn']['change']
    elif action == 'search':
        time.sleep(0.6)
        if fields['query'] == 'zzzz':
            return {'results': [], 'people': [], 'peopleFirst': False}
        return captured('search-person' if 'hanks' in fields['query'].lower() else 'search')
    elif action == 'title':     # As long as Seerr takes to answer the server.
        time.sleep(0.4)
        return title_details(state, fields)
    elif action == 'request':
        time.sleep(1)
        if MODE == 'trouble':
            return {'outcome': 'failed', 'message': 'Seerr could not accept this request. Check status before trying again.', 'detail': ''}
        asked = state.setdefault('requested', {})
        key = f"{fields['type']}:{fields['id']}"
        asked[key] = sorted({*asked.get(key, []), *(fields.get('seasons') or [])})
        return {'outcome': 'requested', 'message': 'Requested.', 'detail': 'It will start when a copy is found.'}
    elif action == 'requests':
        found = captured('requests')
        if MODE == 'idle':     # Every request fulfilled and nothing being looked for.
            found = {'requests': [r for r in found['requests'] if r['status'] == 'In your library'], 'looking': []}
        if MODE in ('new', 'first'):     # Nothing asked for yet, or only City Lights, which finding() has.
            first = lambda rows: [r for r in rows if r.get('tmdbId') == 901] if MODE == 'first' else []
            found = {'requests': first(found['requests']), 'looking': first(found['looking'])}
        found['requests'] = asked_here(state) + found['requests']
        found = {key: [r for r in rows if r.get('tmdbId') not in state.get('deleted', [])] for key, rows in found.items()}
        for job in found['looking']:
            # Where the selector is with each, as Downloads says it (finding()): the one it is busy with, those waiting behind
            # it, and the rest with no copy found yet.
            job['state'] = {'movie:67': 'probing', 'tv:198': 'waiting'}.get(job['id'], 'cooldown')
            job['next'] = time.time() + 5 * 3600 if job['state'] == 'cooldown' else 0
            job['why'] = 'Only copies below 720p are shared' if job['state'] == 'cooldown' else ''
            # Rules let go once from Choose a Copy (allowOnce).
            job['allowed'] = state.get('allowed', {}).get(f"{'movie' if job['id'].startswith('movie:') else 'tv'}:{job.get('tmdbId')}:{job['season']}", [])
        if 'selector' not in PARTS:
            found['looking'] = happened(state, found['requests'])
        return found
    elif action == 'copies':     # Choose a Copy: made-up copies of a title, with what turned each down, as the helper words it.
        time.sleep(1.5)
        return copies(state, fields)
    elif action == 'allowOnce':
        time.sleep(0.8)
        state.setdefault('allowed', {})[f"{fields['type']}:{fields['id']}:{fields['season']}"] = sorted(fields['allow'])
        return {'message': 'Looking again with those let go, this once.' if fields['allow'] else 'Looking with the usual rules again.'}
    elif action == 'takeCopy':
        time.sleep(1.2)
        state.setdefault('taken', []).append(fields['copy'])
        return {'message': 'Downloading this copy now.'}
    elif action in ('person', 'genres'):
        time.sleep(0.4)
        return captured(action)
    elif action == 'discover':
        time.sleep(0.4)
        return captured('discover-' + fields['type'])
    elif action == 'browse':     # Discover's rows, as the server gave them on Dec 7, 2026.
        time.sleep(0.8)
        rows = captured('browse')
        if 'charts' not in rows:     # Captured before the top lists and services were in it.
            rows['charts'] = [{'id': key, 'name': name, 'count': 250, 'pictures': [t['picture'] for t in rows[part][n:n + 4]]}
                              for n, (key, name, part) in enumerate([('imdb', 'IMDb Top 250', 'movies'),
                                                                     ('letterboxd', 'Letterboxd Top 500', 'trending'),
                                                                     ('rottenTomatoes', 'Rotten Tomatoes 300 Best', 'movies')])]
            rows['services'] = SERVICES
        return rows
    elif action == 'explore':     # One captured page stands in for every choice; later pages are copies with new numbers.
        time.sleep(0.5)
        name = f"explore-{fields['type']}" + (f"-{fields['language']}" if fields.get('language') else '')
        name = name if (HERE / f'{name}.json').exists() else f"explore-{fields['type']}"     # Bollywood's has its own.
        found = captured(name) if (HERE / f'{name}.json').exists() else \
            {**captured('discover-' + fields['type']), 'page': 1, 'pages': 3, 'services': SERVICES}
        if fields['sort'] == 'top':
            found['results'] = found['results'][::-1]
        page = fields['page']
        reply = {'results': [{**t, 'id': t['id'] + (page - 1) * 10_000_000} for t in found['results']], 'page': page,
                 'pages': found.get('pages', 3)}
        if page == 1:
            reply['services'] = found.get('services', SERVICES)
        return reply
    elif action == 'chart':     # A captured list, or the popular movies numbered as one.
        time.sleep(0.6)
        if (HERE / f"chart-{fields['list']}.json").exists():
            return captured('chart-' + fields['list'])
        rows = captured('browse')
        titles = [{**t, 'rank': n} | ({'tomatometer': 99 - n // 3} if fields['list'] == 'rottenTomatoes' else {})
                  for n, t in enumerate(rows['movies'] + [t for t in rows['trending'] if t['type'] == 'movie'], 1)]
        names = {'imdb': 'IMDb Top 250', 'letterboxd': 'Letterboxd Top 500', 'rottenTomatoes': 'Rotten Tomatoes 300 Best'}
        return {'id': fields['list'], 'name': names[fields['list']], 'url': 'https://letterboxd.com/', 'updated': 1796600000,
                'results': titles}
    elif action == 'about':     # One movie's and one show's ratings, trailer and more like it stand in for every title.
        time.sleep(0.3)
        return {**captured('about-' + fields['type']), 'id': fields['id']}
    elif action == 'abouts':     # Read ahead, as the helper's: every title but the last on the list, which waits for its page.
        return {'abouts': [{'type': kind, 'id': id, 'about': {**captured('about-' + kind), 'id': id}}
                           for kind, id in fields['titles'][:-1]]}
    elif action == 'books':
        return {'books': book_tasks(state)}
    elif action in ('bookRetry', 'bookRemove'):
        time.sleep(0.8)
        book = next((b for b in book_tasks(state) if b['id'] == fields['id'] and b['state'] in ('error', 'cancelled')), None)
        if not book:
            refuse('That book is no longer among the ones that failed. Nothing was changed.')
        if action == 'bookRetry' and book['state'] == 'cancelled':
            refuse('Shelfmark can’t try this copy again. Choose another one on the book’s page in Discover.')
        state.setdefault('booksRetried' if action == 'bookRetry' else 'booksRemoved', []).append(book['id'])
    elif action == 'bookBrowse':
        return book_browse(state)
    elif action == 'bookChart':
        time.sleep(0.4)
        chart = discovered()['charts'].get(fields['list']) or refuse('This list is still being put together. Try again in a few minutes.')
        return {**chart, 'books': marked(chart['books'], state)}
    elif action == 'bookGenre':
        time.sleep(0.4)
        if MODE == 'trouble':
            refuse('Hardcover isn’t answering. Try again in a few minutes.')
        genres = discovered()['genres']
        if fields['genre'] not in genres:
            refuse('The request has a value that is not allowed. Nothing was changed.')
        return {'genre': fields['genre'], 'page': fields['page'], 'more': False,
                'books': marked(genres[fields['genre']], state) if fields['page'] == 1 else []}
    elif action in ('bookDetails', 'bookDetailsAhead'):
        time.sleep(0.4)
        return book_details(state, fields['hardcover'])
    elif action == 'bookFind':
        time.sleep(1)
        return shelfmark_book(state, fields['hardcover'])
    elif action == 'bookGet':
        time.sleep(1.5)
        return book_get(state, fields['hardcover'], fields['format'])
    elif action == 'bookLibrary':
        if MODE == 'down':
            raise SystemExit(print(json.dumps({'ok': False, 'message': 'Audiobookshelf isn’t answering.'})))
        books = [] if MODE in ('empty', 'new', 'first') else captured('bookLibrary')['books']
        return {'books': [b for b in books if b['id'] not in state.get('deleted', [])]}
    elif action == 'bookLibraryCover':
        covered = {b['picture'] for b in captured('bookLibrary')['books'] if (b.get('picture') or '').startswith('library:')}
        return {'image': made_cover(fields['id']) if 'library:' + fields['id'] in covered else None}
    elif action == 'bookAbout':
        return book_about(state, fields['id'])
    elif action == 'bookReviews':
        return book_reviews(fields['hardcover'])
    elif action == 'goodreadsReviews':
        return goodreads_reviews(fields['goodreads'])
    elif action == 'bookSearch':
        time.sleep(0.6)
        return {'books': []} if fields['query'] == 'zzzz' else captured('bookSearch-audio' if 'doyle' in fields['query'].lower()
                                                                        else 'bookSearch')
    elif action == 'bookReleases':
        time.sleep(1.5)
        names = [('EPUB retail', 'epub', 'English', '1.2 MB', 'MyAnonaMouse', 212),
                 ('EPUB MOBI AZW3 pack', 'epub', 'English', '6.4 MB', 'General Tracker', 57),
                 ('Unabridged audiobook M4B 64 kbps', 'm4b', 'English', '412 MB', 'AudioBook Bay', 31),
                 ('German edition', 'epub', 'German', '900 KB', 'The Pirate Bay', 4), ('PDF scan', 'pdf', '', '48 MB', 'LimeTorrents', 0),
                 ('Unabridged MP3 128 kbps', 'mp3', 'English', '780 MB', 'AudioBook Bay', 12)]
        # Each format's own copies, as Shelfmark's separate sources give them.
        names = [n for n in names if (n[1] in ('m4b', 'mp3')) == (fields['format'] == 'audiobook')]
        return {'releases': [{'id': hashlib.sha256(n[0].encode()).hexdigest(), 'title': f"{fields['title']} · {n[0]}",
                              'format': n[1], 'language': n[2], 'size': n[3], 'indexer': n[4], 'seeders': n[5]} for n in names]}
    elif action == 'pairingCode':
        return {'code': 'K7QM-4XPA', 'server': 'http://100.64.0.7:4172', 'expires': time.time() + 600,
                'link': 'mediamanager://pair?server=http%3A%2F%2F100.64.0.7%3A4172&code=K7QM-4XPA'}
    elif action in ('phones', 'unpair'):
        phones = state.setdefault('phones', [{'id': '5e0c9a71', 'name': 'Alex’s iPhone', 'added': 1764900000}])
        if action == 'unpair':
            state['phones'] = [p for p in phones if p['id'] != fields['id']]
        return {'phones': state['phones']}
    elif action == 'services':
        return services(state)
    elif action == 'restart':
        if time.time() - max(state['restarts'].values(), default=0) < 4:
            raise SystemExit(print(json.dumps({'ok': False, 'message': 'A restart is already under way. Nothing was changed.'})))
        time.sleep(1)
        state['restarts'][fields['service']] = time.time() - 1
        return services(state)
    elif action == 'library':
        library = captured('library')
        if MODE == 'idle':
            library['shows'] = []
        if MODE in ('new', 'first'):
            library.update(movies=[], shows=[])
        if MODE == 'unread':     # Neither answered, and nothing was read before.
            library.update(movies=[], shows=[], errors=['radarr', 'sonarr'])
        if MODE == 'down':     # As last read.
            library['errors'] = ['radarr', 'sonarr']
        for kind, number in (('movies', 'tmdbId'), ('shows', 'tvdbId')):
            library[kind] = [title for title in library[kind] if title[number] not in state.get('deleted', [])]
        newest = max(library['movies'], key=lambda m: m['added'], default=None)
        for movie in library['movies']:     # The one part way through was watched this morning.
            movie['viewing'] = viewing(state, an_id(movie['tmdbId']), {**movie['viewing'], 'last': days_ago(state, 0.1) if movie['viewing']['position'] else None})
            movie['choices'] = choices(movie['size'])
            movie['left'] = is_left(state, f"movie:{movie['tmdbId']}", movie['viewing']['last'])
            movie['ready'] = MODE != 'adding' or movie is not newest
            if not movie['ready']:
                movie.update(viewing=None, choices=[])
            if MODE == 'apart' or MODE == 'odd' and movie is newest:
                del movie['certification']
        if MODE == 'alone':
            library['shows'] = library['shows'][:1]
            for show in library['shows']:
                del show['title']
        library['videos'] = [] if MODE in ('new', 'first', 'unread') else home_videos(state)
        return library
    elif action == 'videoPicture':     # A different frame of the test pattern for each.
        at = next((i for i, v in enumerate(home_videos(state)) if v['id'] == fields['id']), None)
        return {'image': None if at is None else base64.b64encode(made(f'still-{40 + 160 * at}.jpg').read_bytes()).decode()}
    elif action == 'syncSites':     # Prowlarr sends its sites again, and Radarr takes them this time.
        time.sleep(2)
        state['synced'] = True
        return services(state)
    elif action == 'checkSite':
        return check_site(state, fields.get('address') or '', fields.get('indexer') or '')
    elif action == 'siteVPN':
        return site_vpn(state, fields.get('indexer') or '', fields.get('on') is True)
    elif action == 'markWatched':
        time.sleep(0.4)
        id, kept = an_id(fields['id']) if fields['what'] == 'movie' else fields['id'], state.setdefault('viewing', {})
        kept[id] = {'position': 0, 'played': fields['watched'],
                    'last': (kept.get(id) or {}).get('last') or time.time() if fields['watched'] else None}
    elif action == 'leaveWatching':
        time.sleep(0.4)
        state.setdefault('left', {})[f"{fields['what']}:{fields['id']}"] = time.time()
    elif action in ('deletePlan', 'delete'):
        # What the real helper would find: a movie with its download and request, a show, one download, a book in both formats.
        what, id = fields['what'], fields['id']
        titles = ({d['hash']: d['title'] for d in state['downloads']} if what == 'download'
                  else {b['id']: b['title'] for b in captured('bookLibrary')['books']} if what == 'book'
                  else {m['tmdbId']: m['title'] for m in captured('library')['movies']} if what == 'movie'
                  else {s['tvdbId']: s['title'] for s in captured('library')['shows']})
        asked = {r['tmdbId' if what == 'movie' else 'tvdbId']: r['title'] for r in captured('requests')['requests']
                 if r['type'] == ('movie' if what == 'movie' else 'tv')} if what in ('movie', 'show') else {}
        only_asked, titles = id not in titles, asked | titles
        if id not in titles or id in state.get('deleted', []):
            raise SystemExit(print(json.dumps({'ok': False, 'message': 'That is no longer there. Nothing was changed.'})))
        if action == 'delete':
            time.sleep(1)
            state.setdefault('deleted', []).append(id)
            state['downloads'] = [d for d in state['downloads'] if d['hash'] != id]
            return {}
        items = {'movie': [('library', 25_800_000_000), ('download', 25_800_000_000), ('request', 0)],
                 'show': [('library', 61_300_000_000), ('request', 0)], 'download': [('download', 4_200_000_000)],
                 'book': [('ebook', 509_000), ('audiobook', 1_020_000_000)]}[what]
        if what in ('movie', 'show') and only_asked:     # Asked for and not in the library yet.
            items = [('request', 0)]
        return {'what': what, 'title': titles[id], 'digest': 'd' * 64, 'kindle': what == 'book',
                'items': [{'kind': kind, 'title': kind, 'size': size} for kind, size in items]}
    elif action == 'bookDownload':
        time.sleep(1)
    elif action == 'episodes':
        time.sleep(0.4)
        return episodes(state, fields['tvdb'])
    elif action == 'episode':
        time.sleep(0.3)
        return episode_about(state, fields['id'])
    elif action == 'play':
        time.sleep(PLAY_SLOW)
        reply = play(state, fields['what'], fields['id'], fields['fromStart'], fields['audio'])
        if fields['burn'] not in [-1] + [s['index'] for s in reply['subtitles'] if s['burnIn']]:
            refuse('Those subtitles are no longer in this title.')
        if fields['audio'] not in [-1] + [a['index'] for a in reply['audio']]:
            refuse('That audio is no longer in this title.')
        state.setdefault('log', []).append({'action': 'play', **{k: fields[k] for k in ('id', 'fromStart', 'maxBitrate', 'burn', 'audio')}})
        time.sleep(1)     # The server takes a moment to start a stream, so the player's starting state can be seen.
        if reply['what'] != 'book':
            if 'stream' in state:
                # A stream over a link the test slows and frees, of a file it says carries this many bits a second.
                source = state['stream']['source']
                reply.update(url=state['stream']['url'], sourceBitrate=source, bitrate=min(source, fields['maxBitrate'] or source))
        return reply
    elif action == 'thumbnails':
        if fields['sheet'] != 0:
            refuse('Jellyfin has no pictures for that part of the title.')
        return {'image': base64.b64encode(made('sheet.jpg').read_bytes()).decode()}
    elif action == 'place':
        # As the helper keeps a place watched in a download: only if nothing played the title since.
        state.setdefault('log', []).append({'action': 'place', 'id': fields['id'], 'position': fields['position'] and round(fields['position'], 1)})
        last = state.setdefault('lastPlayed', {}).get(fields['id'], 0)
        if fields['position'] is not None and last < fields['at']:
            done = fields['position'] >= 540
            state.setdefault('viewing', {})[fields['id']] = {'position': 0 if done else round(fields['position'], 1), 'played': done,
                                                             'last': time.time()}
            state['lastPlayed'][fields['id']] = time.time()
        return viewing(state, fields['id'])
    elif action == 'bookPlace':
        # As the helper keeps a place listened to in a downloaded book: only if Audiobookshelf's is older.
        state.setdefault('log', []).append({'action': 'bookPlace', 'id': fields['id'],
                                            'position': fields['position'] and round(fields['position'], 1)})
        last = state.setdefault('lastPlayed', {}).get(fields['id'], 0)
        if fields['position'] is not None and last < fields['at']:
            state.setdefault('viewing', {})[fields['id']] = {'position': round(fields['position'], 1), 'played': fields['position'] >= 595}
            state['lastPlayed'][fields['id']] = time.time()
        return viewing(state, fields['id'], {'position': 95.0, 'played': False})
    elif action == 'played':
        # As Jellyfin counts it: stopping in the last tenth marks it watched and starts it over.
        state.setdefault('log', []).append({'action': 'played', 'position': round(fields['position'], 1), 'done': fields['done'],
                                            'session': fields['session'][:6]})
        done = fields['position'] >= 540
        state.setdefault('viewing', {})[fields['id']] = {'position': 0 if done else round(fields['position'], 1), 'played': done,
                                                         'last': time.time()}
        state.setdefault('lastPlayed', {})[fields['id']] = time.time()
    elif action == 'ebook':
        if not any((b.get('ebook') or {}).get('item') == fields['id'] for b in captured('bookLibrary')['books']):
            refuse('This ebook can’t be opened.')
        files, _ = a_book(marked=matched(state, fields['id']))
        digest = hashlib.sha256(json.dumps(files, sort_keys=True).encode()).hexdigest()
        return {'digest': digest, 'spine': ['OEBPS/chapter1.xhtml', 'OEBPS/chapter2.xhtml'],
                'toc': [{'title': 'Chapter 1', 'href': 'OEBPS/chapter1.xhtml', 'level': 0},
                        {'title': 'Chapter 2', 'href': 'OEBPS/chapter2.xhtml', 'level': 0}],
                'files': None if fields['have'] == digest else
                [{'path': path, 'data': base64.b64encode(text.encode()).decode()} for path, text in files.items()]}
    elif action == 'readAlong':
        if MODE == 'trouble':
            return {'state': 'failed', 'times': None}
        if not matched(state, fields['id']):
            state.setdefault('matching', time.time())
            return {'state': 'aligning', 'times': None}
        return {'state': 'ready', 'times': a_book()[1]}
    elif action == 'bookSyncState':
        allowed(isinstance(fields.get('device'), str))
        return book_sync_state(state)
    elif action == 'bookSyncPlace':
        an_ebook(fields.get('id'))
        allowed(isinstance(fields.get('device'), str))
        return book_sync_place(state, fields['id'])
    elif action == 'setBookSyncPlace':
        an_ebook(fields.get('id'))
        whole = lambda v: type(v) is int and v >= 0
        allowed(whole(fields.get('index')) and fields['index'] < 2, whole(fields.get('offset')),
                type(fields.get('at')) in (int, float), isinstance(fields.get('device'), str), isinstance(fields.get('audio'), str))
        state.setdefault('log', []).append({'action': 'setBookSyncPlace', **{k: fields[k] for k in ('id', 'index', 'offset', 'device', 'audio')}})
        return {'saved': True, 'state': 'ok', 'place': None}
    elif action == 'making':
        # A smaller copy is made as it is sent: as far through the test pattern as its bytes have gone. It says four
        # times the speed it plays, as the server's copies of a 4K movie go, whatever the stand-in's pace.
        asked = [json.loads(line) for line in SAVES.read_text().splitlines()] if SAVES.exists() else []
        latest = next((a for a in reversed(asked) if a.get('made') == fields['id']), None)
        if not latest or not latest.get('height'):
            return {'encoding': None}
        done = min((time.time() - latest['started']) / max(latest.get('seconds') or 1, 1), 1)
        return {'encoding': {'at': round(done * 600, 1), 'fps': 95.9, 'speed': 4.0}}
    elif action == 'subtitles':
        clock = lambda t: time.strftime('%H:%M:%S.000', time.gmtime(t))
        fields['index'] %= 1000     # A download's number for it.
        # A title in tracks.json by its ID: a movie's is made from its TMDB number, an episode's from its show's TVDB number.
        own = next((t for key, t in captured('tracks').items() if fields['id'] in (
            [an_id(int(key[6:]))] if key.startswith('movie:') else [e['id'] for e in episodes(state, int(key[5:]))['episodes']])), None)
        language = (next(s['Language'] for s in own['streams'] if s['Index'] == fields['index']) if own
                    else 'eng' if fields['index'] == 2 else 'fre')
        words = {'eng': 'A line of the test subtitles', 'fre': 'Une ligne des sous-titres', 'por': 'Uma linha das legendas de teste',
                 'hin': 'परीक्षण उपशीर्षक की एक पंक्ति'}[language]
        # One after another, so a picture taken at any moment shows one.
        return {'text': 'WEBVTT\n\n' + ''.join(f'{clock(t)} --> {clock(t + 4)}\n{words}, {t // 4 + 1}\n\n' for t in range(0, 600, 4))}
    return {}


def save(state, fields):
    """A download, as the helper sends one: the reply's line, then the test pattern's bytes."""
    if MODE == 'trouble':
        refuse('Jellyfin hasn’t added this movie yet. It does within a few minutes of a download finishing.')
    # A second download comes slowly, so a picture shows one on its way. Each is noted in a file of its own, added to
    # a line at a time: every call rewrites the state file, and calls run side by side, so a note there was lost.
    slow = SAVES.exists()
    reply = play(state, fields['what'], fields['id'], False)
    height = fields.get('height') or 0
    book = fields['what'] == 'book'     # Its audiobook: the tone, as the helper sends one, an MP4 of AAC sound.
    path = made('tone.m4a' if book else 'picture.mp4')
    with SAVES.open('a') as file:
        file.write(json.dumps({'id': fields['id'], 'language': fields['language'], 'action': fields['action'],
                               'plays': fields.get('plays'), 'height': fields.get('height'), 'made': reply['id'],
                               'started': time.time(), 'seconds': -(-path.stat().st_size // (1 << 20)) * 0.5 if slow else 0}) + '\n')
    # As the server describes it: a smaller copy re-encoded as it comes, or the original as it is.
    making = (None if book else
              {'encoded': True, 'picture': f'{height}p HEVC HDR10', 'bitrate': 14_200_000, 'sound': 'E-AC-3 5.1', 'soundFrom': 'TrueHD 7.1 Atmos'}
              if height else {'encoded': False, 'picture': '4K HEVC Dolby Vision', 'bitrate': 58_400_000, 'sound': 'E-AC-3 5.1 Atmos',
                              'soundFrom': ''})
    print(json.dumps({'ok': True, 'data': {
        **{k: reply[k] for k in ('what', 'id', 'source', 'title', 'subtitle', 'duration', 'chapters', 'next', 'segments', 'show', 'position')},
        # As the helper's: the audio in the language asked for, else in the original language. A book's says neither.
        **({} if book else {
            'language': next((a['language'] for a in reply['audio'] if fields['language'] and a['language'] == fields['language']),
                             next(a['language'] for a in reply['audio'] if a['index'] == reply['audioIndex'])),
            'original': reply.get('original', '')}),
        # Each under a number of its own, as the helper lists a download's: 1000 and its place in the file.
        'subtitles': [{**s, 'index': 1000 + s['index']} for s in reply['subtitles'] if not s['burnIn']],
        'played': viewing(state, reply['id'])['played'],
        'size': path.stat().st_size, 'making': making}}), flush=True)
    with path.open('rb') as file:
        while chunk := file.read(1 << 20):
            sys.stdout.buffer.write(chunk)
            if slow:
                time.sleep(0.5)
            if AWAY.exists():
                sys.exit(255)     # The connection drops part way, as ssh's does when the server goes away.


def made_cover(id):
    """A made-up cover for a library book, as Audiobookshelf sends one through the helper: a PNG, base64, of a gradient
    in colours of the book's own."""
    import struct
    import zlib
    digest = hashlib.sha256(id.encode()).digest()
    top, bottom, width, height = digest[:3], digest[3:6], 200, 300
    rows = b''.join(b'\0' + bytes(top[c] + (bottom[c] - top[c]) * y // height for _ in range(width) for c in range(3))
                    for y in range(height))
    chunk = lambda kind, data: (struct.pack('>I', len(data)) + kind + data
                                + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff))
    png = (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0))
           + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b''))
    return base64.b64encode(png).decode()


def asked_here(state):
    """What was asked for since the stand-in started, as Seerr lists it."""
    library, rows = captured('library'), captured('browse')
    known = [{**s, 'type': 'tv'} for s in library['shows']]
    known += [{**t, 'tmdbId': t['id'], 'tvdbId': None} for row in rows.values() if isinstance(row, list) for t in row if 'type' in t]
    made = []
    for key, seasons in state.get('requested', {}).items():
        kind, id = key.split(':')
        title = next((t for t in known if t['type'] == kind and t['tmdbId'] == int(id)), None)
        if title:
            made.append({'id': 900 + len(made), 'type': kind, 'title': title['title'], 'year': str(title['year']), 'picture': title['picture'],
                         'status': 'Looking or downloading', 'seasons': seasons, 'tmdbId': title['tmdbId'], 'tvdbId': title['tvdbId'], 'done': False})
    return made[::-1]


def title_details(state, fields):
    """A title's request state and seasons: captured, changed by what was asked for or deleted here."""
    if fields['type'] == 'movie':
        movie = captured('title-movie')
        # One asked for here, or open in Seerr and not yet deleted, can't be asked for again.
        asked = {r['tmdbId'] for r in captured('requests')['requests'] if r['type'] == 'movie' and not r['done']}
        if f"movie:{fields['id']}" in state.get('requested', {}) or fields['id'] in asked - set(state.get('deleted', [])):
            movie.update(status=2, canRequest=False, message='Already requested.')
        return movie
    show = captured('title-tv')
    show['seasons'][0]['requestable'] = False     # One season that is already in the library.
    # One in the library has its own seasons, and those it has none of can be asked for.
    owned = next((s for s in captured('library')['shows'] if s['tmdbId'] == fields['id']), None)
    if owned:
        show.update({key: owned[key] for key in ('title', 'picture')}, id=fields['id'], year=str(owned['year']), summary=owned['overview'],
                    status=4)
        show['seasons'] = [{'number': s['number'], 'episodes': s['total'], 'requestable': s['owned'] == 0}
                           for s in owned['seasons'] if s['number']]
    asked = state.get('requested', {}).get(f"tv:{fields['id']}", [])
    show['seasons'] = [{**s, 'requestable': s['requestable'] and s['number'] not in asked} for s in show['seasons']]
    if not any(s['requestable'] for s in show['seasons']):
        show.update(canRequest=False, message='No unrequested seasons with episodes.')
    return show


def screen(state, names):
    """The helper's `screen`: every answer the named screens open with, each as its own call gives it here, read at the
    same time. The ratings of Discover's big pictures and the movies' logos are left to their own calls, as on a server
    that hasn't read them ahead yet. Each Discover row title's request state comes too, as read ahead, but for the last
    title, whose sheet waits for its own call."""
    first = [('serverInfo', {})]
    if 'home' in names:
        first += [('library', {}), ('services', {}), ('pictures', {}), ('downloads', {})]
    if 'library' in names and ('library', {}) not in first:
        first.append(('library', {}))
    if 'discover' in names:
        first += [('browse', {}), ('requests', {}), ('genres', {})]
    if 'books' in PARTS and {'home', 'books'} & set(names):
        first.append(('bookLibrary', {}))

    def one(call):
        action, fields = call
        if lacks(NEEDS.get(action)):
            return None
        try:
            data = (joining_action(action, dict(fields)) if action == 'serverInfo'
                    else offered(action, answer(state, action, dict(fields))))
        except SystemExit:     # Refused: the screen's own call asks, and says so.
            return None
        return {'action': action, 'fields': fields, 'data': data}
    # A refusal prints itself, which mustn't land in the reply.
    with contextlib.redirect_stdout(io.StringIO()), concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        answers = [a for a in pool.map(one, first) if a]
        found = {a['action']: a['data'] for a in answers}
        second = []
        if 'home' in names:
            second += [('episodes', {'tvdb': s['tvdbId']}) for s in (found.get('library') or {}).get('shows') or []
                       if s.get('owned') and s.get('tvdbId')][:40]
        if 'books' in names:
            second += [('bookAbout', {'id': b['id']}) for b in (found.get('bookLibrary') or {}).get('books') or []]
        answers += [a for a in pool.map(one, second) if a]
    if found.get('browse'):
        rows = found['browse']
        titles = [(t['type'], t['id']) for name in ('featured', 'trending', 'coming', 'movies', 'shows') for t in rows.get(name) or []]
        titles += [(t['type'], t['id']) for row in rows.get('because') or [] for t in row.get('results') or []]
        answers += [{'action': 'title', 'fields': {'type': kind, 'id': id}, 'data': title_details(state, {'type': kind, 'id': id})}
                    for kind, id in list(dict.fromkeys(titles))[:-1]]
    return {'answers': answers}


def main():
    # Before =offline, which fails the call itself: an unanswered call is not a removed key.
    if len(sys.argv) > 2 and sys.argv[1] == '--key':
        with joining_file() as kept:
            device = next((d for d in kept['devices'] if d['id'] == sys.argv[2]), None)
            by = (kept.get('removed') or {}).get(sys.argv[2])
        if device:
            return print(json.dumps(device))
        print(json.dumps({'by': by} if by else {}))     # Who removed it, for the front door's refusal.
        sys.exit(1)
    if MODE == 'offline':
        sys.exit(255)
    if len(sys.argv) > 1 and sys.argv[1] in ('--hello', '--join', '--join-wait', '--join-cancel', '--redeem'):
        if sys.argv[1] == '--redeem':     # Any code pairs, as the front door's stand-in always did.
            name = str(json.loads(sys.stdin.read() or '{}').get('name') or 'iPhone')[:60]
            return print(json.dumps({'ok': True, 'data': {'key': 'stand-in', 'id': '00000000', 'name': name}}))
        return print(json.dumps({'ok': True, 'data': joined(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else '')}))
    fields = json.loads(sys.stdin.read())
    away = MODE == 'unreachable' or AWAY.exists()
    dropping = DROP.read_text().split() if DROP.exists() else []
    dropped = dropping[:1] == [fields.get('action')]
    if dropped:
        DROP.write_text(' '.join(dropping[1:]))
    # A line a call, with what a place says: the state file's log can lose one to a call beside it.
    with CALLS.open('a') as file:
        file.write(json.dumps({'time': round(time.time(), 2), 'action': fields.get('action'), 'answered': not away and not dropped,
                               'caller': os.environ.get('MEDIA_MANAGER_CALLER'),
                               **{key: fields[key] for key in ('id', 'position', 'hardcover', 'format') if key in fields}}) + '\n')
    if dropped:
        sys.exit(255)
    if away:
        time.sleep(5)
        sys.exit(255)
    time.sleep(SLOW)
    action = fields['action']
    part = NEEDS.get(action) or ('books' if fields.get('what') == 'book' else
                                 'smallerCopies' if action == 'download' and fields.get('height') else
                                 SERVICE_PARTS.get(fields.get('service')) if action == 'restart' else None)
    if lacks(part):
        refuse(f'{NAME} doesn’t have {PART_NAMES[part]}.')
    state = load()
    if fields['action'] in ('save', 'download'):
        return save(state, fields)
    if fields['action'] in ('preferences', 'setPreferences'):
        return print(json.dumps({'ok': True, 'data': preferences(fields.pop('action'), fields)}))
    if fields['action'] in ('joining', 'allow', 'deny', 'devices', 'removeDevice', 'serverInfo', 'rename'):
        return print(json.dumps({'ok': True, 'data': joining_action(fields.pop('action'), fields)}))
    if fields['action'] == 'setHardcover':     # As the helper's: Hardcover asked first; "made-up-token" it turns down.
        token = fields['token'].strip().removeprefix('Bearer ').strip()
        if not token or token == 'made-up-token':
            refuse('Hardcover didn’t accept that token. Copy it again from hardcover.app/account/api, all of it.')
        HARDCOVER_ADDED.write_text('added')
        PARTS.append('hardcover')
        return print(json.dumps({'ok': True, 'data': joining_action('serverInfo', {})}))
    if fields['action'] == 'screen':
        return print(json.dumps({'ok': True, 'data': screen(state, fields['names'])}))
    data = offered(action, answer(state, fields.pop('action'), fields))
    STATE.write_text(json.dumps(state))
    print(json.dumps({'ok': True, 'data': data}))


if __name__ == '__main__':
    main()
