#!/usr/bin/env python3
"""One reply per screen and the copies the helper keeps ahead (`screen`, `ready/`, --warm, --again), checked on
server/helper.py with every service made up, changing nothing real:

    tests/ready.py

It loads the helper from this checkout with a temporary state folder (MEDIA_MANAGER_HOME) holding a made-up
settings.json whose services all point at a closed port, and swaps each call the screens make for a fake that takes a
fifth of a second, so nothing leaves this machine. Runs anywhere Python 3 does, in a few seconds. Each check is printed
with PASS or FAIL, and all of them are saved in results/ready-checks.json; it exits 1 if any fails.

What is checked:
- `screen` gives each screen's answers with the call it stands for, read at the same time, not one after another.
- Kept copies: a second screen within a copy's fresh time asks nothing for it again; an older copy is answered at once
  and read again in the background, at most once a minute; a copy past its longest age isn't answered.
- A ratings page or a logo rides along only once it has been read ahead.
- `abouts` gives the ratings pages read ahead for a list of titles, reading nothing, and refuses a bad list.
- Pulled down (fresh), what is kept is read anew.
- A request, a delete and playing to the end drop the copies they change.
- Each Discover title's request state (`title`) is read ahead by --warm once a quarter of an hour, and rides along with
  Discover while under half an hour old; a request drops that title's.
- The book library: answered from its copy for two minutes, a day-old copy answered while it is read again, a failed
  read keeping the last good one, and a refusal when there is none.
- Requests' titles and posters kept, so Seerr is asked only for the list the next time.
- Requests made at the same moment are sent one after another, and none is lost.
- --warm quick reads only the pictures and the books; --warm reads ahead every ratings page and logo once a day, and has
  Radarr and Sonarr given the titles they don't know (which tests/watching.py checks).
- --again reads only the kinds of call that are kept.
- A copy of Discover's rows depends on the services hidden from it.
- Refusals: unknown screens, the same screen twice, a wrong `fresh`.
"""
import concurrent.futures
import fcntl
import importlib.util
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
CLOSED = 'http://127.0.0.1:9'
BOOK_IDS = ['aaaaaaaa-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000002']


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def load(home):
    settings = {'media': home, 'services': {}, 'audiobookshelf': {'url': CLOSED, 'login': {}},
                **{name: {'url': CLOSED, 'key': 'made-up'} for name in ('jellyfin', 'radarr', 'sonarr', 'prowlarr', 'seerr')}}
    Path(home, 'settings.json').write_text(json.dumps(settings))
    os.environ['MEDIA_MANAGER_HOME'] = home
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('helper_under_test', ROOT / 'server/helper.py')
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    return helper


def main():
    home = tempfile.mkdtemp(prefix='ready-checks-')
    try:
        run(load(home))
    finally:
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/ready-checks.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/ready-checks.json')
    sys.exit(1 if failed else 0)


