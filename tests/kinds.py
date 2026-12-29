#!/usr/bin/env python3
"""A server for some kinds of media, checked on server/setup.py and server/helper.py with every service made up,
changing nothing real:

    tests/kinds.py

Setup asks what the server is for, movies, TV shows and books, and sets up only what those need: Radarr for movies,
Sonarr for shows, Jellyfin, Seerr and Bazarr for either, Audiobookshelf for books, and Prowlarr, the front door and
qBittorrent for any. A kind left out later is stopped and kept. The helper says which kinds the server is for, and
leaves the rest out of what it answers. Runs anywhere Python 3 does, in a few seconds. Each check is printed with PASS or
FAIL, and all of them are saved in results/kinds.json; it exits 1 if any fails.

What is checked:
- setup: the kinds as last answered (all three for a server set up before setup asked), what each needs, the
  questions in Terminal (one each, at least one) and from the setup window (checked; none given keeps them), and a
  whole run with every service made up: for books alone, movies alone, all three, and shows after all three, which
  stops what movies and books brought and keeps it.
- setup's services: Jellyfin makes only the chosen kinds' libraries; Prowlarr switches off the link to an app whose kind
  went and on again when it's back; Seerr links an app chosen after it was set up, and nothing else; Bazarr follows only
  the chosen apps, at its first start and through its API after; the folders are the chosen kinds'; compose.yml starts
  each kind's containers by its profile.
- the helper: it starts for a server without Jellyfin, Radarr, Sonarr or Seerr; serverInfo's media and parts name the
  kinds (an older server's settings, with none named, are for every kind they have); a call for movies and shows is
  refused on a server for books alone, naming them; the library is empty, with nothing counted as not answering, for a
  kind the server isn't for; Discover's lists leave out the other kind's titles; services and media checks leave out
  the kinds' services the server isn't for.
"""
import builtins
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile

# The one password setup gives every service, made up. Short and plain, as a secrets scanner reads a long one beside
# the word password as a real one.
GIVEN = 'made-up'

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
CLOSED = 'http://127.0.0.1:9'


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def load(path, name):
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Stopped(Exception):
    pass


# Setup

def setup_kinds(setup):
    saved = {}
    setup.answers, setup.remember = (lambda: dict(saved)), (lambda **found: saved.update(found))
    check('a server set up before setup asked is for all three kinds', setup.chosen_kinds() == ['movies', 'shows', 'books'],
          str(setup.chosen_kinds()))
    saved['kinds'] = ['books', 'movies']
    check('the kinds as answered, in setup’s order', setup.chosen_kinds() == ['movies', 'books'], str(setup.chosen_kinds()))
    saved['kinds'] = ['music']
    check('kinds setup doesn’t know count as none given', setup.chosen_kinds() == ['movies', 'shows', 'books'],
          str(setup.chosen_kinds()))
    needs = {kind: setup.needed([kind]) for kind in ('movies', 'shows', 'books')}
    check('movies need Jellyfin, Radarr, Seerr and Bazarr', needs['movies'] == {'jellyfin', 'radarr', 'seerr', 'bazarr'},
          str(needs['movies']))
    check('shows need Jellyfin, Sonarr, Seerr and Bazarr', needs['shows'] == {'jellyfin', 'sonarr', 'seerr', 'bazarr'},
          str(needs['shows']))
    check('books need Audiobookshelf and Shelfmark', needs['books'] == {'audiobookshelf', 'shelfmark'}, str(needs['books']))
    check('Prowlarr and the front door are every server’s', not {'prowlarr', 'front door'} & setup.ALL_NEEDED,
          str(setup.ALL_NEEDED))
    check('the kinds in words', [setup.in_words(k) for k in (['books'], ['movies', 'books'], ['movies', 'shows', 'books'])]
          == ['books', 'movies and books', 'movies, TV shows and books'])

    def asked(typed, before):
        said, questions = [], []
        answers = iter(typed)
        setup.say = lambda text='': said.append(text)
        setup.ask = lambda question, default='': questions.append(question) or next(answers)
        return setup.ask_kinds(before), questions, said
    kinds, questions, said = asked(['n', 'no', 'y'], ['movies', 'shows', 'books'])
    check('Terminal asks each kind in turn, and takes the answers', kinds == ['books']
          and questions == ['Movies? [Y/n]', 'TV shows? [Y/n]', 'Books? [Y/n]'], f'{kinds} {questions}')
    kinds, questions, _ = asked(['', '', ''], ['shows'])
    check('Return keeps each kind’s answer from before', kinds == ['shows']
          and questions == ['Movies? [y/N]', 'TV shows? [Y/n]', 'Books? [y/N]'], f'{kinds} {questions}')
    kinds, questions, said = asked(['n', 'n', 'n', 'y', '', 'n'], ['shows'])
    check('none chosen asks again', kinds == ['movies', 'shows'] and 'Choose at least one.' in said
          and len(questions) == 6, f'{kinds} {said}')


