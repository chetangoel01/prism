#!/usr/bin/env python3
"""What the library says about each title, Continue Watching, and marking something watched, checked on server/helper.py
against a made-up Radarr, Sonarr and Jellyfin, changing nothing real:

    tests/watching.py

It loads the helper from this checkout with a temporary state folder (MEDIA_MANAGER_HOME) and stand-ins for the three on
one spare port of this machine, which note what they were asked to do. Runs anywhere Python 3 does, in a few seconds.
Each check is printed with PASS or FAIL, and all of them are saved in results/watching.json; it exits 1 if any fails.

What is checked:
- A film that just finished isn't `ready` until Jellyfin has its file, or for its first hour at most. A better copy that
  replaced one isn't either, until Jellyfin has the new file.
- Jellyfin is asked to look through its movies or its shows when Radarr or Sonarr has other files than when it last
  looked, once for each change, and again every two minutes while a film isn't ready. --warm asks it too. One that is
  slow to answer isn't asked again at every read.
- While Radarr, Sonarr or Jellyfin doesn't answer, its part of the library stays as last read, and `errors` names it. A
  new film isn't called ready meanwhile, unless Jellyfin had it before.
- When each film and show was last played, for Continue Watching's order; and taking one off the row, until it's played
  again, without losing the place. Which of a show's episodes is next.
- Marking a film or an episode watched, or not watched.
- Where someone got to in a copy kept on a device: it counts as playing the title, unless it was played or marked since.
- Radarr and Sonarr are given the titles in their folders that they don't know and Jellyfin does, once each: as they are,
  not monitored and without a search, with the date Jellyfin has for them. Not one still being copied, one with anything
  in its folder that may be another title, one whose year doesn't fit, one they were told never to add, one that was
  removed from them since, or one that is just being deleted. One that goes wrong, or that is cut off, doesn't stop the
  others, and is tried again a day later.
- An episode's own page: what happens in it, when it first aired, its US rating, IMDb's score, who directed and wrote it,
  its guest stars, and its file as Sonarr has it. Without Sonarr, the rest; and only an episode.
- No path, file name or key in any reply; and what the app may send.
"""
import contextlib
import datetime
import errno
import fcntl
import http.server
import importlib.util
import json
import os
from pathlib import Path
import shutil
import sqlite3
import sys
import tempfile
import threading
import time
import types
import unicodedata
import urllib.parse

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
KEY, DEVICE = 'made-up-key', 'made-up-sign-in'
USER = 'c' * 32
MOVIES, SHOWS, MUSIC = '1' * 32, '2' * 32, '3' * 32     # Jellyfin's libraries.
SHOW = 'e' * 32
TICKS = 10_000_000


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail and not ok else ''), flush=True)