def run(h):
    asked, again = [], []

    def fake(name, reply):
        def answer(**fields):
            asked.append(name)
            time.sleep(0.2)
            return json.loads(json.dumps(reply))
        return answer
    replies = {
        'serverInfo': {'parts': ['books']},
        'library': {'movies': [{'tmdbId': 11}, {'tmdbId': 12}], 'shows': [{'tvdbId': 3, 'owned': 2, 'tmdbId': 9},
                                                                          {'tvdbId': 4, 'owned': 0, 'tmdbId': 10}]},
        'services': {'services': []}, 'pictures': {'pictures': {}}, 'downloads': {'downloads': [], 'warnings': []},
        'browse': {'featured': [{'type': 'movie', 'id': 5}], 'trending': [{'type': 'tv', 'id': 7}],
                   'because': [{'results': [{'type': 'movie', 'id': 8}]}]},
        'requests': {'requests': [], 'looking': []}, 'genres': {'movie': [], 'tv': []},
        'bookLibrary': {'books': [{'id': i} for i in BOOK_IDS] + [{'id': 'not an item'}]},
        'bookAbout': {'description': 'Made up.'}, 'episodes': {'episodes': []},
        'about': {'ratings': {'live': 1}}, 'movieLogo': {'logo': None},
    }
    for action, reply in replies.items():
        h.ACTIONS[action] = (fake(action, reply), h.ACTIONS[action][1])
    h.server_parts = lambda: ['movies', 'shows', 'books']
    h.kept_preferences = lambda: ({}, 0)
    h.hidden_services = lambda: ''
    own_read_again = h.read_again
    h.read_again = lambda request: again.append(request)
    ask = lambda request: h.answer(json.dumps(request).encode())
    everything = {'action': 'screen', 'names': ['home', 'library', 'discover', 'books'], 'fresh': False}

    # The first screen: everything read, at the same time.
    started = time.time()
    reply = ask(everything)
    took = time.time() - started
    calls = sorted(json.dumps([a['action'], a['fields']]) for a in reply['answers'])
    wanted = sorted(json.dumps(c) for c in [
        ['serverInfo', {}], ['library', {}], ['services', {}], ['pictures', {}], ['downloads', {}], ['browse', {}], ['requests', {}],
        ['genres', {}], ['bookLibrary', {}], ['episodes', {'tvdb': 3}],
        *[['bookAbout', {'id': i}] for i in BOOK_IDS]])
    check('screen gives each screen\'s answers with their calls', calls == wanted, f'{len(calls)} answers')
    check('the first answers are read at the same time, then the second', took < 1.0, f'{took:.2f} s for 14 calls of 0.2 s')
    check('only owned shows get episodes, only real book ids a page',
          asked.count('episodes') == 1 and asked.count('bookAbout') == 2, f'{asked.count("episodes")} and {asked.count("bookAbout")}')
    check('a ratings page or logo not yet read ahead is left out', 'about' not in asked and 'movieLogo' not in asked)
    check('opening a screen is noted for the front door', h.ASKED.exists())

    # Within a copy's fresh time, nothing kept is asked again.
    asked.clear()
    ask(everything)
    kept = {'browse', 'genres', 'pictures'}
    check('a second screen asks nothing kept again', not kept & set(asked), ', '.join(sorted(set(asked))))
    check('the library, services and episodes are read live each time',
          {'library', 'services', 'episodes', 'serverInfo'} <= set(asked))
    check('Home\'s reply carries the downloads list, read live each time', asked.count('downloads') == 1)
    check('no background read while copies are fresh', again == [], str(again))

    # Older than fresh: answered at once, and read again in the background.
    path = h.copy_path('pictures', {})
    copy = json.loads(path.read_text())
    copy['at'] -= 3 * 60
    path.write_text(json.dumps(copy))
    asked.clear()
    ask({'action': 'pictures'})
    check('a copy past its fresh time is answered at once', 'pictures' not in asked)
    check('and read again in the background', again == [{'action': 'pictures'}], str(again))
    copy['at'] -= h.DAY
    path.write_text(json.dumps(copy))
    asked.clear()
    ask({'action': 'pictures'})
    check('a copy past its longest age is read live', asked == ['pictures'], str(asked))

    # The helper's own read_again: once a minute at most for the same call.
    started_again = []
    real_popen = h.subprocess.Popen
    h.subprocess.Popen = lambda args, **options: started_again.append(args)
    try:
        own_read_again({'action': 'browse'})
        own_read_again({'action': 'browse'})
        own_read_again({'action': 'genres'})
    finally:
        h.subprocess.Popen = real_popen
    check('read_again starts helper.py --again once a minute per call',
          [a[-2:] for a in started_again] == [['--again', '{"action": "browse"}'], ['--again', '{"action": "genres"}']],
          str([a[-1] for a in started_again]))

    # Ratings pages and logos ride along once read ahead.
    h.keep_copy(h.copy_path('about', {'type': 'movie', 'id': 5}), {'ratings': {'kept': 1}})
    h.keep_copy(h.copy_path('movieLogo', {'tmdb': 11}), {'logo': 'tmdb:/made-up.png'})
    asked.clear()
    reply = ask({'action': 'screen', 'names': ['discover', 'library'], 'fresh': False})
    extra = {(a['action'], json.dumps(a['fields'])): a['data'] for a in reply['answers'] if a['action'] in ('about', 'movieLogo')}
    check('a ratings page read ahead rides along with Discover',
          extra.get(('about', '{"type": "movie", "id": 5}')) == {'ratings': {'kept': 1}})
    check('a logo read ahead rides along, one not read ahead doesn\'t',
          list(k for k in extra if k[0] == 'movieLogo') == [('movieLogo', '{"tmdb": 11}')])
    check('neither is read live for a screen', 'about' not in asked and 'movieLogo' not in asked)
    check('Discover alone brings no books', not any(a['action'] == 'bookLibrary' for a in reply['answers']))
    check('no title\'s request state rides along before it is read ahead', not any(a['action'] == 'title' for a in reply['answers']))
    h.keep_copy(h.copy_path('title', {'type': 'movie', 'id': 5}), {'canRequest': True, 'seasons': []})
    old = h.copy_path('title', {'type': 'tv', 'id': 7})
    h.keep_copy(old, {'canRequest': False})
    copy = json.loads(old.read_text())
    copy['at'] -= h.TITLE_COPY + 60
    old.write_text(json.dumps(copy))
    reply = ask({'action': 'screen', 'names': ['discover'], 'fresh': False})
    titles = {json.dumps(a['fields'], sort_keys=True): a['data'] for a in reply['answers'] if a['action'] == 'title'}
    check('a title\'s request state read ahead rides along with Discover, one over half an hour old doesn\'t',
          titles == {'{"id": 5, "type": "movie"}': {'canRequest': True, 'seasons': []}}, str(titles))

    # A page's ratings, read ahead for the apps to keep: kept copies only.
    stale = h.copy_path('about', {'type': 'tv', 'id': 7})
    h.keep_copy(stale, {'ratings': {'old': 1}})
    copy = json.loads(stale.read_text())
    copy['at'] -= 2 * h.DAY
    stale.write_text(json.dumps(copy))
    asked.clear(), again.clear()
    reply = ask({'action': 'abouts', 'titles': [['movie', 5], ['tv', 7], ['movie', 99]]})
    got = {(a['type'], a['id']): a['about'] for a in reply['abouts']}
    check('abouts gives the ratings pages read ahead, as kept', got == {('movie', 5): {'ratings': {'kept': 1}},
                                                                       ('tv', 7): {'ratings': {'old': 1}}}, str(got))
    check('abouts reads nothing now, nor again in the background', asked == [] and again == [], f'{asked} {again}')
    for bad, why in [([], 'an empty list'), ([['movie', 1]] * 121, 'more than 120'), ([['person', 1]], 'a person'),
                     ([['movie', '5']], 'an id that isn\'t a number'), ([{'type': 'movie', 'id': 5}], 'a title that isn\'t a pair')]:
        try:
            ask({'action': 'abouts', 'titles': bad})
            check(f'abouts refuses {why}', False)
        except h.Refused:
            check(f'abouts refuses {why}', True)

    # Pulled down: kept answers read anew.
    asked.clear()
    ask({'action': 'screen', 'names': ['discover'], 'fresh': True})
    check('pulled down, Discover\'s rows and genres are read anew', {'browse', 'genres'} <= set(asked), ', '.join(sorted(asked)))
    h.REFRESHING = False

    # A copy of Discover's rows depends on the services hidden from it.
    plain = h.copy_path('browse', {})
    h.hidden_services = lambda: 'netflix'
    check('hiding a service makes a different copy of Discover\'s rows', h.copy_path('browse', {}) != plain)
    h.hidden_services = lambda: ''

    # Changes drop the copies they change.
    h.seerr_call = lambda *args, **options: (None, {'ok': True})
    ask({'action': 'pictures'})
    check('browse is kept before a request', h.copy_path('browse', {}).exists())
    h.keep_copy(h.copy_path('title', {'type': 'movie', 'id': 603}), {'canRequest': True})
    h.request('movie', 603, [])
    check('a request drops Discover\'s rows', not h.copy_path('browse', {}).exists())
    check('and that title\'s request state, not the others\'', not h.copy_path('title', {'type': 'movie', 'id': 603}).exists()
          and h.copy_path('title', {'type': 'movie', 'id': 5}).exists())
    check('and keeps the rest', h.copy_path('pictures', {}).exists() and h.copy_path('genres', {}).exists())
    ask({'action': 'browse'})
    h.drop_copies('browse', 'pictures', 'title')
    check('a delete\'s drop forgets Discover\'s rows, the pictures and the request states',
          not h.copy_path('browse', {}).exists() and not h.copy_path('pictures', {}).exists()
          and not h.copy_path('title', {'type': 'movie', 'id': 5}).exists())
    ask({'action': 'browse'})
    h.matching = lambda *args: None
    h.jellyfin_key = lambda: 'made-up'
    h.jellyfin_user = lambda key: 'made-up'
    h.signed_in = lambda key, user, device: (device, 'made-up')
    h.jellyfin = lambda *args, **options: {}
    h.played('movie', 'a' * 32, 'a' * 32, 'a' * 32, 10.0, 10.0, False, False, 'phone')
    check('playing part way keeps Discover\'s rows', h.copy_path('browse', {}).exists())
    h.played('movie', 'a' * 32, 'a' * 32, 'a' * 32, 10.0, 10.0, False, True, 'phone')
    check('playing to the end drops them (Because You Watched)', not h.copy_path('browse', {}).exists())

    # --again: only the calls that are kept.
    asked.clear()
    h.again(json.dumps({'action': 'genres'}))
    h.again(json.dumps({'action': 'delete', 'what': 'movie', 'id': 1}))
    h.again('not json')
    check('--again reads a kept call anew and nothing else', asked == ['genres'], str(asked))
    h.REFRESHING = False

    books(h)
    names(h)
    in_turn(h)
    warming(h, asked)

    # Refusals.
    for bad, why in [(['nowhere'], 'an unknown screen'), (['home', 'home'], 'the same screen twice'), ([], 'no screen'),
                     ([{}], 'a screen that isn\'t a name')]:
        try:
            ask({'action': 'screen', 'names': bad, 'fresh': False})
            check(f'refuses {why}', False)
        except h.Refused:
            check(f'refuses {why}', True)
    try:
        ask({'action': 'screen', 'names': ['home'], 'fresh': 1})
        check('refuses a fresh that isn\'t true or false', False)
    except h.Refused:
        check('refuses a fresh that isn\'t true or false', True)