def setup_window(setup, home):
    saved = {}
    setup.answers, setup.remember = (lambda: dict(saved)), (lambda **found: saved.update(found))
    setup.output = lambda *command: 'Made-Up Mac'

    def stop(text, step=None):
        raise Stopped(text)
    setup.stop = stop
    for name, given, kept, stops in (('books alone', ['books'], ['books'], False),
                                     ('in another order', ['books', 'shows'], ['shows', 'books'], False),
                                     ('none given', None, None, False), ('an empty list', [], None, True),
                                     ('a kind setup doesn’t know', ['music'], None, True), ('not a list', 'movies', None, True)):
        saved.clear()
        answers = Path(home, 'answers.json')
        answers.write_text(json.dumps({'media': home, 'name': 'Made-Up Mac', 'vpn': None, 'tvs': False,
                                       **({} if given is None else {'kinds': given})}))
        setup.ANSWERS = answers
        try:
            setup.given_answers()
            stopped = None
        except Stopped as error:
            stopped = str(error)
        if stops:
            check(f'the setup window’s answers, {name}: setup stops and says why', stopped and 'what the server is for' in stopped,
                  str(stopped))
        else:
            check(f'the setup window’s answers, {name}: kept as {kept}', not stopped and saved.get('kinds') == kept,
                  f'{saved} {stopped}')


class Run:
    """setup.py's main() with every service and step made up, noting what it set up."""

    def __init__(self, setup, home, kinds, installed=()):
        self.setup, self.home, self.done, self.events = setup, Path(home), [], []
        self.saved = {'kinds': kinds, 'installed': {name: '1' for name in installed}}
        self.settings = {}
        media = self.home / 'Media'
        media.mkdir(exist_ok=True)
        agents = self.home / 'Library/LaunchAgents'
        agents.mkdir(parents=True, exist_ok=True)
        for name in installed:     # Each service set up before has its LaunchAgent.
            (agents / f'local.media-manager.{name}.plist').write_text('made up')
        note = self.done.append
        setup.SECONDS = dict(SECONDS)
        setup.answers, setup.remember = (lambda: dict(self.saved)), (lambda **found: self.saved.update(found))
        setup.questions = lambda: (media, 'Made-Up Mac', None)
        setup.event = lambda step, state, detail='', **more: self.events.append((step, state, more))
        setup.say = lambda text='': None
        for name in ('checks', 'media_check', 'sign_in', 'weekly_update', 'install_helper'):
            setattr(setup, name, lambda *a, name=name, **k: None)
        setup.free = lambda services: note(('free', tuple(sorted(services))))
        setup.password, setup.APP, setup.tunnel = (lambda: GIVEN), True, (lambda: False)
        setup.brew = lambda *packages, cask=False: note(('brew', packages))
        setup.saved_settings = lambda: dict(self.settings)
        setup.write_settings = lambda settings: self.settings.update(json.loads(json.dumps(settings, default=str)))
        setup.jellyfin = lambda password, key, kinds: note(('jellyfin', tuple(kinds))) or {'url': CLOSED, 'key': 'jf'}
        setup.servarr = lambda app, key, password: note((app,)) or (f'launchd:{app}', {'url': CLOSED, 'key': f'{app}-key'})
        setup.prowlarr_apps = lambda key, keys: note(('prowlarr apps', tuple(sorted(keys))))
        setup.bazarr = lambda password, key, keys: note(('bazarr', tuple(sorted(keys)))) or 'launchd:bazarr'
        setup.seerr = lambda password, keys, media: note(('seerr', tuple(sorted(keys)))) or ('launchd:seerr', {'url': CLOSED, 'key': 's'})
        setup.audiobookshelf = lambda password: note(('audiobookshelf',)) or ('launchd:audiobookshelf', {'url': CLOSED})
        setup.shelfmark = lambda password, key, prowlarr_key, media: note(('shelfmark', prowlarr_key)) or (
            'launchd:shelfmark', {'url': CLOSED, 'key': key})
        setup.touches = lambda settings, media, downloads, kinds: note(('touches', tuple(kinds)))
        setup.finish = lambda secret, downloads, name, port=None: note(('finish',))
        setup.stop_agent = lambda service: note(('stopped', service))
        setup.AGENTS = agents
        setup.main()

    def did(self, *step):
        return step in self.done

    def first(self, name):
        return next((step for step in self.done if step[0] == name), None)


