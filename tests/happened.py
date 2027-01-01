#!/usr/bin/env python3
"""What became of a request, on a server without a media selector, checked on server/helper.py with every service made
up, changing nothing real:

    tests/happened.py

A new server has no selector: Radarr and Sonarr search once, as they're given a title, and after that take only a copy
a site's feed lists as new. `requests` gives each request that isn't in the library, isn't downloading and that no
selector job is about a row in `looking`, as the selector's, with no state and a sentence saying what happened. This
loads the helper from this checkout with a temporary state folder (MEDIA_MANAGER_HOME) holding a made-up settings.json,
and swaps Radarr's, Sonarr's and Seerr's answers for fakes. Runs anywhere Python 3 does, in a second. Each check is
printed with PASS or FAIL, and all of them are saved in results/happened.json; it exits 1 if any fails.

What is checked:
- A movie Radarr searched for and took nothing: when, and that it takes one if a site lists a new copy.
- Searching now, never searched, not monitored, not out yet (with its date), a failed download and why, a grab that
  isn't downloading, and one Radarr wasn't given.
- What stops Radarr for every title: no download client (no VPN), no search sites, every site off after failures.
- A title in the library, in the queue or that a selector job is about gets no row; nor does any title on a server
  with a selector, whose Radarr and Sonarr have no search sites of their own.
- A show: a row for each season asked for with aired episodes missing, naming them; one for a season not aired yet.
- Radarr not answering leaves the list as it was.
"""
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
NOW = time.time()


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def load(home):
    settings = {'media': home, 'services': {},
                **{name: {'url': CLOSED, 'key': 'made-up'} for name in ('jellyfin', 'radarr', 'sonarr', 'prowlarr', 'seerr')}}
    Path(home, 'settings.json').write_text(json.dumps(settings))
    os.environ['MEDIA_MANAGER_HOME'] = home
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('helper_under_test', ROOT / 'server/helper.py')
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    return helper


def iso(stamp):
    return time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(stamp))


def movie(id, tmdb, **more):
    return {'id': id, 'tmdbId': tmdb, 'title': f'Made-Up Movie {id}', 'hasFile': False, 'monitored': True, 'isAvailable': True,
            'minimumAvailability': 'released', 'added': iso(NOW - 3 * 86400), 'images': [], **more}


def request(id, kind, tmdb=None, tvdb=None, seasons=(), status='Looking or downloading'):
    return {'id': id, 'type': kind, 'title': f'Made-Up {kind} {id}', 'year': '2026', 'picture': None, 'status': status,
            'seasons': list(seasons), 'tmdbId': tmdb, 'tvdbId': tvdb, 'done': False}


class Fake:
    """Radarr's and Sonarr's answers, by path."""
    def __init__(self):
        self.clients = {'radarr': [{'enable': True}], 'sonarr': [{'enable': True}]}
        self.sites = {'radarr': [{'id': 1, 'enableAutomaticSearch': True}, {'id': 2, 'enableRss': True}],
                      'sonarr': [{'id': 1, 'enableAutomaticSearch': True}]}
        self.status = {'radarr': [], 'sonarr': []}
        self.queue = {'radarr': [], 'sonarr': []}
        self.movies, self.history, self.shows, self.episodes = [], {}, [], {}
        self.asked = []
        self.down = set()

    def __call__(self, app, path, timeout=5):
        self.asked.append((app, path))
        if app in self.down:
            raise OSError('not answering')
        if path == 'downloadclient':
            return self.clients[app]
        if path == 'indexer':
            return self.sites[app]
        if path == 'indexerstatus':
            return self.status[app]
        if path.startswith('queue?'):
            return {'records': self.queue[app]}
        if path == 'movie':
            return self.movies
        if path == 'series':
            return self.shows
        if path.startswith('history/'):
            return self.history.get(path, [])
        if path.startswith('episode?seriesId='):
            return self.episodes.get(int(path.split('=')[1]), [])
        raise AssertionError(path)