def books(h):
    log, state = [], {'fail': False}

    def items(progress=None):
        log.append('audiobookshelf')
        if state['fail']:
            raise OSError('down')
        return []
    h.audiobookshelf_items = items
    h.read_again = lambda request: log.append('again:' + request['action'])
    h.LIBRARY_CACHE.unlink(missing_ok=True)
    h.book_library()
    check('the book library is read when nothing is kept', log == ['audiobookshelf'], str(log))
    log.clear()
    h.book_library()
    check('and answered from its copy for two minutes', log == [], str(log))
    copy = json.loads(h.LIBRARY_CACHE.read_text())
    copy['time'] -= 600
    h.LIBRARY_CACHE.write_text(json.dumps(copy))
    log.clear()
    h.book_library()
    check('a copy ten minutes old is answered and read again in the background', log == ['again:bookLibrary'], str(log))
    log.clear()
    h.REFRESHING, state['fail'] = True, True
    h.book_library()
    kept = json.loads(h.LIBRARY_CACHE.read_text())['time']
    check('a failed read keeps the last good copy', kept < time.time() - 500 and log == ['audiobookshelf'], str(log))
    h.REFRESHING = False
    copy['time'] -= 2 * h.DAY
    h.LIBRARY_CACHE.write_text(json.dumps(copy))
    try:
        h.book_library()
        check('two days old and failing: refused, as before', False)
    except h.Refused:
        check('two days old and failing: refused, as before', True)