SECONDS = {}


def setup_runs(setup, home):
    global SECONDS
    SECONDS = dict(setup.SECONDS)
    books = Run(setup, tempfile.mkdtemp(dir=home), ['books'])
    check('setup for books alone: Audiobookshelf, Prowlarr with no app to link, and the books folder',
          books.did('audiobookshelf') and books.did('prowlarr') and books.did('prowlarr apps', ())
          and books.did('touches', ('books',)), str(books.done))
    check('setup for books alone: Shelfmark, after Prowlarr, with its key',
          books.did('shelfmark', 'prowlarr-key') and books.done.index(('shelfmark', 'prowlarr-key')) > books.done.index(('prowlarr',)),
          str(books.done))
    check('setup for books alone: no Jellyfin, Radarr, Sonarr, Seerr or Bazarr',
          not any(books.first(name) for name in ('jellyfin', 'radarr', 'sonarr', 'seerr', 'bazarr')), str(books.done))
    check('setup for books alone: Homebrew installs no Bazarr Python or unar, and uv and Python 3.14 for Shelfmark',
          books.first('brew') == ('brew', ('node@22', 'ffmpeg', 'qrencode', 'uv', 'python@3.14')), str(books.first('brew')))
    check('setup for books alone: their ports are checked, and only theirs',
          books.did('free', ('audiobookshelf', 'shelfmark')), str(books.first('free')))
    unneeded = {step for step, state, more in books.events if state == 'skipped' and more.get('unneeded')}
    check('setup for books alone: the others’ steps are marked unneeded for the window',
          unneeded == {'jellyfin', 'radarr', 'sonarr', 'seerr', 'bazarr'}, str(sorted(unneeded)))
    check('setup for books alone: and left out of the progress', not {'jellyfin', 'seerr', 'allow.jellyfin'} & setup.SECONDS.keys()
          and 'audiobookshelf' in setup.SECONDS and 'allow.shelfmark' in setup.SECONDS, str(sorted(setup.SECONDS)))
    check('setup for books alone: settings say so, and list only the services set up',
          books.settings.get('kinds') == ['books']
          and set(books.settings['services']) == {'prowlarr', 'audiobookshelf', 'shelfmark'},
          str(books.settings.get('services')))
    check('setup for books alone: the window’s first step is Prowlarr’s',
          next(e for e in books.events if e[1] == 'running' and e[0] != 'checks')[0] == 'prowlarr', str(books.events[:8]))

    movies = Run(setup, tempfile.mkdtemp(dir=home), ['movies'])
    check('setup for movies alone: Jellyfin with a Movies library, Radarr, Prowlarr linked to Radarr',
          movies.did('jellyfin', ('movies',)) and movies.did('radarr') and movies.did('prowlarr apps', ('radarr',)),
          str(movies.done))
    check('setup for movies alone: Seerr and Bazarr with Radarr alone',
          movies.did('seerr', ('radarr',)) and movies.did('bazarr', ('radarr',)), str(movies.done))
    check('setup for movies alone: no Sonarr, Audiobookshelf or Shelfmark',
          not movies.first('sonarr') and not movies.first('audiobookshelf') and not movies.first('shelfmark'), str(movies.done))
    check('setup for movies alone: Homebrew installs no uv or Python 3.14', 'uv' not in movies.first('brew')[1],
          str(movies.first('brew')))

    every = Run(setup, tempfile.mkdtemp(dir=home), ['movies', 'shows', 'books'])
    check('setup for all three: everything, as before setup asked',
          all(every.first(name) for name in ('jellyfin', 'radarr', 'sonarr', 'prowlarr', 'bazarr', 'seerr', 'audiobookshelf',
                                             'shelfmark'))
          and every.did('prowlarr apps', ('radarr', 'sonarr')) and every.did('seerr', ('radarr', 'sonarr'))
          and every.did('touches', ('movies', 'shows', 'books')) and not every.first('stopped'), str(every.done))

    later = Run(setup, tempfile.mkdtemp(dir=home), ['shows'],
                installed=('jellyfin', 'radarr', 'sonarr', 'prowlarr', 'bazarr', 'seerr', 'audiobookshelf', 'shelfmark'))
    stopped = {step[1] for step in later.done if step[0] == 'stopped'}
    check('shows alone after all three: Radarr, Audiobookshelf and Shelfmark are stopped',
          stopped == {'radarr', 'audiobookshelf', 'shelfmark'}, str(sorted(stopped)))
    agents = Path(later.home / 'Library/LaunchAgents')
    left = sorted(p.name.split('.')[2] for p in agents.glob('local.media-manager.*.plist'))
    check('shows alone after all three: and kept from starting at login, the rest as they were',
          left == ['bazarr', 'jellyfin', 'prowlarr', 'seerr', 'sonarr'], str(left))
    check('shows alone after all three: Prowlarr, Seerr and Bazarr follow Sonarr alone',
          later.did('prowlarr apps', ('sonarr',)) and later.did('seerr', ('sonarr',)) and later.did('bazarr', ('sonarr',)),
          str(later.done))