def said(h, fake, requests, looking=()):
    h.arr = fake
    return {(row['tmdbId'] or row['tvdbId'], row['season']): row for row in h.what_happened(requests, list(looking))}


def main():
    home = tempfile.mkdtemp(prefix='happened-')
    try:
        run(load(home))
    finally:
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/happened.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/happened.json')
    sys.exit(1 if failed else 0)


def run(h):
    fake = Fake()
    fake.movies = [
        movie(1, 101, lastSearchTime=iso(NOW - 2 * 3600)),     # Searched two hours ago, nothing taken.
        movie(2, 102, added=iso(NOW - 30)),     # Just given to Radarr.
        movie(3, 103),     # Never searched.
        movie(4, 104, monitored=False),
        movie(5, 105, isAvailable=False, digitalRelease='2099-03-04T00:00:00Z', physicalRelease='2099-05-01T00:00:00Z'),
        movie(6, 106, lastSearchTime=iso(NOW - 3 * 3600)),     # A failed download since.
        movie(7, 107, lastSearchTime=iso(NOW - 3 * 3600)),     # Grabbed since, not in the queue.
        movie(8, 108, hasFile=True),
        movie(9, 109),     # Downloading.
        movie(10, 110, isAvailable=False),     # No release date.
    ]
    fake.history = {
        'history/movie?movieId=6': [{'eventType': 'grabbed', 'date': iso(NOW - 3 * 3600)},
                                    {'eventType': 'downloadFailed', 'date': iso(NOW - 2 * 3600),
                                     'data': {'message': 'The torrent’s address couldn’t be found.'}}],
        'history/movie?movieId=7': [{'eventType': 'grabbed', 'date': iso(NOW - 600)}],
    }
    fake.queue['radarr'] = [{'movieId': 9}]
    asked = [request(i, 'movie', tmdb=100 + i) for i in range(1, 11)] + [request(11, 'movie', tmdb=111)]
    rows = said(h, fake, asked)
    line = lambda tmdb: (rows.get((tmdb, None)) or {}).get('reason', '')
    check('A movie Radarr searched for and took nothing says when, and what happens next',
          line(101) == 'Radarr searched 2 hours ago and found no copy it would take. It takes one if a site lists a new copy.', line(101))
    check('…as a row like the selector\'s, with no state, for Choose a Copy', rows[(101, None)]['state'] is None
          and rows[(101, None)]['id'] == 'movie:1' and rows[(101, None)]['upgrade'] is False and rows[(101, None)]['allowed'] == [],
          str(rows[(101, None)]))
    check('One just given to Radarr is being searched for', line(102) == 'Radarr is searching for it.', line(102))
    check('One never searched says so', line(103) == 'Radarr hasn’t searched for it.', line(103))
    check('One not monitored says so', line(104) == 'Radarr isn’t looking for it: it’s not monitored there.', line(104))
    check('One not out yet says when it is', line(105) == 'Not out until Mar 4, 2099. Radarr takes a copy when one turns up after that.',
          line(105))
    check('…or that it has no date yet', line(110).startswith('Not out yet.'), line(110))
    check('A failed download says why, and that Radarr takes another',
          line(106) == 'The download failed (The torrent’s address couldn’t be found) 2 hours ago. Radarr takes another copy when it '
                       'finds one.', line(106))
    check('A grab that isn\'t downloading says so', line(107).startswith('Radarr took a copy 10 minutes ago, but it isn’t downloading'),
          line(107))
    check('A movie in the library, or downloading, has no row', (108, None) not in rows and (109, None) not in rows, str(sorted(rows)))
    check('One Radarr wasn\'t given says so', line(111) == 'Radarr hasn’t been given it yet.', line(111))
    briefs = {tmdb: (rows.get((tmdb, None)) or {}).get('brief') for tmdb in (101, 102, 103, 104, 105, 106, 107, 110, 111)}
    check('Each row has a few words for a one-line row', briefs == {
        101: 'No copy found yet', 102: 'Searching', 103: 'Not searched yet', 104: 'Not monitored', 105: 'Not out yet',
        106: 'Download failed', 107: 'Not downloading', 110: 'Not out yet', 111: 'Not added yet'}, str(briefs))
    try:
        title = h.brief({'id': 5, 'title': 'Made Up', 'releaseDate': '2020-01-01'}, 'movie')['title']
    except Exception as error:
        title = repr(error)
    check('…and Discover’s own brief of a title still works beside them', title == 'Made Up', title)

    told = [{'id': 'movie:1', 'tmdbId': 101, 'tvdbId': None}]
    check('A title a selector job is about has no row of these', (101, None) not in said(h, fake, asked[:1], told))
    check('Nor one already in the library, declined or waiting for approval',
          not said(h, fake, [{**asked[0], 'done': True}, request(12, 'movie', tmdb=101, status='Declined'),
                             request(13, 'movie', tmdb=101, status='Waiting for approval')]))

    # What stops Radarr for every title.
    fake.clients['radarr'] = []
    check('No download client: nothing can download until the server has a VPN',
          said(h, fake, asked[:1])[(101, None)]['reason'].startswith('Nothing can download yet: this server needs a VPN first.')
          and said(h, fake, asked[:1])[(101, None)]['brief'] == 'Downloads are off')
    vpn, h.VPN = h.VPN, {'kind': 'wireguard', 'status': '/nonexistent'}
    row = said(h, fake, asked[:1])[(101, None)]
    check('…or, with a VPN, that Radarr has no download client', row['reason'] == 'Radarr has no download client. Server '
          'Details says what’s missing.' and row['brief'] == 'No download client', str(row))
    h.VPN = vpn
    fake.clients['radarr'], fake.sites['radarr'] = [{'enable': True}], []
    check('No search sites: add one in Prowlarr', said(h, fake, asked[:1])[(101, None)]['reason'].startswith(
        'Radarr has no search sites to look on. Add one in Prowlarr'))
    fake.sites['radarr'] = [{'id': 1, 'enableAutomaticSearch': True}, {'id': 2, 'enableRss': True}]
    fake.status['radarr'] = [{'indexerId': 1, 'disabledTill': iso(NOW + 25 * 60 + 20)}, {'indexerId': 2, 'disabledTill': iso(NOW + 3 * 3600)}]
    reason = said(h, fake, asked[:1])[(101, None)]['reason']
    check('Every site off after failures: for how much longer', reason == 'Every search site is off after failures for another 25 '
          'minutes, so Radarr can’t look.', reason)
    fake.status['radarr'] = [{'indexerId': 1, 'disabledTill': iso(NOW + 600)}]
    check('…but not while one is still on', said(h, fake, asked[:1])[(101, None)]['reason'].startswith('Radarr searched'))
    fake.status['radarr'] = []
    fake.asked.clear()
    said(h, fake, asked[:3])
    check('What Radarr can do is read once for all its titles', sum(1 for a in fake.asked if a[1] == 'indexer') == 1, str(fake.asked))

    # A show.
    fake.shows = [{'id': 20, 'tvdbId': 2000, 'tmdbId': 3000, 'title': 'Made-Up Show', 'added': iso(NOW - 86400), 'images': []}]
    episode = lambda id, season, number, aired, **more: {'id': id, 'seasonNumber': season, 'episodeNumber': number,
                                                         'airDateUtc': iso(aired), 'hasFile': False, 'monitored': True, **more}
    fake.episodes[20] = [episode(201, 1, 1, NOW - 9 * 86400, hasFile=True), episode(202, 1, 2, NOW - 8 * 86400,
                                                                                    lastSearchTime=iso(NOW - 5 * 3600)),
                         episode(203, 1, 3, NOW - 7 * 86400, lastSearchTime=iso(NOW - 4 * 3600)),
                         episode(211, 2, 1, NOW - 86400), episode(212, 2, 2, NOW - 3600),
                         episode(221, 3, 1, 4102444800), episode(222, 3, 2, 4103049600),
                         episode(231, 4, 1, NOW - 86400, hasFile=True)]
    fake.queue['sonarr'] = [{'episodeId': 211}]
    rows = said(h, fake, [request(30, 'tv', tmdb=3000, tvdb=2000, seasons=(1, 2, 3, 4), status='Partly in your library')])
    one, two, three = rows.get((3000, 1)) or {}, rows.get((3000, 2)) or {}, rows.get((3000, 3)) or {}
    check('A season with aired episodes missing says what happened, naming those', one.get('episodes') == [2, 3]
          and one.get('reason') == 'Sonarr searched 4 hours ago and found no copy it would take. It takes one if a site lists a new copy.',
          str(one))
    check('…leaving out one downloading', two.get('episodes') == [2] and two.get('reason') == 'Sonarr hasn’t searched for it.', str(two))
    check('…in few words, too', (one.get('brief'), two.get('brief'), three.get('brief')) ==
          ('No copy found yet', 'Not searched yet', 'Not aired yet'))
    check('A season not aired yet says when it starts', three.get('reason') == 'Season 3 starts Jan 1, 2100. Sonarr takes each episode '
          'when a copy turns up after it airs.' and three.get('episodes') == [1, 2], str(three))
    check('A season all in the library has no row', (3000, 4) not in rows, str(sorted(rows)))
    check('Each row names the show, by both its numbers', one.get('title') == 'Made-Up Show' and one.get('tvdbId') == 2000
          and one.get('id') == 'tv:202', str(one))
    fake.episodes[20] += [episode(241, 5, 1, -480000000, hasFile=True), episode(242, 5, 2, -479000000)]
    five = said(h, fake, [request(32, 'tv', tmdb=3000, tvdb=2000, seasons=(5,), status='Partly in your library')]).get((3000, 5)) or {}
    check('A season from the 1950s has aired: its missing episode is named', five.get('episodes') == [2]
          and five.get('brief') == 'Not searched yet', str(five))
    fake.episodes[20] = fake.episodes[20][:-2]
    # Radarr and Sonarr hanging: each list waits out its timeout, but both at once.
    def hangs(app, path, timeout=5):
        if path in ('movie', 'series'):
            time.sleep(0.4)
        return fake(app, path, timeout)
    began = time.monotonic()
    h.arr = hangs
    h.what_happened([request(1, 'movie', tmdb=101), request(31, 'tv', tmdb=3000, tvdb=2000)], [])
    took = time.monotonic() - began
    check('Radarr’s and Sonarr’s are read at once', took < 0.75, f'{took:.2f} s')
    every = said(h, fake, [request(31, 'tv', tmdb=3000, tvdb=2000)])
    check('A request naming no season is about every one', sorted(k[1] for k in every) == [1, 2, 3], str(sorted(every)))

    # Radarr not answering; a server with a selector.
    fake.down = {'radarr'}
    check('Radarr not answering leaves its titles without a row', not said(h, fake, asked[:3]))
    fake.down = set()
    h.seerr = lambda: type('App', (), {'api': None})()
    h.seerr_requests = lambda api: []
    h.title_names = lambda app, keys: {}
    h.SELECTOR = None
    real = h.what_happened
    h.what_happened = lambda listed, looking: [{'id': 'x'}]
    check('`requests` adds them to `looking`', h.requests()['looking'] == [{'id': 'x'}])
    h.SELECTOR = {'status': '/nonexistent', 'agent': 'made.up'}
    check('…but not on a server with a selector, whose Radarr has no search sites', h.requests()['looking'] == [])
    h.what_happened = lambda listed, looking: 1 / 0
    h.SELECTOR = None
    check('…and a failure there leaves the list as it was', h.requests() == {'requests': [], 'looking': []})
    h.what_happened = real


if __name__ == '__main__':
    main()