def names(h):
    log = []

    class Api:
        def get(self, path):
            log.append(path.split('?')[0])
            if path.startswith('/request'):
                return {'results': [{'id': 1, 'type': 'movie', 'status': 2, 'media': {'tmdbId': 603, 'status': 3}},
                                    {'id': 2, 'type': 'tv', 'status': 2, 'media': {'tmdbId': 1399, 'tvdbId': 5, 'status': 5},
                                     'seasons': [{'seasonNumber': 1}]}],
                        'pageInfo': {'results': 2}}
            if path.startswith('/movie/'):
                return {'id': int(path.split('/')[-1]), 'title': 'Made Up', 'releaseDate': '1999-03-31', 'posterPath': '/m.jpg'}
            return {'id': int(path.split('/')[-1]), 'name': 'Made Up Show', 'firstAirDate': '2011-04-17', 'posterPath': '/s.jpg'}

    class App:
        api = Api()
    h.seerr = lambda: App()
    h.selector_jobs = lambda: []
    first = h.requests()
    titles = sorted(r.get('title') for r in first['requests'])
    check('requests show each title\'s name', titles == ['Made Up', 'Made Up Show'], str(titles))
    log.clear()
    h.requests()
    check('the next time Seerr is asked only for the list', log == ['/request'], str(log))