class Api:
    """A made-up service API: answers by (method, path), and notes what was sent."""

    def __init__(self, answers):
        self.answers, self.sent = answers, []

    def __call__(self, url, body=None, method=None, headers=None, form=False, opener=None):
        method = method or ('POST' if body is not None else 'GET')
        path = re.sub(r'^http://127\.0\.0\.1:\d+', '', url)
        if method != 'GET':
            self.sent.append((method, path, body, headers))
        answer = self.answers.get((method, path), self.answers.get(path))
        return answer(body) if callable(answer) else json.loads(json.dumps(answer)) if answer is not None else {}


def setup_services(setup, home):
    # Radarr's and Sonarr's Prism profile, which tests/quality.py checks: here only which app Seerr is linked to.
    setup.download_profile = lambda app, key: {'id': 1, 'name': 'Prism'}
    links = lambda radarr, sonarr: [{'id': n, 'implementation': name, 'syncLevel': level, 'fields': []}
                                    for n, (name, level) in enumerate((('Radarr', radarr), ('Sonarr', sonarr)), 1) if level]
    api = setup.api = Api({'/api/v1/applications': links('fullSync', 'fullSync')})
    setup.prowlarr_apps('made-up', {'radarr': 'r'})
    check('Prowlarr: the link to Sonarr is switched off when shows go, by forceSave, and Radarr’s left alone',
          [(m, p, b['syncLevel']) for m, p, b, _ in api.sent] == [('PUT', '/api/v1/applications/2?forceSave=true', 'disabled')],
          str([s[:2] for s in api.sent]))
    api = setup.api = Api({'/api/v1/applications': links('disabled', None),
                           '/api/v1/applications/schema': [{'implementation': 'Sonarr', 'fields': [{'name': 'apiKey'}]}]})
    setup.prowlarr_apps('made-up', {'radarr': 'r', 'sonarr': 's'})
    check('Prowlarr: Radarr’s link on again when movies come back, and Sonarr linked',
          [(m, p) for m, p, _, _ in api.sent] == [('PUT', '/api/v1/applications/1?forceSave=true'), ('POST', '/api/v1/applications')]
          and api.sent[0][2]['syncLevel'] == 'fullSync', str([s[:2] for s in api.sent]))
    api = setup.api = Api({'/api/v1/applications': links('fullSync', 'disabled')})
    setup.prowlarr_apps('made-up', {'radarr': 'r'})
    check('Prowlarr: a run again with nothing changed changes nothing', api.sent == [], str(api.sent))

    setup.jellyfin_info = lambda: {'StartupWizardCompleted': True}
    api = setup.api = Api({'/Library/VirtualFolders': [], '/System/Configuration': {'QuickConnectAvailable': True}})
    setup.jellyfin_setup(GIVEN, 'made-up', None, ['shows', 'books'])
    made = [p for m, p, _, _ in api.sent if p.startswith('/Library/VirtualFolders?')]
    check('Jellyfin: a Shows library alone for shows and books', len(made) == 1 and 'name=Shows' in made[0], str(made))

    settings = Path(setup.DATA, 'seerr/settings.json')
    settings.parent.mkdir(parents=True, exist_ok=True)
    settings.write_text(json.dumps({'main': {'apiKey': 'seerr-key'}}))
    setup.ready = lambda name, url, seconds=300: None
    test = {'profiles': [{'id': 4, 'name': 'Any'}]}
    api = setup.api = Api({'/api/v1/settings/public': {'initialized': True}, '/api/v1/settings/radarr': [{'id': 0}],
                           ('GET', '/api/v1/settings/sonarr'): [], '/api/v1/settings/sonarr/test': test,
                           ('GET', '/api/v1/settings/jellyfin/library'): [{'id': 'a', 'enabled': True}, {'id': 'b', 'enabled': False}]})
    setup.seerr_setup(GIVEN, {'radarr': 'r', 'sonarr': 's'}, {'radarr': '/m/movies', 'sonarr': '/m/shows'})
    sent = [(m, p) for m, p, _, _ in api.sent]
    check('Seerr: Sonarr linked when shows are chosen after it was set up, with its key, and the new library on',
          sent == [('POST', '/api/v1/settings/jellyfin/library/sync'), ('PUT', '/api/v1/settings/jellyfin/library/b'),
                   ('POST', '/api/v1/settings/sonarr/test'), ('POST', '/api/v1/settings/sonarr')]
          and all(h == {'X-Api-Key': 'seerr-key'} for _, _, _, h in api.sent)
          and api.sent[-1][2]['activeDirectory'] == '/m/shows', str(sent))
    api.sent.clear()
    setup.seerr_setup(GIVEN, {'radarr': 'r'}, {'radarr': '/m/movies'})
    check('Seerr: nothing sent when what’s chosen is linked', api.sent == [], str(api.sent))

    made = setup.bazarr_settings(GIVEN, 'made-up', {'radarr': 'r'})
    check('Bazarr’s first settings: Radarr followed, Sonarr not', made['general']['use_radarr'] is True
          and made['general']['use_sonarr'] is False and made['radarr']['apikey'] == 'r' and 'sonarr' not in made, str(made['general']))
    api = setup.api = Api({'/api/system/settings': {'general': {'use_radarr': True, 'use_sonarr': False}}})
    setup.bazarr_apps('made-up', {'radarr': 'r'})
    check('Bazarr: nothing sent when it follows what’s chosen', api.sent == [], str(api.sent))
    setup.bazarr_apps('made-up', {'radarr': 'r', 'sonarr': 's'})
    form = api.sent[-1][2] if api.sent else {}
    check('Bazarr: Sonarr followed once shows are chosen, through its API',
          form.get('settings-general-use_sonarr') == 'true' and form.get('settings-sonarr-apikey') == 's'
          and form.get('settings-sonarr-port') == 8989 and form.get('settings-sonarr-series_sync_on_live') == 'true'
          and api.sent[-1][3] == {'X-API-KEY': 'made-up'}, str(form))

    api = setup.api = Api({'/api/v3/rootfolder': [], '/Library/VirtualFolders': []})
    setup.folders({'radarr': {'key': 'r'}, 'sonarr': {'key': 's'}, 'jellyfin': {'key': 'j'}},
                  {'shows': Path('/m/shows')}, ('radarr', 'sonarr', 'jellyfin'))
    sent = [(p, b) for _, p, b, _ in api.sent]
    check('folders: Sonarr’s root folder and the Shows library’s, for shows alone',
          sent == [('/api/v3/rootfolder', {'path': '/m/shows'}),
                   ('/Library/VirtualFolders/Paths?refreshLibrary=true', {'Name': 'Shows', 'PathInfo': {'Path': '/m/shows'}})],
          str(sent))

    compose = (ROOT / 'server/compose.yml').read_text()
    profiles = dict(re.findall(r'\n  ([a-z-]+):\n(?:    [^\n]*\n)*?    profiles: \[([^\]]*)\]', compose))
    check('compose.yml starts each kind’s containers by its profile',
          profiles == {'jellyfin': 'movies, shows', 'radarr': 'movies', 'sonarr': 'shows', 'bazarr': 'movies, shows',
                       'seerr': 'movies, shows', 'audiobookshelf': 'books', 'shelfmark': 'books', 'gluetun': 'downloads',
                       'qbittorrent': 'downloads', 'port-sync': 'downloads'}, str(profiles))