def stamp(seconds):
    return datetime.datetime.fromtimestamp(seconds, datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.1234567Z')


def item_id(number):
    return f'{number:032x}'


class Services:
    """What the three hold, and what they were asked to do."""
    down = set()          # Of 'radarr', 'sonarr' and 'jellyfin': answers 503.
    looks = []            # The libraries Jellyfin was asked to look through.
    late = 0              # Seconds Jellyfin takes to say it will.
    wont = set()          # The libraries it answers 500 for.
    marks = []            # (method, item) for each film or episode marked.
    films = {}            # tmdb: {'file', 'added'}, as Radarr has them.
    jellyfin = {}         # tmdb: the file names Jellyfin has.
    watched = {}          # item: Jellyfin's UserData.
    episodes = 3          # Files Sonarr has.
    asked = []
    drive = None          # The media folder, for the titles copied there by hand.
    by_hand = []          # What Jellyfin has of those: (its word for it, its number, its path from the media folder, when it came).
    versions = {}         # number: the paths of a movie's other versions, which Jellyfin shows as one with it.
    unseen = set()        # The names of the episodes Jellyfin hasn't listed yet.
    unknown = set()       # The names of files in a show's folder that Jellyfin takes for episodes, but hasn't found.
    given = []            # (service, what it was asked to add).
    added = {}            # (service, number): (when, what it was asked to add), until it is removed there.
    never = {'radarr': [], 'sonarr': []}     # The numbers each was told never to add.
    refuses = {}          # number: what adding it is answered with.
    drops = set()         # The numbers it adds without ever answering.
    years = {}            # number: the year it is from, where it isn't 1950.
    merged = {}           # number: the one it is looked up as, for one that was merged with another.
    noted = None          # taken-on.json as it was when a title was last added.
    apart = True          # Whether nothing could be deleted in the apps while one was.
    own_show = True       # Whether Sonarr has a show of its own.
    about = {}            # Episode number: what else Jellyfin has of it (its own page's fields).
    fileless = set()      # The episode numbers Sonarr has no file for.

    @classmethod
    def movies(cls):
        return [{'id': tmdb + 1000, 'tmdbId': tmdb, 'title': f'Film {tmdb}', 'year': 1927, 'hasFile': bool(film.get('file')), 'runtime': 100,
                 'added': stamp(film['added']), 'images': cls.poster(tmdb), 'genres': ['Drama'], 'qualityProfileId': film.get('profile', 4),
                 **({'movieFile': {'id': hash(film['file']) % 10_000, 'relativePath': film['file'], 'size': 5_000_000,
                                   'path': f"/data/media/movies/Film {tmdb}/{film['file']}", 'dateAdded': stamp(film['added']),
                                   'quality': {'quality': {'name': 'Bluray-1080p', 'resolution': 1080}}}} if film.get('file') else {})}
                for tmdb, film in cls.films.items()] + cls.taken('radarr')

    @classmethod
    def items(cls):
        return [{'Id': item_id(tmdb), 'Type': 'Movie', 'ProviderIds': {'Tmdb': str(tmdb)}, 'UserData': cls.watched.get(item_id(tmdb), {}),
                 'RunTimeTicks': 6000 * TICKS,
                 'MediaSources': [{'Id': item_id(tmdb), 'Path': f'/Volumes/Media/movies/Film {tmdb}/{name}', 'MediaStreams': []}
                                  for name in names]}
                for tmdb, names in cls.jellyfin.items()] + cls.copied('Movie')

    @staticmethod
    def poster(number):
        return [{'coverType': 'poster', 'remoteUrl': f'https://image.tmdb.org/t/p/original/poster{number}.jpg'}]

    @classmethod
    def copied(cls, word):
        return [{'Id': item_id(number or 9999), 'Type': word, 'Name': f'Title {number}', 'Path': '/Volumes/Media/' + path, 'DateCreated': stamp(since),
                 'ProviderIds': {'Tmdb' if word == 'Movie' else 'Tvdb': str(number)} if number else {}, 'UserData': {},
                 **({'MediaSources': [{'Id': item_id(number or 9999), 'Path': '/Volumes/Media/' + version, 'MediaStreams': []}
                                      for version in (path, *cls.versions.get(number, ()))]} if word == 'Movie' else {})}
                for kind, number, path, since in cls.by_hand if kind == word]

    @classmethod
    def copied_episodes(cls, id):
        """The episodes of a show that was copied there, by the names of its files: "Part 3" in "Season 2" is episode 3 of it."""
        path = next((path for kind, number, path, _ in cls.by_hand if kind == 'Series' and item_id(number) == id), None)
        files = sorted((cls.drive / path).rglob('*.mkv')) if path else []
        digits = lambda name: int(name) if (name := ''.join(filter(str.isdigit, name))) else None
        return [{'Id': item_id(5000 + n), 'Name': file.stem, 'Path': '/Volumes/Media/' + str(file.relative_to(cls.drive)),
                 'ParentIndexNumber': digits(file.parent.name), 'IndexNumber': digits(file.stem),
                 **({} if file.name in cls.unknown else {'PremiereDate': '1950-01-01T00:00:00.0000000Z'})}
                for n, file in enumerate(files) if file.name not in cls.unseen]

    @classmethod
    def taken(cls, service):
        """What was added to Radarr or Sonarr, with the files each finds in its folder."""
        found = []
        for (app, id), (at, body) in cls.added.items():
            if app != service:
                continue
            files = sorted((cls.drive / body['path'].removeprefix('/data/media/')).rglob('*.mkv'))
            title = {**body, 'id': id + 1000, 'added': stamp(at), 'images': cls.poster(id), 'genres': []}
            if app == 'radarr':
                title.update(hasFile=bool(files), movieFile={'id': 1, 'relativePath': files[0].name, 'size': 5, 'dateAdded': stamp(at + 2),
                                                             'quality': {}} if files else None)
            else:
                title['statistics'] = {'episodeFileCount': len(files), 'sizeOnDisk': 5}
            found.append(title)
        return found

    @classmethod
    def roots(cls, service):
        """Its folder, with those in it that aren't any of its titles'."""
        root = cls.drive / ('movies' if service == 'radarr' else 'tv')
        known = {t['path'] for t in cls.taken(service)}
        return [{'id': 1, 'path': f'/data/media/{root.name}', 'accessible': root.is_dir(), 'unmappedFolders': [
            {'name': p.name, 'path': f'/data/media/{root.name}/{p.name}', 'relativePath': p.name}
            for p in sorted(root.glob('*')) if p.is_dir() and f'/data/media/{root.name}/{p.name}' not in known]}]

    @classmethod
    def shared(cls, service, method, asked, query, body):
        """The calls Radarr and Sonarr answer alike, or None."""
        listed, number, never = (('movie', 'tmdbId', 'exclusions') if service == 'radarr' else ('series', 'tvdbId', 'importlistexclusion'))
        found = lambda id: {'title': f'Title {id}', number: id, 'year': cls.years.get(id, 1950), 'monitored': True,
                            **({'minimumAvailability': 'tba'} if service == 'radarr' else
                               {'monitorNewItems': 'all', 'seasons': [{'seasonNumber': 1, 'monitored': True}]})}
        if (method, asked) == ('GET', 'api/v3/rootfolder'):
            return cls.roots(service)
        if (method, asked) == ('GET', f'api/v3/{never}'):
            return [{number: id} for id in cls.never[service]]
        if (method, asked) == ('GET', 'api/v3/qualityprofile'):
            return [{'id': 4, 'name': 'Any'}, {'id': 6, 'name': 'Good'}]
        if (method, asked) == ('GET', 'api/v3/movie/lookup/tmdb'):
            return found(cls.merged.get(int(query['tmdbId']), int(query['tmdbId'])))
        if (method, asked) == ('GET', 'api/v3/series/lookup'):
            return [found(1), found(int(query['term'].removeprefix('tvdb:')))]
        if (method, asked) == ('POST', f'api/v3/{listed}'):
            if body[number] in cls.refuses:
                return cls.refuses[body[number]]
            cls.noted = json.loads((cls.drive.parent / 'taken-on.json').read_text())
            with (cls.drive.parent / 'delete.lock').open('a') as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    cls.apart = False
                except BlockingIOError:
                    pass
            cls.given.append((service, body))
            cls.added[service, body[number]] = (time.time(), body)
            return ('nothing', None) if body[number] in cls.drops else (201, body)
        if method == 'DELETE' and query['deleteFiles'] == 'true':
            _, body = cls.added.pop((service, int(asked.rsplit('/', 1)[-1]) - 1000))
            shutil.rmtree(cls.drive / body['path'].removeprefix('/data/media/'))
            return {}
        return None

    @classmethod
    def item(cls, id):
        """One film, episode or show by Jellyfin's ID, as its own page has it."""
        found = next((i for i in cls.items() + [{**e, 'Type': 'Episode', 'SeriesId': SHOW} for e in cls.show_episodes()] if i['Id'] == id), None)
        return {'Id': SHOW, 'Type': 'Series', 'ProviderIds': {'Tvdb': '77'}} if id == SHOW else found

    @classmethod
    def show_episodes(cls):
        return [{'Id': item_id(900 + n), 'Name': f'Part {n}', 'ParentIndexNumber': 1, 'IndexNumber': n, 'RunTimeTicks': 1800 * TICKS,
                 'UserData': cls.watched.get(item_id(900 + n), {}), 'MediaSources': [], 'Path': f'/Volumes/Media/tv/A Show/Season 1/Part {n}.mkv',
                 **cls.about.get(n, {})}
                for n in range(1, cls.episodes + 1)]

    @classmethod
    def episode_file(cls, n):
        """Sonarr's file for an episode, with its path, which no reply may carry."""
        return {'id': 400 + n, 'seriesId': 7, 'seasonNumber': 1, 'size': 1_500_000_000, 'path': f'/data/media/tv/A Show/Season 1/Part {n}.mkv',
                'relativePath': f'Season 1/Part {n}.mkv',
                'dateAdded': (datetime.datetime(2026, 11, 1, 10) + datetime.timedelta(days=n - 1)).strftime('%Y-%m-%dT%H:%M:%SZ'),
                'quality': {'quality': {'name': 'WEBDL-2160p', 'resolution': 2160}},
                'mediaInfo': {'videoCodec': 'x265', 'videoDynamicRangeType': 'DV HDR10', 'resolution': '3840x2160', 'audioCodec': 'EAC3 Atmos',
                              'audioChannels': 5.1, 'audioLanguages': 'eng/spa', 'subtitles': 'eng/fre'}}


class Answer(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.body = json.loads(self.rfile.read(int(self.headers.get('Content-Length') or 0)) or 'null')
        path = urllib.parse.urlsplit(self.path)
        service, asked = path.path.lstrip('/').split('/', 1)
        query = dict(urllib.parse.parse_qsl(path.query))
        Services.asked.append((self.command, service, asked))
        if service in Services.down:
            return self.reply(503, {'error': 'down'})
        signed = self.headers.get('Authorization', '')     # The server's key, or a device's own sign-in, which has only its own calls.
        own = f'Token="{DEVICE}"' in signed and asked.startswith(('Users/Me', 'Items/', 'Sessions/', 'UserItems/')) or asked.startswith('QuickConnect/Initiate')
        key = self.headers.get('X-Api-Key') if service != 'jellyfin' else KEY if f'Token="{KEY}"' in signed or own or 'WithQuickConnect' in asked else ''
        if key != KEY:
            return self.reply(401, {'error': 'no key'})
        if self.command == 'POST' and service != 'jellyfin' and self.headers.get('Content-Type') != 'application/json':
            return self.reply(415, {'error': 'not JSON'})     # As the real two answer.
        found = getattr(self, service)(asked, query)
        self.reply(*(found if isinstance(found, tuple) else (404, None) if found is None else (200, found)))

    do_POST = do_DELETE = do_GET

    def reply(self, status, body):
        if status == 'nothing':
            self.close_connection = True
            return
        data = b'' if status == 204 else json.dumps(body).encode()
        self.send_response(status)
        self.send_header('Content-Length', str(len(data)))
        with contextlib.suppress(BrokenPipeError):     # The helper stopped waiting.
            self.end_headers()
            self.wfile.write(data)

    def radarr(self, asked, query):
        if (self.command, asked) == ('GET', 'api/v3/movie'):
            return Services.movies()
        return Services.shared('radarr', self.command, asked, query, self.body)

    def sonarr(self, asked, query):
        if (self.command, asked) == ('GET', 'api/v3/series'):
            return [{'id': 7, 'tvdbId': 77, 'tmdbId': 0, 'title': 'A Show', 'year': 1950, 'images': [], 'genres': [], 'seasons': [],
                     'qualityProfileId': 6, 'path': '/data/media/tv/A Show',
                     'statistics': {'episodeFileCount': Services.episodes, 'sizeOnDisk': Services.episodes * 1000}}
                    ][:Services.own_show] + Services.taken('sonarr')
        if asked == 'api/v3/episode':
            # Each first aired in the evening in America, the next day in UTC.
            return [{'id': 300 + n, 'seasonNumber': 1, 'episodeNumber': n, 'hasFile': n not in Services.fileless,
                     'airDate': str(datetime.date(2001, 3, 1) + datetime.timedelta(days=n)),
                     'airDateUtc': f'{datetime.date(2001, 3, 2) + datetime.timedelta(days=n)}T02:00:00Z',
                     **({} if n in Services.fileless else {'episodeFileId': 400 + n})} for n in range(1, Services.episodes + 1)]
        if asked == 'api/v3/episodefile' and query.get('seriesId') == '7':
            return [Services.episode_file(n) for n in range(1, Services.episodes + 1) if n not in Services.fileless]
        if asked.startswith('api/v3/episodefile/'):
            n = int(asked.rsplit('/', 1)[1]) - 400
            return Services.episode_file(n) if 1 <= n <= Services.episodes and n not in Services.fileless else None
        return Services.shared('sonarr', self.command, asked, query, self.body)

    def jellyfin(self, asked, query):
        method, parts = self.command, asked.split('/')
        if asked == 'Users':
            return [{'Id': USER, 'Policy': {'IsAdministrator': True}}, {'Id': 'd' * 32, 'Policy': {}}]
        if asked == 'Library/VirtualFolders':
            return [{'Name': 'Movies', 'CollectionType': 'movies', 'ItemId': MOVIES}, {'Name': 'TV', 'CollectionType': 'tvshows', 'ItemId': SHOWS},
                    {'Name': 'Music', 'CollectionType': 'music', 'ItemId': MUSIC}]
        if method == 'POST' and parts[0] == 'Items' and parts[2] == 'Refresh':
            Services.looks.append((parts[1], query))
            time.sleep(Services.late)
            return (500, None) if parts[1] in Services.wont else (204, None)
        if parts[0] == 'UserPlayedItems' and method in ('POST', 'DELETE') and query == {'userId': USER}:
            known = [item_id(t) for t in Services.jellyfin] + [e['Id'] for e in Services.show_episodes()]
            if parts[1] not in known:
                return 404, None
            Services.marks.append((method, parts[1]))
            # As the real one: marking gives a date only to what had none.
            before = Services.watched.get(parts[1], {}).get('LastPlayedDate')
            Services.watched[parts[1]] = {'Played': True, 'PlaybackPositionTicks': 0, 'LastPlayedDate': before or stamp(time.time())} if method == 'POST' else {}
            return {}
        if asked == 'Users/Me':
            return {'Id': USER}
        if asked == 'QuickConnect/Initiate':
            return {'Code': '123456', 'Secret': 'made-up-secret'}
        if asked == 'QuickConnect/Authorize':
            return True
        if asked == 'Users/AuthenticateWithQuickConnect':
            return {'AccessToken': DEVICE}
        if asked == 'Sessions/Playing/Stopped':     # It keeps the place, and leaves the date as it is: only a start sets that.
            Services.watched.setdefault(self.body['ItemId'], {})['PlaybackPositionTicks'] = self.body['PositionTicks']
            return 204, None
        if method == 'POST' and parts[0] == 'UserItems' and parts[2] == 'UserData' and query == {'userId': USER}:
            Services.watched.setdefault(parts[1], {}).update(self.body)     # Only what is sent changes.
            return {}
        if method == 'GET' and parts[0] == 'Items' and len(parts) == 2 and query == {'userId': USER}:
            return Services.item(parts[1])
        if asked == 'Items' and query.get('IncludeItemTypes') in ('Movie', 'Movie,Video'):
            # As the real one when it groups movies into collections: the collection comes instead, unless told otherwise.
            return {'Items': Services.items() if 'HasTmdbId' in query or query.get('CollapseBoxSetItems') == 'false' else []}
        if asked == 'Items' and query.get('IncludeItemTypes') == 'Series':
            return {'Items': [{'Id': SHOW, 'Name': 'A Show', 'Type': 'Series', 'ProviderIds': {'Tvdb': '77'}}] + Services.copied('Series')}
        if asked == f'Shows/{SHOW}/Episodes':
            return {'Items': Services.show_episodes()}
        if parts[0] == 'Shows' and parts[2] == 'Episodes':
            return {'Items': Services.copied_episodes(parts[1])}
        return None


def load(home, port):
    url = f'http://127.0.0.1:{port}/'
    settings = {'media': home, 'services': {}, **{name: {'url': url + name, 'key': KEY} for name in ('radarr', 'sonarr', 'jellyfin')},
                **{name: {'url': 'http://127.0.0.1:9', 'key': KEY} for name in ('prowlarr', 'seerr')}}
    Path(home, 'settings.json').write_text(json.dumps(settings))
    os.environ['MEDIA_MANAGER_HOME'] = home
    os.environ.pop('SSH_CONNECTION', None)
    os.environ.pop('MEDIA_MANAGER_CALLER', None)
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('helper_under_test', ROOT / 'server/helper.py')
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    return helper


def run(h):
    S = Services
    replies = []

    def ask(action, **fields):
        reply = h.answer(json.dumps({'action': action, **fields}).encode())
        replies.append(json.dumps(reply, ensure_ascii=False))
        return reply

    def refusal(action, **fields):
        try:
            ask(action, **fields)
        except h.Refused as error:
            return str(error)
        return None

    def film(tmdb, reply=None):
        return next(m for m in (reply or ask('library'))['movies'] if m['tmdbId'] == tmdb)

    looked = lambda: [library for library, _ in S.looks]
    now = time.time()

    # Before anything was ever read, and nothing answers.
    S.down = {'radarr', 'sonarr', 'jellyfin'}
    reply = ask('library')
    check('nothing read yet and nothing answers: no lists, and all three named', reply == {'movies': None, 'shows': None,
          'videos': None, 'errors': ['radarr', 'sonarr', 'jellyfin']}, str(reply))
    S.down = set()

    # An ordinary library.
    S.films = {1: {'file': 'Film 1 Bluray-1080p.mkv', 'added': now - 90 * 86400}, 2: {'file': 'Film 2.mkv', 'added': now - 86400},
               3: {'file': None, 'added': now - 60}}
    S.jellyfin = {1: ['Film 1 Bluray-1080p.mkv'], 2: ['Film 2.mkv']}
    S.watched = {item_id(1): {'PlaybackPositionTicks': 1500 * TICKS, 'LastPlayedDate': stamp(now - 7200)}}
    reply = ask('library')
    check('the library: films with a file, shows, no errors', [m['tmdbId'] for m in reply['movies']] == [1, 2]
          and [s['tvdbId'] for s in reply['shows']] == [77] and reply['errors'] == [], str(reply['errors']))
    check('a film Jellyfin has is ready', all(m['ready'] for m in reply['movies']))
    check('the place in a film, and when it was last played', film(1, reply)['viewing'] == {'position': 1500.0, 'played': False,
          'last': float(int(now - 7200))}, str(film(1, reply)['viewing']))
    check('one never played says so', film(2, reply)['viewing'] == {'position': 0.0, 'played': False, 'last': None}, str(film(2, reply)['viewing']))
    check('the first read has Jellyfin look through its movies and its shows, not its music', looked() == [MOVIES, SHOWS], str(looked()))
    check('it looks for new files, and reads no title anew', S.looks[0][1] == {'metadataRefreshMode': 'Default', 'imageRefreshMode': 'Default'},
          str(S.looks[0][1]))
    kept = (Path(h.STATE) / 'last-library.json').stat().st_mtime_ns
    ask('library')
    check('nothing changed: Jellyfin isn’t asked again, and nothing is written again', len(S.looks) == 2
          and (Path(h.STATE) / 'last-library.json').stat().st_mtime_ns == kept, str(looked()))

    # A film that just finished.
    S.looks.clear()
    S.films[3] = {'file': 'Film 3.mkv', 'added': now - 20}
    reply = ask('library')
    check('a film that just finished, and Jellyfin hasn’t added: not ready, nothing watched', film(3, reply)['ready'] is False
          and film(3, reply)['viewing'] is None and film(1, reply)['ready'] is True)
    check('Jellyfin is asked to look through its movies, and only those', looked() == [MOVIES], str(looked()))
    ask('library')
    check('not asked again while it looks', looked() == [MOVIES], str(looked()))
    looked_at = Path(h.STATE) / 'jellyfin-looked.json'
    old = json.loads(looked_at.read_text())
    old['movies']['at'] -= h.LOOK_AGAIN + 1
    looked_at.write_text(json.dumps(old))
    ask('library')
    check('asked again two minutes later, while the film still isn’t there', looked() == [MOVIES, MOVIES], str(looked()))
    S.jellyfin[3] = ['Film 3.mkv']
    old = json.loads(looked_at.read_text())
    old['movies']['at'] -= h.LOOK_AGAIN + 1
    looked_at.write_text(json.dumps(old))
    check('ready once Jellyfin has it, and Jellyfin is left alone', film(3)['ready'] is True and looked() == [MOVIES, MOVIES], str(looked()))

    # Replaced by a better copy: Jellyfin still has the file that is gone.
    S.films[3] = {'file': 'Film 3 Remux-2160p.mkv', 'added': now - 5}
    S.looks.clear()
    check('replaced by a better copy: not ready until Jellyfin has that one', film(3)['ready'] is False and looked() == [MOVIES], str(looked()))
    S.jellyfin[3] = ['Film 3 Remux-2160p.mkv']
    check('then ready', film(3)['ready'] is True)
    S.jellyfin[3] = ['Film 3 Remux-1080p.mkv', 'Film 3 Remux-2160p.mkv']
    check('ready with the new file as one of two', film(3)['ready'] is True)
    S.films[4] = {'file': unicodedata.normalize('NFC', 'Amélie.mkv'), 'added': now - 5}
    S.jellyfin[4] = [unicodedata.normalize('NFD', 'Amélie.mkv')]
    check('é written as one letter or two is the same file', film(4)['ready'] is True)
    S.films[5] = {'file': 'Film 5.mkv', 'added': now - h.JUST_ADDED - 60}
    check('a film Jellyfin still hasn’t added after an hour isn’t called getting ready', film(5)['ready'] is True)
    del S.films[5]

    # Jellyfin hears, but is too busy to say so in time.
    ask('library')
    S.looks.clear()
    S.films[7] = {'file': 'Film 7.mkv', 'added': now - 5}
    S.jellyfin[7] = ['Film 7.mkv']
    S.late, h.LOOK_ANSWER = 0.6, 0.2
    for _ in range(3):
        ask('library')
    check('slow to answer: not asked to look again at every read', looked() == [MOVIES], str(looked()))
    old = json.loads(looked_at.read_text())
    old['movies']['at'] -= h.LOOK_AGAIN + 1
    looked_at.write_text(json.dumps(old))
    S.late, h.LOOK_ANSWER = 0, 3
    ask('library')
    ask('library')
    check('asked once more two minutes later, and then no more', looked() == [MOVIES, MOVIES], str(looked()))
    S.looks.clear()
    S.wont = {MOVIES}
    del S.films[7], S.jellyfin[7]
    ask('library')
    ask('library')
    check('a library it won’t look through isn’t asked about at every read either', looked() == [MOVIES], str(looked()))
    S.wont = set()

    # A new episode, seen by --warm before any screen opens.
    ask('library')
    S.looks.clear()
    S.episodes = 4
    h.tell_jellyfin()
    check('--warm: a new episode has Jellyfin look through its shows', looked() == [SHOWS], str(looked()))
    ask('library')
    check('and the next read of the library doesn’t ask again', looked() == [SHOWS], str(looked()))
    S.films[6] = {'file': 'Film 6.mkv', 'added': now}
    S.jellyfin[6] = ['Film 6.mkv']
    S.down = {'jellyfin'}
    h.tell_jellyfin()
    S.down = set()
    h.tell_jellyfin()
    check('Jellyfin away when a film finished: asked once it answers', looked() == [SHOWS, MOVIES], str(looked()))

    # One of the three doesn't answer.
    before = ask('library')
    S.looks.clear()
    S.down = {'radarr'}
    S.watched[item_id(1)] = {'PlaybackPositionTicks': 1800 * TICKS, 'LastPlayedDate': stamp(now - 600)}
    reply = ask('library')
    check('Radarr doesn’t answer: its films stay, and it is named', [m['tmdbId'] for m in reply['movies']] == [1, 2, 3, 4, 6]
          and reply['shows'] == before['shows'] and reply['errors'] == ['radarr'], str(reply['errors']))
    check('and the place in a film still comes from Jellyfin', film(1, reply)['viewing']['position'] == 1800.0, str(film(1, reply)['viewing']))
    S.down = {'sonarr'}
    reply = ask('library')
    check('Sonarr doesn’t answer: its shows stay, and it is named', reply['shows'] == before['shows'] and reply['errors'] == ['sonarr'], str(reply['errors']))
    S.down = {'jellyfin'}
    reply = ask('library')
    check('Jellyfin doesn’t answer: places stay as last read, and it is named', film(1, reply)['viewing']['position'] == 1800.0
          and reply['errors'] == ['jellyfin'] and len(reply['movies']) == 5, str(reply['errors']))
    check('and what it had stays ready', all(m['ready'] for m in reply['movies']), str([m['tmdbId'] for m in reply['movies'] if not m['ready']]))
    known = {n: dict(film) for n, film in S.films.items()}
    S.films[8] = {'file': 'Film 8.mkv', 'added': now - 30}
    S.films[4] = {'file': 'Amélie Remux.mkv', 'added': now - 4}
    reply = ask('library')
    check('a film that finishes meanwhile isn’t called ready, nor one replaced by a better copy', film(8, reply)['ready'] is False
          and film(4, reply)['ready'] is False and film(6, reply)['ready'] is True)
    S.films[8]['added'] = now - h.JUST_ADDED - 60
    check('and an hour later it isn’t called getting ready any more', film(8)['ready'] is True)
    S.films = known
    ask('library')
    S.down = {'radarr', 'sonarr', 'jellyfin'}
    reply = ask('library')
    check('none answers: the library as last read, all three named', [m['tmdbId'] for m in reply['movies']] == [1, 2, 3, 4, 6]
          and film(1, reply)['viewing']['position'] == 1800.0 and reply['shows'] == before['shows'] and len(reply['errors']) == 3)
    check('and Jellyfin is asked for nothing', looked() == [], str(looked()))
    kept = (Path(h.STATE) / 'last-library.json').read_text()
    check('it says which release of the helper kept it', json.loads(kept)['release'] == h.RELEASE)
    for broken in ('', '[]', '{"movies": 3, "shows": null}', '{"movies": [1, null]}', f'{{"release": {h.RELEASE}, "movies": [{{"title": "x"}}], "shows": null}}',
                   json.dumps({**json.loads(kept), 'release': h.RELEASE - 1})):
        (Path(h.STATE) / 'last-library.json').write_text(broken)
        reply = ask('library')
        if reply['shows'] is not None or reply['movies'] not in (None, []):
            check('a damaged copy, or another release’s, counts as none', False, broken)
            break
    else:
        check('a damaged copy, or another release’s, counts as none', True)
    (Path(h.STATE) / 'last-library.json').write_text(kept)
    S.down = set()

    # Taking something off Continue Watching.
    check('nothing is off the row to begin with', film(1)['left'] is False and ask('episodes', tvdb=77)['left'] is False)
    ask('leaveWatching', what='movie', id=1)
    reply = ask('library')
    check('a film taken off the row keeps its place', film(1, reply)['left'] is True and film(1, reply)['viewing']['position'] == 1800.0
          and film(2, reply)['left'] is False)
    S.watched[item_id(1)] = {'PlaybackPositionTicks': 2000 * TICKS, 'LastPlayedDate': stamp(time.time() + 5)}
    check('back on it once played again', film(1)['left'] is False)
    S.watched[item_id(901)] = {'Played': True, 'LastPlayedDate': stamp(now - 9000)}
    S.watched[item_id(902)] = {'PlaybackPositionTicks': 60 * TICKS, 'LastPlayedDate': stamp(now - 3000)}
    show = ask('episodes', tvdb=77)
    check('when a show was last played: its latest episode', show['last'] == float(int(now - 3000)) and show['next'] == item_id(902), str(show['last']))
    ask('leaveWatching', what='show', id=77)
    show = ask('episodes', tvdb=77)
    check('a show taken off the row keeps its place', show['left'] is True and show['next'] == item_id(902)
          and next(e for e in show['episodes'] if e['id'] == show['next'])['position'] == 60.0)
    S.watched[item_id(903)] = {'PlaybackPositionTicks': 5 * TICKS, 'LastPlayedDate': stamp(time.time() + 5)}
    check('back on it once an episode is played', ask('episodes', tvdb=77)['left'] is False)
    ask('leaveWatching', what='show', id=1)
    check('a show’s number isn’t a film’s', film(1)['left'] is False)
    (Path(h.STATE) / 'left-watching.json').write_text('[broken')
    check('a damaged list counts as nothing taken off', film(1)['left'] is False)
    ask('leaveWatching', what='movie', id=2)
    check('and is written anew', film(2)['left'] is True)
    check('a show Jellyfin doesn’t have', ask('episodes', tvdb=78) == {'episodes': [], 'next': None, 'show': None, 'last': None, 'left': False})

    # Marking as watched.
    S.marks.clear()
    ask('markWatched', what='movie', id=1, watched=True)
    check('a film marked watched: Jellyfin is told, for the owner', S.marks == [('POST', item_id(1))] and film(1)['viewing']['played'] is True, str(S.marks))
    ask('markWatched', what='movie', id=1, watched=False)
    check('and not watched', S.marks[-1] == ('DELETE', item_id(1)) and film(1)['viewing'] == {'position': 0.0, 'played': False, 'last': None}, str(S.marks))
    ask('markWatched', what='episode', id=item_id(902), watched=True)
    ask('markWatched', what='episode', id=item_id(903), watched=True)
    show = ask('episodes', tvdb=77)
    check('episodes marked watched: the one after them is next', S.marks[-2:] == [('POST', item_id(902)), ('POST', item_id(903))]
          and show['next'] == item_id(904), str(show['next']))

    # Which episode is next, from the one played last. Each is (how it was left, hours ago), Part 1 first.
    def up_next(*left):
        for n, (how, hours) in enumerate(left, 1):
            S.watched[item_id(900 + n)] = {**{'done': {'Played': True}, 'partway': {'PlaybackPositionTicks': 600 * TICKS}, 'opened': {}, 'never': {}}[how],
                                           **({'LastPlayedDate': stamp(now - hours * 3600)} if hours else {})}
        S.episodes = len(left)
        id = ask('episodes', tvdb=77)['next']
        return id and int(id, 16) - 900
    never = ('never', 0)
    for name, wanted, left in (
            ('none played: the first', 1, [never] * 3),
            ('one part way through', 2, [('done', 3), ('partway', 2), never]),
            ('one given up on early doesn’t come back', 4, [('partway', 9), ('done', 3), ('done', 2), never]),
            ('one gone back to does', 1, [('partway', 1), ('done', 3), ('done', 2), never]),
            ('past those already watched', 4, [('done', 1), ('done', 3), ('done', 2), never]),
            ('one opened for a moment doesn’t count', 3, [('opened', 1), ('done', 3), ('partway', 2)]),
            ('watched again: the one after', 2, [('done', 1), ('done', 9), ('done', 8)]),
            ('the last one finished: the first', 1, [('done', 3), ('done', 2), ('done', 1)]),
            ('watched with no dates kept: after the last of them', 3, [('done', 0), ('done', 0), never])):
        found = up_next(*left)
        check('next up, ' + name, found == wanted, str(found))
    S.episodes = 4

    S.watched = {item_id(901): {'Played': True, 'LastPlayedDate': stamp(now - 9000)}}
    ask('leaveWatching', what='show', id=77)
    ask('markWatched', what='episode', id=item_id(902), watched=True)
    show = ask('episodes', tvdb=77)
    check('marking isn’t playing: a show taken off the row stays off', show['left'] is True and show['next'] == item_id(903), str((show['left'], show['next'])))
    S.watched[item_id(903)] = {'PlaybackPositionTicks': 5 * TICKS, 'LastPlayedDate': stamp(time.time() + 5)}
    ask('markWatched', what='episode', id=item_id(904), watched=True)
    check('and one that was played again since stays on', ask('episodes', tvdb=77)['left'] is False)

    # A copy kept on a device, watched there and told later.
    S.watched = {}
    ask('leaveWatching', what='movie', id=2)
    kept = lambda at, position=700.0, id=item_id(2), what='movie': ask('place', what=what, id=id, device='A Phone', position=position, at=at)
    before = time.time() - 60
    check('a place from before it was taken off the row keeps it off', kept(before) == {'position': 700.0, 'played': False,
          'last': float(int(before))} and film(2)['left'] is True, str(S.watched))
    time.sleep(1.1)     # Jellyfin's dates have whole seconds here.
    reply = kept(time.time(), 900.0)
    check('watched on a device since: it is back on the row, and the last thing played', film(2)['left'] is False
          and time.time() - film(2)['viewing']['last'] < 3 and reply['position'] == 900.0, str(film(2)['viewing']))
    check('one watched earlier, but told later, doesn’t move it back', kept(time.time() - 500, 50.0)['position'] == 900.0)
    ahead = kept(time.time() + 9000, 950.0)
    check('a device whose clock is ahead doesn’t date it in the future', ahead['position'] == 950.0 and ahead['last'] <= time.time(), str(ahead))
    ask('markWatched', what='movie', id=2, watched=False)
    check('marked as not watched since: an older place doesn’t bring Resume back', kept(time.time() - 20, 800.0) == {'position': 0.0,
          'played': False, 'last': None}, str(S.watched))
    check('nor does reading the place change anything', kept(time.time(), None)['position'] == 0.0)
    kept(time.time(), 60.0, item_id(901), 'episode')
    check('an episode’s date is its show’s', time.time() - ask('episodes', tvdb=77)['last'] < 3)
    ready = Path(h.READY)
    ready.mkdir(parents=True, exist_ok=True)
    (ready / 'browse-made-up.json').write_text('{}')
    ask('markWatched', what='movie', id=1, watched=True)
    check('Discover’s rows are read anew, for Because You Watched', not (ready / 'browse-made-up.json').exists())
    count = len(S.marks)
    check('a film Jellyfin hasn’t added can’t be marked, and says why', 'hasn’t added this movie yet' in (refusal('markWatched', what='movie', id=5, watched=True) or ''))
    check('an episode that’s gone says so', refusal('markWatched', what='episode', id='f' * 32, watched=True) == 'That is no longer in Jellyfin.')
    wrong = [dict(what='movie', id=item_id(1), watched=True), dict(what='episode', id=1, watched=True), dict(what='book', id=1, watched=True),
             dict(what='movie', id=1, watched=1), dict(what='movie', id=1), dict(what='episode', id='../Items', watched=True)]
    check('anything else is refused, and changes nothing', all(refusal('markWatched', **fields) for fields in wrong) and len(S.marks) == count)
    wrong = [dict(what='book', id=1), dict(what='movie', id=0), dict(what='show', id='77'), dict(what='movie', id=1, extra=1)]
    check('taking off the row too', all(refusal('leaveWatching', **fields) for fields in wrong))

    # An episode's own page.
    S.episodes, S.down = 4, set()
    S.about = {2: {'Overview': 'A long day. ' * 80, 'PremiereDate': '2024-05-06T00:00:00.0000000Z', 'OfficialRating': 'TV-14',
                   'ProviderIds': {'Imdb': 'tt1234567', 'Tvdb': '555'},
                   'People': [{'Name': 'Ana Director', 'Type': 'Director'}, {'Name': 'Ben Writer', 'Type': 'Writer'},
                              {'Name': 'Cleo Writer', 'Type': 'Writer'}, {'Name': 'Ben Writer', 'Type': 'Writer'},
                              {'Name': 'Dev Guest', 'Role': 'The Visitor', 'Type': 'GuestStar'}, {'Name': 'Eli Guest', 'Type': 'GuestStar'},
                              {'Name': 'Fay Regular', 'Role': 'Herself', 'Type': 'Actor'}, {'Name': ' ', 'Type': 'Director'}]},
               3: {'ProviderIds': {'Imdb': 'nm999'}}}
    with contextlib.closing(sqlite3.connect(h.IMDB_RATINGS)) as db:     # IMDb's file, as fetched today.
        db.execute('create table ratings (id integer primary key, rating real not null, votes integer not null)')
        db.execute('insert into ratings values (1234567, 8.4, 2100)')
        db.commit()
    about = ask('episode', id=item_id(902))
    check('an episode’s page: all of what happens in it, when it first aired and its US rating',
          about['overview'] == ('A long day. ' * 80).strip() and about['aired'] == datetime.datetime(2024, 5, 6, tzinfo=datetime.timezone.utc).timestamp()
          and about['certification'] == 'TV-14' and (about['season'], about['number'], about['title']) == (1, 2, 'Part 2'), str(about)[:300])
    check('IMDb’s score for the episode, with its page', about['ratings'] == {'imdb': {'score': 8.4, 'votes': 2100,
          'url': 'https://www.imdb.com/title/tt1234567/', 'reviews': 'https://www.imdb.com/title/tt1234567/reviews/'}, 'rottenTomatoes': None,
          'letterboxd': None}, str(about['ratings']))
    check('who directed and wrote it, once each, and its guest stars with their parts, not the show’s own cast',
          about['directors'] == ['Ana Director'] and about['writers'] == ['Ben Writer', 'Cleo Writer']
          and about['guests'] == [{'name': 'Dev Guest', 'character': 'The Visitor'}, {'name': 'Eli Guest', 'character': ''}], str(about)[-400:])
    check('its file as Sonarr has it, as a film’s', about['file'] == {'size': 1_500_000_000, 'quality': 'WEBDL-2160p', 'label': '4K',
          'video': {'resolution': '3840×2160', 'range': 'Dolby Vision', 'codec': 'HEVC'},
          'audio': {'codec': 'Dolby Digital Plus Atmos', 'channels': '5.1', 'languages': ['eng', 'spa']}, 'subtitles': ['eng', 'fre'],
          'added': datetime.datetime(2026, 11, 2, 10, tzinfo=datetime.timezone.utc).timestamp()}, str(about['file']))
    about = ask('episode', id=item_id(903))
    check('one Jellyfin knows less of: the day Sonarr says it aired there, no score, nobody named',
          about['aired'] == datetime.datetime(2001, 3, 4, tzinfo=datetime.timezone.utc).timestamp() and about['ratings']['imdb'] is None
          and about['directors'] == about['writers'] == about['guests'] == [] and about['overview'] == '' and about['certification'] == '', str(about))
    told, S.about = S.about, {4: {'ParentIndexNumber': 2, 'IndexNumber': 1, 'Path': '/Volumes/Media/tv/A Show/Season 1/Part 3.mkv'}}
    about = ask('episode', id=item_id(904))
    check('numbered otherwise in Jellyfin than in Sonarr: Sonarr’s episode is the one with its file, not its number',
          (about['season'], about['number']) == (2, 1) and about['file']['added'] == datetime.datetime(2026, 11, 3, 10, tzinfo=datetime.timezone.utc).timestamp()
          and about['aired'] == datetime.datetime(2001, 3, 4, tzinfo=datetime.timezone.utc).timestamp(), str(about))
    S.about = {4: {'Path': '/Volumes/Media/tv/A Show/Season 1/Part 4 (copy).mkv'}}
    about = ask('episode', id=item_id(904))
    check('a file Sonarr doesn’t know: nothing of Sonarr’s', about['file'] is None and about['aired'] is None, str(about))
    S.about, S.fileless = told, {3}
    check('one Sonarr has no file for: no file', ask('episode', id=item_id(903))['file'] is None)
    S.down, S.fileless = {'sonarr'}, set()
    about = ask('episode', id=item_id(902))
    check('Sonarr not answering: the rest of the page still comes', about['file'] is None and about['directors'] == ['Ana Director']
          and about['aired'] is not None, str(about)[:200])
    S.down = set()
    check('an episode that’s gone says so', refusal('episode', id='f' * 32) == 'That is no longer in Jellyfin.')
    check('a film isn’t an episode', refusal('episode', id=item_id(1)) == 'That is no longer in Jellyfin.')
    wrong = [dict(id=902), dict(id='../Items'), dict(id='F' * 32), dict(id=item_id(902), extra=1), dict()]
    check('anything else is refused', all(refusal('episode', **fields) for fields in wrong))
    S.about = {}

    everything = '\n'.join(replies)
    check('no path, file name or key in any reply', not any(word in everything for word in ('/data', '/Users', '.mkv', KEY)))


def take_on(h):
    """Titles copied into the folders by hand."""
    S, now = Services, time.time()
    S.films = {n: {'file': f'Film {n}.mkv', 'added': now - n * 86400, 'profile': profile} for n, profile in ((1, 5), (2, 6), (3, 6), (4, 4))}
    S.jellyfin, S.watched, S.episodes = {n: [f'Film {n}.mkv'] for n in S.films}, {}, 1
    S.drive, notes, spring = Path(h.DATA) / 'media', Path(h.STATE) / 'taken-on.json', float(int(now - 200 * 86400))
    usual_profile, looked_up = h.usual_profile, ('GET', 'radarr', 'api/v3/movie/lookup/tmdb')

    def copy(path, since=spring, size=4):
        """A file copied there with the date it had."""
        file = S.drive / path
        file.parent.mkdir(parents=True, exist_ok=True)
        with file.open('wb') as whole:
            whole.truncate(size)
        os.utime(file, (since, since))

    def put(word, number, path, since=spring):
        """A film, or a show's first episode, copied there, which Jellyfin has."""
        copy(path if word == 'Movie' else path + '/Season 1/Part 1.mkv', since)
        S.by_hand.append((word, number, path, since))

    def read(number=None):
        """The notes, by their folders; or the one about a title, by its number."""
        noted = json.loads(notes.read_text())
        return noted if number is None else next((note for note in noted.values() if note['id'] == number), {})

    def run():
        """What each was given in one run, by its number."""
        S.given.clear()
        S.asked.clear()
        h.take_on()
        return [(service, body.get('tmdbId') or body['tvdbId']) for service, body in S.given]

    def dates():
        reply = h.answer(json.dumps({'action': 'library'}).encode())
        return {t.get('tmdbId') or t['tvdbId']: t['added'] for t in reply['movies'] + reply['shows']}

    def a_day_later(number, **changes):
        noted = read()
        for note in noted.values():
            if note['id'] == number:
                note.update(at=note['at'] - h.DAY - 1, **changes)
        notes.write_text(json.dumps(noted))

    (S.drive / 'movies').mkdir(parents=True)
    (S.drive / 'tv').mkdir()
    check('nothing in their folders they don’t know: Jellyfin isn’t asked for anything', run() == []
          and {service for _, service, _ in S.asked} == {'radarr', 'sonarr'}, str(S.asked))

    # Still being copied, then a while later.
    put('Movie', 500, 'movies/Title 500 (1950)/Title.500.1950.1080p.mkv')
    put('Series', 600, 'tv/Title 600')
    check('one copied there a moment ago may not be whole yet, whatever date it has', run() == [], str(S.given))
    h.SETTLED = 0
    found = run()
    check('a film and a show nobody asked for are added, once nothing in their folders has changed for a while',
          found == [('radarr', 500), ('sonarr', 600)], str(found))
    film, show = (dict(S.given)[service] for service in ('radarr', 'sonarr'))
    check('each with the folder it is in, and the quality most of its titles have', (film['path'], show['path']) ==
          ('/data/media/movies/Title 500 (1950)', '/data/media/tv/Title 600') and (film['qualityProfileId'], show['qualityProfileId']) == (6, 6), str(S.given))
    check('not monitored, and without a search: nothing is downloaded in its place', film['monitored'] is False
          and film['addOptions'] == {'searchForMovie': False} and show['monitored'] is False and not any(s['monitored'] for s in show['seasons'])
          and show['addOptions'] == {'monitor': 'none', 'searchForMissingEpisodes': False, 'searchForCutoffUnmetEpisodes': False}, str(S.given))
    check('nor would a later season be, and a film asked for later waits until it is out', show['monitorNewItems'] == 'none'
          and film['minimumAvailability'] == 'released', str(S.given))
    came = dates()
    check('they are in the library, with the date Jellyfin has for them', (came.get(500), came.get(600)) == (spring, spring), str(came))
    check('and the others’ dates are their own', all(came[n] == float(int(S.films[n]['added'])) for n in S.films), str(came))
    walls = h.library_pictures()['posters']
    check('nor are they the newest on the Connect screens’ walls', walls == [f'/poster{n}.jpg' for n in (1, 2, 3, 4, 500, 600)], str(walls))
    reply = h.answer(json.dumps({'action': 'library'}).encode())
    check('ready to play', all(m['ready'] for m in reply['movies']))
    check('no path or file name of theirs in the library', not any(word in json.dumps(reply) for word in ('/data', '/Volumes', '.mkv')))
    check('nothing is asked for twice', run() == [])
    (S.drive / 'movies/Title 500 (1950)/Title.500.1950.1080p.mkv').rename(S.drive / 'movies/Title 500 (1950)/Better.mkv')
    check('a better copy in its place has its own date', dates()[500] >= int(now))
    (S.drive / 'movies/Title 500 (1950)/Better.mkv').rename(S.drive / 'movies/Title 500 (1950)/Title.500.1950.1080p.mkv')
    at, body = S.added['radarr', 500]
    S.added['radarr', 500] = at + 5 * 3600, body
    check('and so has one asked for later, though its file is called the same', dates()[500] >= int(now))
    S.added['radarr', 500] = at, body

    # What isn't one of theirs.
    put('Movie', 501, 'movies/Two Films/One.mkv')
    put('Movie', 502, 'movies/Two Films/Other.mkv')
    put('Movie', 509, 'movies/One and a Stranger/One.mkv')
    put('Movie', None, 'movies/One and a Stranger/Other.mkv')
    put('Movie', None, 'movies/A Stranger/It.mkv')
    put('Movie', 503, 'movies/Title 503 1984 1920x1080/Title.503.mkv')
    put('Movie', 511, 'movies/Title 511/Title.511.1984.2160p.mkv')
    put('Movie', 514, 'movies/Title 514 (1948)/Title.514.mkv')
    put('Movie', 504, 'movies/Title 504/Title.504.mkv')
    S.never['radarr'] = [504]
    put('Movie', 505, 'movies/Title 505/Title.505.mkv')
    (S.drive / 'movies/Title 505/Title.505.mkv').rename(S.drive / 'movies/Title 505/Another.mkv')     # Since Jellyfin looked.
    copy('movies/Nobody Knows/x.mkv')
    put('Movie', 513, 'movies/Title 513/Title.513.mkv')
    S.merged[513] = 1
    put('Movie', 2, 'movies/Film 2 again/Film.2.mkv')
    put('Series', 601, 'tv/Shows/Title 601')
    (S.drive / 'tv/Title 603').mkdir()
    put('Series', 603, 'tv/Title 603')
    (S.drive / 'tv/Title 603/Season 1/Part 1.mkv').unlink()
    found = run()
    check('not two films in one folder, also when Jellyfin can’t say what the other one is, nor one whose file is gone, one they '
          'have or were told never to add, one Jellyfin doesn’t know, one that is looked up as another, or a show further in', found == [], str(found))
    check('nor one whose name has another year: that is noted, and it isn’t looked up again today', all('1984' in read(number)['error']
          for number in (503, 511)) and '1948' in read(514)['error'] and looked_up in S.asked and run() == [] and looked_up not in S.asked, str(read()))
    S.years.update({1917: 2019, 2049: 2017})
    put('Movie', 1917, 'movies/Title 1917/Title.1917.mkv')
    put('Movie', 2049, 'movies/Title 2049 (2017) 2160p/Title.2049.mkv')
    put('Movie', 530, 'movies/Title 530 1920x1080/Title.530.mkv')
    put('Movie', 531, 'movies/Title 531 (1951)/Title.531.mkv')
    put('Movie', 532, 'movies/Title 532 (1950) Restored 2011/Title.532.mkv')
    put('Movie', 516, 'movies/Title 517/Title.516.mkv')
    (S.drive / 'movies/Title 517/Title.516.mkv').unlink()     # Jellyfin doesn't know yet that it is another now.
    put('Movie', 517, 'movies/Title 517/Title.517.mkv')
    check('a year that is part of its title doesn’t count, nor does the picture’s width, and it can be a year out, or one of two; '
          'nor does a film that was in the folder before', sorted(run()) == [('radarr', number) for number in (517, 530, 531, 532, 1917, 2049)], str(S.given))

    # Anything in the folder that may be another title's, whether Jellyfin has listed it or not.
    alone = {'movies/Title 540/Title.540.mkv': 540, 'movies/Title 541/Title.541.mkv': 541, 'movies/Title 542/Title.542.mkv': 542,
             'movies/Title 543/Title.543.mkv': 543, 'movies/Title 544/Title.544.mkv': 544, 'movies/Title 546/Title.546.mkv': 546,
             'movies/Title 539/Title.539.mkv': 539, 'movies/Title 548/Title.548.mkv': 548, 'movies/Title 548/Shorts/Another Film.mkv': 549}
    for path, number in alone.items():
        put('Movie', number, path)
    copy('movies/Title 540/Another Film.mp4')
    copy('movies/Title 541/Another (1960)/Film.AVI')
    copy('movies/Title 542/Another Film.iso')
    copy('movies/Title 543/Title.543.sample.mkv')
    copy('movies/Title 543/Featurettes/How It Was Made.mkv', size=h.LARGE)
    copy('movies/Title 543/Featurettes/Pictures.zip', size=h.LARGE)
    copy('movies/Title 543/Title.543-trailer.mp4')
    copy('movies/Title 543/Subs/2_English.srt')
    copy('movies/Title 543/._Title.543.mkv')
    copy('movies/Title 544/Title 544 - Another Film.mkv')     # Called like that, it comes as a version of the first.
    S.versions[544] = ['movies/Title 544/Title 544 - Another Film.mkv']
    put('Movie', 545, 'elsewhere/Title.545.1080p.mkv')
    copy('movies/Title 545/Title.545.2160p.mkv')
    S.versions[545] = ['movies/Title 545/Title.545.2160p.mkv']
    for part in range(3):
        copy(f'movies/Title 546/Another Film/another.r0{part}', size=h.LARGE // 3 + 1)
    copy('movies/Title 539/Closed/Another Film.mkv')
    for number in range(610, 616):
        put('Series', number, f'tv/Title {number}')
    S.by_hand[-3] = ('Series', 613, 'elsewhere/Title 613', spring)     # Jellyfin has that one, and not the one in Sonarr's folder.
    copy('elsewhere/Title 613/Season 1/Part 1.mkv')
    copy('tv/Title 613/Season 1/Part 2.mkv')
    copy('tv/Title 610/Season 2/Part 1.mkv')
    copy('tv/Title 611/Season 2/Unlisted.mkv')
    copy('tv/Title 612/Another Show 1/Part 1.mkv')     # The same number, as it goes by.
    copy('tv/Title 614/Film.mkv')
    copy('tv/Title 615/Another Show/Season 2/Part 1.mkv')
    S.unseen, S.unknown, look = {'Unlisted.mkv'}, {'Film.mkv'}, os.scandir

    def closed(folder='.'):
        if Path(folder).name == 'Closed':
            raise PermissionError(errno.EACCES, 'Permission denied')
        return look(folder)
    os.scandir = closed
    found = run()
    os.scandir = look
    left = {539: 'a folder that can’t be read', 540: 'another film', 541: 'one in a folder in there', 542: 'a disc image',
            544: 'one that comes as a version of it', 546: 'an archive in parts', 548: 'one that Jellyfin knows among the shorts',
            611: 'an episode Jellyfin hasn’t listed', 612: 'another show', 613: 'another library’s show', 614: 'a film',
            615: 'another show with other seasons'}
    for number, other in left.items():
        check(f"left alone, as Delete would take both: a {'film' if number < 600 else 'show'}’s folder with {other} in it",
              number not in {id for _, id in found} and not read(number), str(found))
    check('its own are a sample, a trailer, the folders for extras, subtitles and what a Mac leaves beside a file; and one whose other '
          'version is elsewhere is added, like a show with two seasons', found == [('radarr', 543), ('radarr', 545), ('sonarr', 610)], str(found))
    (S.drive / 'movies/Title 540/Another Film.mp4').unlink()
    check('once the other is gone, it is added', run() == [('radarr', 540)], str(S.given))
    came = dates()
    check('either version of a film has the date Jellyfin has for it', came[545] == spring, str(came))

    # Another way to write the folder's name, and a refusal.
    put('Movie', 506, 'movies/' + unicodedata.normalize('NFC', 'Amélie (1950)') + '/Discs/Film.mkv')
    S.by_hand[-1] = ('Movie', 506, 'movies/' + unicodedata.normalize('NFD', 'Amélie (1950)') + '/Discs/Film.mkv', spring)
    put('Movie', 507, 'movies/Title 507/Title.507.mkv')
    S.refuses[507] = (400, [{'errorMessage': 'No room'}])
    put('Movie', 508, 'movies/Title 508/Title.508.mkv')
    found = run()
    check('é written as one letter or two is the same folder, a file further in counts, and one that is refused doesn’t stop the rest',
          sorted(found) == [('radarr', 506), ('radarr', 508)], str(found))
    check('what it was refused with is noted', '400' in read(507)['error'] and 'No room' in read(507)['error'])
    put('Movie', 507, 'movies/Title 507 again/Title.507.mkv', spring - 86400)
    run()
    check('one in two folders isn’t looked up again today for either', run() == [] and looked_up not in S.asked, str(S.asked))
    S.refuses.clear()
    a_day_later(507)
    check('and it’s tried again the next day, for one of them', run() == [('radarr', 507)], str(S.given))
    run()
    check('whose date it has', dates()[507] == spring, str(dates()))
    put('Movie', 515, 'movies/Title 515/Title.515.mkv')
    notes.write_text(json.dumps({**read(), '/data/media/movies/Title 515': {**read(507), 'id': 515, 'at': time.time() + 9 * h.DAY, 'error': 'No room'}}))
    check('also one refused while the clock was ahead', run() == [('radarr', 515)], str(S.given))

    # Moved by Radarr.
    (S.drive / 'movies/Title 508').rename(S.drive / 'movies/Title 508 (1950)')
    S.added['radarr', 508][1]['path'] += ' (1950)'
    run()
    check('one whose folder Radarr gave another name keeps its date', dates()[508] == spring, str(dates()))

    # Removed from Radarr.
    del S.added['radarr', 500], S.added['radarr', 507]
    check('one removed from Radarr that kept its files stays out, also when there are two of it', run() == [], str(S.given))
    folder = S.drive / 'movies/Title 500 (1950)'
    (S.drive / 'movies').rename(S.drive / 'away')
    run()
    (S.drive / 'movies').mkdir()     # The empty folder a drive is seen in, while it is away.
    run()
    (S.drive / 'movies').rmdir()
    (S.drive / 'away').rename(S.drive / 'movies')
    check('and still does once the drive was away', run() == [] and read(500), str(S.given))
    folder.rename(S.drive / 'Kept')
    shutil.copytree(S.drive / 'Kept', folder)
    check('and when all of it was moved to another drive', run() == [] and read(500), str(S.given))
    shutil.rmtree(folder)
    run()
    check('once its folder is gone, it is forgotten', not read(500), str(read(500)))
    (S.drive / 'Kept').rename(folder)
    check('so it is a new one when it is there again', run() == [('radarr', 500)], str(S.given))
    h.make_plan = lambda what, id: {'what': what, 'id': id, 'digest': '1', 'hashes': [], 'radarr': id + 1000}
    h.delete('movie', 500, '1')
    copy('movies/Title 500 (1950)/Title.500.1950.1080p.mkv')
    check('and so is one that was deleted in the apps and copied there again at once', run() == [('radarr', 500)], str(S.given))
    put('Movie', 518, 'movies/Title 518/Title.518.mkv')
    h.usual_profile = lambda app, _: app == 'radarr' and h.forget_taken('movie', 500) or 6     # Deleted here.
    check('one deleted while a run is at the others isn’t noted again', run() == [('radarr', 518)] and not read(500), str(read(500)))
    h.usual_profile = usual_profile
    check('nothing could be deleted while one was being added', S.apart)
    put('Movie', 519, 'movies/Title 519/Title.519.mkv')
    with (Path(h.STATE) / 'delete.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        check('nor is one added while something is being deleted', run() == [], str(S.given))
    check('but it is after that', run() == [('radarr', 519)], str(S.given))

    # Cut off, or never answered.
    put('Movie', 520, 'movies/Title 520/Title.520.mkv')
    put('Movie', 521, 'movies/Title 521/Title.521.mkv')
    S.drops = {520}
    found = run()
    check('an answer that never comes ends the run', found == [('radarr', 520)] and read(520).get('error'), str(found))
    check('its note says so from before it was asked for: cut off there, it is tried again',
          S.noted['/data/media/movies/Title 520']['error'] == 'Not finished', str(S.noted))
    S.drops, roots = set(), S.roots
    S.roots = lambda service: []     # As when it was the only one they didn't know.
    run()
    S.roots = roots
    check('as it was there after all, it counts as added', read(520) and 'error' not in read(520), str(read(520)))
    check('and the others don’t wait a day for it', run() == [('radarr', 521)], str(S.given))
    del S.added['radarr', 520]
    a_day_later(520)
    check('so it stays out once it is removed', run() == [], str(S.given))
    a_day_later(521, error='Not finished')
    del S.added['radarr', 521]
    check('one that wasn’t there is added a day later', run() == [('radarr', 521)], str(S.given))
    put('Movie', 522, 'movies/Title 522/Title.522.mkv')
    put('Movie', 523, 'movies/Title 523/Title.523.mkv')
    S.refuses[522] = (503, {'message': 'The film database is away'})
    check('nor is the rest asked for while the two have nothing to look them up in', run() == [] and not read(523), str(S.given))
    S.refuses.clear()
    check('and it is next time', run() == [('radarr', 523)], str(S.given))

    # Time, and services that don't answer.
    put('Movie', 570, 'movies/Title 570/Title.570.mkv')
    put('Series', 602, 'tv/Title 602')
    h.TAKE_ON = -1
    check('it ends when its time is up', run() == [] and not S.asked, str(S.asked))
    h.TAKE_ON, real, late = 60, h.time, time.time() + 61
    h.usual_profile = lambda *_: setattr(h, 'time', types.SimpleNamespace(time=lambda: late)) or 6     # The time is up here.
    check('also in between', run() == [], str(S.given))
    h.time, h.usual_profile = real, usual_profile
    S.down = {'radarr'}
    check('Radarr doesn’t answer: Sonarr is given its shows all the same', run() == [('sonarr', 602)], str(S.given))
    S.down = {'jellyfin'}
    check('Jellyfin doesn’t answer: nothing is added', run() == [], str(S.given))
    S.down = set()
    check('and it is once they do', run() == [('radarr', 570)], str(S.given))

    # All of them gone at once.
    kept, noted = (S.films, S.own_show, S.added, S.by_hand), read()
    S.films, S.own_show, S.added = {}, False, {}
    shows = {number for word, number, _, _ in S.by_hand if word == 'Series'} - {600}
    S.by_hand = [title for title in S.by_hand if title[1] not in shows]
    notes.write_text(json.dumps({path: note for path, note in noted.items() if note['id'] not in shows}))
    S.refuses[518] = (503, {'message': 'Not just now'})
    found = run()
    S.refuses.clear()
    more = run()
    check('a Radarr with no titles at all is a new one, and is given them again, also those a run didn’t get to', len(found) > 5 and len(more) > 2
          and all(service == 'radarr' for service, _ in found + more) and not set(found) & set(more), f'{found} {more}')
    check('but a show that was the only one stays out', read(600) and ('sonarr', 600) not in found + more, str(found))
    refused = {path: note for path, note in noted.items() if note.get('error')}
    S.added, S.by_hand = {}, [title for title in S.by_hand if title[1] in {note['id'] for note in refused.values()}]
    notes.write_text(json.dumps(refused))
    check('one with none at all isn’t asked again today for those it refused', len(refused) > 2 and run() == [] and looked_up not in S.asked, str(S.asked))
    S.films, S.own_show, S.added, S.by_hand = kept
    notes.write_text(json.dumps(noted))

    # Notes that can't be read, or that say something else.
    put('Movie', 590, 'movies/Title 590/Title.590.mkv')
    added, came, at = dict(S.added), dates(), '/data/media/movies/Title '
    sound = {'kind': 'movie', 'id': 508, 'at': S.added['radarr', 508][0], 'files': ['Title.508.mkv'], 'added': 5}
    notes.write_text(json.dumps({at + '508': sound}))
    check('a date that was noted is the one it has', dates()[508] == 5, str(dates()))
    for broken in ('', '[]', '[' * 100_000, '{"a": 3}', '{"a": {}}', *(json.dumps({at + '508': {**sound, **wrong}}) for wrong in (
            {'kind': []}, {'id': []}, {'at': 'x'}, {'at': float('nan')}, {'files': 5}, {'added': 'x'}, {'added': float('nan')}))):
        notes.write_text(broken)
        reply = h.answer(json.dumps({'action': 'library'}).encode())
        now_dated = {t.get('tmdbId') or t['tvdbId']: t['added'] for t in reply['movies'] + reply['shows']}
        fits = not reply['errors'] and now_dated.keys() == came.keys() and all(at >= spring for number, at in now_dated.items() if number != 77)
        if not fits or ('radarr', 590) not in run():
            check('damaged notes count as none', False, broken + str(reply['errors']) + str(now_dated) + str(S.given))
            break
        S.added = dict(added)
    else:
        check('damaged notes count as none', True)


def main():
    home = tempfile.mkdtemp(prefix='watching-checks-')
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Answer)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        helper = load(home, server.server_port)
        run(helper)
        take_on(helper)
    finally:
        server.shutdown()
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/watching.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/watching.json')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