def in_turn(h):
    """Three + pressed in a row: Seerr takes one request at a time, and none may be lost."""
    going, together, asked = [], [], []

    class Seerr:
        def get(self, path):
            return {'id': int(path.split('/')[-1]), 'title': 'Made Up'}

        def post(self, path, request):
            going.append(1)
            together.append(len(going))
            time.sleep(0.3)
            going.pop()
            asked.append(request['mediaId'])
            return 201, {'id': 1, 'status': 2}
    app = h.Application(Seerr(), h.STATE / 'seerr-in-turn.lock')
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        said = list(pool.map(lambda id: app.request({'type': 'movie', 'id': id})[1]['outcome'], (1, 2, 3)))
    check('three requests at once: each waits for the one before it, and all three are sent',
          said == ['requested'] * 3 and sorted(asked) == [1, 2, 3] and max(together) == 1, str((said, asked, together)))
    h.REQUEST_WAIT = 0.1
    with open(app.lock_path, 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        status, reply = app.request({'type': 'movie', 'id': 4})
    check('one that waited too long says it failed, not that it is asked for', reply['outcome'] == 'failed' and 4 not in asked, str(reply))

    waiting = h.STATE / 'made-up.waiting'     # Touched while a page waits for a site, which a sweep makes room for.
    waiting.touch()
    os.utime(waiting, (time.time() + 3600,) * 2)
    started = time.time()
    with h.site_turn('made-up', wait=60, gap=0) as turn:
        check('a page that waited before the clock was set back doesn’t hold up a sweep', turn and time.time() - started < 2)


def warming(h, asked):
    log = []
    real_piece, real_library = h.piece, h.book_library
    h.piece = lambda action, fields, only_kept=False: log.append(action)
    h.book_library = lambda: log.append('bookLibrary')
    h.take_on = lambda: log.append('takeOn')     # tests/watching.py checks that one.
    h.warm(True)
    check('--warm quick reads the pictures and the books only', sorted(log) == ['bookLibrary', 'pictures'], str(sorted(log)))
    h.piece, h.book_library = real_piece, real_library

    log.clear()
    h.REFRESHING = False
    h.book_library = lambda: {}
    h.keep_copy(h.copy_path('about', {'type': 'movie', 'id': 9}), {'kept': 1})
    for name in ('about-', 'movieLogo-'):
        for path in h.READY.glob(name + '*'):
            if 'about' in name and path == h.copy_path('about', {'type': 'movie', 'id': 9}):
                continue
            path.unlink()
    h.ACTIONS['library'] = (lambda: {'movies': [{'tmdbId': 8}, {'tmdbId': 9}], 'shows': [{'tmdbId': 6}]}, {})
    h.about = lambda kind, id: log.append(f'about {kind} {id}') or {'ratings': {}}
    h.movie_logo = lambda tmdb: log.append(f'logo {tmdb}') or {'logo': None}
    h.title = lambda kind, id: log.append(f'title {kind} {id}') or {'canRequest': True, 'id': id}
    asked.clear()
    h.warm(False)
    read = sorted(line for line in log if line.startswith('title'))
    check('--warm reads each Discover title\'s request state', read == ['title movie 5', 'title movie 8', 'title tv 7'], str(read))
    check('and keeps it for the sheet', h.copy_path('title', {'type': 'tv', 'id': 7}).exists())
    abouts = [line for line in log if line.startswith('about')]
    # Discover's rows (read anew: 5, tv 7, 8) then the library (8, 9, tv 6); 9 was read today.
    check('--warm reads ahead each title\'s ratings once, skipping one kept today',
          abouts == ['about movie 5', 'about tv 7', 'about movie 8', 'about tv 6'], str(abouts))
    check('--warm reads ahead the library\'s logos', [l for l in log if l.startswith('logo')] == ['logo 8', 'logo 9'])
    check('--warm gives Radarr and Sonarr the titles they don\'t know', log.count('takeOn') == 1)
    check('--warm reads Discover\'s rows, genres and requests anew', {'browse', 'genres', 'requests', 'pictures'} <= set(asked),
          ', '.join(sorted(set(asked))))
    log.clear()
    h.warm(False)
    check('a second --warm within a quarter of an hour reads no request state again', not [l for l in log if l.startswith('title')], str(log))
    check('a second --warm the same day reads no ratings page or logo again',
          not [line for line in log if line.startswith(('about', 'logo'))], str(log))
    aged = h.copy_path('title', {'type': 'tv', 'id': 7})
    copy = json.loads(aged.read_text())
    copy['at'] -= h.TITLE_READ + 60
    aged.write_text(json.dumps(copy))
    log.clear()
    h.warm(False)
    check('one read over a quarter of an hour ago is read again', [l for l in log if l.startswith('title')] == ['title tv 7'], str(log))
    h.REFRESHING = False


if __name__ == '__main__':
    main()