# The helper

def setup_shelfmark(setup):
    environment = setup.shelfmark_environment('sm-key', 'prowlarr-key', GIVEN, Path('/m/books'), Path('/d/sm'))
    check('Shelfmark: on 127.0.0.1, with its own accounts and setup’s key, and no first-run wizard',
          environment['FLASK_HOST'] == '127.0.0.1' and environment['FLASK_PORT'] == '8084'
          and environment['AUTH_METHOD'] == 'builtin' and environment['SHELFMARK_API_KEY'] == 'sm-key'
          and environment['ONBOARDING'] == 'false', str({k: environment[k] for k in ('FLASK_HOST', 'AUTH_METHOD')}))
    check('Shelfmark: Prowlarr’s sites, qBittorrent, and no direct downloads',
          environment['PROWLARR_ENABLED'] == 'true' and environment['PROWLARR_API_KEY'] == 'prowlarr-key'
          and environment['PROWLARR_TORRENT_CLIENT'] == 'qbittorrent' and environment['QBITTORRENT_URL'] == setup.QBITTORRENT
          and environment['DIRECT_DOWNLOAD_ENABLED'] == 'false', '')
    check('Shelfmark: books and audiobooks each in a folder of their author, in books/, its settings in its data folder',
          environment['INGEST_DIR'] == '/m/books' and environment['CONFIG_DIR'] == '/d/sm'
          and environment['FILE_ORGANIZATION'] == environment['FILE_ORGANIZATION_AUDIOBOOK'] == 'organize', '')

    def refused(body):
        raise setup.urllib.error.HTTPError('http://127.0.0.1:8084/api/auth/login', 401, 'Unauthorized', {}, None)
    setup.ready = lambda *a, **k: None
    api = setup.api = Api({('POST', '/api/auth/login'): {'success': True}})
    made = setup.shelfmark_admin(GIVEN, 'sm-key')
    check('Shelfmark: an admin that signs in is left as it is',
          [s[:2] for s in api.sent] == [('POST', '/api/auth/login')]
          and made == {'url': setup.SHELFMARK_URL, 'key': 'sm-key', 'login': {'username': 'admin', 'password': GIVEN},
                       'sources': {'ebook': 'prowlarr', 'audiobook': 'prowlarr'}}, str(made))
    api = setup.api = Api({('POST', '/api/auth/login'): refused, '/api/admin/users': []})
    setup.shelfmark_admin(GIVEN, 'sm-key')
    check('Shelfmark: the first time, its admin is made with setup’s key and the one password',
          api.sent[-1] == ('POST', '/api/admin/users', {'username': 'admin', 'password': GIVEN, 'role': 'admin'},
                           {'X-Api-Key': 'sm-key'}), str(api.sent[-1:]))
    api = setup.api = Api({('POST', '/api/auth/login'): refused, '/api/admin/users': [{'id': 3, 'username': 'admin'}]})
    setup.shelfmark_admin(GIVEN, 'sm-key')
    check('Shelfmark: an admin whose password isn’t the one is given it again',
          api.sent[-1][:3] == ('PUT', '/api/admin/users/3', {'password': GIVEN, 'role': 'admin'}), str(api.sent[-1:]))


def helper_for(home, name, settings):
    folder = Path(tempfile.mkdtemp(dir=home))
    Path(folder, 'settings.json').write_text(json.dumps({'media': str(folder), 'services': {}, **settings}))
    os.environ['MEDIA_MANAGER_HOME'] = str(folder)
    return load(ROOT / 'server/helper.py', f'helper_{name}')


def made_up(*names):
    return {name: {'url': CLOSED, 'key': 'made-up'} for name in names}


def helper_kinds(home):
    books = helper_for(home, 'books', {**made_up('prowlarr'), 'audiobookshelf': {'url': CLOSED, 'login': {}},
                                       'kinds': ['books'], 'services': {'prowlarr': 'launchd:local.media-manager.prowlarr',
                                                                        'audiobookshelf': 'launchd:local.media-manager.audiobookshelf'}})
    info = books.server_info()
    check('the helper starts for books alone, without Jellyfin, Radarr, Sonarr or Seerr', True)
    check('books alone: serverInfo’s media and parts say books', info['media'] == ['books'] and 'books' in info['parts']
          and not {'movies', 'shows', 'smallerCopies'} & set(info['parts']), str(info))
    for action in ('browse', 'search', 'requests', 'library'):
        try:
            reply = books.answer(json.dumps({'action': action, **({'query': 'x'} if action == 'search' else {})}))
            outcome = reply
        except books.Refused as refused:
            outcome = str(refused)
        if action == 'library':
            check('books alone: the library is empty, and nothing counts as not answering',
                  isinstance(outcome, dict) and outcome.get('movies') == [] and outcome.get('shows') == []
                  and outcome.get('videos') == [] and outcome.get('errors') == [], str(outcome))
        else:
            check(f'books alone: {action} is refused, naming movies and TV shows', outcome == f'{books.server_name()} doesn’t have movies or TV shows.',
                  str(outcome))
    probes = [row['service'] for row in books.media(wait=1)['media']]
    check('books alone: the media check asks the helper and Audiobookshelf alone', probes == ['helper', 'audiobookshelf'], str(probes))
    check('a Shelfmark set up by hand: ebooks through Prowlarr, audiobooks from AudiobookBay, as before',
          books.SOURCES == {'ebook': 'prowlarr', 'audiobook': 'audiobookbay'}, str(books.SOURCES))
    shelf = helper_for(home, 'shelf', {**made_up('prowlarr'), 'audiobookshelf': {'url': CLOSED, 'login': {}}, 'kinds': ['books'],
                                       'shelfmark': {'url': CLOSED, 'login': {}, 'sources': {'ebook': 'prowlarr', 'audiobook': 'prowlarr'}}})
    check('a Shelfmark setup set up: both through Prowlarr', shelf.SOURCES == {'ebook': 'prowlarr', 'audiobook': 'prowlarr'},
          str(shelf.SOURCES))
    asked = []
    shelf.shelfmark = lambda: (lambda path, data=None, method=None: asked.append(path) or {'success': True})
    found = {row['service']: row['state'] for row in shelf.media(wait=2)['media']}
    check('books with Shelfmark: the media check asks Shelfmark to check books/, as setup’s Allow step does',
          found.get('shelfmark') == 'ok' and asked == ['/api/settings/downloads/action/test_destination'], f'{found} {asked}')
    shelf.shelfmark = lambda: (lambda path, data=None, method=None: {'success': False, 'message': 'Permission denied'})
    found = {row['service']: row['state'] for row in shelf.media(wait=2)['media']}
    check('…and a Shelfmark that can’t write there is refused', found.get('shelfmark') == 'refused', str(found))
    check('books alone: Server Details lists Prowlarr and Audiobookshelf, and no Jellyfin',
          list(books.SERVICES) == ['prowlarr', 'audiobookshelf'] and books.VIDEO is False, str(list(books.SERVICES)))
    check('books alone: What’s Missing asks no Radarr or Sonarr', books.MANAGERS == {} and books.APPS == {})

    movies = helper_for(home, 'movies', {**made_up('prowlarr', 'radarr', 'jellyfin', 'seerr'), 'kinds': ['movies']})
    info = movies.server_info()
    check('movies alone: serverInfo’s media and parts say movies', info['media'] == ['movies'] and 'movies' in info['parts']
          and not {'shows', 'books'} & set(info['parts']), str(info))
    reply = movies.library()
    check('movies alone: the library has no shows, and only Radarr and Jellyfin count as not answering',
          reply['shows'] == [] and sorted(reply['errors']) == ['jellyfin', 'radarr'], str(reply['errors']))
    rows = {'featured': [{'type': 'movie', 'id': 1}, {'type': 'tv', 'id': 2}], 'shows': [{'type': 'tv', 'id': 3}],
            'because': [{'type': 'tv', 'id': 4, 'results': [{'type': 'movie', 'id': 5}]},
                        {'type': 'movie', 'id': 6, 'results': [{'type': 'tv', 'id': 7}, {'type': 'movie', 'id': 8}]}],
            'people': [{'id': 9, 'name': 'Made-Up Person'}]}
    shown = movies.as_offered('browse', rows)
    check('movies alone: Discover’s lists leave out the shows, however deep',
          shown == {'featured': [{'type': 'movie', 'id': 1}], 'shows': [],
                    'because': [{'type': 'movie', 'id': 6, 'results': [{'type': 'movie', 'id': 8}]}],
                    'people': [{'id': 9, 'name': 'Made-Up Person'}]}, json.dumps(shown))
    check('movies alone: a call that isn’t for movies and shows is left as it is',
          movies.as_offered('downloads', rows) == rows)
    try:
        movies.answer(json.dumps({'action': 'bookLibrary'}))
        outcome = 'answered'
    except movies.Refused as refused:
        outcome = str(refused)
    check('movies alone: Books’ calls are refused, naming Audiobookshelf', 'doesn’t have Audiobookshelf' in outcome, outcome)

    every = {**made_up('prowlarr', 'radarr', 'sonarr', 'jellyfin', 'seerr', 'bazarr'),
             'audiobookshelf': {'url': CLOSED, 'login': {}},
             'services': {name: f'launchd:local.media-manager.{name}' for name in
                          ('radarr', 'sonarr', 'prowlarr', 'bazarr', 'seerr', 'audiobookshelf')}}
    shows = helper_for(home, 'shows', {**every, 'kinds': ['shows']})
    info = shows.server_info()
    check('shows alone after all three: serverInfo says shows, and no books though Audiobookshelf’s settings stay',
          info['media'] == ['shows'] and not {'movies', 'books'} & set(info['parts']), str(info))
    check('shows alone after all three: Server Details leaves out Radarr and Audiobookshelf',
          list(shows.SERVICES) == ['sonarr', 'prowlarr', 'bazarr', 'seerr'], str(list(shows.SERVICES)))
    shown = shows.as_offered('requests', {'requests': [{'type': 'movie', 'id': 1}, {'type': 'tv', 'id': 2}]})
    check('shows alone: requests leave out the movies', shown == {'requests': [{'type': 'tv', 'id': 2}]}, str(shown))
    status = Path(tempfile.mkdtemp(dir=home), 'status.json')
    status.write_text(json.dumps({'jobs': [{'key': 'movie:1', 'state': 'probing'}, {'key': 'tv:2', 'state': 'probing'}]}))
    shows.SELECTOR = {'status': str(status)}
    jobs = [j['key'] for j in shows.selector_jobs()]
    check('shows alone: the selector’s movie jobs from before are no one’s request', jobs == ['tv:2'], str(jobs))

    old = helper_for(home, 'old', every)
    info = old.server_info()
    check('a server set up before setup asked is for every kind it has', info['media'] == ['movies', 'shows', 'books']
          and {'movies', 'shows', 'books'} <= set(info['parts']), str(info))
    rows = {'trending': [{'type': 'movie', 'id': 1}, {'type': 'tv', 'id': 2}]}
    check('and its Discover is as it was', old.as_offered('browse', rows) == rows)
    old_video = helper_for(home, 'old_video', {k: v for k, v in every.items() if k != 'audiobookshelf'})
    check('one without Audiobookshelf is for movies and shows', old_video.server_info()['media'] == ['movies', 'shows'],
          str(old_video.server_info()['media']))


def main():
    home = tempfile.mkdtemp(prefix='kinds-')
    real_input = builtins.input
    try:
        os.environ['HOME'] = home
        setup = load(ROOT / 'server/setup.py', 'setup_under_test')
        setup.PROGRESS = Path(home, 'progress.jsonl')
        setup_kinds(load(ROOT / 'server/setup.py', 'setup_kinds'))
        setup_window(load(ROOT / 'server/setup.py', 'setup_window'), home)
        setup_runs(load(ROOT / 'server/setup.py', 'setup_runs'), home)
        setup_services(setup, home)
        setup_shelfmark(load(ROOT / 'server/setup.py', 'setup_shelfmark'))
        helper_kinds(home)
    finally:
        builtins.input = real_input
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/kinds.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'{len(RESULTS) - len(failed)} passed, {len(failed)} failed')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
